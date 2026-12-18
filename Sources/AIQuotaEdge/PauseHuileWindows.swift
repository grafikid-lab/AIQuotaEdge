import AppKit
import Combine
import Metal
import MetalKit
import QuartzCore
import SwiftUI

/// Élément de libellé d'un service pour PHLabelsView (pourcentage sous l'anneau).
struct PHLabelItem: Identifiable {
    let id: ProviderID
    let label: String
    let available: Bool
}

/// Libellés du panneau qui s'effacent pendant la liquéfaction et reviennent à la reformation :
/// pourcentages sous les anneaux, roue des réglages et filet sous les sessions.
/// Les anneaux eux-mêmes ne sont pas dessinés ici : ils deviennent les gommettes des poissons (F18).
struct PHLabelsView: View {
    let layout: EdgeLayout
    let items: [PHLabelItem]
    let alpha: Double

    var body: some View {
        let L = layout
        ZStack(alignment: .topLeading) {
            if L.sessions {
                Rectangle()
                    .fill(Color.white.opacity(0.09))
                    .frame(width: 36 * L.s, height: 1)
                    .position(x: L.sessCenter.x, y: L.dividerY)
            }

            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                let c = L.ringCenter(i)
                Text(item.label)
                    .font(.system(size: 14 * L.s, weight: .semibold).monospacedDigit())
                    .foregroundStyle(item.available ? Color.white : inkSecondary)
                    .frame(width: L.colW)
                    .position(x: c.x, y: c.y + 13 * L.s + L.ringD * 0.5 + 13.5 * L.s)
            }

            Image(systemName: "gearshape")
                .font(.system(size: 13 * L.s, weight: .medium))
                .foregroundStyle(.white.opacity(0.42))
                .frame(width: L.gearD, height: L.gearD)
                .position(L.gearCenter)
        }
        .frame(width: L.width, height: L.height, alignment: .topLeading)
        .opacity(alpha)
        .allowsHitTesting(false)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Fenêtre de superposition plein écran (encre Metal, libellés, poissons)

/// Fenêtre plein écran transparente au-dessus des autres fenêtres, qui ne prend jamais le focus (D2, F15).
final class PHOverlayWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        sharingType = PauseHuile.hideFromCapture ? .none : .readOnly
    }
}

/// Vue de contenu de PHOverlayWindow : reçoit le premier clic sans activer l'app,
/// relaie les gestes vers PHSimulation et maintient le curseur imposé.
final class PHOverlayContentView: NSView {
    var forcedCursor: NSCursor?
    var onMouseDown: (() -> Void)?
    var onMouseDragged: (() -> Void)?
    var onMouseUp: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Retourne toujours la vue elle-même afin que les sous-vues (MTKView, NSHostingView)
    /// n'interceptent pas acceptsFirstMouse ni les événements souris du jeu.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview != nil ? convert(point, from: superview) : point
        return bounds.contains(local) ? self : nil
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        forcedCursor?.set()
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        forcedCursor?.set()
    }

    override func mouseDragged(with event: NSEvent) {
        onMouseDragged?()
        forcedCursor?.set()
    }

    override func mouseUp(with event: NSEvent) {
        onMouseUp?()
        forcedCursor?.set()
    }

    override func cursorUpdate(with event: NSEvent) {
        if let c = forcedCursor {
            c.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }
}

// MARK: - Fenêtre de l'anneau d'ancrage (fin de pause au clic, D3)

/// État réactif partagé entre PauseHuileController et la vue SwiftUI de l'anneau d'ancrage.
@MainActor
final class PHAnchorState: ObservableObject {
    @Published var hovered: Bool = false
    @Published var haloVisible: Bool = true
    @Published var fallbackOpacity: Double = 1.0
}

private final class PHAnchorHostingView<V: View>: NSHostingView<V> {
    var forcedCursor: NSCursor?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); forcedCursor?.set() }
    override func mouseDown(with event: NSEvent) { super.mouseDown(with: event); forcedCursor?.set() }
    override func mouseDragged(with event: NSEvent) { super.mouseDragged(with: event); forcedCursor?.set() }
    override func mouseUp(with event: NSEvent) { super.mouseUp(with: event); forcedCursor?.set() }
    override func cursorUpdate(with event: NSEvent) {
        if let c = forcedCursor { c.set() } else { super.cursorUpdate(with: event) }
    }
}

