import AppKit
import Combine
import CoreAudio
import Darwin
import Foundation
import IOKit.pwr_mgt

/// Point d'entrée de la fonction Pause huile (désactivée par défaut).
@MainActor
enum PauseHuile {
    private static weak var edgeController: EdgePanelController?
    private static var activeController: PauseHuileController?
    private static var scheduler: PauseHuileScheduler?

    /// Contrôleur du panneau courant, lu par PauseHuileGuard.
    static var currentEdgeController: EdgePanelController? { edgeController }

    /// Cache les fenêtres de la pause aux captures d'écran (F13) ; basculer à false pour filmer une démo.
    static let hideFromCapture = true

    /// Vrai tant qu'une pause est affichée à l'écran.
    static var isActive: Bool { activeController != nil }

    /// Enregistre le contrôleur du panneau au démarrage et installe le minuteur de temps d'écran.
    static func install(edge: EdgePanelController) {
        edgeController = edge
        scheduler?.stop()
        scheduler = PauseHuileScheduler(edge: edge)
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

    /// Lance une pause immédiatement (bouton « Essayer maintenant » ou échéance du minuteur).
    static func startNow() {
        guard activeController == nil else { return }
        guard Prefs.shared.edge != .top else {
            log("pas de pause : panneau en haut")
            return
        }
        guard let edge = edgeController else {
            logError("panneau non initialisé")
            return
        }
        guard let controller = PauseHuileController(edge: edge, onFinished: {
            activeController = nil
            scheduler?.pauseDidFinish()
        }) else {
            return
        }
        activeController = controller
        controller.start()
    }

    /// Termine la pause en cours (clic sur l'anneau, réglage décoché ou abandon).
    static func stop(animated: Bool) {
        guard let controller = activeController else { return }
        controller.stop(animated: animated, reason: animated ? "clic" : "arrêt")
    }

    nonisolated static var logEnabled: Bool {
        ProcessInfo.processInfo.environment["AIQUOTAEDGE_PAUSE_LOG"] == "1"
    }

    nonisolated static func log(_ message: String) {
        guard logEnabled else { return }
        if let data = "pause-huile : \(message)\n".data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }

    /// Écrit toujours une erreur sur la sortie d'erreur (indépendamment de AIQUOTAEDGE_PAUSE_LOG).
    nonisolated static func logError(_ message: String) {
        if let data = "pause-huile : \(message)\n".data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }
}

/// Minuteur de temps d'écran, détection de pause naturelle (D1) et remises à zéro (F14).
@MainActor
final class PauseHuileScheduler {
    private static let tickInterval: TimeInterval = 15
    private static let tickTolerance: TimeInterval = 5
    private static let maxTickDelta: TimeInterval = 30
    private static let defaultIdleThreshold: TimeInterval = 300

    private weak var edge: EdgePanelController?
    private let overrideIntervalSeconds: TimeInterval?
    private let idleThresholdSeconds: TimeInterval
    private var timer: Timer?
    private var screenTime: TimeInterval = 0
    private var lastTickUptime: TimeInterval
    private var workspaceObservers: [NSObjectProtocol] = []
    private var unlockObserver: NSObjectProtocol?
    private var enabledCancellable: AnyCancellable?

    init(edge: EdgePanelController) {
        self.edge = edge
        self.overrideIntervalSeconds = Self.readPositiveEnv("AIQUOTAEDGE_PAUSE_SECONDS")
        self.idleThresholdSeconds = Self.readPositiveEnv("AIQUOTAEDGE_PAUSE_IDLE") ?? Self.defaultIdleThreshold
        self.lastTickUptime = ProcessInfo.processInfo.systemUptime

        installObservers()
        startTimer()
    }

    /// Arrête le minuteur et retire les observateurs système.
    func stop() {
        timer?.invalidate()
        timer = nil

        let wsCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            wsCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        if let unlockObserver {
            DistributedNotificationCenter.default().removeObserver(unlockObserver)
            self.unlockObserver = nil
        }

        enabledCancellable?.cancel()
        enabledCancellable = nil
    }

    /// Appelé à la fin d'une pause : remet le compte de temps d'écran à zéro.
    func pauseDidFinish() {
        screenTime = 0
        lastTickUptime = ProcessInfo.processInfo.systemUptime
        PauseHuile.log("compte remis à zéro (fin de pause)")
    }

    private var targetIntervalSeconds: TimeInterval {
        overrideIntervalSeconds ?? TimeInterval(PauseHuilePrefs.shared.minutes) * 60
    }

