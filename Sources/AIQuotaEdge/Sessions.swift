import AppKit
import Foundation
import SQLite3

/// Une session d'agent ouverte sur ce Mac.
struct AgentSession: Identifiable, Equatable {
    enum Phase: Int, Comparable {
        /// A fini son tour depuis peu : le résultat attend d'être lu ou d'avoir une réponse.
        case waiting = 0
        case working = 1
        /// Ouverte, rien de récent.
        case idle = 2
        static func < (a: Phase, b: Phase) -> Bool { a.rawValue < b.rawValue }
    }

    let id: String
    let tool: ProviderID
    let name: String
    let folder: String?
    let phase: Phase
    /// Dernier changement d'état.
    let since: Date
    /// Lien qui ouvre cette session dans l'app ; nil pour une session de terminal.
    let link: URL?
    /// Ouverte dans un terminal ou un éditeur : pas de lien direct.
    let where_: String

    var seenKey: String { "\(id)@\(Int(since.timeIntervalSince1970))" }
    /// Un clic ouvre cette session (ou l'éditeur Antigravity) ; une session de terminal n'a pas de lien.
    var canOpen: Bool { link != nil || where_ == "éditeur Antigravity" }
}

/// Lit, sans rien modifier, les fichiers que Claude Code, Codex et Antigravity tiennent sur ce Mac.
/// Formats internes non documentés : un format qui change donne une liste vide pour cet outil,
/// jamais un état inventé.
enum SessionScanner {
    /// Un tour fini depuis moins longtemps que ça compte comme « t'attend ».
    static let waitingWindow: TimeInterval = 2 * 3600
    /// Une session sans activité depuis plus longtemps que ça n'est plus listée.
    static let listWindow: TimeInterval = 12 * 3600

    static func scan(tools: Set<ProviderID>, now: Date = Date()) -> [AgentSession] {
        var out: [AgentSession] = []
        if tools.contains(.claude) { out += claude(now) }
        if tools.contains(.codex) { out += codex(now) }
        if tools.contains(.antigravity) { out += antigravity(now) }
        return out.sorted { ($0.phase, -$0.since.timeIntervalSince1970) < ($1.phase, -$1.since.timeIntervalSince1970) }
    }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    // MARK: Claude Code

    /// `~/.claude/sessions/<pid>.json` : une fiche par session interactive, tenue par Claude Code
    /// (CLI, app Claude, PhpStorm), avec nom, dossier et état `busy` ou `idle`.
    private static func claude(_ now: Date) -> [AgentSession] {
        let dir = home.appendingPathComponent(".claude/sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var out: [AgentSession] = []
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), data.count < 64_000,
                  let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = d["pid"] as? Int, let sid = d["sessionId"] as? String,
                  (d["kind"] as? String ?? "interactive") == "interactive",
                  isAlive(pid) else { continue }
            let status = d["status"] as? String ?? ""
            let started = ms(d["startedAt"]) ?? now
            let changed = ms(d["statusUpdatedAt"]) ?? ms(d["updatedAt"]) ?? started
            let phase: AgentSession.Phase
            switch status {
            case "busy": phase = .working
            case "idle":
                // Une session ouverte sans aucun tour garde la date de son ouverture.
                let ranATurn = changed.timeIntervalSince(started) > 5
                phase = ranATurn && now.timeIntervalSince(changed) < waitingWindow ? .waiting : .idle
            default: continue
            }
            let cwd = d["cwd"] as? String
            let host = d["hostSessionId"] as? String
            var link: URL?
            if let host, host.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil {
                link = URL(string: "claude://code/continue?session=\(host)")
            }
            let entry = d["entrypoint"] as? String ?? ""
            let name = (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? folderName(cwd) ?? "Session"
            out.append(AgentSession(id: "claude:\(sid)", tool: .claude, name: name, folder: cwd,
                                    phase: phase, since: changed, link: link,
                                    where_: entry == "claude-desktop" ? "app Claude" : "terminal"))
        }
        return out
    }

    // MARK: Codex