private struct PHAnchorView: View {
    let layout: EdgeLayout
    @ObservedObject var state: PHAnchorState
    @ObservedObject var sessions: SessionStore = .shared
    let onResume: () -> Void

    var body: some View {
        let L = layout
        let u = L.s / 0.9
        let w = L.colW
        let h = L.ringD + 50 * L.s
        let cx = w * 0.5
        let cy = h * 0.5
        let hitD = L.ringD + 16 * L.s

        ZStack(alignment: .topLeading) {
            // Halo pulsant (#F5A524) autour de l'anneau d'ancrage.
            if state.haloVisible {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let pulse = 0.5 + 0.5 * sin(2.2 * t)
                    let radius = L.ringD * 0.5 + 5 * u + 2 * u * CGFloat(pulse)
                    let opacity = state.hovered ? 0.65 : (0.12 + 0.25 * pulse)
                    Circle()
                        .stroke(SessionInk.waiting.opacity(opacity), lineWidth: 1.5)
                        .frame(width: radius * 2, height: radius * 2)
                        .animation(.easeOut(duration: 0.16), value: state.hovered)
                }
                .position(x: cx, y: cy)
                .allowsHitTesting(false)
            }

            // Bouton d'ancrage cliquable : anneau des sessions en direct, ou goutte si sessions masquées.
            Button(action: onResume) {
                ZStack {
                    if L.sessions {
                        SessionRingMark(sessions: sessions.sessions, layout: L)
                    } else {
                        ZStack {
                            Circle()
                                .stroke(Color.white.opacity(0.11), lineWidth: L.ringStroke)
                            Image(systemName: "drop")
                                .font(.system(size: L.ringD * 0.36, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.60))
                        }
                        .frame(width: L.ringD - L.ringStroke, height: L.ringD - L.ringStroke)
                        .opacity(state.fallbackOpacity)
                        .animation(.easeOut(duration: 0.25), value: state.fallbackOpacity)
                    }
                }
                .frame(width: hitD, height: hitD)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(x: cx, y: cy)
            .accessibilityLabel("Reprendre : reformer le panneau")

            // Libellé « reprendre » au survol, fondu 0,16 s.
            Text("reprendre")
                .font(.system(size: 11 * L.s, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.90))
                .opacity(state.hovered && state.haloVisible ? 1 : 0)
                .animation(.easeOut(duration: 0.16), value: state.hovered)
                .position(x: cx, y: cy + L.ringD * 0.5 + 19 * L.s)
                .allowsHitTesting(false)
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }
}

/// Petite fenêtre dédiée, centrée sur le centre visuel de l'anneau des sessions, au-dessus de la superposition.
final class PHAnchorWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let hostView: PHAnchorHostingView<PHAnchorView>

    var forcedCursor: NSCursor? {
        get { hostView.forcedCursor }
        set { hostView.forcedCursor = newValue }
    }

    init(geometry: PHGeometry, state: PHAnchorState, onResume: @escaping () -> Void) {
        let L = geometry.layout
        let w = L.colW
        let h = L.ringD + 50 * L.s
        let centerX = geometry.screenFrame.minX + geometry.anchorCenter.x
        let centerY = geometry.screenFrame.maxY - geometry.anchorCenter.y
        let rect = NSRect(x: centerX - w * 0.5, y: centerY - h * 0.5, width: w, height: h)

        let root = PHAnchorView(layout: L, state: state, onResume: onResume)
        self.hostView = PHAnchorHostingView(rootView: root)
        self.hostView.sizingOptions = []

        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        sharingType = PauseHuile.hideFromCapture ? .none : .readOnly
        contentView = hostView
    }
}

// MARK: - Contrôleur d'une pause à l'écran (une instance par pause)

@MainActor
final class PauseHuileController: NSObject, MTKViewDelegate {
    private struct PendingClick {
        let blobId: UInt32
        let startPoint: CGPoint
        let offset: CGVector
    }

