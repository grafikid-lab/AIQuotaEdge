import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var edge: EdgePanelController!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var visibleItem: NSMenuItem!
    private var updateItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), args.indices.contains(i + 1) {
            Task { @MainActor in
                await Snapshot.run(to: args[i + 1])
                NSApp.terminate(nil)
            }
            return
        }
        if args.contains("--limits") {
            // Diagnostic : lit les limites en direct et les affiche.
            Task.detached {
                for (name, r) in [("Claude Code", LiveLimits.shared.claude(force: true)), ("Codex", LiveLimits.shared.codex(force: true))] {
                    if let u = r.0 {
                        let w = [u.short, u.long].compactMap { $0 }.map { "\($0.label) \(Int($0.usedPercent.rounded())) %" }
                        print("\(name) (\(u.plan ?? "?")) : \(w.joined(separator: ", "))")
                    } else {
                        print("\(name) : \(r.1?.message(name) ?? "aucune donnée")")
                    }
                }
                let week = Date().addingTimeInterval(-7 * 86400)
                for (name, c) in [("Claude Code", ClaudeCostScanner.shared.estimate(since: week)),
                                  ("Codex", CodexCostScanner.shared.estimate(since: week)),
                                  ("Cursor", CursorCostScanner.shared.estimate(since: week)),
                                  ("Antigravity", AntigravityCostScanner.shared.estimate(since: week))] {
                    let missing = c.unpriced.isEmpty ? "" : " (sans tarif : \(c.unpriced.sorted().joined(separator: ", ")))"
                    print("Coût \(name) sur 7 jours : \(Fmt.dollars(c.dollars))\(missing)")
                }
                await MainActor.run { NSApp.terminate(nil) }
            }
            return
        }
        if let i = args.firstIndex(of: "--air-bridge") {
            // Pont PhpStorm Air : install, remove ou status.
            let verb = i + 1 < args.count ? args[i + 1] : "status"
            switch verb {
            case "install": do { try AirBridge.install(); print("Pont installé : \(AirBridge.appFile.path)") } catch { print("Échec : \(error)") }
            case "remove": AirBridge.uninstall(); print("Pont retiré.")
            default: print("installé : \(AirBridge.isInstalled) · actif : \(AirBridge.isAlive) · sessions vues : \(AirBridge.sessions().count)")
            }
            NSApp.terminate(nil)
            return
        }
        if args.contains("--sessions") {
            // Diagnostic : liste les sessions vues par la pastille.
            Task.detached {
                let t0 = Date()
                let all = SessionScanner.scan(tools: [.claude, .codex, .antigravity])
                let label: [AgentSession.Phase: String] = [.waiting: "t'attend", .working: "travaille", .idle: "inactive"]
                for s in all {
                    print("\(label[s.phase] ?? "?") · \(s.tool.name) · \(s.name.prefix(40)) · \(SessionScanner.folderName(s.folder) ?? "-") · \(s.host.label) · \(Fmt.age(of: s.since))\(s.asks.map { " · " + $0 } ?? "") · \(SessionScanner.describe(s.action))")
                }
                print("\(all.count) sessions lues en \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
                await MainActor.run { NSApp.terminate(nil) }
            }
            return
        }
        if args.contains("--update") {
            // Mise à jour en ligne de commande : vérifie, installe si une version plus récente existe.
            Task { @MainActor in
                let u = Updater.shared
                u.check()
                while u.phase == .checking { try? await Task.sleep(nanoseconds: 200_000_000) }
                switch u.phase {
                case .available(let r):
                    print("Version \(r.version) disponible, installation…")
                    u.install()
                    while case .installing = u.phase { try? await Task.sleep(nanoseconds: 200_000_000) }
                    if case .failed(let m) = u.phase { print("Échec : \(m)") }
                case .failed(let m): print("Échec : \(m)")
                default: print("AI Quota Edge \(u.current) est à jour.")
                }
                NSApp.terminate(nil)
            }
            return
        }
        if let i = args.firstIndex(of: "--icon"), args.indices.contains(i + 1) {
            AppIconRenderer.run(to: args[i + 1])
            NSApp.terminate(nil)
            return
        }
        if let i = args.firstIndex(of: "--promo"), args.indices.contains(i + 1) {
            Task { @MainActor in
                await Promo.run(to: args[i + 1])
                NSApp.terminate(nil)
            }
            return
        }
        edge = EdgePanelController(openSettings: { [weak self] in self?.openSettings() })
        UsageStore.shared.refresh(force: true)
        buildStatusItem()
        Updater.shared.start()
        PriceList.shared.start()
        if CommandLine.arguments.contains("--settings") { openSettings() }
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent",
                                           accessibilityDescription: "AI Quota Edge")
        let menu = NSMenu()
        visibleItem = NSMenuItem(title: "Afficher le panneau", action: #selector(toggleVisible), keyEquivalent: "")
        visibleItem.target = self
        menu.addItem(visibleItem)
        let refresh = NSMenuItem(title: "Actualiser maintenant", action: #selector(refreshNow), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)
        menu.addItem(.separator())
        updateItem = NSMenuItem(title: "", action: #selector(openSettingsAction), keyEquivalent: "")
        updateItem.target = self
        updateItem.isHidden = true
        menu.addItem(updateItem)
        let settings = NSMenuItem(title: "Réglages…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quitter AI Quota Edge", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        statusItem.menu = menu
    }

    @objc private func toggleVisible() { Prefs.shared.panelVisible.toggle() }
    @objc private func refreshNow() { UsageStore.shared.refresh(force: true) }
    @objc private func openSettingsAction() { openSettings() }

    func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 640),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "Réglages d'AI Quota Edge"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(prefs: .shared, store: .shared))
            w.setContentSize(NSSize(width: 500, height: 640))
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        visibleItem.state = Prefs.shared.panelVisible ? .on : .off
        if let r = Updater.shared.available {
            updateItem.title = "Mise à jour \(r.version) disponible…"
            updateItem.isHidden = false
        } else {
            updateItem.isHidden = true
        }
    }
}

// Un outil interrogé (claude, codex) qui se ferme avant notre écriture ne doit pas tuer l'app.
signal(SIGPIPE, SIG_IGN)

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