    private static func readPositiveEnv(_ name: String) -> TimeInterval? {
        guard let raw = ProcessInfo.processInfo.environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let value = Double(raw),
              value.isFinite,
              value > 0
        else {
            return nil
        }
        return value
    }

    private func startTimer() {
        let t = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = Self.tickTolerance
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func installObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter

        let wakeObs = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reset(reason: "réveil") }
        }
        workspaceObservers.append(wakeObs)

        let sleepScreenObs = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { PauseHuileGuard.screensAsleep = true }
        }
        workspaceObservers.append(sleepScreenObs)

        let wakeScreenObs = wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                PauseHuileGuard.screensAsleep = false
                self?.reset(reason: "écrans réveillés")
            }
        }
        workspaceObservers.append(wakeScreenObs)

        unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reset(reason: "déverrouillage") }
        }

        // Si l'utilisateur active le rappel après un long usage désactivé, on repart de zéro.
        enabledCancellable = PauseHuilePrefs.shared.$enabled
            .dropFirst()
            .filter { $0 }
            .sink { [weak self] _ in
                guard let self else { return }
                let hadTime = self.screenTime > 0
                self.screenTime = 0
                self.lastTickUptime = ProcessInfo.processInfo.systemUptime
                if hadTime {
                    PauseHuile.log("compte remis à zéro (réglage activé)")
                }
            }
    }

    private func reset(reason: String) {
        screenTime = 0
        lastTickUptime = ProcessInfo.processInfo.systemUptime
        PauseHuile.log("compte remis à zéro (\(reason))")
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        // Aucun comptage ni fin automatique pendant une pause active (D3).
        if PauseHuile.isActive {
            lastTickUptime = now
            return
        }

        let elapsed = min(max(now - lastTickUptime, 0), Self.maxTickDelta)
        lastTickUptime = now

        let idle = PauseHuileGuard.idleSeconds()
        var videoDetected: Bool? = nil
        var naturalReset = false

        // Règle D1 : temps d'écran si activité récente ou vidéo en lecture, sinon pause naturelle.
        if idle < idleThresholdSeconds {
            screenTime += elapsed
        } else {
            let playing = PauseHuileGuard.videoPlaying()
            videoDetected = playing
            if playing {
                screenTime += elapsed
            } else {
                if screenTime > 0 {
                    naturalReset = true
                }
                screenTime = 0
            }
        }

        var deferReason: String? = nil
        var shouldStart = false

        if screenTime >= targetIntervalSeconds && PauseHuilePrefs.shared.enabled {
            let outcome = PauseHuileGuard.evaluateDefer(edge: edge, knownVideoPlaying: videoDetected)
            if let checked = outcome.videoChecked {
                videoDetected = checked
            }
            if let reason = outcome.reason {
                deferReason = reason
            } else {
                shouldStart = true
            }
        }

        if naturalReset {
            PauseHuile.log("compte remis à zéro (pause naturelle)")
        }

        let countSec = Int(screenTime.rounded())
        let idleSec = Int(idle.rounded())
        let videoLabel = (videoDetected == true) ? "oui" : "non"
        PauseHuile.log("compte \(countSec) s · inactivité \(idleSec) s · vidéo \(videoLabel)")

        if let reason = deferReason {
            PauseHuile.log("report (\(reason))")
        } else if shouldStart {
            PauseHuile.startNow()
        }
    }
}

/// Conditions de report d'une pause et détection de lecture vidéo (V17, F10, F21, D4).
@MainActor
enum PauseHuileGuard {
    /// Sources d'assertions d'écran allumé exclues de la détection vidéo (F21).
    struct IgnoredVideoSources {
        let processes: Set<String>
        let nameSubstrings: [String]
    }

    /// Liste de départ : à compléter d'après le journal de la machine si d'autres faux positifs apparaissent.
    static let ignoredVideoSources = IgnoredVideoSources(
        processes: ["caffeinate", "Amphetamine", "chrome-headless-shell"],
        nameSubstrings: ["Capturing"]
    )

    /// Vrai entre NSWorkspace.screensDidSleepNotification et NSWorkspace.screensDidWakeNotification.
    static var screensAsleep: Bool = false

    private struct VideoSource: Hashable {
        let process: String
        let type: String
        let name: String
        let retained: Bool
    }

    private static let videoAssertionTypes: Set<String> = [
        kIOPMAssertPreventUserIdleDisplaySleep as String,
        kIOPMAssertionTypeNoDisplaySleep as String
    ]