    private let edge: EdgePanelController
    private let onFinished: () -> Void

    private let commandQueue: MTLCommandQueue
    private let renderer: PHRenderer
    private let sim: PHSimulation

    private let overlayWindow: PHOverlayWindow
    private let overlayContentView: PHOverlayContentView
    private let mtkView: MTKView
    private let labelsHost: NSHostingView<PHLabelsView>
    private let fishView: NSView
    private let fishContainer: CALayer
    private var fishLayers: [ProviderID: PHFishLayer] = [:]

    private let anchorState = PHAnchorState()
    private let anchorWindow: PHAnchorWindow

    /// Niveau 0 (phase E) : 1 pixel par point, tuiles, 60 i/s pendant le jeu, 30 i/s sinon.
    private let pixelsPerPoint: CGFloat = 1.0

    private var monitors: [Any] = []
    private var screenObserver: NSObjectProtocol?
    private var bag = Set<AnyCancellable>()

    private var lastFrameTime: CFTimeInterval?
    private var lastMouse: CGPoint?
    private var mouseVelocity: CGVector = .zero
    private var lastMouseMoveTime: CFTimeInterval = CACurrentMediaTime()

    private var pendingClick: PendingClick?
    private var grabbedBlobId: UInt32?
    private var isButtonDown = false

    private var pauseChangedCursor = false
    private var activeCursor: NSCursor?

    private var reformingRequested = false
    private var reverseFadeStarted = false
    private var isEnded = false

