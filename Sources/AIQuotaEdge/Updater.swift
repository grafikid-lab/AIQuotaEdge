import AppKit
import CryptoKit
import Foundation

/// Mise à jour depuis les releases GitHub du dépôt.
/// Vérification : au plus une fois par jour (si activée) et à la demande.
/// Installation, toujours sur clic : télécharge AIQuotaEdge.zip et AIQuotaEdge.zip.sha256,
/// vérifie l'empreinte, l'identifiant du paquet, la version et la signature, remplace l'app puis la relance.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    static let repo = "grafikid-lab/AIQuotaEdge"

    struct Release: Equatable {
        let version: String
        let page: URL
        let zip: URL?
        let checksum: URL?
        /// Installable sur place seulement si la release fournit l'archive et son empreinte.
        var installable: Bool { zip != nil && checksum != nil }
    }

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastCheck: Date?
    @Published var autoCheck: Bool {
        didSet {
            UserDefaults.standard.set(autoCheck, forKey: "autoCheckUpdates")
            if autoCheck { checkIfDue() }
        }
    }

    let current: String
    let build: String
    private var timer: Timer?

    var available: Release? {
        if case .available(let r) = phase { return r }
        return nil
    }

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        current = info["CFBundleShortVersionString"] as? String ?? "0"
        build = info["CFBundleVersion"] as? String ?? ""
        autoCheck = UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true
        lastCheck = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date
    }

    /// Lancé au démarrage : première vérification après quelques secondes, puis contrôle toutes les heures.
    func start() {
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            checkIfDue()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated { Updater.shared.checkIfDue() }
        }
    }

    func checkIfDue() {
        guard autoCheck else { return }
        if let d = lastCheck, Date().timeIntervalSince(d) < 86_400 { return }
        check(silent: true)
    }

    /// `silent` : une vérification automatique qui échoue (hors ligne) ne laisse pas de message d'erreur.
    func check(silent: Bool = false) {
        switch phase {
        case .checking, .installing: return
        default: break
        }
        phase = .checking
        Task {
            do {
                let r = try await fetchLatest()
                lastCheck = Date()
                UserDefaults.standard.set(lastCheck, forKey: "lastUpdateCheck")
                if let r, Self.compare(r.version, current) > 0 {
                    phase = .available(r)
                } else {
                    phase = .upToDate
                }
            } catch {
                phase = silent ? .idle : .failed(Self.message(error))
            }
        }
    }

    func install() {
        guard let r = available else { return }
        guard r.installable, let zip = r.zip, let sum = r.checksum else {
            NSWorkspace.shared.open(r.page)
            return
        }
        phase = .installing("Téléchargement…")
        Task {
            do {
                try await perform(r, zip: zip, checksum: sum)
            } catch {
                phase = .failed(Self.message(error))
            }
        }
    }

    // MARK: Lecture de la release

    /// `AIQUOTAEDGE_UPDATE_FEED` remplace l'adresse de l'API (tests locaux, URL file:// acceptées).
    private var testFeed: String? { ProcessInfo.processInfo.environment["AIQUOTAEDGE_UPDATE_FEED"] }

    private func fetchLatest() async throws -> Release? {
        let url = testFeed.flatMap(URL.init(string:)) ?? URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("AIQuotaEdge/\(current)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse {
            if h.statusCode == 404 { return nil }  // aucune release publiée
            guard h.statusCode == 200 else { throw Failure("GitHub a répondu \(h.statusCode). Réessaie plus tard.") }
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let page = (obj["html_url"] as? String).flatMap(URL.init(string:))
        else { throw Failure("Réponse de GitHub illisible.") }
        let assets = obj["assets"] as? [[String: Any]] ?? []
        func asset(_ name: String) -> URL? {
            assets.first { $0["name"] as? String == name }
                .flatMap { ($0["browser_download_url"] as? String).flatMap(URL.init(string:)) }
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, page: page, zip: asset("AIQuotaEdge.zip"), checksum: asset("AIQuotaEdge.zip.sha256"))
    }

    // MARK: Installation

    private func perform(_ r: Release, zip: URL, checksum: URL) async throws {
        try checkSource(zip)
        try checkSource(checksum)
        let fm = FileManager.default
        let target = Bundle.main.bundleURL.standardizedFileURL
        let parent = target.deletingLastPathComponent()
        guard target.pathExtension == "app" else { throw Failure("L'app ne tourne pas depuis un paquet .app.") }
        guard fm.isWritableFile(atPath: parent.path), fm.isWritableFile(atPath: target.path) else {
            throw Failure("Pas le droit de remplacer l'app dans \(parent.path). Télécharge la version depuis sa page GitHub.")
        }

        // Dossier de travail sur le même volume que l'app, pour un remplacement atomique.
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? fm.removeItem(at: work) }

        let expected = try await fetchChecksum(checksum)
        let archive = work.appendingPathComponent("AIQuotaEdge.zip")
        let (tmp, resp) = try await URLSession.shared.download(from: zip)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
            throw Failure("Téléchargement refusé par GitHub (\(h.statusCode)).")
        }
        try fm.moveItem(at: tmp, to: archive)

        phase = .installing("Vérification…")
        let digest = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        guard digest == expected else {
            throw Failure("L'archive téléchargée ne correspond pas à son empreinte SHA-256 : installation annulée.")
        }
        let out = work.appendingPathComponent("extrait")
        try Self.run("/usr/bin/ditto", ["-x", "-k", archive.path, out.path], what: "Décompression")
        let app = out.appendingPathComponent("AIQuotaEdge.app")
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              let v = info["CFBundleShortVersionString"] as? String, Self.compare(v, current) > 0
        else { throw Failure("L'archive ne contient pas une version plus récente d'AI Quota Edge.") }
        try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], what: "Contrôle de la signature")
        try? Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path], what: "")

        phase = .installing("Installation…")
        _ = try fm.replaceItemAt(target, withItemAt: app, backupItemName: nil, options: [])
        relaunch(target)
    }

    private func fetchChecksum(_ url: URL) async throws -> String {
        let (data, resp) = try await URLSession.shared.data(from: url)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
            throw Failure("Empreinte SHA-256 introuvable (\(h.statusCode)).")
        }
        guard let first = String(data: data, encoding: .utf8)?.split(whereSeparator: \.isWhitespace).first,
              first.count == 64, first.allSatisfy(\.isHexDigit)
        else { throw Failure("Empreinte SHA-256 illisible.") }
        return first.lowercased()
    }

    /// Téléchargements limités à GitHub en HTTPS (et aux fichiers locaux en mode test).
    private func checkSource(_ url: URL) throws {
        if url.isFileURL, testFeed != nil { return }
        let host = url.host?.lowercased() ?? ""
        guard url.scheme == "https", host == "github.com" || host.hasSuffix(".github.com") || host.hasSuffix(".githubusercontent.com")
        else { throw Failure("Adresse de téléchargement inattendue : \(url.absoluteString)") }
    }

    /// Relance l'app remplacée une fois ce processus terminé.
    private func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                       "sh", String(ProcessInfo.processInfo.processIdentifier), app.path]
        try? p.run()
        NSApp.terminate(nil)
    }

    // MARK: Outils

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    static func message(_ e: Error) -> String {
        if let u = e as? URLError, [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost].contains(u.code) {
            return "GitHub injoignable. Vérifie la connexion puis réessaie."
        }
        return (e as? LocalizedError)?.errorDescription ?? e.localizedDescription
    }

    /// Compare deux versions « 1.10.2 » composante par composante : -1, 0 ou 1.
    static func compare(_ a: String, _ b: String) -> Int {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q ? -1 : 1 }
        }
        return 0
    }

    static func run(_ exe: String, _ args: [String], what: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure("\(what) : échec (code \(p.terminationStatus)).") }
    }
}