    private static var loggedIdleFallback = false
    private static var lastSeenVideoSources: Set<VideoSource> = []

    /// Temps d'inactivité clavier/souris en secondes (V4), sans déballage forcé.
    static func idleSeconds() -> TimeInterval {
        let eventType: CGEventType
        if let anyInput = CGEventType(rawValue: ~0) {
            eventType = anyInput
        } else {
            if !loggedIdleFallback {
                loggedIdleFallback = true
                PauseHuile.log("inactivité : CGEventType(~0) indisponible, repli sur mouseMoved")
            }
            eventType = .mouseMoved
        }

        let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: eventType)
        guard seconds.isFinite, seconds >= 0 else {
            PauseHuile.log("inactivité : lecture CGEventSource indisponible")
            return 0
        }
        return seconds
    }

    /// Vrai si un autre processus maintient une assertion d'écran allumé assimilée à une vidéo (V17, F21).
    static func videoPlaying() -> Bool {
        var rawDict: Unmanaged<CFDictionary>?
        let status = IOPMCopyAssertionsByProcess(&rawDict)
        guard status == kIOReturnSuccess, let cfDict = rawDict?.takeRetainedValue() else {
            PauseHuile.log("vidéo : IOPMCopyAssertionsByProcess impossible (code \(status))")
            return false
        }

        let nsDict = cfDict as NSDictionary
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var seenSources = Set<VideoSource>()
        var foundVideo = false

        for (rawKey, rawValue) in nsDict {
            guard let pid = (rawKey as? NSNumber)?.int32Value, pid != selfPID else { continue }
            guard let assertions = rawValue as? [[String: Any]] else { continue }

            let relevant = assertions.compactMap { item -> (type: String, name: String)? in
                guard let assertType = item[kIOPMAssertionTypeKey as String] as? String,
                      videoAssertionTypes.contains(assertType)
                else {
                    return nil
                }
                let level = (item[kIOPMAssertionLevelKey as String] as? NSNumber)?.intValue ?? 0
                guard level != 0 else { return nil }
                let assertName = (item[kIOPMAssertionNameKey as String] as? String) ?? ""
                return (type: assertType, name: assertName)
            }

            guard !relevant.isEmpty else { continue }

            guard let processName = readProcessName(pid: pid) else {
                PauseHuile.log("vidéo : proc_name impossible pour pid \(pid)")
                continue
            }

            for entry in relevant {
                let ignoredByProcess = ignoredVideoSources.processes.contains(processName)
                let ignoredByName = ignoredVideoSources.nameSubstrings.contains { entry.name.contains($0) }
                let retained = !(ignoredByProcess || ignoredByName)
                seenSources.insert(VideoSource(
                    process: processName,
                    type: entry.type,
                    name: entry.name,
                    retained: retained
                ))
                if retained {
                    foundVideo = true
                }
            }
        }

        if seenSources != lastSeenVideoSources {
            let added = seenSources.subtracting(lastSeenVideoSources).sorted { a, b in
                if a.process != b.process { return a.process < b.process }
                if a.type != b.type { return a.type < b.type }
                return a.name < b.name
            }
            for source in added {
                let verdict = source.retained ? "retenue" : "ignorée"
                PauseHuile.log("vidéo \(source.process) · \(source.type) · « \(source.name) » · \(verdict)")
            }
            lastSeenVideoSources = seenSources
        }

        return foundVideo
    }

    /// Renvoie la raison de reporter la pause selon l'ordre du plan, ou nil si elle peut démarrer.
    static func reasonToDefer() -> String? {
        evaluateDefer(edge: PauseHuile.currentEdgeController, knownVideoPlaying: nil).reason
    }

    /// Évalue les raisons de report dans l'ordre, en réutilisant une lecture vidéo déjà faite sur le même tic.
    static func evaluateDefer(
        edge: EdgePanelController?,
        knownVideoPlaying: Bool?
    ) -> (reason: String?, videoChecked: Bool?) {
        if Prefs.shared.edge == .top {
            return ("panneau en haut", knownVideoPlaying)
        }
        if !Prefs.shared.panelVisible {
            return ("panneau masqué", knownVideoPlaying)
        }
        if isScreenLocked() {
            return ("écran verrouillé", knownVideoPlaying)
        }
        if screensAsleep {
            return ("écrans en veille", knownVideoPlaying)
        }
        if let edge, isPanelInUse(edge) {
            return ("panneau en cours d'usage", knownVideoPlaying)
        }
        if isMicrophoneActive() {
            return ("micro actif", knownVideoPlaying)
        }
        let playing = knownVideoPlaying ?? videoPlaying()
        if playing {
            return ("vidéo en lecture", true)
        }
        if isFrontmostAppFullScreen(edge: edge) {
            return ("app plein écran", playing)
        }
        return (nil, playing)
    }

    private static func readProcessName(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count - 1))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    static func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            PauseHuile.log("écran verrouillé : CGSessionCopyCurrentDictionary indisponible")
            return false
        }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool {
            return locked
        }
        if let lockedNumber = dict["CGSSessionScreenIsLocked"] as? NSNumber {
            return lockedNumber.boolValue
        }
        return false
    }

    private static func isPanelInUse(_ edge: EdgePanelController) -> Bool {
        edge.state.hovered != nil
            || edge.state.sessionsHovered
            || edge.state.dragging
            || edge.panel.ignoresMouseEvents == false
    }

    private static func isMicrophoneActive() -> Bool {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defaultInputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let statusDefault = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultInputAddress,
            0,
            nil,
            &size,
            &deviceID
        )
        guard statusDefault == noErr else {
            PauseHuile.log("micro : lecture du périphérique d'entrée par défaut impossible (code \(statusDefault))")
            return false
        }
        guard deviceID != kAudioObjectUnknown else {
            PauseHuile.log("micro : aucun périphérique d'entrée par défaut")
            return false
        }

        var running: UInt32 = 0
        var runningSize = UInt32(MemoryLayout<UInt32>.size)
        var runningAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let statusRunning = AudioObjectGetPropertyData(
            deviceID,
            &runningAddress,
            0,
            nil,
            &runningSize,
            &running
        )
        guard statusRunning == noErr else {
            PauseHuile.log("micro : lecture de l'état d'activité impossible (code \(statusRunning))")
            return false
        }
        return running != 0
    }

    private static func globalTopLeftFrame(of screen: NSScreen) -> CGRect {
        if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            let displayID = CGDirectDisplayID(number.uint32Value)
            let bounds = CGDisplayBounds(displayID)
            if !bounds.isEmpty {
                return bounds
            }
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        return CGRect(
            x: screen.frame.minX,
            y: primaryHeight - screen.frame.maxY,
            width: screen.frame.width,
            height: screen.frame.height
        )
    }

    private static func isFrontmostAppFullScreen(edge: EdgePanelController?) -> Bool {
        guard let edge else {
            PauseHuile.log("plein écran : contrôleur de panneau indisponible")
            return false
        }
        guard !NSScreen.screens.isEmpty else {
            PauseHuile.log("plein écran : aucun écran disponible")
            return false
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            PauseHuile.log("plein écran : application au premier plan indisponible")
            return false
        }
        let frontPID = frontApp.processIdentifier
        if frontPID == ProcessInfo.processInfo.processIdentifier {
            return false
        }
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            PauseHuile.log("plein écran : CGWindowListCopyWindowInfo indisponible")
            return false
        }

        let screenRect = globalTopLeftFrame(of: edge.screen)
        for info in windowList {
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPID == frontPID
            else {
                continue
            }
            guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0
            else {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict)
            else {
                continue
            }
            if abs(bounds.minX - screenRect.minX) <= 1,
               abs(bounds.minY - screenRect.minY) <= 1,
               abs(bounds.width - screenRect.width) <= 1,
               abs(bounds.height - screenRect.height) <= 1
            {
                return true
            }
        }
        return false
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
    /// Style de la pause : mercure et koïs (défaut) ou koïs seuls (tâche pause-koi).
    @Published var style: PauseHuileStyle { didSet { d.set(style.rawValue, forKey: "pauseHuile.style") } }

    private init() {
        enabled = d.object(forKey: "pauseHuile.enabled") as? Bool ?? false
        let stored = d.object(forKey: "pauseHuile.minutes") as? Int ?? 30
        minutes = Self.minuteChoices.contains(stored) ? stored : 30
        style = PauseHuileStyle(rawValue: d.string(forKey: "pauseHuile.style") ?? "") ?? .mercure
    }
}

enum PauseHuileStyle: String, CaseIterable {
    case mercure, kois

    var label: String {
        switch self {
        case .mercure: return "Mercure et koïs"
        case .kois: return "Koïs seuls"
        }
    }
}
