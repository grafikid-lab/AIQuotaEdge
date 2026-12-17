import Foundation

/// Tarif API en dollars par million de tokens.
struct Price: Codable, Equatable {
    var input: Double
    var output: Double
    var cacheRead: Double
    var cacheWrite5m: Double
    var cacheWrite1h: Double
}

/// Fichier `Resources/prices.json` du dépôt.
struct PriceFile: Codable, Equatable {
    var version: Int
    var updated: String
    var models: [String: Price]
    var aliases: [String: String]?

    /// Refuse une liste incomplète ou aberrante plutôt que de fausser les coûts.
    var isValid: Bool {
        version == 1 && updated.count == 10 && !models.isEmpty && models.values.allSatisfy { p in
            [p.input, p.output, p.cacheRead, p.cacheWrite5m, p.cacheWrite1h].allSatisfy { $0.isFinite && $0 >= 0 && $0 < 10_000 }
        }
    }
}

/// Grille de prix : la copie livrée avec l'app, remplacée par la dernière liste publiée sur GitHub
/// si elle est plus récente. Téléchargée au plus une fois par jour, sans rien envoyer de ce Mac.
/// Un modèle absent n'est pas compté : il apparaît dans `unpriced` pour que l'écart reste visible.
final class PriceList: ObservableObject, @unchecked Sendable {
    static let shared = PriceList()
    static let remote = URL(string: "https://raw.githubusercontent.com/grafikid-lab/AIQuotaEdge/main/Resources/prices.json")!

    private let lock = NSLock()
    private var file: PriceFile
    @MainActor @Published private(set) var updated: String
    @MainActor @Published var keepUpdated: Bool {
        didSet {
            UserDefaults.standard.set(keepUpdated, forKey: "updatePrices")
            if keepUpdated { refreshIfDue() }
        }
    }
    private var timer: Timer?

    private static var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIQuotaEdge/prices.json")
    }

    private init() {
        let bundled = Bundle.main.url(forResource: "prices", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(PriceFile.self, from: $0) }
        let cached = (try? Data(contentsOf: Self.cacheURL)).flatMap { try? JSONDecoder().decode(PriceFile.self, from: $0) }
        let candidates = [bundled, cached].compactMap { $0 }.filter(\.isValid)
        let best = candidates.max { $0.updated < $1.updated } ?? PriceFile(version: 1, updated: "", models: [:], aliases: nil)
        file = best
        _updated = Published(initialValue: best.updated)
        _keepUpdated = Published(initialValue: UserDefaults.standard.object(forKey: "updatePrices") as? Bool ?? true)
    }

    /// Prix d'un modèle : nom exact, alias de la liste, puis nom simplifié
    /// (minuscules, points en tirets, sans date ni suffixe de réflexion).
    func price(_ model: String) -> Price? {
        lock.lock(); defer { lock.unlock() }
        if let p = file.models[model] { return p }
        if let a = file.aliases?[model], let p = file.models[a] { return p }
        var m = model.lowercased().replacingOccurrences(of: ".", with: "-")
        if let r = m.range(of: #"-20\d{6}$"#, options: .regularExpression) { m.removeSubrange(r) }
        for suffix in ["-thinking", "-xhigh", "-high", "-medium", "-low", "-fast"] where m.hasSuffix(suffix) {
            m.removeLast(suffix.count)
        }
        if let p = file.models[m] { return p }
        if let a = file.aliases?[m], let p = file.models[a] { return p }
        // Les noms OpenAI gardent leurs points (« gpt-5.6-luna »).
        return file.models.first { $0.key.replacingOccurrences(of: ".", with: "-") == m }?.value
    }

    // MARK: Mise à jour

    /// Adopte une liste plus récente (ou corrigée le même jour) ; vrai si elle remplace l'actuelle.
    private func adopt(_ fresh: PriceFile) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard fresh.updated > file.updated || (fresh.updated == file.updated && fresh != file) else { return false }
        file = fresh
        return true
    }

    @MainActor func start() {
        Task {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            refreshIfDue()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated { PriceList.shared.refreshIfDue() }
        }
    }

    @MainActor func refreshIfDue() {
        guard keepUpdated else { return }
        if let last = UserDefaults.standard.object(forKey: "lastPriceCheck") as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        Task { await refresh() }
    }

    @MainActor func refresh() async {
        UserDefaults.standard.set(Date(), forKey: "lastPriceCheck")
        var req = URLRequest(url: Self.remote, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("AIQuotaEdge", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let fresh = try? JSONDecoder().decode(PriceFile.self, from: data), fresh.isValid else { return }
        guard adopt(fresh) else { return }
        try? FileManager.default.createDirectory(at: Self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.cacheURL, options: .atomic)
        updated = fresh.updated
        UsageStore.shared.refresh()
    }
}