    /// Fils récents de `~/.codex/state_5.sqlite` (app ChatGPT, CLI, éditeurs), hors `codex exec`
    /// et sous-agents ; l'état vient du dernier événement de tour du journal du fil.
    private static func codex(_ now: Date) -> [AgentSession] {
        let db = home.appendingPathComponent(".codex/state_5.sqlite").path
        let since = Int(now.addingTimeInterval(-listWindow).timeIntervalSince1970)
        let sql = """
            select id, rollout_path, cwd, coalesce(nullif(name,''), title), source, coalesce(originator,''), updated_at
            from threads where archived = 0 and updated_at > \(since) order by updated_at desc limit 30
            """
        var out: [AgentSession] = []
        for r in query(db, sql, columns: 7) {
            let source = r[4]
            guard source == "vscode" || source == "cli" else { continue }
            let (lastEvent, eventDate) = lastTurnEvent(r[1])
            let updated = Date(timeIntervalSince1970: Double(r[6]) ?? 0)
            let mod = (try? URL(fileURLWithPath: r[1]).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? updated
            let phase: AgentSession.Phase
            let when = eventDate ?? updated
            switch lastEvent {
            case "task_started":
                // Un tour lancé sans trace depuis 15 min : processus arrêté en route.
                phase = now.timeIntervalSince(mod) < 900 ? .working : .idle
            case "task_complete":
                phase = now.timeIntervalSince(when) < waitingWindow ? .waiting : .idle
            default:
                phase = .idle
            }
            let title = r[3].split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            let originator = r[5].lowercased()
            let inApp = originator.contains("desktop")
            let place = inApp ? "app ChatGPT" : (originator.contains("tui") || source == "cli" ? "terminal" : "éditeur")
            out.append(AgentSession(id: "codex:\(r[0])", tool: .codex,
                                    name: title.isEmpty ? (folderName(r[2]) ?? "Fil Codex") : String(title.prefix(80)),
                                    folder: r[2], phase: phase, since: when,
                                    link: inApp ? URL(string: "codex://threads/\(r[0])") : nil,
                                    where_: place))
        }
        return out
    }

    /// Dernier `task_started`, `task_complete` ou `turn_aborted` du journal (lu par la fin).
    private static func lastTurnEvent(_ path: String) -> (String?, Date?) {
        guard let h = FileHandle(forReadingAtPath: path) else { return (nil, nil) }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let chunk: UInt64 = 256 * 1024
        try? h.seek(toOffset: size > chunk ? size - chunk : 0)
        guard let data = try? h.readToEnd(), let text = String(data: data, encoding: .utf8) else { return (nil, nil) }
        for line in text.split(separator: "\n").reversed() where line.contains("\"event_msg\"") {
            guard line.contains("task_started") || line.contains("task_complete") || line.contains("turn_aborted"),
                  let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = (obj["payload"] as? [String: Any])?["type"] as? String,
                  ["task_started", "task_complete", "turn_aborted"].contains(type) else { continue }
            return (type, (obj["timestamp"] as? String).flatMap(iso))
        }
        return (nil, nil)
    }

    // MARK: Antigravity

    /// Conversations de la CLI `agy` et de l'éditeur. Une conversation compte comme ouverte
    /// si un `agy` interactif tourne dans son dossier (CLI) ou si l'éditeur tourne.
    /// En travail si sa base a été écrite il y a moins d'une minute.
    private static func antigravity(_ now: Date) -> [AgentSession] {
        let gemini = home.appendingPathComponent(".gemini")
        let agyDirs = Set(interactiveAgyFolders())
        let editorRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.lastPathComponent == "Antigravity.app" }
        var out: [AgentSession] = []
        for (sub, isEditor) in [("antigravity-cli/conversations", false), ("antigravity/conversations", true)] {
            if isEditor && !editorRunning { continue }
            if !isEditor && agyDirs.isEmpty { continue }
            let dir = gemini.appendingPathComponent(sub)
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            var latestPerFolder: [String: (URL, Date)] = [:]
            for url in files where url.pathExtension == "db" {
                let mod = lastWrite(url)
                guard now.timeIntervalSince(mod) < listWindow else { continue }
                let info = conversationInfo(url)
                let folder = info.folder ?? ""
                if !isEditor && !agyDirs.contains(folder) { continue }
                // Une seule conversation par session agy : la plus récente de ce dossier.
                let key = isEditor ? url.path : folder
                if let cur = latestPerFolder[key], cur.1 >= mod { continue }
                latestPerFolder[key] = (url, mod)
            }
            for (_, (url, mod)) in latestPerFolder {
                let info = conversationInfo(url)
                let age = now.timeIntervalSince(mod)
                let phase: AgentSession.Phase = age < 60 ? .working : (age < waitingWindow ? .waiting : .idle)
                out.append(AgentSession(id: "agy:\(url.deletingPathExtension().lastPathComponent)", tool: .antigravity,
                                        name: info.title ?? folderName(info.folder) ?? "Conversation",
                                        folder: info.folder, phase: phase, since: mod,
                                        link: nil, where_: isEditor ? "éditeur Antigravity" : "terminal"))
            }
        }
        return out
    }

