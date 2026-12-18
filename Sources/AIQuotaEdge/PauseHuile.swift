import AppKit
import Combine
import Foundation

/// Point d'entrée de la fonction Pause huile (désactivée par défaut).
@MainActor
enum PauseHuile {
    private static weak var edgeController: EdgePanelController?

    /// Cache les fenêtres de la pause aux captures d'écran (F13) ; basculer à false pour filmer une démo.
    static let hideFromCapture = true

    /// Vrai tant qu'une pause est affichée à l'écran.
    static var isActive: Bool { false }

    /// Enregistre le contrôleur du panneau au démarrage (sans effet visuel tant que la pause n'est pas déclenchée).
    static func install(edge: EdgePanelController) {
        edgeController = edge
    }

    /// Traite les options en ligne de commande propres à la pause (--pause-check, --pause-snapshot).
    static func handleCommandLine(_ args: [String]) -> Bool {
        if args.contains("--pause-check") {
            let code = PHCheck.run()
            fflush(stdout)
            exit(code)
        }
        if let i = args.firstIndex(of: "--pause-snapshot"), args.indices.contains(i + 1) {
            let dir = args[i + 1]
            Task { @MainActor in
                await PHSnapshot.run(to: dir)
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return true
        }
        return false
    }

    /// Lance une pause immédiatement (bouton « Essayer maintenant »).
    static func startNow() {
        log("demandé")
    }

    /// Termine la pause en cours (clic sur l'anneau, réglage décoché ou abandon).
    static func stop(animated: Bool) {
        _ = animated
        log("demandé")
    }

    static var logEnabled: Bool {
        ProcessInfo.processInfo.environment["AIQUOTAEDGE_PAUSE_LOG"] == "1"
    }

    static func log(_ message: String) {
        guard logEnabled else { return }
        if let data = "pause-huile : \(message)\n".data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }
}

/// Réglages persistés de la pause huile dans UserDefaults (clés préfixées pauseHuile.).
@MainActor
final class PauseHuilePrefs: ObservableObject {
    static let shared = PauseHuilePrefs()
    static let minuteChoices = [25, 30, 50, 60, 90]

    private let d = UserDefaults.standard

    @Published var enabled: Bool { didSet { d.set(enabled, forKey: "pauseHuile.enabled") } }
    @Published var minutes: Int { didSet { d.set(minutes, forKey: "pauseHuile.minutes") } }

    private init() {
        enabled = d.object(forKey: "pauseHuile.enabled") as? Bool ?? false
        let stored = d.object(forKey: "pauseHuile.minutes") as? Int ?? 30
        minutes = Self.minuteChoices.contains(stored) ? stored : 30
    }
}
