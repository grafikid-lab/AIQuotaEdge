import Foundation

/// Limites lues en direct auprès des outils officiels, qui gèrent eux-mêmes leur connexion :
/// AI Quota Edge ne lit aucun jeton et n'envoie aucun message à un modèle.
/// - Claude Code : requête de contrôle `get_usage` (les mêmes chiffres que /usage), sans outil, MCP ni hook.
/// - Codex : `codex app-server`, méthode `account/rateLimits/read`.
/// Chaque lecture réussie reste valable quelques minutes ; un échec espace les tentatives.
final class LiveLimits: @unchecked Sendable {
    static let shared = LiveLimits()

    enum Failure: Error, Equatable {
        case missing, signIn, noPlan, outdated, unreachable

        func message(_ tool: String) -> String {
            switch self {
            case .missing: return "\(tool) introuvable sur ce Mac."
            case .signIn: return "\(tool) n'est pas connecté à un compte."
            case .noPlan: return "\(tool) n'a pas de limites de forfait (connexion par clé API ?)."
            case .outdated: return "\(tool) est trop ancien pour donner ses limites : mets-le à jour."
            case .unreachable: return "\(tool) n'a pas répondu."
            }
        }
    }

    final class Slot {
        var usage: Usage?
        var attempt: Date?
        var failure: Failure?
        var failures = 0
        var running = false
    }

    private let lock = NSLock()
    private let claudeSlot = Slot(), codexSlot = Slot()

    /// Une lecture réussie reste fraîche ce temps-là.
    static let freshness: TimeInterval = 180

    func claude(force: Bool) -> (Usage?, Failure?) { read(claudeSlot, force: force, ClaudeLive.fetch) }
    func codex(force: Bool) -> (Usage?, Failure?) { read(codexSlot, force: force, CodexLive.fetch) }

    private func read(_ slot: Slot, force: Bool, _ fetch: () -> Result<Usage, Failure>) -> (Usage?, Failure?) {
        lock.lock()
        let due = !slot.running && (force || slot.attempt.map { Date().timeIntervalSince($0) >= Self.wait(slot) } ?? true)
        if due { slot.running = true }
        lock.unlock()
        if due {
            let r = fetch()
            lock.lock()
            slot.attempt = Date()
            slot.running = false
            switch r {
            case .success(let u): slot.usage = u; slot.failure = nil; slot.failures = 0
            case .failure(let f): slot.failure = f; slot.failures += 1
            }
            lock.unlock()
        }
        lock.lock(); defer { lock.unlock() }
        return (Self.current(slot.usage), slot.failure)
    }

    /// Attente avant la tentative suivante : courte après un succès, doublée à chaque échec réseau,
    /// longue pour ce que seule la personne peut régler (installation, connexion, mise à jour).
    private static func wait(_ s: Slot) -> TimeInterval {
        switch s.failure {
        case nil: return freshness
        case .unreachable?: return min(1800, 300 * Double(1 << min(3, max(0, s.failures - 1))))
        default: return 1800
        }
    }

    /// Retire les fenêtres déjà remises à zéro, sans inventer un 0 % : du travail ailleurs
    /// a pu entamer la fenêtre suivante avant la prochaine lecture.
    private static func current(_ u: Usage?) -> Usage? {
        guard var u else { return nil }
        if u.short?.isExpired == true { u.short = nil }
        if u.long?.isExpired == true { u.long = nil }
        return u.short == nil && u.long == nil ? nil : u
    }
}

// MARK: - Claude Code

