import AppKit
import SwiftUI

/// `AIQuotaEdge --snapshot <dossier>` : rend le panneau et les réglages en PNG puis quitte.
/// Sert à vérifier le rendu sans autorisation d'enregistrement d'écran.
@MainActor
enum Snapshot {
    static func run(to dir: String) async {
        let store = UsageStore.shared
        let prefs = Prefs.shared
        store.refresh(force: true)
        if prefs.showSessions { SessionStore.shared.refresh() }
        for _ in 0..<480 where store.state(.antigravity) == .loading || store.state(.codex) == .loading || store.state(.copilot) == .loading || store.state(.cursor) == .loading || store.state(.vibe) == .loading || store.costs[.claude] == nil || store.costs[.codex] == nil || store.costs[.antigravity] == nil {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let scenes: [(String, ProviderID?, Bool, DockEdge)] = [
            ("panel-rest", nil, false, .right),
            ("panel-claude", .claude, false, .right),
            ("panel-codex", .codex, false, .right),
            ("panel-antigravity", .antigravity, false, .right),
            ("panel-copilot", .copilot, false, .right),
            ("panel-cursor", .cursor, false, .right),
            ("panel-vibe", .vibe, false, .right),
            ("panel-retracted", nil, true, .right),
            ("panel-left-claude", .claude, false, .left),
            ("panel-sessions", nil, false, .right),
            ("panel-left-sessions", nil, false, .left),
            ("panel-pinned-claude", .claude, false, .right),
            ("panel-expanded-sessions", nil, false, .right),
            ("panel-top-rest", nil, false, .top),
            ("panel-top-claude", .claude, false, .top),
            ("panel-top-vibe", .vibe, false, .top),
            ("panel-top-sessions", nil, false, .top),
            ("panel-top-pinned-claude", .claude, false, .top),
            ("panel-top-retracted", nil, true, .top),
        ]
        let savedPin = UserDefaults.standard.object(forKey: "sessionsPinned")
        defer { UserDefaults.standard.set(savedPin, forKey: "sessionsPinned") }
        let savedEdge = prefs.edge
        for (name, hovered, retracted, edge) in scenes {
            prefs.edge = edge
            let st = PanelState()
            st.hovered = hovered
            st.retracted = retracted
            st.sessionsHovered = name.hasSuffix("sessions")
            if name.contains("pinned") { st.sessionsPinned = true }
            if name.contains("expanded") {
                st.sessionsExpanded = true
                if let r = SessionStore.shared.sessions.dropFirst(1).first { st.hoveredSessionRow = r.id; st.lastSessionRow = r.id }
            }
            let L = EdgeLayout(s: prefs.scale, n: prefs.activeProviders.count, edge: edge, sessions: prefs.showSessions)
            // Fond clair et découpe à la taille de la fenêtre : montre si l'ombre est coupée.
            let light = ProcessInfo.processInfo.environment["AIQUOTAEDGE_SNAPSHOT_LIGHT"] != nil
            let view = ZStack(alignment: edge == .right ? .topTrailing : .topLeading) {
                if light { Color(hex: "#F4F7F8") } else { Backdrop() }
                EdgeView(prefs: prefs, store: store, panel: st, openSettings: {})
                    .transaction { $0.animation = nil }
                    .frame(width: L.width, height: L.height)
                    .clipped()
                    .padding(.top, edge == .top ? 24 : 0)
            }
            .frame(width: L.width + (edge == .top ? 0 : 160), height: L.height + (edge == .top ? 84 : 0))
            write(view, to: "\(dir)/\(name).png")
        }
        prefs.edge = savedEdge

        // Liste avec une session par logiciel, une ligne survolée.
        // Une session par logiciel, pour voir toutes les icônes.
        let realSessions = SessionStore.shared.all
        let now = Date()
        let phpstorm = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.jetbrains.PhpStorm")
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Applications/PhpStorm.app")
        let term = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        func sample(_ i: Int, _ tool: ProviderID, _ name: String, _ folder: String, _ phase: AgentSession.Phase,
                    _ min: Double, _ host: SessionHost, _ action: SessionAction) -> AgentSession {
            AgentSession(id: "trial-\(i)", tool: tool, name: name, folder: "/tmp/\(folder)", phase: phase,
                         since: now.addingTimeInterval(-min * 60), host: host, action: action)
        }
        SessionStore.shared.overrideForSnapshot([
            sample(1, .claude, "Refonte du panneau", "quota-edge", .waiting, 2, .claudeApp, .url(URL(string: "claude://x")!)),
            sample(2, .codex, "Corriger l'import CSV", "facturation", .waiting, 12, .chatGPTApp, .url(URL(string: "codex://x")!)),
            sample(3, .claude, "Migration du moteur", "site-client", .waiting, 25, SessionHost(id: "air", label: "PhpStorm Air"), .air(ide: phpstorm, project: nil)),
            sample(4, .claude, "Classes principales", "moteur", .working, 1, SessionHost(id: "herdr", label: "herdr"), .herdr(exe: "/bin/true", pane: "w1:p1", terminal: nil, attached: true)),
            sample(5, .codex, "Tests de bout en bout", "api", .working, 3, SessionHost(id: "com.apple.Terminal", label: "Terminal"), .terminalTab(app: term, bundleID: "com.apple.terminal", tty: "ttys001")),
            sample(6, .antigravity, "Prototype de carte", "carto", .idle, 50, .antigravityEditor, .service(.antigravity)),
            sample(7, .claude, "Audit sécurité", "admin", .idle, 70, SessionHost(id: "air", label: "PhpStorm Air"), .air(ide: phpstorm, project: nil)),
        ])
        for n in ["1", "1"] {
            let st = PanelState()
            st.sessionsHovered = true
            let rows = SessionStore.shared.sessions
            if rows.count > 2 { st.hoveredSessionRow = rows[2].id; st.lastSessionRow = rows[2].id }
            let L = EdgeLayout(s: prefs.scale, n: prefs.activeProviders.count, edge: .right, sessions: true)
            let view = ZStack(alignment: .topTrailing) {
                Backdrop()
                EdgeView(prefs: prefs, store: store, panel: st, openSettings: {})
                    .transaction { $0.animation = nil }
                    .frame(width: L.width, height: L.height)
            }
            .frame(width: L.width + 40, height: L.height)
            // Premier rendu jeté : le tout premier passage peut sortir à mi-transition.
            write(view, to: "\(dir)/sessions-hosts.png")
            write(view, to: "\(dir)/sessions-hosts.png")
        }
        SessionStore.shared.overrideForSnapshot(realSessions)

        // Cas limites : chargement, erreur longue, libellé long, tailles extrêmes.
        func render(_ name: String, _ hovered: ProviderID) {
            let st = PanelState()
            st.hovered = hovered
            let L = EdgeLayout(s: prefs.scale, n: prefs.activeProviders.count, edge: prefs.edge, sessions: prefs.showSessions)
            let view = ZStack(alignment: .topTrailing) {
                Backdrop()
                EdgeView(prefs: prefs, store: store, panel: st, openSettings: {})
                    .transaction { $0.animation = nil }
            }
            .frame(width: L.width + 160, height: L.height)
            write(view, to: "\(dir)/\(name).png")
        }
        let realCodex = store.state(.codex), realAgy = store.state(.antigravity)
        store.overrideForSnapshot(.codex, .loading)
        render("edge-loading", .codex)
        store.overrideForSnapshot(.antigravity, .unavailable("agy usage a échoué : la session Google a expiré, relance « agy login » dans un terminal puis réessaie."))
        render("edge-error", .antigravity)
        if var u = realAgy.usage {
            u.plan = "Claude · GPT"
            store.overrideForSnapshot(.antigravity, .ok(u))
            render("edge-long-plan", .antigravity)
        }
        store.overrideForSnapshot(.codex, realCodex)
        store.overrideForSnapshot(.antigravity, realAgy)
        let savedScale = prefs.scale
        for sc in [0.75, 1.3] {
            prefs.scale = sc
            render("scale-\(Int(sc * 100))", .claude)
        }
        prefs.scale = savedScale

        // Les contrôles AppKit du Form ne passent pas par ImageRenderer : vraie fenêtre hors écran.
        if ProcessInfo.processInfo.environment["AIQUOTAEDGE_UPDATE_FEED"] != nil {
            Updater.shared.check()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        // La vraie fenêtre, barre d'onglets comprise, sur deux onglets.
        await renderSettingsWindow(prefs: prefs, store: store, tabs: [0: "\(dir)/settings-window-0.png",
                                                                      4: "\(dir)/settings-window-4.png"])

        // Chaque onglet à sa taille réelle, puis haut de 2000 pour voir tout le contenu.
        for tab in SettingsTab.allCases {
            await renderSettings(tab, prefs: prefs, store: store, to: "\(dir)/settings-\(tab.rawValue).png")
            await renderSettings(tab, prefs: prefs, store: store, height: 2000, to: "\(dir)/settings-\(tab.rawValue)-full.png")
        }

        if ProcessInfo.processInfo.environment["AIQUOTAEDGE_SNAPSHOT_REEL"] != nil {
            await reel(to: "\(dir)/reel")
        }
    }

    // MARK: Scènes des vidéos de présentation

    /// `AIQUOTAEDGE_SNAPSHOT_REEL=1 AIQuotaEdge --snapshot <dossier>` : scènes de `docs/video/`, dans
    /// `<dossier>/reel`. Fond transparent, bord droit de l'image = bord de l'écran, cinq services en
    /// valeurs de démonstration, sessions d'exemple. Les réglages modifiés sont rétablis à la fin.
    static func reel(to dir: String) async {
        let store = UsageStore.shared
        let prefs = Prefs.shared
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let saved = (prefs.edge, prefs.scale, prefs.enabled, prefs.showSessions, prefs.hideSessionNames,
                     prefs.sessionsActiveOnly, prefs.sessionWindowHours, prefs.hiddenHosts, prefs.pinnedSessions)
        let savedPin = UserDefaults.standard.object(forKey: "sessionsPinned")
        let savedStates = ProviderID.allCases.map { ($0, store.state($0)) }
        let savedSessions = SessionStore.shared.all
        defer {
            (prefs.edge, prefs.scale, prefs.enabled, prefs.showSessions, prefs.hideSessionNames,
             prefs.sessionsActiveOnly, prefs.sessionWindowHours, prefs.hiddenHosts, prefs.pinnedSessions) = saved
            UserDefaults.standard.set(savedPin, forKey: "sessionsPinned")
            for (id, s) in savedStates { store.overrideForSnapshot(id, s) }
            SessionStore.shared.overrideForSnapshot(savedSessions)
        }

        prefs.edge = .right
        prefs.scale = 1
        prefs.enabled = Dictionary(uniqueKeysWithValues: ProviderID.allCases.map { ($0, true) })
        prefs.hideSessionNames = false
        prefs.sessionsActiveOnly = false
        prefs.sessionWindowHours = 72
        prefs.hiddenHosts = []
        prefs.pinnedSessions = []
        for (id, s) in Promo.states { store.overrideForSnapshot(id, s) }
        // Coûts, tokens et forfaits de démonstration : aucun chiffre réel dans les images publiées.
        let savedExtras = (store.costs, store.tokens, store.detectedPlans)
        defer { store.overrideExtrasForSnapshot(costs: savedExtras.0, tokens: savedExtras.1, plans: savedExtras.2) }
        func demoExtras() {
            store.overrideExtrasForSnapshot(
                costs: Promo.costs,
                tokens: [.vibe: TokenCount(tokens: 1_240_000, since: Date().addingTimeInterval(-7 * 86400))],
                plans: Promo.plans.merging([.vibe: "Pro"]) { a, _ in a })
        }
        demoExtras()
        store.overrideForSnapshot(.vibe, .noLimits("Budget du forfait non lisible sur ce Mac : seule l'app Vibe le connaît, par ta connexion Mistral."))
        // Cursor n'enregistre pas ses limites sur le Mac : l'app montre un anneau vide, comme ici.
        store.overrideForSnapshot(.cursor, .noLimits("Limites non lisibles : Cursor ne les enregistre pas sur ce Mac."))

        // Sessions d'exemple : une par logiciel en tête, puis des plus anciennes pour l'accordéon.
        // Six logiciels : à sept, les pastilles du filtre ne tiennent plus dans la largeur de la liste.
        let now = Date()
        let phpstorm = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.jetbrains.PhpStorm")
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Applications/PhpStorm.app")
        let term = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let air = SessionHost(id: "air", label: "PhpStorm Air")
        let herdr = SessionHost(id: "herdr", label: "herdr")
        let terminal = SessionHost(id: "com.apple.Terminal", label: "Terminal")
        func x(_ i: Int, _ tool: ProviderID, _ name: String, _ folder: String, _ phase: AgentSession.Phase,
               _ min: Double, _ host: SessionHost) -> AgentSession {
            let action: SessionAction
            switch host.id {
            case air.id: action = .air(ide: phpstorm, project: nil)
            case herdr.id: action = .herdr(exe: "/bin/true", pane: "w1:p\(i)", terminal: nil, attached: true)
            case terminal.id: action = .terminalTab(app: term, bundleID: "com.apple.terminal", tty: "ttys00\(i)")
            case SessionHost.antigravityEditor.id: action = .service(.antigravity)
            case SessionHost.chatGPTApp.id: action = .url(URL(string: "codex://x")!)
            default: action = .url(URL(string: "claude://x")!)
            }
            return AgentSession(id: "reel-\(i)", tool: tool, name: name, folder: "/tmp/\(folder)", phase: phase,
                                since: now.addingTimeInterval(-min * 60), host: host, action: action)
        }
        let list: [AgentSession] = [
            x(1, .claude, "Refonte du panneau", "quota-edge", .waiting, 2, .claudeApp),
            x(2, .codex, "Corriger l'import CSV", "facturation", .waiting, 6, .chatGPTApp),
            x(3, .claude, "Migration du moteur", "site-client", .waiting, 14, air),
            x(4, .claude, "Classes principales", "moteur", .working, 1, herdr),
            x(5, .codex, "Tests de bout en bout", "api", .working, 3, herdr),
            x(6, .codex, "Script de déploiement", "infra", .working, 4, terminal),
            x(7, .antigravity, "Prototype de carte", "carto", .idle, 35, .antigravityEditor),
            x(8, .claude, "Audit sécurité", "admin", .idle, 50, air),
            x(9, .claude, "Page de tarifs", "site-vitrine", .idle, 70, .claudeApp),
            x(10, .codex, "Export PDF des factures", "facturation", .idle, 95, .chatGPTApp),
            x(11, .claude, "Recherche plein texte", "catalogue", .idle, 130, herdr),
            x(12, .antigravity, "Écran de connexion", "app-mobile", .idle, 170, .antigravityEditor),
            x(13, .claude, "Nettoyage des logs", "api", .idle, 220, terminal),
            x(14, .codex, "Cache des images", "site-vitrine", .idle, 300, herdr),
            x(15, .claude, "Formulaire de contact", "site-client", .idle, 380, air),
            x(16, .claude, "Notes de version", "quota-edge", .idle, 460, .claudeApp),
            x(17, .codex, "Index de la base", "catalogue", .idle, 600, .chatGPTApp),
            x(18, .claude, "Thème sombre", "app-mobile", .idle, 780, herdr),
            x(19, .antigravity, "Tableau de bord", "carto", .idle, 980, .antigravityEditor),
            x(20, .claude, "Traductions", "site-vitrine", .idle, 1300, terminal),
            x(21, .codex, "Webhooks", "api", .idle, 1700, .chatGPTApp),
            x(22, .claude, "Sauvegardes", "infra", .idle, 2400, air),
        ]
        SessionStore.shared.overrideForSnapshot(list)

        func panel(_ name: String, sessions: Bool, _ setup: (PanelState) -> Void = { _ in }) {
            prefs.showSessions = sessions
            let st = PanelState()
            st.sessionsPinned = false
            setup(st)
            let L = EdgeLayout(s: 1, n: prefs.activeProviders.count, edge: .right, sessions: sessions)
            let view = EdgeView(prefs: prefs, store: store, panel: st, openSettings: {})
                .transaction { $0.animation = nil }
                .frame(width: L.width, height: L.height)
            write(view, to: "\(dir)/\(name).png", px: 3)
        }

        // Quotas : colonne seule, bulle de chaque service, panneau rentré.
        panel("q-rest", sessions: false)
        for id in ProviderID.allCases { panel("q-\(id.rawValue)", sessions: false) { $0.hovered = id } }
        panel("q-retracted", sessions: false) { $0.retracted = true }

        // Sessions
        panel("s-rest", sessions: true)
        panel("s-list", sessions: true) { $0.sessionsHovered = true }
        for i in 1...8 {
            panel("s-list-row\(i)", sessions: true) {
                $0.sessionsHovered = true; $0.hoveredSessionRow = "reel-\(i)"; $0.lastSessionRow = "reel-\(i)"
            }
        }
        panel("s-pinned", sessions: true) { $0.sessionsPinned = true }
        panel("s-pinned-row8", sessions: true) {
            $0.sessionsPinned = true; $0.hoveredSessionRow = "reel-8"; $0.lastSessionRow = "reel-8"
        }
        panel("s-pinned-claude", sessions: true) { $0.sessionsPinned = true; $0.hovered = .claude }
        panel("s-pinned-codex", sessions: true) { $0.sessionsPinned = true; $0.hovered = .codex }
        panel("s-expanded", sessions: true) { $0.sessionsPinned = true; $0.sessionsExpanded = true }
        // Filtre : PhpStorm Air masqué, puis Air et Codex masqués.
        prefs.hiddenHosts = ["air"]
        panel("s-filter-air", sessions: true) { $0.sessionsPinned = true }
        prefs.hiddenHosts = ["air", SessionHost.chatGPTApp.id]
        panel("s-filter-air-codex", sessions: true) { $0.sessionsPinned = true }
        prefs.hiddenHosts = []
        // Punaise : « Audit sécurité » gardée en tête.
        prefs.pinnedSessions = ["reel-8"]
        panel("s-pin-audit", sessions: true) {
            $0.sessionsPinned = true; $0.hoveredSessionRow = "reel-8"; $0.lastSessionRow = "reel-8"
        }
        panel("s-pin-audit-rest", sessions: true) { $0.sessionsPinned = true }
        // Seulement en travail et en attente (la session épinglée reste).
        prefs.sessionsActiveOnly = true
        panel("s-active-only", sessions: true) { $0.sessionsPinned = true }
        prefs.sessionsActiveOnly = false
        prefs.pinnedSessions = []

        // Lignes de l'accordéon déplié : la vue défilante n'est pas rendue, la pile complète l'est.
        let L = EdgeLayout(s: 1, n: prefs.activeProviders.count, edge: .right, sessions: true)
        let rows = SessionList(sessions: Array(list.prefix(SessionList.expandedCap)), all: list, pinned: true,
                               maxRows: SessionList.expandedCap + 5, hideNames: false, s: 1,
                               onOpen: { _ in }, hoveredRow: nil, onRowHover: { _ in })
            .frame(width: L.listW - L.overlap, alignment: .topLeading)
            .background(Color(hex: "#0A0A0A"))
        write(rows, to: "\(dir)/s-rows.png", px: 3)

        // Images du README (docs/) : fond dégradé, valeurs de démonstration.
        let docs = "\(dir)/docs"
        try? FileManager.default.createDirectory(atPath: docs, withIntermediateDirectories: true)
        prefs.showSessions = true
        func doc(_ name: String, edge: DockEdge, _ setup: (PanelState) -> Void = { _ in }) {
            demoExtras()
            prefs.edge = edge
            let st = PanelState()
            st.sessionsPinned = false
            st.sessionsExpanded = false
            setup(st)
            let L = EdgeLayout(s: 1, n: prefs.activeProviders.count, edge: edge, sessions: true)
            let view = ZStack(alignment: edge == .top ? .top : .topTrailing) {
                Backdrop()
                EdgeView(prefs: prefs, store: store, panel: st, openSettings: {})
                    .transaction { $0.animation = nil }
                    .frame(width: L.width, height: L.height)
                    .padding(.top, edge == .top ? 24 : 0)
            }
            .frame(width: edge == .top ? L.width + 80 : 520, height: edge == .top ? L.height + 60 : L.height + 40)
            write(view, to: "\(docs)/\(name).png")
        }
        // Images du GIF : même cadre, une étape par image.
        doc("gif-01", edge: .right)
        for (i, id) in ProviderID.allCases.enumerated() { doc("gif-\(String(format: "%02d", i + 2))-\(id.rawValue)", edge: .right) { $0.hovered = id } }
        doc("gif-08-sessions", edge: .right) { $0.sessionsHovered = true; $0.hoveredSessionRow = "reel-3"; $0.lastSessionRow = "reel-3" }
        doc("gif-09-pinned", edge: .right) { $0.sessionsPinned = true; $0.hovered = .claude }
        doc("top-claude", edge: .top) { $0.hovered = .claude }
        prefs.edge = .right
        demoExtras()
        await renderSettingsWindow(prefs: prefs, store: store, tabs: [0: "\(docs)/settings.png"])

        // Réglages des sessions : inactives gardées 12 h, 2 h, 3 jours, puis « Seulement en travail ».
        prefs.showSessions = true
        for (name, only, hours) in [("set-12h", false, 12), ("set-2h", false, 2), ("set-3j", false, 72), ("set-active", true, 72)] {
            prefs.sessionsActiveOnly = only
            prefs.sessionWindowHours = hours
            await renderSettings(.sessions, prefs: prefs, store: store, to: "\(dir)/\(name).png")
        }
    }

    /// La fenêtre des réglages entière (barre d'onglets comprise), hors écran, un PNG par onglet demandé.
    private static func renderSettingsWindow(prefs: Prefs, store: UsageStore, tabs: [Int: String]) async {
        let sw = makeSettingsWindow(prefs: prefs, store: store)
        sw.appearance = NSAppearance(named: .darkAqua)
        sw.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        sw.orderFrontRegardless()
        for (i, path) in tabs.sorted(by: { $0.key < $1.key }) {
            (sw.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = i
            try? await Task.sleep(nanoseconds: 900_000_000)
            if let frame = sw.contentView?.superview {
                frame.layoutSubtreeIfNeeded()
                if let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                    frame.cacheDisplay(in: frame.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    print("écrit \(path)")
                }
            }
        }
        sw.orderOut(nil)
    }

    /// Les contrôles AppKit du Form ne passent pas par ImageRenderer : vraie fenêtre hors écran.
    private static func renderSettings(_ tab: SettingsTab, prefs: Prefs, store: UsageStore,
                                       height: CGFloat? = nil, to path: String) async {
        let h = height ?? tab.height
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 500, height: h),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: tab.view(prefs: prefs, store: store, height: h))
        w.contentView = host
        w.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 800_000_000)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            print("écrit \(path)")
        }
        w.orderOut(nil)
    }

    private static func write<V: View>(_ v: V, to path: String, scheme: ColorScheme = .dark, px: CGFloat = 2) {
        let r = ImageRenderer(content: v.environment(\.colorScheme, scheme))
        r.scale = px
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            print("échec rendu \(path)"); return
        }
        try? png.write(to: URL(fileURLWithPath: path))
        print("écrit \(path)")
    }
}

/// Fond sombre proche d'un fond d'écran, pour juger le contraste.
private struct Backdrop: View {
    var body: some View {
        LinearGradient(colors: [Color(hex: "#1C3A3C"), Color(hex: "#0E1517"), Color(hex: "#2A4A48")],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
