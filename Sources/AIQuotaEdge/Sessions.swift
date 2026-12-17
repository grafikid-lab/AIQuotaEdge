import AppKit
import Foundation
import SQLite3

/// Une session d'agent ouverte sur ce Mac.
struct AgentSession: Identifiable, Equatable, Sendable {
    enum Phase: Int, Comparable, Sendable {
        /// A fini son tour depuis peu, ou attend une réponse ou une permission.
        case waiting = 0
        case working = 1
        /// Ouverte, rien de récent.
        case idle = 2
        static func < (a: Phase, b: Phase) -> Bool { a.rawValue < b.rawValue }
    }

    let id: String
    let tool: ProviderID
    var name: String
    let folder: String?
    var phase: Phase
    /// Dernier changement d'état.
    let since: Date
    /// Logiciel où tourne la session.
    var host: SessionHost
    /// Effet d'un clic.
    var action: SessionAction
    /// Ce que la session attend quand l'outil le dit : « permission » ou « question ».
    var asks: String? = nil

    var seenKey: String { "\(id)@\(Int(since.timeIntervalSince1970))" }
    var canOpen: Bool { action != .none }
}

/// Lit, sans rien modifier, les fichiers que Claude Code, Codex et Antigravity tiennent sur ce Mac,
/// puis demande à herdr et à PhpStorm Air l'état exact des sessions qu'ils hébergent.
/// Formats internes non documentés : un format qui change donne une liste vide pour cet outil,
/// jamais un état inventé.
enum SessionScanner {
    /// Un tour fini depuis moins longtemps que ça compte comme « t'attend ».
    static let waitingWindow: TimeInterval = 2 * 3600
    /// Une session sans activité depuis plus longtemps que ça n'est plus listée.
    static let listWindow: TimeInterval = 12 * 3600

    /// Contexte d'un passage : processus, règles, herdr et Air lus une seule fois.
    struct Context {
        let procs: ProcTable
        let resolver: HostResolver
        let herdrExe: String?
        let herdr: [HerdrAgent]
        let airBridged: [AirBridged]
        var airLocal: [Int32: [AirLocal]] = [:]

        init() {
            procs = ProcTable.read()
            resolver = HostResolver(procs: procs, rules: HostRule.load())
            herdrExe = Herdr.exe(procs)
            herdr = herdrExe.map(Herdr.agents) ?? []
            airBridged = AirBridge.sessions()
        }

        /// Logiciel d'un agent ; `terminal` par défaut.
        mutating func host(pid: Int32, folder: String?, session: String, name: String) -> (SessionHost, SessionAction, AirLocal?) {
            guard let f = resolver.resolve(pid: pid, folder: folder, session: session, name: name) else { return (.terminal, .none, nil) }
            guard let air = f.airHost else { return (f.host, f.action, nil) }
            if airLocal[air] == nil {
                airLocal[air] = Air.local(hostExe: procs.exe(air), args: procs.procs[air]?.args ?? [])
            }
            let local = airLocal[air]?.first { $0.childPid == pid }
            if case .air(_, let ide, let project) = f.action {
                // L'identifiant local d'air-session est celui de l'onglet dans l'IDE (vérifié sur l'index d'Air).
                return (f.host, .air(resource: local?.localId, ide: ide, project: local?.project ?? project), local)
            }
            return (f.host, f.action, local)
        }
    }

    static func scan(tools: Set<ProviderID>, now: Date = Date()) -> [AgentSession] {
        var ctx = Context()
        var out: [AgentSession] = []
        if tools.contains(.claude) { out += claude(now, &ctx) }
        if tools.contains(.codex) { out += codex(now, &ctx) }
        if tools.contains(.antigravity) { out += antigravity(now, &ctx) }
        out = out.map { enrich($0, ctx) }
        out += airOnly(tools: tools, known: out, ctx: ctx, now: now)
        return out.sorted { ($0.phase, -$0.since.timeIntervalSince1970) < ($1.phase, -$1.since.timeIntervalSince1970) }
    }

    /// État exact et lien précis venus de herdr ou du pont Air, quand ils connaissent la session.
    private static func enrich(_ x: AgentSession, _ ctx: Context) -> AgentSession {
        var x = x
        let sid = String(x.id.split(separator: ":", maxSplits: 1).last ?? "")
        let toolName = x.tool == .antigravity ? "agy" : (x.tool == .claude ? "claude" : "codex")
        if let h = ctx.herdr.first(where: { $0.session == sid })
            ?? (x.host.id == "herdr" ? ctx.herdr.first(where: { $0.agent == toolName && $0.session == nil && $0.cwd == x.folder }) : nil),
           let exe = ctx.herdrExe {
            x.host = SessionHost(id: "herdr", label: "herdr")
            x.action = .herdr(exe: exe, pane: h.pane, terminal: ctx.resolver.herdrTerminal)
            if let (p, asks) = herdrPhase(h.status) { x.phase = p; x.asks = asks }
        }
        if case .air(_, let ide, let project) = x.action,
           let b = ctx.airBridged.first(where: { $0.agentSessionId == sid }) {
            x.action = .air(resource: b.resource, ide: ide, project: b.project ?? project)
            if let (p, asks) = airPhase(b.activity) { x.phase = p; x.asks = asks }
            if !b.title.isEmpty, x.name == folderName(x.folder) { x.name = b.title }
        }
        return x
    }