enum ClaudeLive {
    /// Préférences de confidentialité et réseau que la personne garde dans ses réglages Claude Code,
    /// ignorés par `--setting-sources ""` et donc recopiés dans l'environnement.
    static let carried = ["DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC",
                          "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "NODE_EXTRA_CA_CERTS"]

    static func fetch() -> Result<Usage, LiveLimits.Failure> {
        guard let exe = Tools.find("claude") else { return .failure(.missing) }
        let args = ["--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}",
                    "--setting-sources", "", "--settings", "{\"disableAllHooks\":true}"]
        guard let ch = LineChannel(exe, args, environment: environment()) else { return .failure(.unreachable) }
        defer { ch.close() }
        let deadline = Date().addingTimeInterval(25)
        func ask(_ id: String, _ request: [String: Any]) -> Result<[String: Any], LiveLimits.Failure> {
            guard ch.send(["type": "control_request", "request_id": id, "request": request]) else { return .failure(.unreachable) }
            guard let m = ch.wait(until: deadline, { m in
                m["type"] as? String == "control_response" && (m["response"] as? [String: Any])?["request_id"] as? String == id
            }), let r = m["response"] as? [String: Any] else { return .failure(.unreachable) }
            guard r["subtype"] as? String == "success" else {
                let e = (r["error"] as? String ?? "").lowercased()
                if e.contains("unsupported") || e.contains("unknown") { return .failure(.outdated) }
                if e.contains("login") || e.contains("log in") || e.contains("auth") { return .failure(.signIn) }
                return .failure(.unreachable)
            }
            return .success(r["response"] as? [String: Any] ?? [:])
        }
        return ask("initialize", ["subtype": "initialize"])
            .flatMap { _ in ask("usage", ["subtype": "get_usage", "skip_behaviors": true]) }
            .flatMap(parse)
    }

    static func parse(_ r: [String: Any]) -> Result<Usage, LiveLimits.Failure> {
        guard r["rate_limits_available"] as? Bool == true, let limits = r["rate_limits"] as? [String: Any] else {
            return .failure(.noPlan)
        }
        func window(_ key: String, _ label: String) -> QuotaWindow? {
            guard let w = limits[key] as? [String: Any],
                  let p = (w["utilization_precise"] as? NSNumber ?? w["utilization"] as? NSNumber)?.doubleValue,
                  p.isFinite else { return nil }
            return QuotaWindow(label: label, usedPercent: min(100, max(0, p)),
                               resetsAt: (w["resets_at"] as? String).flatMap(parseISO))
        }
        let short = window("five_hour", "5 h"), long = window("seven_day", "7 j")
        guard short != nil || long != nil else { return .failure(.noPlan) }
        let plan = (r["subscription_type"] as? String).flatMap { $0.isEmpty ? nil : $0.prefix(1).uppercased() + $0.dropFirst() }
        return .success(Usage(short: short, long: long, plan: plan, measuredAt: Date()))
    }

    /// L'environnement de l'app, sans les jetons ni le routage qu'un autre outil aurait pu y laisser :
    /// la connexion reste celle de Claude Code. Jamais de mise à jour automatique pendant la lecture.
    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter {
            carried.contains($0.key) || !($0.key.hasPrefix("CLAUDE") || $0.key.hasPrefix("ANTHROPIC"))
        }
        env["PATH"] = Tools.searchPath
        env["DISABLE_AUTOUPDATER"] = "1"
        let settings = Tools.home.appendingPathComponent(".claude/settings.json")
        if let data = try? Data(contentsOf: settings),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let vars = json["env"] as? [String: Any] {
            for key in carried {
                switch vars[key] {
                case let s as String: env[key] = s
                case let n as NSNumber:
                    env[key] = CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
                default: break
                }
            }
        }
        return env
    }
}

/// Secours : l'historique que l'app Claude tient sur ce Mac quand son icône de barre des menus est active
/// (un pourcentage par fenêtre toutes les quelques minutes, sans heure de remise à zéro).
enum ClaudeAppHistory {
    static let file = Tools.home.appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")

    static func recent(maxAge: TimeInterval = 1800) -> Usage? {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["version"] as? Int == 2,
              let last = (json["samples"] as? [[String: Any]])?.last,
              let ms = (last["t"] as? NSNumber)?.doubleValue,
              let u = last["u"] as? [String: Any] else { return nil }
        let at = Date(timeIntervalSince1970: ms / 1000)
        guard Date().timeIntervalSince(at) < maxAge else { return nil }
        func window(_ key: String, _ label: String) -> QuotaWindow? {
            (u[key] as? NSNumber).map { QuotaWindow(label: label, usedPercent: min(100, max(0, $0.doubleValue)), resetsAt: nil) }
        }
        let short = window("fh", "5 h"), long = window("sd", "7 j")
        guard short != nil || long != nil else { return nil }
        return Usage(short: short, long: long, plan: nil, measuredAt: at)
    }
}

// MARK: - Codex

