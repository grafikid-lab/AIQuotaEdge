import AppKit
import Foundation

/// Logiciel dans lequel tourne une session : app Claude, PhpStorm Air, herdr, Ghostty…
struct SessionHost: Hashable, Sendable {
    /// Clé stable des réglages (identifiant d'app, `air`, `herdr`, `rule:<nom>`).
    let id: String
    let label: String

    static let terminal = SessionHost(id: "terminal", label: "terminal")
    static let claudeApp = SessionHost(id: "com.anthropic.claudefordesktop", label: "app Claude")
    static let chatGPTApp = SessionHost(id: "com.openai.chat", label: "app ChatGPT")
    static let editor = SessionHost(id: "editor", label: "éditeur")
    static let antigravityEditor = SessionHost(id: "antigravity-editor", label: "éditeur Antigravity")
}

/// Ce que fait un clic sur la session.
enum SessionAction: Equatable, Sendable {
    case none
    /// Lien profond de l'app (Claude, Codex).
    case url(URL)
    /// Met l'app au premier plan.
    case activate(URL)
    /// Ouvre le dossier avec l'app (fenêtre du projet d'un éditeur).
    case openFolder(app: URL, folder: String)
    /// Onglet exact de Terminal ou iTerm2, retrouvé par son tty.
    case terminalTab(app: URL, bundleID: String, tty: String)
    /// Volet exact de herdr, puis le terminal qui l'affiche au premier plan.
    case herdr(exe: String, pane: String, terminal: URL?)
    /// Session PhpStorm Air : onglet exact par le pont, sinon la fenêtre du projet.
    case air(resource: String?, ide: URL?, project: String?)
    /// L'app du service (éditeur Antigravity).
    case service(ProviderID)
}

// MARK: - Processus

/// Instantané des processus : parent, terminal et arguments ; chemin de l'exécutable à la demande.
struct ProcTable {
    struct Proc { let ppid: Int32; let tty: String?; let args: [String] }
    private(set) var procs: [Int32: Proc] = [:]

    static func read() -> ProcTable {
        var t = ProcTable()
        let out = Shell.run("/bin/ps", ["-axo", "pid=,ppid=,tty=,args="], timeout: 3) ?? ""
        for line in out.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
            let tty = parts[2] == "??" ? nil : String(parts[2])
            t.procs[pid] = Proc(ppid: ppid, tty: tty, args: parts[3].split(separator: " ").map(String.init))
        }
        return t
    }

    func exe(_ pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 { return String(cString: buf) }
        return procs[pid]?.args.first ?? ""
    }

    /// Le processus et ses parents, du plus proche au plus lointain (launchd exclu).
    func chain(_ pid: Int32) -> [Int32] {
        var out: [Int32] = []
        var p = pid
        while p > 1, out.count < 30, let proc = procs[p] {
            out.append(p)
            p = proc.ppid
        }
        return out
    }

    func pids(named name: String) -> [Int32] {
        procs.compactMap { pid, p in
            guard let a = p.args.first, (a as NSString).lastPathComponent == name else { return nil }
            return pid
        }
    }

    static func cwd(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }
}

enum Shell {
    /// Lance un programme sans shell, avec un délai maximal ; nil si échec ou délai dépassé.
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 2) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let deadline = DispatchTime.now() + timeout
        let done = DispatchSemaphore(value: 0)
        var data = Data()
        DispatchQueue.global(qos: .utility).async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: deadline) == .timedOut {
            p.terminate()
            return nil
        }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

// MARK: - Règles personnelles