    init?(edge: EdgePanelController, onFinished: @escaping () -> Void) {
        guard !NSScreen.screens.isEmpty else {
            PauseHuile.logError("aucun écran disponible")
            return nil
        }
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue()
        else {
            PauseHuile.logError("Metal indisponible")
            return nil
        }
        guard let renderer = PHRenderer(device: device) else {
            return nil
        }

        let screen = edge.screen
        let layout = edge.layout
        let panelFrame = edge.panel.frame
        let screenFrame = screen.frame
        let retracted = edge.state.retracted

        let prefs = Prefs.shared
        let store = UsageStore.shared
        let providers = prefs.activeProviders
        let geometry = PHGeometry(
            layout: layout,
            panelFrame: panelFrame,
            screenFrame: screenFrame,
            retracted: retracted
        )
        let seed = UInt64.random(in: 1...UInt64.max)
        let sim = PHSimulation(
            geometry: geometry,
            providers: providers,
            seed: seed,
            still: false,
            glitchesEnabled: !Motion.reduced
        )
        sim.melt()

        self.edge = edge
        self.onFinished = onFinished
        self.commandQueue = queue
        self.renderer = renderer
        self.sim = sim

        // Fenêtre de superposition et vue de contenu.
        let overlay = PHOverlayWindow(screen: screen)
        let contentBounds = NSRect(origin: .zero, size: screenFrame.size)
        let contentView = PHOverlayContentView(frame: contentBounds)
        contentView.autoresizingMask = [.width, .height]
        overlay.contentView = contentView

        // 1. Bas : vue Metal en tuiles (1 px/pt au niveau 0).
        let mtk = MTKView(frame: contentBounds, device: device)
        mtk.autoresizingMask = [.width, .height]
        mtk.colorPixelFormat = .bgra8Unorm
        mtk.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtk.framebufferOnly = true
        mtk.autoResizeDrawable = false
        mtk.drawableSize = CGSize(
            width: max(1, (screenFrame.width * pixelsPerPoint).rounded()),
            height: max(1, (screenFrame.height * pixelsPerPoint).rounded())
        )
        mtk.preferredFramesPerSecond = 60
        mtk.isPaused = true
        mtk.enableSetNeedsDisplay = false
        mtk.layer?.isOpaque = false
        if let metalLayer = mtk.layer as? CAMetalLayer {
            metalLayer.isOpaque = false
            metalLayer.pixelFormat = .bgra8Unorm
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        }
        contentView.addSubview(mtk)

        // 2. Milieu : libellés du panneau (pourcentages, roue, filet) au cadre exact du panneau.
        let labelItems: [PHLabelItem] = providers.map { id in
            let st = store.state(id)
            let pct = store.ringPercent(id)
            let text: String
            switch st {
            case .loading: text = "…"
            case .unavailable: text = "\u{2014}"
            case .ok: text = pct.map(Fmt.percent) ?? "\u{2014}"
            }
            return PHLabelItem(id: id, label: text, available: st.usage != nil)
        }
        let labelsView = PHLabelsView(layout: layout, items: labelItems, alpha: 1.0)
        let labelsHost = NSHostingView(rootView: labelsView)
        labelsHost.sizingOptions = []
        let panelTopLeft = geometry.toScreen(CGPoint.zero)
        labelsHost.frame = NSRect(
            x: panelTopLeft.x,
            y: screenFrame.height - (panelTopLeft.y + layout.height),
            width: layout.width,
            height: layout.height
        )
        contentView.addSubview(labelsHost)

        // 3. Haut : calques Core Animation des poissons dans un conteneur inversé (isGeometryFlipped = true).
        let fishView = NSView(frame: contentBounds)
        fishView.autoresizingMask = [.width, .height]
        fishView.wantsLayer = true
        fishView.layer?.masksToBounds = false
        contentView.addSubview(fishView)

        let fishContainer = CALayer()
        fishContainer.isGeometryFlipped = true
        fishContainer.frame = contentBounds
        fishContainer.masksToBounds = false
        fishView.layer?.addSublayer(fishContainer)

        // Fenêtre dédiée de l'anneau d'ancrage (floating + 1).
        let anchorWindow = PHAnchorWindow(geometry: geometry, state: anchorState) {
            PauseHuile.stop(animated: true)
        }

        self.overlayWindow = overlay
        self.overlayContentView = contentView
        self.mtkView = mtk
        self.labelsHost = labelsHost
        self.fishView = fishView
        self.fishContainer = fishContainer
        self.anchorWindow = anchorWindow

        super.init()

        // Chargement des textures mipmappées des koïs une fois pour toute la pause.
        renderer.loadKoiTextures(for: providers, commandQueue: queue)

        // Pré-rendu des gommettes de chaque service une fois pour toute la pause.
        for id in providers {
            let st = store.state(id)
            let pct = store.ringPercent(id)
            let color = prefs.color(id)
            let gradient = (id == .antigravity && prefs.antigravityGradient)
            if let parts = PHFishPainter.parts(
                for: id,
                color: color,
                gradient: gradient,
                percent: pct,
                available: st.usage != nil,
                layout: layout
            ) {
                let fishLayer = PHFishLayer(parts: parts, hasKoi: renderer.hasKoi(for: id))
                fishLayers[id] = fishLayer
                fishContainer.addSublayer(fishLayer.layer)
            }
        }
        syncFishLayers()

        overlayContentView.onMouseDown = { [weak self] in self?.handleMouseDown() }
        overlayContentView.onMouseDragged = { [weak self] in self?.handleMouseDragged() }
        overlayContentView.onMouseUp = { [weak self] in self?.handleMouseUp() }

        mtkView.delegate = self
        installMonitors()
        installAbortObservers()
    }

    // MARK: Cycle de vie

