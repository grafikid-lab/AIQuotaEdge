import AppKit
import SwiftUI
import Combine

/// Panneau sans bordure, collé au bord de l'écran, qui ne prend jamais le focus.
final class EdgeNSPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseHostingView<V: View>: NSHostingView<V> {
    /// Curseur imposé par le contrôleur (main ouverte ou fermée). AppKit et SwiftUI
    /// remettent la flèche en traitant chaque événement souris : on le réapplique après eux.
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

@MainActor
final class EdgePanelController {
    let panel: EdgeNSPanel
    let state = PanelState()
    private let prefs = Prefs.shared
    private let store = UsageStore.shared
    private var host: FirstMouseHostingView<EdgeView>!
    private var monitors: [Any] = []
    private var bag = Set<AnyCancellable>()
    private var leaveWork: DispatchWorkItem?
    private var retractWork: DispatchWorkItem?
    /// Glisser le long du bord : position de la souris et du panneau au moment du clic
    /// (y et haut du panneau sur un bord latéral, x et gauche du panneau en haut).
    private var dragStart: (mouse: CGFloat, panel: CGFloat)?
    /// Vrai quand AIQuotaEdge a mis une main (ouverte ou fermée) comme curseur.
    private var handCursor = false

    /// AIQuotaEdge n'est jamais l'app active : sans ce réglage de la session WindowServer,
    /// le système remet la flèche dès que la souris bouge. API privée (CoreGraphics),
    /// cherchée à l'exécution : si elle manque, on garde simplement la flèche.
    private static func allowCursorInBackground() {
        typealias DefConn = @convention(c) () -> Int32
        typealias SetProp = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let h = dlopen(nil, RTLD_NOW)
        guard let c = dlsym(h, "_CGSDefaultConnection"), let p = dlsym(h, "CGSSetConnectionProperty") else { return }
        let conn = unsafeBitCast(c, to: DefConn.self)()
        _ = unsafeBitCast(p, to: SetProp.self)(conn, conn, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }

    init(openSettings: @escaping () -> Void) {
        Self.allowCursorInBackground()
        panel = EdgeNSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let root = EdgeView(prefs: prefs, store: store, panel: state, openSettings: openSettings)
        host = FirstMouseHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host

        // Repositionne à chaque réglage qui change la géométrie.
        Publishers.MergeMany(
            prefs.$edge.map { _ in () }.eraseToAnyPublisher(),
            prefs.$verticalPosition.map { _ in () }.eraseToAnyPublisher(),
            prefs.$horizontalPosition.map { _ in () }.eraseToAnyPublisher(),
            prefs.$scale.map { _ in () }.eraseToAnyPublisher(),
            prefs.$screenIndex.map { _ in () }.eraseToAnyPublisher(),
            prefs.$enabled.map { _ in () }.eraseToAnyPublisher(),
            prefs.$showSessions.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in self?.place() }
        .store(in: &bag)

        prefs.$panelVisible.receive(on: RunLoop.main).sink { [weak self] v in
            guard let self else { return }
            if v { self.panel.orderFrontRegardless() } else { self.panel.orderOut(nil) }
        }.store(in: &bag)

        prefs.$showSessions.receive(on: RunLoop.main).sink { [weak self] on in
            if on { SessionStore.shared.start() } else { SessionStore.shared.stop(); self?.state.sessionsHovered = false }
        }.store(in: &bag)

        prefs.$autoRetract.receive(on: RunLoop.main).sink { [weak self] on in
            self?.state.retracted = on
        }.store(in: &bag)

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }

        let handler: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { e in handler(e); return e }) {
            monitors.append(l)
        }
        if let d = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], handler: { [weak self] e in
            let type = e.type, window = e.windowNumber
            let pass = MainActor.assumeIsolated { self?.handleDrag(type, window: window) ?? true }
            return pass ? e : nil
        }) {
            monitors.append(d)
        }
        place()
    }

    var layout: EdgeLayout {
        EdgeLayout(s: prefs.scale, n: prefs.activeProviders.count, edge: prefs.edge, sessions: prefs.showSessions)
    }

    /// Lignes de la liste des sessions, comme EdgeView les calcule.
    private var listRows: Int {
        SessionList.layout(SessionStore.shared.sessions, maxRows: layout.maxListRows,
                           pinned: prefs.pinnedSessions, expanded: state.sessionsExpanded).visibleRows
    }

    var screen: NSScreen {
        let all = NSScreen.screens
        return all.indices.contains(prefs.screenIndex) ? all[prefs.screenIndex] : (NSScreen.main ?? all[0])
    }

    func place() {
        let L = layout
        let vf = screen.visibleFrame
        let full = screen.frame
        if L.isTop {
            // Sous la barre des menus ; si elle est masquée, sous l'encoche.
            let top = min(vf.maxY, full.maxY - screen.safeAreaInsets.top)
            let w = min(L.width, vf.width), h = min(L.height, top - vf.minY)
            // horizontalPosition 0 = gauche, 1 = droite
            let x = vf.minX + (vf.width - w) * prefs.horizontalPosition
            panel.setFrame(NSRect(x: x, y: top - h, width: w, height: h), display: true)
            if prefs.panelVisible { panel.orderFrontRegardless() }
            return
        }
        let h = min(L.height, vf.height)
        let free = vf.height - h
        // verticalPosition 0 = haut, 1 = bas
        let y = vf.maxY - h - free * prefs.verticalPosition
        let x = prefs.edge == .right ? full.maxX - L.width : full.minX
        panel.setFrame(NSRect(x: x, y: y, width: L.width, height: h), display: true)
        if prefs.panelVisible { panel.orderFrontRegardless() }
    }

    // MARK: Glisser vertical

    /// Seuil avant de déplacer : en dessous, le clic reste un clic (ouvrir l'app de l'anneau).
    private var dragThreshold: CGFloat { 4 }

    /// Renvoie faux pour avaler l'événement (le glisser ne doit pas atteindre SwiftUI).
    private func handleDrag(_ type: NSEvent.EventType, window: Int) -> Bool {
        guard window == panel.windowNumber else { return true }
        let m = NSEvent.mouseLocation
        switch type {
        case .leftMouseDown:
            let top = prefs.edge == .top
            dragStart = isDragHandle(localMouse()) ? (top ? m.x : m.y, top ? panel.frame.minX : panel.frame.maxY) : nil
            if dragStart != nil { setHand(.closedHand) }
            return true
        case .leftMouseDragged:
            guard let start = dragStart else { return true }
            // Remis à chaque mouvement : l'app au premier plan peut réimposer sa flèche.
            setHand(.closedHand)
            let top = prefs.edge == .top
            let dy = (top ? m.x : m.y) - start.mouse
            if !state.dragging {
                guard abs(dy) >= dragThreshold else { return true }
                state.dragging = true
                state.hovered = nil
            }
            let vf = screen.visibleFrame
            if top {
                let w = panel.frame.width
                let free = vf.width - w
                guard free > 0 else { return false }
                let left = min(max(start.panel + dy, vf.minX), vf.maxX - w)
                prefs.horizontalPosition = Double((left - vf.minX) / free)
                return false
            }
            let h = panel.frame.height
            let free = vf.height - h
            guard free > 0 else { return false }
            let panelTop = min(max(start.panel + dy, vf.minY + h), vf.maxY)
            prefs.verticalPosition = Double((vf.maxY - panelTop) / free)
            return false
        case .leftMouseUp:
            let grabbed = dragStart != nil
            dragStart = nil
            if grabbed { setHand(hoverCursor(localMouse())) }
            guard state.dragging else { return true }
            state.dragging = false
            // Le relâchement passe encore par SwiftUI : on neutralise le tap qui suit.
            state.suppressTap = true
            DispatchQueue.main.async { [weak self] in self?.state.suppressTap = false }
            return true
        default:
            return true
        }
    }

    /// nil rend la flèche, seulement si c'est AIQuotaEdge qui avait mis la main.
    private func setHand(_ cursor: NSCursor?) {
        if let cursor {
            host.forcedCursor = cursor
            cursor.set()
            // Filet : après le traitement de l'événement en cours.
            DispatchQueue.main.async { [weak self] in
                if self?.host.forcedCursor === cursor { cursor.set() }
            }
            handCursor = true
        } else if handCursor {
            host.forcedCursor = nil
            NSCursor.arrow.set()
            handCursor = false
        }
    }

    /// Zone de prise : tout le noir de la colonne (anneaux compris) et la lèvre de bord,
    /// hors bouton réglages et bulle.
    /// Anneau sous le pointeur : un clic ouvre l'app du service.
    private func isOverRing(_ p: CGPoint) -> Bool {
        let L = layout
        guard !state.retracted else { return false }
        return prefs.activeProviders.indices.contains { i in
            let c = L.ringCenter(i)
            return hypot(p.x - c.x, p.y - c.y) < L.ringD / 2 + 6 * L.s
        }
    }

    /// Main pointée sur un anneau (clic = ouvrir l'app), main ouverte sur le reste du noir (glisser).
    private func hoverCursor(_ p: CGPoint) -> NSCursor? {
        if isOverRing(p) { return .pointingHand }
        let L = layout
        if L.sessions, !state.retracted, hypot(p.x - L.sessCenter.x, p.y - L.sessCenter.y) < L.sessHitR { return .pointingHand }
        return isDragHandle(p) ? .openHand : nil
    }

    private func isDragHandle(_ p: CGPoint) -> Bool {
        let L = layout
        if state.retracted { return false }
        let g = L.gearCenter
        if hypot(p.x - g.x, p.y - g.y) < L.gearD / 2 + 4 * L.s { return false }
        if L.sessions, hypot(p.x - L.sessCenter.x, p.y - L.sessCenter.y) < L.sessHitR { return false }
        let distEdge = L.edgeDistance(p)
        let inCol = L.column.contains(p) && distEdge <= L.colW
        let inLip = L.lipRect.contains(p) && distEdge < L.lipW + 6 * L.s
        return inCol || inLip
    }

    // MARK: Survol

    /// Point souris en coordonnées locales SwiftUI (haut-gauche).
    private func localMouse() -> CGPoint {
        let m = NSEvent.mouseLocation
        let f = panel.frame
        return CGPoint(x: m.x - f.minX, y: f.maxY - m.y)
    }

    private func track() {
        guard panel.isVisible, !state.dragging else { return }
        let L = layout
        let p = localMouse()
        let pad = 6 * L.s
        let ids = prefs.activeProviders

        let distEdge = L.edgeDistance(p)

        var inside = false
        var row: Int?
        var overBadge = false

        if state.retracted {
            let lip = L.lipRect
            inside = distEdge < 18 * L.s && L.alongInside(lip, p)
        } else {
            let col = L.column.insetBy(dx: -pad, dy: -pad)
            let g = L.gearCenter
            let inGear = hypot(p.x - g.x, p.y - g.y) < L.gearD / 2 + pad
            var inBubble = false
            if let shown = state.shown, let i = ids.firstIndex(of: shown) {
                inBubble = L.bubble(row: Double(i), progress: 1).insetBy(dx: -pad, dy: -pad).contains(p)
            }
            let inCol = col.contains(p) && distEdge <= L.colW + pad
            var inList = false
            if L.sessions {
                let c = L.sessCenter
                overBadge = hypot(p.x - c.x, p.y - c.y) < L.sessHitR + pad
                if state.sessionsPinned || (state.sessionsHovered && state.hovered == nil) {
                    inList = L.list(rows: listRows, progress: 1).insetBy(dx: -pad, dy: -pad).contains(p)
                }
                // Liste épinglée : la bulle se ferme dès que le pointeur repasse sur la liste.
                if state.sessionsPinned, state.hovered != nil, inList, !inBubble, !col.contains(p) { state.hovered = nil }
            }
            inside = inCol || inGear || inBubble || overBadge || inList || (L.lipRect.contains(p) && distEdge < L.lipW + pad)
            if inCol && !inGear {
                for i in ids.indices where L.inRow(i, p) { row = i }
            }
        }

        panel.ignoresMouseEvents = !inside
        // Main pointée sur les anneaux, ouverte sur la zone de prise ; le bouton de la bulle garde la sienne.
        if !state.openHover {
            setHand(inside ? hoverCursor(p) : nil)
        }

        if inside {
            leaveWork?.cancel(); leaveWork = nil
            retractWork?.cancel(); retractWork = nil
            if state.retracted { state.retracted = false }
            if let r = row, ids.indices.contains(r), state.hovered != ids[r] {
                state.hovered = ids[r]
                state.sessionsHovered = false
            }
            if overBadge && !state.sessionsHovered {
                state.sessionsHovered = true
                state.hovered = nil
                SessionStore.shared.refresh()
            }
        } else if leaveWork == nil && (state.hovered != nil || state.sessionsHovered || (prefs.autoRetract && !state.retracted && !state.sessionsPinned)) {
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.state.hovered = nil
                self.state.sessionsHovered = false
                if !self.state.sessionsPinned { self.state.sessionsExpanded = false }
                self.leaveWork = nil
                // Liste épinglée : le panneau reste sorti.
                if self.prefs.autoRetract && !self.state.sessionsPinned {
                    let r = DispatchWorkItem { [weak self] in self?.state.retracted = true }
                    self.retractWork = r
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: r)
                }
            }
            leaveWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
        }
    }
}