    private static func lastWrite(_ url: URL) -> Date {
        let a = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let b = (try? URL(fileURLWithPath: url.path + "-wal").resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return [a, b].compactMap { $0 }.max() ?? .distantPast
    }

    /// Titre (première ligne du premier message) et dossier de travail d'une conversation.
    private static func conversationInfo(_ url: URL) -> (title: String?, folder: String?) {
        var title: String?, folder: String?
        if let blob = blobs(url.path, "select data from trajectory_metadata_blob limit 1").first,
           let s = Proto(blob).message(1)?.string(1) ?? Proto(blob).string(7),
           let u = URL(string: s), u.isFileURL {
            folder = u.path
        }
        if let blob = blobs(url.path, "select step_payload from steps where step_type = 14 order by idx limit 1").first,
           let text = Proto(blob).message(19)?.string(2) {
            var line = text.split(separator: "\n").first.map(String.init) ?? text
            if line.hasPrefix("/plan ") { line.removeFirst(6) }
            line = line.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { title = String(line.prefix(80)) }
        }
        return (title, folder)
    }

    /// Dossiers des `agy` interactifs en cours (hors `-p`, `--print`, `--prompt`).
    private static func interactiveAgyFolders() -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,args="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var out: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            let args = parts[1].split(separator: " ").map(String.init)
            guard let exe = args.first, ["agy", "antigravity"].contains((exe as NSString).lastPathComponent),
                  !args.contains(where: { ["-p", "--print", "--prompt", "-i"].contains($0) || ["acp", "usage", "conversations", "models", "mcp", "login", "logout", "update", "install", "plugin", "plugins", "agent", "agents", "changelog", "help", "mic-serve", "remote-control"].contains($0) }),
                  let cwd = cwdOf(pid) else { continue }
            out.append(cwd)
        }
        return out
    }

    private static func cwdOf(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    // MARK: Outils

    private static func isAlive(_ pid: Int) -> Bool {
        kill(pid_t(pid), 0) == 0 || errno == EPERM
    }

    private static func ms(_ v: Any?) -> Date? {
        guard let n = v as? Double ?? (v as? Int).map(Double.init) else { return nil }
        return Date(timeIntervalSince1970: n / 1000)
    }

    private static func iso(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    static func folderName(_ path: String?) -> String? {
        guard let p = path, !p.isEmpty else { return nil }
        return (p as NSString).lastPathComponent
    }

    /// Lecture seule ; `mode=ro` laisse SQLite lire le journal WAL de l'outil sans rien écrire.
    private static func open(_ path: String) -> OpaquePointer? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?
        let uri = "file:\(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db); return nil
        }
        sqlite3_busy_timeout(db, 300)
        return db
    }

    private static func query(_ path: String, _ sql: String, columns: Int32) -> [[String]] {
        guard let db = open(path) else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var rows: [[String]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append((0..<columns).map { i in sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" })
        }
        return rows
    }

    private static func blobs(_ path: String, _ sql: String) -> [Data] {
        guard let db = open(path) else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [Data] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let n = Int(sqlite3_column_bytes(stmt, 0))
            if n > 0, let p = sqlite3_column_blob(stmt, 0) { out.append(Data(bytes: p, count: n)) }
        }
        return out
    }
}

/// Sessions affichées, relues toutes les 5 s quand la pastille est active.
@MainActor
final class SessionStore: ObservableObject {
    static let shared = SessionStore()
    @Published private(set) var sessions: [AgentSession] = []
    /// Sessions « t'attend » déjà ouvertes depuis la liste : elles passent en inactives.
    @Published private var seen: Set<String> = []
    private var timer: Timer?
    private var running = false

    private init() {}

    var waiting: [AgentSession] { sessions.filter { $0.phase == .waiting } }
    var workingCount: Int { sessions.filter { $0.phase == .working }.count }

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { SessionStore.shared.refresh() }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        sessions = []
    }

    func refresh() {
        guard !running else { return }
        running = true
        let tools = Set(Prefs.shared.activeProviders)
        Task.detached(priority: .utility) {
            let found = SessionScanner.scan(tools: tools)
            await MainActor.run {
                let s = SessionStore.shared
                s.running = false
                s.seen = s.seen.filter { k in found.contains { $0.seenKey == k } }
                s.sessions = found.map { x in
                    guard x.phase == .waiting, s.seen.contains(x.seenKey) else { return x }
                    return AgentSession(id: x.id, tool: x.tool, name: x.name, folder: x.folder, phase: .idle,
                                        since: x.since, link: x.link, where_: x.where_)
                }.sorted { ($0.phase, -$0.since.timeIntervalSince1970) < ($1.phase, -$1.since.timeIntervalSince1970) }
            }
        }
    }

    /// Ouvre la session dans son app, sinon l'app du service ; une session « t'attend » devient vue.
    func open(_ x: AgentSession) {
        if x.phase == .waiting { seen.insert(x.seenKey) }
        if let link = x.link {
            NSWorkspace.shared.open(link)
        } else if x.canOpen {
            Prefs.shared.open(x.tool)
        }
        refresh()
    }

    /// Pour les captures : liste imposée.
    func overrideForSnapshot(_ list: [AgentSession]) { sessions = list }
}