    static func herdrPhase(_ s: String) -> (AgentSession.Phase, String?)? {
        switch s {
        case "working": return (.working, nil)
        case "blocked": return (.waiting, "permission")
        case "done": return (.waiting, nil)
        case "idle": return (.idle, nil)
        default: return nil
        }
    }

    static func airPhase(_ s: String) -> (AgentSession.Phase, String?)? {
        switch s {
        case "PROCESSING", "REVIEWING": return (.working, nil)
        case "NEEDS_INPUT": return (.waiting, "question")
        case "UNREAD": return (.waiting, nil)
        case "READY", "DRAFT": return (.idle, nil)
        default: return nil
        }
    }

    /// Sessions Air que le pont voit sans processus local (Codex par ACP, par exemple).
    private static func airOnly(tools: Set<ProviderID>, known: [AgentSession], ctx: Context, now: Date) -> [AgentSession] {
        let ids = Set(known.map { String($0.id.split(separator: ":", maxSplits: 1).last ?? "") })
        let ide = NSWorkspace.shared.runningApplications.first { ($0.bundleIdentifier ?? "").hasPrefix("com.jetbrains.") }?.bundleURL
        let label = "\(ide?.deletingPathExtension().lastPathComponent ?? "JetBrains") Air"
        return ctx.airBridged.compactMap { b in
            guard ["PROCESSING", "REVIEWING", "NEEDS_INPUT", "UNREAD"].contains(b.activity),
                  let mod = b.modified, now.timeIntervalSince(mod) < listWindow,
                  !ids.contains(b.agentSessionId ?? b.resource) else { return nil }
            let tool: ProviderID
            switch b.provider.lowercased() {
            case let p where p.contains("claude"): tool = .claude
            case let p where p.contains("codex"): tool = .codex
            default: return nil
            }
            guard tools.contains(tool), let (phase, asks) = airPhase(b.activity) else { return nil }
            return AgentSession(id: "air:\(b.resource)", tool: tool,
                                name: b.title.isEmpty ? (folderName(b.project) ?? "Session Air") : String(b.title.prefix(80)),
                                folder: b.project, phase: phase, since: mod,
                                host: SessionHost(id: "air", label: label),
                                action: .air(resource: b.resource, ide: ide, project: b.project), asks: asks)
        }
    }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// Diagnostic : effet d'un clic, en clair.
    static func describe(_ a: SessionAction) -> String {
        switch a {
        case .none: return "pas d'ouverture"
        case .url(let u): return "lien \(u.scheme ?? "")://"
        case .activate(let app): return "app \(app.deletingPathExtension().lastPathComponent)"
        case .openFolder(let app, _): return "dossier dans \(app.deletingPathExtension().lastPathComponent)"
        case .terminalTab(_, _, let tty): return "onglet \(tty)"
        case .herdr(_, let pane, _): return "volet herdr \(pane)"
        case .air(let r, let ide, _):
            let app = ide?.deletingPathExtension().lastPathComponent ?? "?"
            return r != nil && AirBridge.isAlive ? "onglet Air dans \(app)" : "projet dans \(app)"
        case .service(let id): return "app \(id.name)"
        }
    }

    // MARK: Claude Code

    /// `~/.claude/sessions/<pid>.json` : une fiche par session interactive, tenue par Claude Code
    /// (CLI, app Claude, PhpStorm), avec nom, dossier et état `busy` ou `idle`.
    private static func claude(_ now: Date, _ ctx: inout Context) -> [AgentSession] {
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
            let name = (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? folderName(cwd) ?? "Session"
            let host: SessionHost
            let action: SessionAction
            if (d["entrypoint"] as? String) == "claude-desktop" {
                host = .claudeApp
                if let h = d["hostSessionId"] as? String, h.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil,
                   let u = URL(string: "claude://code/continue?session=\(h)") {
                    action = .url(u)
                } else {
                    action = .none
                }
            } else {
                (host, action, _) = ctx.host(pid: Int32(pid), folder: cwd, session: sid, name: name)
            }
            out.append(AgentSession(id: "claude:\(sid)", tool: .claude, name: name, folder: cwd,
                                    phase: phase, since: changed, host: host, action: action))
        }
        return out
    }