enum CodexLive {
    static func fetch() -> Result<Usage, LiveLimits.Failure> {
        guard let exe = Tools.find("codex") else { return .failure(.missing) }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Tools.searchPath
        guard let ch = LineChannel(exe, ["-c", "features.plugins=false", "app-server"], environment: env) else {
            return .failure(.unreachable)
        }
        defer { ch.close() }
        let deadline = Date().addingTimeInterval(20)
        func ask(_ id: Int, _ method: String, _ params: [String: Any]) -> Result<[String: Any], LiveLimits.Failure> {
            guard ch.send(["id": id, "method": method, "params": params]) else { return .failure(.unreachable) }
            guard let m = ch.wait(until: deadline, { $0["method"] == nil && ($0["id"] as? NSNumber)?.intValue == id }) else {
                return .failure(.unreachable)
            }
            if let e = m["error"] as? [String: Any] {
                let text = (e["message"] as? String ?? "").lowercased()
                if text.contains("method not found") || text.contains("unknown variant") { return .failure(.outdated) }
                // Connexion par clé API : Codex n'a pas de limites de forfait à donner.
                if text.contains("authentication required to read rate limits") { return .failure(.noPlan) }
                if text.contains("auth") || text.contains("login") || text.contains("logged") { return .failure(.signIn) }
                return .failure(.unreachable)
            }
            return .success(m["result"] as? [String: Any] ?? [:])
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"
        return ask(1, "initialize", ["clientInfo": ["name": "aiquotaedge", "title": "AI Quota Edge", "version": version]])
            .flatMap { _ -> Result<[String: Any], LiveLimits.Failure> in
                _ = ch.send(["method": "initialized"])
                return ask(2, "account/rateLimits/read", [:])
            }
            .flatMap(parse)
    }

    static func parse(_ r: [String: Any]) -> Result<Usage, LiveLimits.Failure> {
        let snap = (r["rateLimitsByLimitId"] as? [String: Any])?["codex"] as? [String: Any] ?? r["rateLimits"] as? [String: Any]
        guard let snap else { return .failure(.signIn) }
        func window(_ key: String, _ fallback: String) -> (QuotaWindow?, Int?) {
            guard let w = snap[key] as? [String: Any], let p = (w["usedPercent"] as? NSNumber)?.doubleValue else { return (nil, nil) }
            let minutes = (w["windowDurationMins"] as? NSNumber)?.intValue
            let reset = (w["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return (QuotaWindow(label: minutes.map(CodexProvider.windowLabel) ?? fallback,
                                usedPercent: min(100, max(0, p)), resetsAt: reset), minutes)
        }
        let (p, pm) = window("primary", "5 h"), (s, sm) = window("secondary", "7 j")
        let (short, long) = Usage.arranged(p, minutesA: pm, s, minutesB: sm)
        guard short != nil || long != nil else { return .failure(.noPlan) }
        let plan = (snap["planType"] as? String).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return .success(Usage(short: short, long: long, plan: plan, measuredAt: Date()))
    }
}

// MARK: - Outils

enum Tools {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    /// Dossiers où l'installateur, Homebrew, npm et les gestionnaires de versions de Node rangent les CLI.
    static var folders: [String] {
        let h = home.path
        var f = ["\(h)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(h)/.claude/local", "\(h)/.volta/bin",
                 "\(h)/.bun/bin", "\(h)/.npm-global/bin", "\(h)/Library/pnpm", "\(h)/.local/share/pnpm"]
        f += newest(in: "\(h)/.nvm/versions/node").map { $0 + "/bin" }
        f += newest(in: "\(h)/.local/share/mise/installs/node").map { $0 + "/bin" }
        f += newest(in: "\(h)/.asdf/installs/nodejs").map { $0 + "/bin" }
        return f
    }

    static var searchPath: String { (folders + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":") }

    static func find(_ name: String) -> URL? {
        folders.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Sous-dossiers nommés comme une version (« v22.11.0 »), le plus récent d'abord.
    private static func newest(in folder: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.compactMap { name -> ([Int], String)? in
            let parts = (name.hasPrefix("v") ? String(name.dropFirst()) : name).split(separator: ".").map { Int($0) }
            guard !parts.isEmpty, !parts.contains(nil) else { return nil }
            return (parts.compactMap { $0 }, folder + "/" + name)
        }
        .sorted { $1.0.lexicographicallyPrecedes($0.0) }
        .map(\.1)
    }
}

/// Un sous-processus qui échange des objets JSON, un par ligne, sur stdin et stdout.
final class LineChannel: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let lock = NSLock()
    private let signal = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var messages: [[String: Any]] = []
    private var closed = false

    init?(_ exe: URL, _ args: [String], environment: [String: String]) {
        process.executableURL = exe
        process.arguments = args
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] h in self?.receive(h.availableData) }
        do { try process.run() } catch { return nil }
    }

    private func receive(_ data: Data) {
        lock.lock()
        var count = 0
        if data.isEmpty {
            closed = true
            output.fileHandleForReading.readabilityHandler = nil
            count = 1
        } else {
            buffer.append(data)
            while let i = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<i])
                buffer.removeSubrange(buffer.startIndex...i)
                if buffer.count > 8_000_000 { buffer.removeAll() }
                if let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    messages.append(m)
                    count += 1
                }
            }
        }
        lock.unlock()
        for _ in 0..<count { signal.signal() }
    }

    func send(_ obj: [String: Any]) -> Bool {
        guard process.isRunning, let d = try? JSONSerialization.data(withJSONObject: obj) else { return false }
        do {
            try input.fileHandleForWriting.write(contentsOf: d + Data([0x0A]))
            return true
        } catch { return false }
    }

    /// Le premier message qui satisfait `match` ; nil à l'échéance ou si le processus s'arrête.
    func wait(until deadline: Date, _ match: ([String: Any]) -> Bool) -> [String: Any]? {
        while true {
            lock.lock()
            if let i = messages.firstIndex(where: match) {
                let m = messages[i]
                messages.removeSubrange(0...i)
                lock.unlock()
                return m
            }
            messages.removeAll()
            let done = closed
            lock.unlock()
            if done { return nil }
            let left = deadline.timeIntervalSinceNow
            if left <= 0 || signal.wait(timeout: .now() + left) == .timedOut { return nil }
        }
    }

    func close() {
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    deinit { close() }
}