/// `~/Library/Application Support/AIQuotaEdge/hosts.json` : chacun y nomme ses logiciels
/// et dit comment les ouvrir. Jamais de commande shell : une app, un dossier ou un lien.
struct HostRule: Sendable {
    let match: String
    let name: String
    /// `app` (défaut), `folder`, `none`, ou un lien avec `{folder}`, `{session}`, `{name}`.
    let open: String

    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIQuotaEdge/hosts.json")
    }

    static func load() -> [HostRule] {
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["hosts"] as? [[String: Any]] else { return [] }
        return list.compactMap { d in
            guard let m = (d["match"] as? String)?.trimmingCharacters(in: .whitespaces), m.count >= 2 else { return nil }
            let name = (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? m
            return HostRule(match: m.lowercased(), name: name, open: (d["open"] as? String) ?? "app")
        }
    }

    static let example = """
    {
      "hosts": [
        { "match": "wezterm", "name": "WezTerm" },
        { "match": "dev.zed.Zed", "name": "Zed", "open": "folder" },
        { "match": "com.exemple.monapp", "name": "Mon app", "open": "monapp://open?path={folder}" }
      ]
    }

    """

    /// Crée le fichier d'exemple s'il manque et l'ouvre dans l'éditeur de texte.
    @MainActor static func reveal() {
        let f = file
        if !FileManager.default.fileExists(atPath: f.path) {
            try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(example.utf8).write(to: f)
        }
        NSWorkspace.shared.open([f], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    func action(app: URL?, folder: String?, session: String, name: String) -> SessionAction {
        switch open {
        case "none": return .none
        case "folder":
            if let app, let folder { return .openFolder(app: app, folder: folder) }
            return app.map(SessionAction.activate) ?? .none
        case "app", "": return app.map(SessionAction.activate) ?? .none
        default:
            func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "" }
            let s = open.replacingOccurrences(of: "{folder}", with: enc(folder ?? ""))
                .replacingOccurrences(of: "{session}", with: enc(session))
                .replacingOccurrences(of: "{name}", with: enc(name))
            // Un lien file: pourrait lancer un programme : refusé.
            guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme != "file" else { return .none }
            return .url(u)
        }
    }
}

// MARK: - Logiciel hôte

/// Trouve le logiciel d'une session en remontant les processus parents de son agent.
struct HostResolver {
    let procs: ProcTable
    let rules: [HostRule]
    /// Terminal qui affiche herdr (parent du client herdr).
    private(set) var herdrTerminal: URL?

    struct Found {
        let host: SessionHost
        let action: SessionAction
        /// Processus `air-session` qui héberge la session (PhpStorm Air).
        var airHost: Int32? = nil
    }

    init(procs: ProcTable, rules: [HostRule]) {
        self.procs = procs
        self.rules = rules
        for pid in procs.pids(named: "herdr") where !(procs.procs[pid]?.args.contains("server") ?? true) {
            if let app = procs.chain(pid).lazy.compactMap({ Self.appBundle(procs.exe($0)) }).first {
                herdrTerminal = app
                break
            }
        }
    }

    func resolve(pid: Int32, folder: String?, session: String, name: String) -> Found? {
        let tty = procs.procs[pid]?.tty
        for p in procs.chain(pid).dropFirst() {
            let exe = procs.exe(p)
            let base = (exe as NSString).lastPathComponent
            if base.hasPrefix("air-session") {
                let ide = Self.jetBrainsApp(fromCachePath: exe)
                let product = ide.map { $0.deletingPathExtension().lastPathComponent } ?? "JetBrains"
                return Found(host: SessionHost(id: "air", label: "\(product) Air"),
                             action: .air(resource: nil, ide: ide, project: folder), airHost: p)
            }
            if base == "herdr" {
                return Found(host: SessionHost(id: "herdr", label: "herdr"), action: herdrTerminal.map(SessionAction.activate) ?? .none)
            }
            let app = Self.appBundle(exe)
            let bundleID = app.flatMap { Bundle(url: $0)?.bundleIdentifier }?.lowercased() ?? ""
            if let rule = rules.first(where: { exe.lowercased().contains($0.match) || (!bundleID.isEmpty && bundleID.contains($0.match)) }) {
                return Found(host: SessionHost(id: "rule:\(rule.name)", label: rule.name),
                             action: rule.action(app: app, folder: folder, session: session, name: name))
            }
            if let app {
                let bundle = Bundle(url: app)
                let id = bundle?.bundleIdentifier ?? app.lastPathComponent
                let label = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? app.deletingPathExtension().lastPathComponent
                let action: SessionAction
                if ["com.apple.terminal", "com.googlecode.iterm2"].contains(id.lowercased()), let tty {
                    action = .terminalTab(app: app, bundleID: id, tty: tty)
                } else if Self.isEditor(id), let folder {
                    action = .openFolder(app: app, folder: folder)
                } else {
                    action = .activate(app)
                }
                return Found(host: SessionHost(id: id, label: Self.isEditor(id) ? "terminal \(label)" : label), action: action)
            }
        }
        return nil
    }

    /// Éditeurs dont « ouvrir ce dossier » ramène la fenêtre du projet.
    static func isEditor(_ bundleID: String) -> Bool {
        let b = bundleID.lowercased()
        return b.hasPrefix("com.jetbrains.") || ["com.microsoft.vscode", "com.todesktop.230313mzl4w4u92", "dev.zed.zed",
                                                  "com.exafunction.windsurf", "com.vscodium"].contains(b)
    }

    /// `.app` le plus extérieur du chemin (ChatGPT.app pour son Codex embarqué).
    static func appBundle(_ path: String) -> URL? {
        guard let r = path.range(of: ".app/") else { return nil }
        return URL(fileURLWithPath: String(path[..<r.lowerBound]) + ".app")
    }

    /// `…/Caches/JetBrains/PhpStorm2026.3/air/bin/…` : l'IDE PhpStorm qui tourne (ou installé).
    static func jetBrainsApp(fromCachePath path: String) -> URL? {
        guard let r = path.range(of: "/Caches/JetBrains/") else { return nil }
        let folder = path[r.upperBound...].split(separator: "/").first.map(String.init) ?? ""
        let product = folder.replacingOccurrences(of: #"[0-9.]+$"#, with: "", options: .regularExpression)
        guard !product.isEmpty else { return nil }
        let running = NSWorkspace.shared.runningApplications.first {
            ($0.bundleIdentifier ?? "").hasPrefix("com.jetbrains.") && ($0.bundleURL?.lastPathComponent ?? "").hasPrefix(product)
        }
        return running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.jetbrains.\(product)")
    }
}

// MARK: - herdr

/// `herdr agent list` : état exact des agents des volets herdr (dont « bloqué » sur une permission).
struct HerdrAgent: Sendable {
    let agent: String
    let status: String
    let pane: String
    let cwd: String?
    let session: String?
}

enum Herdr {
    /// Exécutable du serveur herdr en cours, sinon rien (herdr fermé).
    static func exe(_ procs: ProcTable) -> String? {
        for pid in procs.pids(named: "herdr") where procs.procs[pid]?.args.contains("server") == true {
            let e = procs.exe(pid)
            if e.hasPrefix("/") { return e }
        }
        let fallback = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/herdr").path
        return procs.pids(named: "herdr").isEmpty ? nil : (FileManager.default.isExecutableFile(atPath: fallback) ? fallback : nil)
    }

    static func agents(_ exe: String) -> [HerdrAgent] {
        guard let out = Shell.run(exe, ["agent", "list"], timeout: 2),
              let obj = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
              let list = (obj["result"] as? [String: Any])?["agents"] as? [[String: Any]] else { return [] }
        return list.compactMap { a in
            guard let agent = a["agent"] as? String, let status = a["agent_status"] as? String,
                  let pane = a["pane_id"] as? String else { return nil }
            let session = (a["agent_session"] as? [String: Any])?["value"] as? String
            return HerdrAgent(agent: agent, status: status, pane: pane, cwd: a["cwd"] as? String, session: session)
        }
    }
}

// MARK: - PhpStorm Air

/// Session d'agent hébergée par `air-session` (liste locale, sans l'IDE).
struct AirLocal: Sendable {
    let childPid: Int32
    let localId: String?
    let project: String?
}

/// Ligne du pont : état exact d'Air et identifiant pour ouvrir l'onglet.
struct AirBridged: Sendable {
    let resource: String
    let provider: String
    let title: String
    let activity: String
    let agentSessionId: String?
    let project: String?
    let modified: Date?
}

enum Air {
    /// `air-session list --json` du dossier de sessions de ce processus hôte.
    static func local(hostExe: String, args: [String]) -> [AirLocal] {
        var a = ["list", "--json"]
        if let i = args.firstIndex(of: "--session-dir"), i + 1 < args.count { a += ["--session-dir", args[i + 1]] }
        guard let out = Shell.run(hostExe, a, timeout: 2),
              let obj = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
              let list = obj["sessions"] as? [[String: Any]] else { return [] }
        return list.compactMap { s in
            guard let pid = s["child_pid"] as? Int else { return nil }
            let launch = (s["launch_session"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            return AirLocal(childPid: Int32(pid), localId: launch?["localSessionId"] as? String,
                            project: launch?["projectDirectory"] as? String)
        }
    }
}

/// Pont vers PhpStorm Air : une app utilisateur Air (`~/.air/apps/ai-quota-edge.yaml`) dont le
/// processus a le droit de lister les sessions de l'IDE et d'en ouvrir une. Il écrit la liste
/// toutes les 5 s et lit les demandes d'ouverture dans une FIFO. Approuvé une fois dans l'IDE.
enum AirBridge {
    static let appID = "ai-quota-edge"
    static var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AIQuotaEdge")
    }
    static var stateFile: URL { supportDir.appendingPathComponent("air-sessions.json") }
    static var fifo: URL { supportDir.appendingPathComponent("air-open.fifo") }
    static var appsDir: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".air/apps") }
    static var appFile: URL { appsDir.appendingPathComponent("\(appID).yaml") }
    static var script: URL { appsDir.appendingPathComponent("\(appID)/bridge.zsh") }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: appFile.path) }

    /// Le pont a écrit la liste il y a moins de 20 s.
    static var isAlive: Bool {
        guard let d = (try? stateFile.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
        return Date().timeIntervalSince(d) < 20
    }

    static func sessions() -> [AirBridged] {
        guard isAlive, let data = try? Data(contentsOf: stateFile),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["items"] as? [[String: Any]] else { return [] }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return items.compactMap { it in
            guard let r = it["resource"] as? String else { return nil }
            let meta = (it["_meta"] as? [String: Any])?["x-air-ij"] as? [String: Any] ?? [:]
            let mod = (it["modifiedAt"] as? String).flatMap { f.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
            return AirBridged(resource: r, provider: it["provider"] as? String ?? "",
                              title: it["title"] as? String ?? "", activity: meta["activity"] as? String ?? "",
                              agentSessionId: meta["agentSessionId"] as? String,
                              project: meta["projectDirectory"] as? String, modified: mod)
        }
    }

    /// Demande au pont d'ouvrir l'onglet ; false si aucun pont n'écoute.
    static func requestOpen(_ resource: String) -> Bool {
        guard isAlive, resource.range(of: #"^[A-Za-z0-9._:-]{1,128}$"#, options: .regularExpression) != nil else { return false }
        let fd = Darwin.open(fifo.path, O_WRONLY | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let line = Array((resource + "\n").utf8)
        return write(fd, line, line.count) == line.count
    }

    static func install() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let body = scriptText.replacingOccurrences(of: "__DIR__", with: supportDir.path)
        try Data(body.utf8).write(to: script, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let yaml = """
        # AI Quota Edge : ouvre une session Air depuis le panneau du bord de l'écran.
        # Écrit par AI Quota Edge ; « Retirer le pont » dans ses réglages le supprime.
        format: 1
        id: \(appID)
        name: AI Quota Edge
        description: Liste les sessions Air pour le panneau AI Quota Edge et ouvre celle qu'on y clique.
        server:
          command: /bin/zsh
          args: [\(script.path)]
        ide: [sessions]
        agent:
          tools: model

        """
        try Data(yaml.utf8).write(to: appFile, options: .atomic)
    }

    static func uninstall() {
        try? FileManager.default.removeItem(at: appFile)
        try? FileManager.default.removeItem(at: script.deletingLastPathComponent())
        try? FileManager.default.removeItem(at: stateFile)
    }

    /// Script du pont. Stable : un changement redemande l'approbation dans l'IDE.
    static let scriptText = #"""
    #!/bin/zsh
    # Pont AI Quota Edge pour Air (JetBrains). Écrit par AI Quota Edge.
    # 1. Écrit la liste des sessions de l'IDE (air-ide session list --json) toutes les 5 s.
    # 2. Ouvre la session dont le panneau écrit l'identifiant dans la FIFO.
    # 3. Répond au protocole MCP minimal d'une app Air : aucun outil.
    emulate -L zsh
    D='__DIR__'
    FIFO="$D/air-open.fifo"
    STATE="$D/air-sessions.json"
    mkdir -p "$D"
    [[ -p $FIFO ]] || { rm -f "$FIFO"; mkfifo -m 600 "$FIFO" }

    opener() {
      local id
      while true; do
        while IFS= read -r id; do
          [[ $id =~ '^[A-Za-z0-9._:-]{1,128}$' ]] && air-ide session open "$id" >&2
        done < "$FIFO"
      done
    }
    lister() {
      while true; do
        air-ide session list --json > "$STATE.$$" 2>/dev/null && mv -f "$STATE.$$" "$STATE"
        sleep 5
      done
    }
    opener & P1=$!
    lister & P2=$!
    trap 'kill $P1 $P2 2>/dev/null; rm -f "$STATE.$$"' EXIT INT TERM

    reply() { print -r -- "$1" }
    while IFS= read -r line; do
      [[ $line =~ '"method"[[:space:]]*:[[:space:]]*"([^"]+)"' ]] || continue
      m=$match[1]
      [[ $line =~ '"id"[[:space:]]*:[[:space:]]*("[^"]*"|-?[0-9]+)' ]] || continue
      id=$match[1]
      case $m in
        initialize)
          v='2025-06-18'
          [[ $line =~ '"protocolVersion"[[:space:]]*:[[:space:]]*"([^"]+)"' ]] && v=$match[1]
          reply '{"jsonrpc":"2.0","id":'$id',"result":{"protocolVersion":"'$v'","capabilities":{"tools":{}},"serverInfo":{"name":"ai-quota-edge","version":"1"},"instructions":"Pont du panneau AI Quota Edge. Aucun outil pour les agents."}}' ;;
        ping) reply '{"jsonrpc":"2.0","id":'$id',"result":{}}' ;;
        tools/list) reply '{"jsonrpc":"2.0","id":'$id',"result":{"tools":[]}}' ;;
        *) reply '{"jsonrpc":"2.0","id":'$id',"error":{"code":-32601,"message":"method not found"}}' ;;
      esac
    done

    """#
}

// MARK: - Ouverture

@MainActor
enum SessionOpener {
    static func perform(_ a: SessionAction) {
        let ws = NSWorkspace.shared
        switch a {
        case .none: break
        case .url(let u): ws.open(u)
        case .activate(let app): ws.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        case .openFolder(let app, let folder):
            ws.open([URL(fileURLWithPath: folder)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        case .terminalTab(let app, let bundleID, let tty):
            if !selectTab(bundleID: bundleID, tty: tty) {
                ws.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            }
        case .herdr(let exe, let pane, let terminal):
            Task.detached { _ = Shell.run(exe, ["agent", "focus", pane], timeout: 2) }
            if let terminal { ws.openApplication(at: terminal, configuration: NSWorkspace.OpenConfiguration()) }
        case .air(let resource, let ide, let project):
            if let resource, AirBridge.requestOpen(resource) {
                if let ide { ws.openApplication(at: ide, configuration: NSWorkspace.OpenConfiguration()) }
                return
            }
            if let ide, let project {
                ws.open([URL(fileURLWithPath: project)], withApplicationAt: ide, configuration: NSWorkspace.OpenConfiguration())
            } else if let ide {
                ws.openApplication(at: ide, configuration: NSWorkspace.OpenConfiguration())
            }
        case .service(let id): Prefs.shared.open(id)
        }
    }

    /// Sélectionne l'onglet dont le tty est `tty` (macOS demande une fois l'autorisation de piloter l'app).
    private static func selectTab(bundleID: String, tty: String) -> Bool {
        guard tty.range(of: #"^ttys?[0-9]{1,4}$"#, options: .regularExpression) != nil else { return false }
        let dev = "/dev/\(tty)"
        let src: String
        if bundleID.lowercased() == "com.apple.terminal" {
            src = """
            tell application id "com.apple.Terminal"
              repeat with w in windows
                repeat with t in tabs of w
                  if tty of t is "\(dev)" then
                    set selected of t to true
                    set index of w to 1
                    activate
                    return true
                  end if
                end repeat
              end repeat
            end tell
            return false
            """
        } else {
            src = """
            tell application id "com.googlecode.iterm2"
              repeat with w in windows
                repeat with t in tabs of w
                  repeat with s in sessions of t
                    if tty of s is "\(dev)" then
                      select w
                      tell t to select
                      tell s to select
                      activate
                      return true
                    end if
                  end repeat
                end repeat
              end repeat
            end tell
            return false
            """
        }
        var err: NSDictionary?
        let r = NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil && r?.booleanValue == true
    }
}
