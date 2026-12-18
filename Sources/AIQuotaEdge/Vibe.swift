import Foundation

/// Mistral Vibe (app de bureau et CLI `vibe`) : forfait, tokens et sessions, lus dans ~/.vibe.
/// Le budget du forfait n'est connu que du serveur de Mistral (l'app le demande avec la connexion
/// du compte) : AI Quota Edge ne l'affiche pas et ne lit aucun jeton.
/// Formats internes non documentés : un format qui change donne « rien », jamais un chiffre inventé.
enum Vibe {
    static var root: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vibe") }
    static var sessionsDir: URL { root.appendingPathComponent("logs/session/unified") }
    static let appBundleID = "ai.mistral.lechat.desktop"

    /// Une session Vibe telle que la décrit son `meta.json`.
    struct Session: Sendable {
        let id: String
        let title: String?
        let folder: String?
        /// `desktop` (app) ou `cli` (terminal).
        let entrypoint: String?
        let lastActivity: Date
        /// Le journal a bougé après la fin du dernier tour : un tour est en cours.
        let working: Bool
        /// Tour fini que l'utilisateur n'a pas encore regardé dans Vibe.
        let unseen: Bool
        let tokens: Int
    }

    // MARK: Forfait et usage

    /// Forfait lu dans le cache que Vibe garde de son compte : nom (« Free », « Pro ») et type
    /// (`chat` pour un forfait, `api` pour une clé API). Seuls `plan_name` et `plan_type` sont lus.
    static func plan() -> (name: String?, api: Bool) {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("whoami_cache.json")),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, false) }
        let newest = obj.values.compactMap { $0 as? [String: Any] }
            .max { ($0["stored_at_timestamp"] as? Double ?? 0) < ($1["stored_at_timestamp"] as? Double ?? 0) }
        let payload = newest?["payload"] as? [String: Any]
        let api = (payload?["plan_type"] as? String)?.lowercased() == "api"
        guard let p = payload?["plan_name"] as? String, !p.isEmpty else { return (api ? "API" : nil, api) }
        return (p.prefix(1).uppercased() + p.dropFirst().lowercased(), api)
    }

    struct Reading: Sendable {
        var state: ProviderState
        var plan: String?
        var tokens: TokenCount?
    }

    static func fetch(since: Date) -> Reading {
        guard FileManager.default.fileExists(atPath: root.path) else {
            return Reading(state: .unavailable("Vibe n'est pas installé ou n'a jamais été ouvert sur ce Mac."), plan: nil, tokens: nil)
        }
        let p = plan()
        let why = p.api
            ? "Paiement à l'usage (clé API Mistral) : pas de budget de forfait, limites de débit de l'API seulement."
            : "Budget du forfait non lisible sur ce Mac : seule l'app Vibe le connaît, par ta connexion Mistral."
        return Reading(state: .noLimits(why), plan: p.name, tokens: TokenCount(tokens: tokens(since: since), since: since))
    }

    /// Tokens des réponses du modèle depuis `since`, toutes sessions comprises (archivées et
    /// sous-agents aussi). Session commencée dans la période : le total de son `meta.json`
    /// (ses journaux compactés n'ont plus toutes les réponses). Session plus ancienne : Vibe ne
    /// date pas chaque réponse, un segment de journal compte s'il a été écrit depuis `since`.
    static func tokens(since: Date) -> Int {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil) else { return 0 }
        var total = 0
        for dir in dirs where !dir.lastPathComponent.hasPrefix(".") {
            if let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
               let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let start = (m["start_time"] as? String).flatMap(parseISO), start >= since,
               let n = ((m["token_usage"] as? [String: Any])?["total_tokens"] as? NSNumber)?.intValue {
                total += n
                continue
            }
            let j = dir.appendingPathComponent("journal")
            for f in (try? fm.contentsOfDirectory(at: j, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where f.pathExtension == "jsonl" {
                guard let mod = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      mod >= since, let data = try? Data(contentsOf: f) else { continue }
                for line in data.split(separator: 0x0A)
                where line.range(of: Data("\"completion_succeeded\"".utf8)) != nil && line.range(of: Data("\"action_result\"".utf8)) != nil {
                    guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                          (o["type"] as? String) == "action_result",
                          let r = (o["payload"] as? [String: Any])?["result"] as? [String: Any],
                          let usage = (r["result"] as? [String: Any])?["usage"] as? [String: Any],
                          let n = (usage["total_tokens"] as? NSNumber)?.intValue else { continue }
                    total += n
                }
            }
        }
        return total
    }

    // MARK: Sessions

    /// Sessions principales (pas les sous-agents) actives depuis moins de `window` secondes.
    static func sessions(within window: TimeInterval, now: Date = Date()) -> [Session] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var out: [Session] = []
        for dir in dirs where !dir.lastPathComponent.hasPrefix(".") {
            let meta = dir.appendingPathComponent("meta.json")
            guard let data = try? Data(contentsOf: meta),
                  let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  m["archived_at"] == nil || m["archived_at"] is NSNull,
                  m["parent_session_id"] == nil || m["parent_session_id"] is NSNull else { continue }
            let end = (m["end_time"] as? String).flatMap(parseISO)
            let journal = lastJournalWrite(dir)
            let last = [end, journal, (m["bumped_at"] as? String).flatMap(parseISO)].compactMap { $0 }.max() ?? .distantPast
            guard now.timeIntervalSince(last) < window else { continue }
            let seen = (m["seen_at"] as? String).flatMap(parseISO)
            let unseenAt = (m["unseen_at"] as? String).flatMap(parseISO)
            let env = m["environment"] as? [String: Any]
            // Conversation sans projet : Vibe travaille dans ~/.vibe/scratch/<id>, ce n'est pas un dossier à montrer.
            let folder = ((env?["working_directory"] as? String) ?? (m["origin_directory"] as? String))
                .flatMap { $0.hasPrefix(root.appendingPathComponent("scratch").path) ? nil : $0 }
            let usage = m["token_usage"] as? [String: Any]
            let owner = (try? Data(contentsOf: dir.appendingPathComponent("owner.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let working = journal.map { j in now.timeIntervalSince(j) < 60 && (end.map { j > $0.addingTimeInterval(2) } ?? true) } ?? false
            let title = (m["title"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            out.append(Session(id: dir.lastPathComponent,
                               title: title?.isEmpty == false ? String(title!.prefix(80)) : nil,
                               folder: folder, entrypoint: owner?["entrypoint"] as? String,
                               lastActivity: last, working: working,
                               unseen: unseenAt.map { u in seen.map { u > $0 } ?? true } ?? false,
                               tokens: (usage?["total_tokens"] as? NSNumber)?.intValue ?? 0))
        }
        return out
    }

    private static func lastJournalWrite(_ dir: URL) -> Date? {
        let j = dir.appendingPathComponent("journal")
        let files = (try? FileManager.default.contentsOfDirectory(at: j, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
    }

    /// Lien qui ouvre la session dans l'app Vibe.
    static func link(_ id: String) -> URL? {
        guard let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "lechat://code/\(enc)")
    }

    /// CLI `vibe` interactifs en cours et leur dossier. `vibe` est un script Python : son chemin
    /// est le premier argument qui se termine par `/vibe`.
    static func cliProcesses(_ procs: ProcTable) -> [Int32: String] {
        var out: [Int32: String] = [:]
        for (pid, p) in procs.procs where p.args.prefix(2).contains(where: { $0 == "vibe" || $0.hasSuffix("/bin/vibe") }) {
            if let cwd = ProcTable.cwd(pid) { out[pid] = cwd }
        }
        return out
    }
}

/// Tokens consommés sur une période, quand aucun tarif ne permet d'en donner le coût.
struct TokenCount: Equatable, Sendable {
    var tokens: Int
    var since: Date
}
