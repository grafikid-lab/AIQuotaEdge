import Foundation

/// Un groupe de modèles Antigravity (« Gemini Models », « Claude and GPT models »)
/// qui partage une limite 5 h et une limite hebdomadaire.
struct AntigravityGroup: Equatable, Identifiable {
    var name: String
    var short: QuotaWindow?
    var long: QuotaWindow?
    var id: String { name }

    var worst: Double { max(short?.effectivePercent ?? 0, long?.effectivePercent ?? 0) }
}

/// Lit les quotas via la CLI Antigravity : `agy usage --json`.
/// Pas de jeton manipulé ici : la CLI s'authentifie elle-même.
enum AntigravityProvider {
    static let candidates = ["/opt/homebrew/bin/agy", "/usr/local/bin/agy",
                             FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy").path]

    static func executable() -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func fetchGroups() async throws -> [AntigravityGroup] {
        guard let exe = executable() else {
            throw ProviderError.message("CLI agy introuvable (attendue dans /opt/homebrew/bin). Installe antigravity-cli.")
        }
        let data = try await run(exe, ["usage", "--json"], timeout: 45)
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> [AntigravityGroup] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.message("Réponse de agy illisible.")
        }
        guard (obj["status"] as? String) == "SUCCESS",
              let cmd = obj["command"] as? [String: Any],
              let d = cmd["data"] as? [String: Any],
              let groups = d["groups"] as? [[String: Any]] else {
            let why = (obj["response"] as? String)?.prefix(160) ?? "statut inattendu"
            throw ProviderError.message("agy usage a échoué : \(why)")
        }
        return groups.compactMap { g in
            guard let name = g["name"] as? String else { return nil }
            var out = AntigravityGroup(name: name)
            for b in g["buckets"] as? [[String: Any]] ?? [] {
                guard let f = (b["remaining_fraction"] as? NSNumber)?.doubleValue else { continue }
                let reset = (b["reset_time"] as? String).flatMap(parseISO)
                switch b["window"] as? String {
                case "5h": out.short = QuotaWindow(label: "5 h", usedPercent: (1 - f) * 100, resetsAt: reset)
                case "weekly": out.long = QuotaWindow(label: "7 j", usedPercent: (1 - f) * 100, resetsAt: reset)
                default: break
                }
            }
            return out
        }
    }

    /// Groupe affiché : celui choisi dans les réglages, sinon le plus entamé.
    static func usage(from groups: [AntigravityGroup], selected: String) -> Usage {
        let g = groups.first { $0.name == selected } ?? groups.max { $0.worst < $1.worst }!
        return Usage(short: g.short, long: g.long, plan: shortName(g.name), measuredAt: Date())
    }

    static func shortName(_ group: String) -> String {
        switch group {
        case "Gemini Models": return "Gemini"
        case "Claude and GPT models": return "Claude · GPT"
        default: return group
        }
    }

    /// Lance `exe` et rend sa sortie standard. La sortie va dans un fichier temporaire et la fin
    /// est signalée par `terminationHandler` : `waitUntilExit` sur un fil GCD peut ne jamais rendre
    /// la main (vu le 19 déc. 2026 : agy bloqué 12 h, quotas figés). Le délai conclut toujours.
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval, label: String = "agy usage") async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            p.environment = env
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("aiquotaedge-\(UUID().uuidString).out")
            guard FileManager.default.createFile(atPath: url.path, contents: nil),
                  let out = try? FileHandle(forWritingTo: url) else {
                cont.resume(throwing: ProviderError.message("\(label) : fichier temporaire impossible."))
                return
            }
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            let lock = NSLock()
            var done = false
            func finish(_ r: Result<Data, Error>) {
                lock.lock()
                let first = !done
                done = true
                lock.unlock()
                guard first else { return }
                try? out.close()
                try? FileManager.default.removeItem(at: url)
                cont.resume(with: r)
            }
            p.terminationHandler = { _ in
                let data = (try? Data(contentsOf: url)) ?? Data()
                finish(.success(data))
            }
            do { try p.run() } catch { finish(.failure(error)); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if p.isRunning { p.terminate() }
                finish(.failure(ProviderError.message("\(label) n'a pas répondu en \(Int(timeout)) s.")))
            }
        }
    }
}