    /// Affiche la superposition, dessine la première image au repos et lance le fondu croisé de 0,12 s.
    func start() {
        guard !isEnded else { return }

        overlayWindow.alphaValue = 0
        anchorWindow.alphaValue = 0
        overlayWindow.orderFrontRegardless()
        anchorWindow.orderFrontRegardless()

        // Première image au repos (colAmt = 1, sheen = 0) avant le fondu croisé, puis boucle active.
        mtkView.draw()
        mtkView.isPaused = false

        let panelWasVisible = edge.panel.isVisible
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .linear)
            overlayWindow.animator().alphaValue = 1
            anchorWindow.animator().alphaValue = 1
            if panelWasVisible {
                edge.panel.animator().alphaValue = 0
            }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isEnded, !self.reverseFadeStarted else { return }
                if panelWasVisible {
                    self.edge.panel.orderOut(nil)
                    self.edge.panel.alphaValue = 1
                }
            }
        })

        PauseHuile.log("début")
    }

    /// Demande la fin de la pause : reformation animée (clic sur l'anneau) ou abandon immédiat.
    func stop(animated: Bool, reason: String) {
        guard !isEnded else { return }
        if !animated {
            abort(reason: reason, restorePanel: true)
            return
        }
        guard !reformingRequested else { return }
        reformingRequested = true
        PauseHuile.log("fin (\(reason))")

        clearGesture()
        setCursor(nil)
        anchorState.hovered = false
        anchorState.haloVisible = false
        anchorState.fallbackOpacity = 0
        anchorWindow.ignoresMouseEvents = true
        overlayWindow.ignoresMouseEvents = true
        lastMouseMoveTime = CACurrentMediaTime()

        sim.reform()
    }

    /// Abandon immédiat sans animation (F11) : ferme les fenêtres, retire les moniteurs, remet panel.alphaValue = 1.
    private func abort(reason: String, restorePanel: Bool) {
        guard !isEnded else { return }
        PauseHuile.log("fin (\(reason))")

        // Annule tout fondu en cours sur le panneau et rétablit son opacité immédiatement.
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            edge.panel.animator().alphaValue = 1
        }
        edge.panel.alphaValue = 1
        if restorePanel && Prefs.shared.panelVisible {
            edge.panel.orderFrontRegardless()
        }

        cleanup()
    }

    private func cleanup() {
        guard !isEnded else { return }
        isEnded = true

        mtkView.isPaused = true
        mtkView.delegate = nil
        mtkView.removeFromSuperview()

        removeMonitors()
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
        bag.removeAll()

        clearGesture()
        setCursor(nil)

        overlayContentView.onMouseDown = nil
        overlayContentView.onMouseDragged = nil
        overlayContentView.onMouseUp = nil

        overlayWindow.contentView = nil
        overlayWindow.orderOut(nil)
        overlayWindow.close()

        anchorWindow.contentView = nil
        anchorWindow.orderOut(nil)
        anchorWindow.close()

        fishLayers.removeAll()
        renderer.releaseKoiTextures()
        onFinished()
    }

    // MARK: Boucle de rendu (MTKViewDelegate)

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !isEnded else { return }

        let now = CACurrentMediaTime()
        let dt: Double
        if let prev = lastFrameTime {
            dt = min(max(now - prev, 0), 1.0 / 20.0)
        } else {
            dt = 0
        }
        lastFrameTime = now

        let mouse = sim.geometry.mouseToScreen(NSEvent.mouseLocation)
        updateMouseVelocity(mouse: mouse, dt: dt, now: now)

        if dt > 0 {
            sim.step(dt: dt, mouse: mouse, mouseVelocity: mouseVelocity, buttonDown: isButtonDown)
        }

        // Vérifie si une goutte attrapée a disparu ou si la phase ne permet plus le jeu.
        if let grabbed = grabbedBlobId,
           (sim.phase != .melting && sim.phase != .oil) || !sim.blobs.contains(where: { $0.id == grabbed && $0.grabbed }) {
            grabbedBlobId = nil
        }
        if sim.phase != .melting && sim.phase != .oil {
            clearGesture()
        }

        // Cadence niveau 0 : 60 i/s pendant le jeu (souris en mouvement depuis < 2 s ou goutte attrapée), 30 i/s sinon.
        let isPlaying = (mouse != nil && (now - lastMouseMoveTime) < 2.0) || grabbedBlobId != nil
        let targetFPS = isPlaying ? 60 : 30
        if view.preferredFramesPerSecond != targetFPS {
            view.preferredFramesPerSecond = targetFPS
        }

        updateLabelsVisibility()
        syncFishLayers()
        updateMouseCaptureAndCursor(mouse: mouse)

        // Fondu croisé inverse à la fin de la reformation (1,7 à 1,82 s).
        if !reverseFadeStarted && ((sim.phase == .reforming && sim.phaseTime >= 1.7) || sim.phase == .finished) {
            beginReverseCrossFade()
        }

        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmd = commandQueue.makeCommandBuffer()
        else {
            return
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        renderer.encode(pass: pass, commandBuffer: cmd, sim: sim, pixelsPerPoint: pixelsPerPoint)
        cmd.present(drawable)
        cmd.commit()
    }

    private func beginReverseCrossFade() {
        reverseFadeStarted = true
        let showPanel = Prefs.shared.panelVisible
        if showPanel {
            edge.panel.alphaValue = 0
            edge.panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .linear)
            if showPanel {
                edge.panel.animator().alphaValue = 1
            }
            overlayWindow.animator().alphaValue = 0
            anchorWindow.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.cleanup()
            }
        })
    }

    private func updateLabelsVisibility() {
        let a = sim.labelsAlpha
        if a <= 0.001 {
            if labelsHost.superview != nil {
                labelsHost.removeFromSuperview()
            }
        } else {
            if labelsHost.superview == nil {
                overlayContentView.addSubview(labelsHost, positioned: .above, relativeTo: mtkView)
            }
            labelsHost.alphaValue = a
        }
    }

    private func syncFishLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for f in sim.fish {
            fishLayers[f.provider]?.update(f)
        }
        CATransaction.commit()
    }

    // MARK: Souris, capture et gestes (§ Jeu à la souris)

    private func updateMouseVelocity(mouse: CGPoint?, dt: Double, now: CFTimeInterval) {
        guard dt > 1e-4 else {
            if let mouse { lastMouse = mouse }
            return
        }
        if let m = mouse {
            if let prev = lastMouse {
                let dx = m.x - prev.x
                let dy = m.y - prev.y
                if dx != 0 || dy != 0 {
                    let ivx = dx / CGFloat(dt)
                    let ivy = dy / CGFloat(dt)
                    mouseVelocity.dx += (ivx - mouseVelocity.dx) * 0.35
                    mouseVelocity.dy += (ivy - mouseVelocity.dy) * 0.35
                    lastMouseMoveTime = now
                }
            }
            lastMouse = m
        } else {
            lastMouse = nil
        }
        let decay = CGFloat(exp(-6.0 * dt))
        mouseVelocity.dx *= decay
        mouseVelocity.dy *= decay
    }

    private func handlePointerMove() {
        guard !isEnded else { return }
        let mouse = sim.geometry.mouseToScreen(NSEvent.mouseLocation)
        if mouse != nil {
            lastMouseMoveTime = CACurrentMediaTime()
        }
        updateMouseCaptureAndCursor(mouse: mouse)
    }

    private func updateMouseCaptureAndCursor(mouse: CGPoint?) {
        guard !isEnded else { return }
        let interactive = sim.phase == .melting || sim.phase == .oil

        let c = sim.geometry.anchorCenter
        let anchorHitR = sim.geometry.layout.ringD * 0.5 + 8 * sim.geometry.layout.s
        let overAnchor: Bool
        if interactive, let m = mouse {
            overAnchor = hypot(m.x - c.x, m.y - c.y) < anchorHitR
        } else {
            overAnchor = false
        }

        anchorWindow.ignoresMouseEvents = !overAnchor
        if anchorState.hovered != overAnchor {
            anchorState.hovered = overAnchor
        }

        let holdingBlob = grabbedBlobId != nil || pendingClick != nil
        let overBlob: Bool
        if interactive && !overAnchor, let m = mouse {
            overBlob = sim.pick(at: m) != nil
        } else {
            overBlob = false
        }

        let overlayCaptures = interactive && (holdingBlob || overBlob)
        overlayWindow.ignoresMouseEvents = !overlayCaptures

        if overAnchor && !holdingBlob {
            setCursor(.pointingHand)
        } else if holdingBlob {
            setCursor(.closedHand)
        } else if overBlob {
            setCursor(.openHand)
        } else {
            setCursor(nil)
        }
    }

    private func handleMouseDown() {
        guard !isEnded, sim.phase == .melting || sim.phase == .oil else { return }
        guard let m = sim.geometry.mouseToScreen(NSEvent.mouseLocation) else { return }
        guard let id = sim.pick(at: m),
              let blob = sim.blobs.first(where: { $0.id == id })
        else {
            return
        }
        isButtonDown = true
        lastMouseMoveTime = CACurrentMediaTime()
        let offset = CGVector(dx: blob.p.x - m.x, dy: blob.p.y - m.y)
        pendingClick = PendingClick(blobId: id, startPoint: m, offset: offset)
        setCursor(.closedHand)
    }

    private func handleMouseDragged() {
        guard !isEnded else { return }
        lastMouseMoveTime = CACurrentMediaTime()
        guard let m = sim.geometry.mouseToScreen(NSEvent.mouseLocation) else { return }

        if let pending = pendingClick, grabbedBlobId == nil {
            let moved = hypot(m.x - pending.startPoint.x, m.y - pending.startPoint.y)
            if moved > 6 {
                sim.grab(id: pending.blobId, offset: pending.offset)
                grabbedBlobId = pending.blobId
                pendingClick = nil
                setCursor(.closedHand)
            }
        } else if grabbedBlobId != nil {
            setCursor(.closedHand)
        }
    }

    private func handleMouseUp() {
        guard !isEnded else { return }
        isButtonDown = false
        if grabbedBlobId != nil {
            sim.release(velocity: mouseVelocity)
            grabbedBlobId = nil
        } else if let pending = pendingClick {
            pendingClick = nil
            sim.burst(id: pending.blobId, power: 1)
        }
        updateMouseCaptureAndCursor(mouse: sim.geometry.mouseToScreen(NSEvent.mouseLocation))
    }

    private func clearGesture() {
        pendingClick = nil
        grabbedBlobId = nil
        isButtonDown = false
    }

    /// Impose un curseur pendant la pause ; nil rend la flèche seulement si la pause l'avait changé.
    private func setCursor(_ cursor: NSCursor?) {
        if let cursor {
            overlayContentView.forcedCursor = cursor
            anchorWindow.forcedCursor = cursor
            if activeCursor !== cursor || !pauseChangedCursor {
                cursor.set()
                DispatchQueue.main.async { [weak self] in
                    if self?.activeCursor === cursor {
                        cursor.set()
                    }
                }
            } else {
                cursor.set()
            }
            activeCursor = cursor
            pauseChangedCursor = true
        } else if pauseChangedCursor {
            overlayContentView.forcedCursor = nil
            anchorWindow.forcedCursor = nil
            activeCursor = nil
            NSCursor.arrow.set()
            pauseChangedCursor = false
        }
    }

    // MARK: Moniteurs et abonnements d'abandon (F11, F15)

    private func installMonitors() {
        let handler: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.handlePointerMove() }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { e in
            handler(e)
            return e
        }) {
            monitors.append(l)
        }
    }

    private func removeMonitors() {
        for m in monitors {
            NSEvent.removeMonitor(m)
        }
        monitors.removeAll()
    }

    private func installAbortObservers() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.abort(reason: "changement d'écran", restorePanel: false)
            }
        }

        let prefs = Prefs.shared
        // Déclencheurs de EdgePanelController.place() et panelVisible : place() ou panelVisible remet le panneau.
        Publishers.MergeMany(
            prefs.$edge.dropFirst().map { _ in "bord" }.eraseToAnyPublisher(),
            prefs.$verticalPosition.dropFirst().map { _ in "position" }.eraseToAnyPublisher(),
            prefs.$scale.dropFirst().map { _ in "échelle" }.eraseToAnyPublisher(),
            prefs.$screenIndex.dropFirst().map { _ in "écran" }.eraseToAnyPublisher(),
            prefs.$enabled.dropFirst().map { _ in "services" }.eraseToAnyPublisher(),
            prefs.$showSessions.dropFirst().map { _ in "sessions" }.eraseToAnyPublisher(),
            prefs.$panelVisible.dropFirst().map { _ in "visibilité" }.eraseToAnyPublisher()
        )
        .sink { [weak self] cause in
            self?.abort(reason: "réglage \(cause)", restorePanel: false)
        }
        .store(in: &bag)

        // Réglage Pause huile décoché : EdgePanelController ne relance pas place(), on remet donc le panneau ici.
        PauseHuilePrefs.shared.$enabled
            .dropFirst()
            .filter { !$0 }
            .sink { [weak self] _ in
                self?.abort(reason: "réglage désactivé", restorePanel: true)
            }
            .store(in: &bag)
    }
}
