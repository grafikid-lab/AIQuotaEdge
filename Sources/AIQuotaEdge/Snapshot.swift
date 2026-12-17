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
        for _ in 0..<480 where store.state(.antigravity) == .loading || store.state(.codex) == .loading || store.state(.copilot) == .loading || store.state(.cursor) == .loading || store.costs[.claude] == nil || store.costs[.codex] == nil || store.costs[.antigravity] == nil {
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
            ("panel-retracted", nil, true, .right),
            ("panel-left-claude", .claude, false, .left),
            ("panel-sessions", nil, false, .right),
            ("panel-left-sessions", nil, false, .left),
        ]
        let savedEdge = prefs.edge
        for (name, hovered, retracted, edge) in scenes {
            prefs.edge = edge
            let st = PanelState()
            st.hovered = hovered
            st.retracted = retracted
            st.sessionsHovered = name.hasSuffix("sessions")
            let L = EdgeLayout(s: prefs.scale, n: prefs.activeProviders.count, edge: edge, sessions: prefs.showSessions)
            // Fond clair et découpe à la taille de la fenêtre : montre si l'ombre est coupée.
            let light = ProcessInfo.processInfo.environment["AIQUOTAEDGE_SNAPSHOT_LIGHT"] != nil
            let view = ZStack(alignment: edge == .right ? .topTrailing : .topLeading) {
                if light { Color(hex: "#F4F7F8") } else { Backdrop() }
                EdgeView(prefs: prefs, store: store, panel: st, openSettings: {})
                    .transaction { $0.animation = nil }
                    .frame(width: L.width, height: L.height)
                    .clipped()
            }
            .frame(width: L.width + 160, height: L.height)
            write(view, to: "\(dir)/\(name).png")
        }
        prefs.edge = savedEdge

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
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 500, height: 2000),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: SettingsView(prefs: prefs, store: store))
        w.contentView = host
        w.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 800_000_000)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/settings.png"))
            print("écrit \(dir)/settings.png")
        }
        w.orderOut(nil)
    }

    private static func write<V: View>(_ v: V, to path: String, scheme: ColorScheme = .dark) {
        let r = ImageRenderer(content: v.environment(\.colorScheme, scheme))
        r.scale = 2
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
