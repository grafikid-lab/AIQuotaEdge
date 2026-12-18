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

    /// Nom du forfait (« Free », « Pro »), lu dans le cache que Vibe garde de son compte.
    /// Seul le champ `plan_name` est lu.
    static func plan() -> String? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("whoami_cache.json")),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let newest = obj.values.compactMap { $0 as? [String: Any] }
            .max { ($0["stored_at_timestamp"] as? Double ?? 0) < ($1["stored_at_timestamp"] as? Double ?? 0) }
        guard let p = (newest?["payload"] as? [String: Any])?["plan_name"] as? String, !p.isEmpty else { return nil }
        return p.prefix(1).uppercased() + p.dropFirst().lowercased()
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
        let list = sessions(within: Date().timeIntervalSince(since))
        let total = list.filter { $0.lastActivity >= since }.reduce(0) { $0 + $1.tokens }
        return Reading(state: .noLimits("Budget du forfait non lisible sur ce Mac : seule l'app Vibe le connaît, par ta connexion Mistral."),
                       plan: plan(), tokens: TokenCount(tokens: total, since: since))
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