    // MARK: Codex

    /// Fils récents de `~/.codex/state_5.sqlite` (app ChatGPT, CLI, éditeurs), hors `codex exec`
    /// et sous-agents ; l'état vient du dernier événement de tour du journal du fil.
    private static func codex(_ now: Date, _ ctx: inout Context) -> [AgentSession] {
        let db = home.appendingPathComponent(".codex/state_5.sqlite").path
        let since = Int(now.addingTimeInterval(-listWindow).timeIntervalSince1970)
        let sql = """
            select id, rollout_path, cwd, coalesce(nullif(name,''), title), source, coalesce(originator,''), updated_at
            from threads where archived = 0 and updated_at > \(since) order by updated_at desc limit 30
            """
        // Codex interactifs en cours, par dossier : leur logiciel hôte se lit dans leurs parents.
        var codexByFolder: [String: Int32] = [:]
        for pid in ctx.procs.pids(named: "codex") {
            let args = ctx.procs.procs[pid]?.args ?? []
            guard !args.contains(where: { ["app-server", "exec", "mcp-server", "daemon", "proto"].contains($0) }),
                  let cwd = ProcTable.cwd(pid) else { continue }
            codexByFolder[cwd] = pid
        }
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
            let name = title.isEmpty ? (folderName(r[2]) ?? "Fil Codex") : String(title.prefix(80))
            let originator = r[5].lowercased()
            var host: SessionHost
            var action: SessionAction = .none
            if originator.contains("desktop") {
                host = .chatGPTApp
                action = URL(string: "codex://threads/\(r[0])").map(SessionAction.url) ?? .none
            } else {
                host = originator.contains("tui") || source == "cli" ? .terminal : .editor
                if let pid = codexByFolder.removeValue(forKey: r[2]) {
                    (host, action, _) = ctx.host(pid: pid, folder: r[2], session: r[0], name: name)
                }
            }
            out.append(AgentSession(id: "codex:\(r[0])", tool: .codex, name: name,
                                    folder: r[2], phase: phase, since: when, host: host, action: action))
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
    private static func antigravity(_ now: Date, _ ctx: inout Context) -> [AgentSession] {
        let gemini = home.appendingPathComponent(".gemini")
        let agyPids = interactiveAgy(ctx.procs)
        let agyDirs = Set(agyPids.values)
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
                let sid = url.deletingPathExtension().lastPathComponent
                let name = info.title ?? folderName(info.folder) ?? "Conversation"
                var host = isEditor ? SessionHost.antigravityEditor : .terminal
                var action: SessionAction = isEditor ? .service(.antigravity) : .none
                if !isEditor, let pid = agyPids.first(where: { $0.value == info.folder })?.key {
                    (host, action, _) = ctx.host(pid: pid, folder: info.folder, session: sid, name: name)
                }
                out.append(AgentSession(id: "agy:\(sid)", tool: .antigravity, name: name,
                                        folder: info.folder, phase: phase, since: mod, host: host, action: action))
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

    /// `agy` interactifs en cours et leur dossier (hors `-p`, `--print`, `--prompt` et sous-commandes).
    private static func interactiveAgy(_ procs: ProcTable) -> [Int32: String] {
        let skip: Set<String> = ["-p", "--print", "--prompt", "-i", "acp", "usage", "conversations", "models", "mcp", "login",
                                 "logout", "update", "install", "plugin", "plugins", "agent", "agents", "changelog", "help",
                                 "mic-serve", "remote-control"]
        var out: [Int32: String] = [:]
        for pid in procs.pids(named: "agy") + procs.pids(named: "antigravity") {
            guard let args = procs.procs[pid]?.args, !args.dropFirst().contains(where: skip.contains),
                  let cwd = ProcTable.cwd(pid) else { continue }
            out[pid] = cwd
        }
        return out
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
                Prefs.shared.noteHosts(found.map(\.host))
                let hidden = Prefs.shared.hiddenHosts
                s.sessions = found.filter { !hidden.contains($0.host.id) }.map { x in
                    guard x.phase == .waiting, x.asks == nil, s.seen.contains(x.seenKey) else { return x }
                    var y = x
                    y.phase = .idle
                    return y
                }.sorted { ($0.phase, -$0.since.timeIntervalSince1970) < ($1.phase, -$1.since.timeIntervalSince1970) }
            }
        }
    }

    /// Ouvre la session dans son logiciel ; une session « t'attend » devient vue.
    func open(_ x: AgentSession) {
        if x.phase == .waiting { seen.insert(x.seenKey) }
        SessionOpener.perform(x.action)
        refresh()
    }

    /// Pour les captures : liste imposée.
    func overrideForSnapshot(_ list: [AgentSession]) { sessions = list }
}
