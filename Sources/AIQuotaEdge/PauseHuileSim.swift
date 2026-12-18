import CoreGraphics
import Foundation

// MARK: - Générateur pseudo-aléatoire à graine (SplitMix64, F8)

/// Générateur déterministe SplitMix64 : aucun tirage système dans la simulation.
struct PHRandom {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Flottant uniforme dans [0, 1[.
    mutating func unit() -> Double {
        Double(next() >> 11) * (1.0 / Double(1 << 53))
    }

    /// Flottant uniforme dans [low, high[.
    mutating func uniform(_ low: Double, _ high: Double) -> Double {
        low + unit() * (high - low)
    }

    /// Flottant CGFloat uniforme dans [low, high[.
    mutating func uniform(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
        CGFloat(uniform(Double(low), Double(high)))
    }
}

// MARK: - Géométrie de la pause (repère écran, points, origine haut-gauche)

/// Conversion entre le repère local d'EdgeLayout et l'écran de la pause (origine haut-gauche).
struct PHGeometry {
    let layout: EdgeLayout
    let panelFrame: CGRect
    let screenFrame: CGRect
    let retracted: Bool

    init(layout: EdgeLayout, panelFrame: CGRect, screenFrame: CGRect, retracted: Bool) {
        self.layout = layout
        self.panelFrame = panelFrame
        self.screenFrame = screenFrame
        self.retracted = retracted
    }

    /// Écran virtuel pour les contrôles et les états figés (cadre calculé comme EdgePanelController.place).
    static func virtual(
        screen: CGSize = CGSize(width: 1512, height: 982),
        layout: EdgeLayout = EdgeLayout(s: 0.9, n: 5, edge: .right, sessions: true),
        retracted: Bool = false
    ) -> PHGeometry {
        let screenFrame = CGRect(origin: .zero, size: screen)
        let h = min(layout.height, screenFrame.height)
        let free = screenFrame.height - h
        let y = screenFrame.maxY - h - free * 0.5
        let x = layout.edge == .right ? screenFrame.maxX - layout.width : screenFrame.minX
        let panelFrame = CGRect(x: x, y: y, width: layout.width, height: h)
        return PHGeometry(layout: layout, panelFrame: panelFrame, screenFrame: screenFrame, retracted: retracted)
    }

    var screenSize: CGSize { screenFrame.size }

    /// Facteur d'échelle des longueurs liées au panneau (1.0 à l'échelle par défaut s = 0.9).
    var u: CGFloat { layout.s / 0.9 }

    /// Direction vers l'intérieur de l'écran (-1 bord droit, +1 bord gauche).
    var inwardSign: CGFloat { layout.edge == .right ? -1 : 1 }

    /// Signe de l'ombre portée dans le shader (+1 bord droit, -1 bord gauche).
    var shadowSign: CGFloat { layout.edge == .right ? 1 : -1 }

    private var originX: CGFloat {
        panelFrame.minX - screenFrame.minX + (retracted ? layout.retractDistance * layout.retractSign : 0)
    }

    private var originY: CGFloat {
        screenFrame.maxY - panelFrame.maxY
    }

    /// Point local EdgeLayout vers repère écran (haut-gauche).
    func toScreen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: originX + p.x, y: originY + p.y)
    }

    /// Rectangle local EdgeLayout vers repère écran (haut-gauche).
    func toScreen(_ r: CGRect) -> CGRect {
        CGRect(origin: toScreen(r.origin), size: r.size)
    }

    /// Point souris AppKit (bas-gauche global) vers repère écran (haut-gauche), nil hors écran.
    func mouseToScreen(_ appKitPoint: CGPoint) -> CGPoint? {
        guard screenFrame.contains(appKitPoint) else { return nil }
        return CGPoint(x: appKitPoint.x - screenFrame.minX, y: screenFrame.maxY - appKitPoint.y)
    }

    var columnRect: CGRect { toScreen(layout.column) }
    var lipRect: CGRect { toScreen(layout.lipRect) }

    /// Centre horizontal de la colonne en coordonnées écran.
    var colCenterX: CGFloat {
        toScreen(CGPoint(x: layout.mx(layout.colX), y: 0)).x
    }

    /// Centre visuel de l'anneau des sessions (même position si les sessions sont masquées).
    var anchorCenter: CGPoint {
        let local = CGPoint(x: layout.sessCenter.x, y: layout.sessCenter.y + 13 * layout.s)
        return toScreen(local)
    }

    /// Centre de l'ancre B, 20 pt au-delà du bord de l'écran.
    var lipAnchorCenter: CGPoint {
        CGPoint(x: layout.edge == .right ? screenSize.width + 20 : -20, y: anchorCenter.y)
    }

    /// Centre visuel de l'anneau du service d'indice i.
    func ringVisualCenter(_ index: Int) -> CGPoint {
        let c = layout.ringCenter(index)
        return toScreen(CGPoint(x: c.x, y: c.y + 13 * layout.s))
    }

    /// Bornes verticales de naissance et de reformation des gouttes (repère écran).
    var blobY0: CGFloat {
        let localY = layout.sessions ? layout.dividerY + 10 * u : layout.colTop + layout.padV
        return originY + localY
    }

    var blobY1: CGFloat {
        originY + layout.colTop + layout.colH - 10 * u
    }

    /// Paramètres (cx, cy, demi-largeur, demi-hauteur) pour le shader Metal.
    var columnParams: SIMD4<Float> {
        let r = columnRect
        return SIMD4<Float>(Float(r.midX), Float(r.midY), Float(r.width * 0.5), Float(r.height * 0.5))
    }

    var lipParams: SIMD4<Float> {
        let r = lipRect
        return SIMD4<Float>(Float(r.midX), Float(r.midY), Float(r.width * 0.5), Float(r.height * 0.5))
    }
}

// MARK: - Modèle de simulation

enum PHPhase: Equatable {
    case melting
    case oil
    case reforming
    case finished
}

/// Déclencheurs actifs du glitch ASCII selon le niveau de charge (phase G).
enum PHGlitchMode: Equatable {
    /// Niveaux 0 à 2 : au hasard, panique, fonte et reformation.
    case all
    /// Niveau 3 : fonte et reformation seules.
    case transitionsOnly
    /// Niveau 4 ou « Réduire les animations » : aucun glitch.
    case none
}

struct PHBlob {
    let id: UInt32
    var p: CGPoint
    var v: CGVector
    var r: CGFloat
    var tr: CGFloat
    var jig: CGFloat
    /// Phase d'ondulation propre à la goutte (F16).
    var phi: CGFloat
    var seed: Double
    var delay: Double
    var kick: CGVector
    var noMerge: Double
    var crash: Double
    var fixed: Bool
    var isLipAnchor: Bool
    var grabbed: Bool
    var home: CGPoint
    var reformStart: CGPoint
    var reformStartR: CGFloat
    var reformDelay: Double
    var reformArcSign: CGFloat
}

struct PHFish {
    let provider: ProviderID
    var p: CGPoint
    /// Angle de cap, ramené dans (-pi, pi] à chaque pas (F20).
    var a: CGFloat
    var speed: CGFloat
    var target: CGFloat
    var phase: CGFloat
    var seed: Double
    var grow: CGFloat
    var scared: Double
    var nextBlink: Double
    var blinkRemaining: Double
    var home: CGPoint
    /// Courbure latérale du corps dans les virages (phase C2, bornée à [-0.5, 0.5]).
    var bend: CGFloat = 0
    /// But courant du koï libre sur tout l'écran (phase C3).
    var goal: CGPoint = .zero
    /// Instant de renouvellement du but (phase C3).
    var goalTime: Double = 0
    /// État du glitch ASCII (phase C5) : .infinity quand aucun glitch n'est prévu ni actif.
    var glitchStart: Double = .infinity
    var glitchHold: Double = 0
    var glitchSeed: UInt32 = 0
    var nextGlitch: Double = .infinity
    var wasScared: Bool = false
    /// Instant de fin du dernier glitch terminé (pour le délai de 2 s sur la panique).
    var lastGlitchEnd: Double = -.infinity

    /// Vrai quand le poisson nage vers la gauche (miroir horizontal).
    var facingLeft: Bool { cos(a) < 0 }

    /// Inclinaison bornée dans [-0.7, 0.7] rad, jamais la tête en bas (F20).
    var tilt: CGFloat {
        let raw = facingLeft ? PHSimulation.wrapAngle(a - .pi) : a
        return min(max(raw, -0.7), 0.7)
    }

    var isBlinking: Bool { blinkRemaining > 0 }
}

// MARK: - Simulation pure

final class PHSimulation {
    static let glitchIn: Double = 0.35
    static let glitchHoldBase: Double = 2.2
    static let glitchOut: Double = 0.35

    let geometry: PHGeometry
    let providers: [ProviderID]
    let isStill: Bool
    /// Koïs seuls (tâche pause-koi) : ni ancres ni gouttes, colonne sans reflet de mercure.
    let koiOnly: Bool
    /// Déclencheurs de glitch autorisés selon le niveau de charge (phase G).
    var glitchMode: PHGlitchMode
    var glitchesEnabled: Bool {
        get { glitchMode != .none }
        set { glitchMode = newValue && !isStill && !frozenStill ? .all : .none }
    }

    /// Limites configurables (adaptées par les niveaux du mode dégradé en phase G).
    var maxBlobs: Int = 64
    var shedCap: Int = 52
    var spontaneousShedding: Bool = true

    private(set) var time: Double = 0
    private(set) var phase: PHPhase = .melting
    private(set) var phaseTime: Double = 0
    private(set) var colAmt: CGFloat = 1
    private(set) var sheen: CGFloat = 0
    private(set) var labelsAlpha: CGFloat = 1
    private(set) var blobs: [PHBlob] = []
    private(set) var fish: [PHFish] = []
    private(set) var blobBase: CGFloat = 80

    private var rng: PHRandom
    /// Générateur dédié aux buts des koïs pour ne pas décaler les tirages des gouttes (phase C3).
    private var fishRng: PHRandom
    /// Générateur dédié au glitch ASCII pour ne décaler ni les gouttes ni les buts des koïs (phase C5).
    private var glitchRng: PHRandom
    private var nextId: UInt32 = 1
    private var grabbedId: UInt32?
    private var grabOffset: CGVector = .zero
    private var frozenStill: Bool = false

    init(
        geometry: PHGeometry,
        providers: [ProviderID],
        seed: UInt64,
        still: Bool = false,
        glitchesEnabled: Bool = true,
        maxBlobs: Int = 64,
        koiOnly: Bool = false
    ) {
        self.geometry = geometry
        self.providers = providers
        self.isStill = still
        self.koiOnly = koiOnly
        self.glitchMode = (glitchesEnabled && !still) ? .all : .none
        self.maxBlobs = max(12, maxBlobs)
        self.rng = PHRandom(seed: seed)
        self.fishRng = PHRandom(seed: seed ^ 0x5DEE_CE66_D1CE_4E5B)
        self.glitchRng = PHRandom(seed: seed ^ 0x9E37_79B9_7F4A_7C15)
        self.blobBase = Self.computeBlobBase(geometry: geometry, maxBlobs: self.maxBlobs)

        // Positionne les poissons au repos (croissance 0) avant le départ de la liquéfaction.
        self.fish = providers.enumerated().map { idx, id in
            let home = geometry.ringVisualCenter(idx)
            return PHFish(
                provider: id,
                p: home,
                a: geometry.layout.edge == .left ? 0 : .pi,
                speed: 0,
                target: 30,
                phase: 0,
                seed: 0,
                grow: 0,
                scared: 0,
                nextBlink: 5,
                blinkRemaining: 0,
                home: home,
                bend: 0,
                goal: .zero,
                goalTime: 0
            )
        }

        if still {
            // Nature morte (F2) : simulation avancée hors écran de 12 s puis figée.
            meltInternal()
            let dt = 1.0 / 30.0
            for _ in 0..<360 {
                stepInternal(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
            }
            for i in fish.indices {
                fish[i].scared = 0
                fish[i].grow = 1
                fish[i].blinkRemaining = 0
                fish[i].glitchStart = .infinity
                fish[i].glitchHold = 0
                fish[i].nextGlitch = .infinity
                fish[i].wasScared = false
                fish[i].lastGlitchEnd = -.infinity
            }
            frozenStill = true
        }
    }

    // MARK: Transitions

    func melt() {
        if frozenStill { return }
        meltInternal()
    }

    private func meltInternal() {
        let u = geometry.u
        let L = geometry.layout
        let W = geometry.screenSize.width
        let H = geometry.screenSize.height

        grabbedId = nil
        grabOffset = .zero
        blobs.removeAll(keepingCapacity: true)

        // Koïs seuls : aucune goutte, les koïs sont créés plus bas comme d'habitude.
        if !koiOnly {
            // Ancres fixes A (anneau des sessions) et B (lèvre hors écran).
            let anchorA = makeBlob(
                p: geometry.anchorCenter,
                v: .zero,
                r: L.colW * 0.5 + 1,
                tr: L.colW * 0.5 + 1,
                jig: 0,
                noMerge: 0,
                fixed: true,
                isLipAnchor: false
            )
            let anchorB = makeBlob(
                p: geometry.lipAnchorCenter,
                v: .zero,
                r: 34 * u,
                tr: 34 * u,
                jig: 0,
                noMerge: 0,
                fixed: true,
                isLipAnchor: true
            )
            blobs.append(anchorA)
            blobs.append(anchorB)

            let y0 = geometry.blobY0
            let y1 = geometry.blobY1
            let stepY = 12 * u
            let rawCount = max(1, Int(floor((y1 - y0) / stepY)) + 1)
            let meltCap = max(1, maxBlobs - 10)
            let countN = min(rawCount, meltCap)
            let actualStepY: CGFloat = (countN < rawCount && countN > 1) ? (y1 - y0) / CGFloat(countN - 1) : stepY
            blobBase = sqrt(0.36 * W * H / (CGFloat(countN) * .pi))

            let r0 = L.colW * 0.5 - 3 * u
            let dir = geometry.inwardSign
            // Élan proportionnel à la largeur de l'écran au-delà de 1512 pt (grands écrans).
            let kickScale = max(CGFloat(1), W / 1512)

            for i in 0..<countN {
                let y = y0 + CGFloat(i) * actualStepY
                let x = geometry.colCenterX + rng.uniform(-5 * u, 5 * u)
                let tr = blobBase * rng.uniform(0.4, 1.3)
                let ang = (dir > 0 ? CGFloat(0) : CGFloat.pi) + rng.uniform(-1.5, 1.5)
                let kickSpeed = rng.uniform(320.0, 1000.0) * kickScale
                let kick = CGVector(
                    dx: cos(ang) * kickSpeed,
                    dy: sin(ang) * kickSpeed
                )
                let delay = 0.1 + rng.uniform(0.0, 0.3)
                let b = makeBlob(
                    p: CGPoint(x: x, y: y),
                    v: .zero,
                    r: r0,
                    tr: tr,
                    jig: 0,
                    noMerge: 0.9,
                    delay: delay,
                    kick: kick
                )
                blobs.append(b)
            }
        }

        let startAngle: CGFloat = L.edge == .left ? 0 : .pi
        fish = providers.enumerated().map { idx, id in
            let home = geometry.ringVisualCenter(idx)
            return PHFish(
                provider: id,
                p: home,
                a: startAngle,
                speed: 0,
                target: 30,
                phase: rng.uniform(0.0, 6.0),
                seed: rng.uniform(0.0, 100.0),
                grow: 0,
                scared: 0,
                nextBlink: rng.uniform(3.0, 8.0),
                blinkRemaining: 0,
                home: home,
                bend: 0,
                goal: .zero,
                goalTime: 0
            )
        }

        phase = .melting
        phaseTime = 0
        colAmt = 1
        sheen = 0
        labelsAlpha = 1

        // Déclencheur fonte (phase C5) : koï i à 1.4 + 0.25 i s.
        if glitchMode != .none && !isStill && !frozenStill {
            for i in fish.indices {
                startGlitch(fishIndex: i, delay: 1.4 + 0.25 * Double(i), holdScale: 1.0)
            }
        }
    }

    /// Applique les limites d'un niveau de charge et fusionne les plus petites gouttes jusqu'au plafond.
    func applyLoadSettings(
        maxBlobs newMaxBlobs: Int,
        shedCap newShedCap: Int,
        spontaneousShedding newSpontaneousShedding: Bool,
        glitchMode newGlitchMode: PHGlitchMode
    ) {
        maxBlobs = max(12, newMaxBlobs)
        shedCap = max(0, min(newShedCap, maxBlobs))
        spontaneousShedding = newSpontaneousShedding
        glitchMode = (isStill || frozenStill) ? .none : newGlitchMode
        blobBase = Self.computeBlobBase(geometry: geometry, maxBlobs: maxBlobs)
        if phase == .melting || phase == .oil {
            enforceBlobCap()
        }
    }

    /// Fusionne les plus petites gouttes mobiles dans leur voisine la plus proche jusqu'à respecter maxBlobs.
    func enforceBlobCap() {
        while blobs.count > maxBlobs {
            var smallIdx: Int?
            for idx in blobs.indices {
                let b = blobs[idx]
                if b.fixed || b.grabbed { continue }
                if let current = smallIdx {
                    if b.r < blobs[current].r || (b.r == blobs[current].r && b.id < blobs[current].id) {
                        smallIdx = idx
                    }
                } else {
                    smallIdx = idx
                }
            }
            guard let sIdx = smallIdx else { break }

            let small = blobs[sIdx]
            var bestPartner: Int?
            var bestDistSq: CGFloat = .infinity
            for idx in blobs.indices where idx != sIdx {
                let b = blobs[idx]
                if b.fixed { continue }
                let dx = b.p.x - small.p.x
                let dy = b.p.y - small.p.y
                let dSq = dx * dx + dy * dy
                if let current = bestPartner {
                    if dSq < bestDistSq || (dSq == bestDistSq && b.id < blobs[current].id) {
                        bestDistSq = dSq
                        bestPartner = idx
                    }
                } else {
                    bestDistSq = dSq
                    bestPartner = idx
                }
            }
            guard let pIdx = bestPartner else { break }

            let removed = mergePair(i: pIdx, j: sIdx, impact: 0)
            blobs.remove(at: removed)
        }
    }

    /// Fige la simulation en nature morte lors d'une montée au niveau 4 en cours de pause.
    func freezeStill() {
        frozenStill = true
        grabbedId = nil
        for i in blobs.indices {
            blobs[i].grabbed = false
        }
        glitchMode = .none
        clearGlitches()
    }

    func reform() {
        if frozenStill { return }
        guard phase == .oil || phase == .melting else { return }

        grabbedId = nil
        for i in blobs.indices {
            blobs[i].grabbed = false
        }

        let u = geometry.u
        let y0 = geometry.blobY0
        let y1 = geometry.blobY1

        let movableIndices = blobs.indices
            .filter { !blobs[$0].fixed }
            .sorted { a, b in
                if blobs[a].p.y != blobs[b].p.y {
                    return blobs[a].p.y < blobs[b].p.y
                }
                return blobs[a].id < blobs[b].id
            }

        let count = movableIndices.count
        for (order, idx) in movableIndices.enumerated() {
            let frac: CGFloat = count > 1 ? CGFloat(order) / CGFloat(count - 1) : 0.5
            let home = CGPoint(
                x: geometry.colCenterX + rng.uniform(-4 * u, 4 * u),
                y: y0 + (y1 - y0) * frac
            )
            blobs[idx].home = home
            blobs[idx].reformStart = blobs[idx].p
            blobs[idx].reformStartR = blobs[idx].r
            blobs[idx].reformDelay = rng.uniform(0.0, 0.2)
            blobs[idx].reformArcSign = blobs[idx].seed < 0.5 ? 1 : -1
            blobs[idx].v = .zero
            blobs[idx].delay = 0
        }

        phase = .reforming
        phaseTime = 0

        // Déclencheur reformation (phase C5) : koï i à 0.06 i s, échelle 0.25.
        if glitchMode != .none && !isStill && !frozenStill {
            for i in fish.indices {
                startGlitch(fishIndex: i, delay: 0.06 * Double(i), holdScale: 0.25)
            }
        }
    }

    // MARK: Pas de simulation

    func step(dt rawDt: Double, mouse: CGPoint?, mouseVelocity: CGVector, buttonDown: Bool) {
        if frozenStill || phase == .finished { return }
        let dt = min(max(rawDt, 0), 1.0 / 20.0)
        if dt <= 0 { return }
        stepInternal(dt: dt, mouse: mouse, mouseVelocity: mouseVelocity, buttonDown: buttonDown)
    }

    private func stepInternal(dt: Double, mouse: CGPoint?, mouseVelocity: CGVector, buttonDown: Bool) {
        time += dt
        phaseTime += dt

        switch phase {
        case .melting:
            colAmt = CGFloat(1.0 - Self.ease((phaseTime - 0.15) / 0.8))
            sheen = CGFloat(Self.ease(phaseTime / 1.6))
            labelsAlpha = CGFloat(1.0 - Self.ease(phaseTime / 0.35))
            if phaseTime >= 2.8 - 1e-9 {
                phase = .oil
                phaseTime = 0
                colAmt = 0
                sheen = 1
                labelsAlpha = 0
            }
        case .oil:
            colAmt = 0
            sheen = 1
            labelsAlpha = 0
        case .reforming:
            colAmt = CGFloat(Self.ease((phaseTime - 0.9) / 0.6))
            sheen = CGFloat(1.0 - Self.ease(phaseTime / 1.2))
            labelsAlpha = CGFloat(Self.ease((phaseTime - 1.25) / 0.45))
        case .finished:
            return
        }
        // Koïs seuls : la colonne s'efface en encre du panneau, sans reflet ni ombre de mercure.
        if koiOnly { sheen = 0 }

        stepBlobs(dt: dt, mouse: mouse, mouseVelocity: mouseVelocity, buttonDown: buttonDown)
        stepFish(dt: dt, mouse: mouse, mouseVelocity: mouseVelocity)
        stepGlitch()

        if phase == .reforming && phaseTime >= 1.82 - 1e-9 {
            phase = .finished
            colAmt = 1
            sheen = 0
            labelsAlpha = 1
            for i in fish.indices {
                fish[i].grow = 0
            }
        }
    }

    // MARK: Gestes à la souris

    /// Renvoie l'identifiant de la goutte mobile la plus proche sous 10 pt du bord, ou nil.
    func pick(at point: CGPoint) -> UInt32? {
        guard !frozenStill, phase == .melting || phase == .oil else { return nil }
        var bestId: UInt32?
        var bestDist: CGFloat = 10
        for b in blobs {
            if b.fixed || b.delay > 0 { continue }
            let d = hypot(point.x - b.p.x, point.y - b.p.y) - b.r
            if d < bestDist {
                bestDist = d
                bestId = b.id
            }
        }
        return bestId
    }

    /// Attrape une goutte par son identifiant, avec le décalage (centre - souris) du clic.
    func grab(id: UInt32, offset: CGVector) {
        guard !frozenStill, phase == .melting || phase == .oil else { return }
        for i in blobs.indices where blobs[i].grabbed {
            blobs[i].grabbed = false
        }
        grabbedId = nil
        guard let idx = blobs.firstIndex(where: { $0.id == id && !$0.fixed }) else { return }
        blobs[idx].grabbed = true
        grabbedId = id
        grabOffset = offset
    }

    /// Relâche la goutte attrapée en lui transmettant la vitesse de la souris.
    func release(velocity: CGVector) {
        guard let id = grabbedId else { return }
        grabbedId = nil
        guard let idx = blobs.firstIndex(where: { $0.id == id }) else { return }
        blobs[idx].grabbed = false
        blobs[idx].v = CGVector(dx: velocity.dx * 1.15, dy: velocity.dy * 1.15)
        blobs[idx].noMerge = 0.15
        blobs[idx].jig = min(0.4, blobs[idx].jig + 0.1)
    }

    /// Fait éclater une goutte en 2 à 10 billes (aire conservée).
    func burst(id: UInt32, power: CGFloat = 1) {
        guard !frozenStill else { return }
        guard let idx = blobs.firstIndex(where: { $0.id == id }) else { return }
        let parent = blobs[idx]
        guard !parent.fixed && parent.r >= 9 else { return }

        let rawN = Int(floor(2.0 + pow(rng.unit(), 1.3) * 9.0))
        let maxByCap = maxBlobs - blobs.count + 1
        let maxByRadius = max(2, Int(floor(parent.r / 5.0)))
        let n = min(rawN, min(maxByCap, maxByRadius))
        guard n >= 2 else { return }

        var weights = [Double]()
        weights.reserveCapacity(n)
        var sum = 0.0
        for _ in 0..<n {
            let w = rng.uniform(0.2, 1.0)
            weights.append(w)
            sum += w
        }

        if grabbedId == parent.id {
            grabbedId = nil
        }

        let area = parent.r * parent.r
        let targetArea = parent.tr * parent.tr
        let a0 = rng.uniform(0.0, 2.0 * .pi)
        let twoPiOverN = (2.0 * CGFloat.pi) / CGFloat(n)

        for i in 0..<n {
            let frac = CGFloat(weights[i] / sum)
            let ri = sqrt(area * frac)
            let tri = sqrt(targetArea * frac)
            let ang = CGFloat(a0) + CGFloat(i) * twoPiOverN + rng.uniform(-0.5, 0.5)
            let spd = min(950.0, rng.uniform(150.0, 480.0) * power * pow(parent.r / max(ri, 0.1), 0.35))
            let dirX = cos(ang)
            let dirY = sin(ang)
            let pos = CGPoint(x: parent.p.x + dirX * parent.r * 0.3, y: parent.p.y + dirY * parent.r * 0.3)
            let vel = CGVector(dx: parent.v.dx * 0.4 + dirX * spd, dy: parent.v.dy * 0.4 + dirY * spd)
            let noMerge = rng.uniform(0.45, 1.2)
            let pieceId = (i == 0) ? parent.id : allocateId()
            let piece = makeBlob(
                id: pieceId,
                p: pos,
                v: vel,
                r: ri,
                tr: tri,
                jig: 0.32,
                noMerge: noMerge
            )
            if i == 0 {
                blobs[idx] = piece
            } else {
                blobs.append(piece)
            }
        }
    }

    // MARK: Champ de distance signée (sans ondulation) et amplitudes pour le shader

    func sdf(_ p: CGPoint) -> CGFloat {
        let u = geometry.u
        var d: CGFloat = 1e5
        if colAmt > 0.001 {
            let cr = geometry.columnRect
            let lr = geometry.lipRect
            let dc = Self.sdBox(
                p,
                center: CGPoint(x: cr.midX, y: cr.midY),
                half: CGSize(width: cr.width * 0.5, height: cr.height * 0.5),
                radius: 27 * u
            )
            let dl = Self.sdBox(
                p,
                center: CGPoint(x: lr.midX, y: lr.midY),
                half: CGSize(width: lr.width * 0.5, height: lr.height * 0.5),
                radius: 7 * u
            )
            d = Self.smin(dc, dl, k: 26 * u) + (1 - colAmt) * 140 * u
        }
        let k = 16 * u
        for b in blobs {
            let lim = d + b.r + k
            if lim <= 0 { continue }
            let dx = p.x - b.p.x
            if abs(dx) >= lim { continue }
            let dy = p.y - b.p.y
            if abs(dy) >= lim { continue }
            let dist = hypot(dx, dy) - b.r
            if dist - d < k {
                d = Self.smin(d, dist, k: k)
            }
        }
        return d
    }

    /// Rayon de base des gouttes pour la géométrie et le plafond donnés (couverture 36 %, pas 12u).
    private static func computeBlobBase(geometry: PHGeometry, maxBlobs: Int = 64) -> CGFloat {
        let u = geometry.u
        let W = geometry.screenSize.width
        let H = geometry.screenSize.height
        let stepY = 12 * u
        let meltCap = max(1, maxBlobs - 10)
        let countN = min(max(1, Int(floor((geometry.blobY1 - geometry.blobY0) / stepY)) + 1), meltCap)
        return sqrt(0.36 * W * H / (CGFloat(countN) * .pi))
    }

    /// Amplitudes (sin 3*theta, cos 2*theta) par goutte pour le shader Metal (F16).
    func waveAmplitudes() -> [(w3: Float, wob: Float)] {
        let t = Float(time)
        return blobs.map { b in
            if b.fixed { return (0, 0) }
            let base: CGFloat = b.r > 25 ? 0.03 : 0.012
            let w = Float(min(max(base + b.jig, 0), 0.45) * 0.5)
            let phi = Float(b.phi)
            return (w * sin(6.0 * t + phi), w * cos(4.3 * t + 1.3 * phi))
        }
    }

    // MARK: Dynamique des gouttes

    private struct PendingShed {
        let parentId: UInt32
        let radius: CGFloat
        let angle: CGFloat
        let speed: CGFloat
    }

    private func stepBlobs(dt: Double, mouse: CGPoint?, mouseVelocity: CGVector, buttonDown: Bool) {
        let melting = phase == .melting
        let reforming = phase == .reforming
        let oil = phase == .oil
        let u = geometry.u
        let W = geometry.screenSize.width
        let H = geometry.screenSize.height
        let mSpeed = hypot(mouseVelocity.dx, mouseVelocity.dy)
        let jigDecay = CGFloat(exp(-2.2 * dt))
        let spreadFactor = CGFloat(min(1.0, 0.3 * dt))
        let dtCG = CGFloat(dt)
        let maxReformR = geometry.layout.colW * 0.5 - 3 * u

        var sheds = [PendingShed]()
        var bursts = [(UInt32, CGFloat)]()

        for i in blobs.indices {
            blobs[i].jig *= jigDecay
            if blobs[i].fixed {
                if !blobs[i].isLipAnchor {
                    blobs[i].r = geometry.layout.colW * 0.5 + 1 + CGFloat(sin(time * 1.6)) * 1.5 * u
                }
                continue
            }

            blobs[i].noMerge -= dt
            blobs[i].crash -= dt

            if reforming {
                let dur = max(1.3 - blobs[i].reformDelay, 0.01)
                let e = CGFloat(Self.easeInOutCubic((phaseTime - blobs[i].reformDelay) / dur))
                let dx = blobs[i].home.x - blobs[i].reformStart.x
                let dy = blobs[i].home.y - blobs[i].reformStart.y
                let dist = hypot(dx, dy)
                var nx: CGFloat = 0
                var ny: CGFloat = 0
                if dist > 1e-4 {
                    nx = (-dy / dist) * blobs[i].reformArcSign
                    ny = (dx / dist) * blobs[i].reformArcSign
                }
                let bulge = sin(.pi * e) * min(40.0, 0.08 * dist)
                blobs[i].p = CGPoint(
                    x: blobs[i].reformStart.x + dx * e + nx * bulge,
                    y: blobs[i].reformStart.y + dy * e + ny * bulge
                )
                let targetR = min(blobs[i].reformStartR, maxReformR)
                blobs[i].r = blobs[i].reformStartR + (targetR - blobs[i].reformStartR) * e
                continue
            }

            if melting && blobs[i].delay > 0 {
                blobs[i].delay -= dt
                if blobs[i].delay <= 0 {
                    blobs[i].v.dx += blobs[i].kick.dx
                    blobs[i].v.dy += blobs[i].kick.dy
                    blobs[i].jig += 0.2
                }
                continue
            }

            // Étalement progressif vers le rayon cible.
            blobs[i].r += (blobs[i].tr - blobs[i].r) * spreadFactor

            if blobs[i].grabbed {
                if let m = mouse {
                    let tx = m.x + grabOffset.dx
                    let ty = m.y + grabOffset.dy
                    let nvx = (tx - blobs[i].p.x) * 16
                    let nvy = (ty - blobs[i].p.y) * 16
                    blobs[i].jig = min(0.35, blobs[i].jig + hypot(nvx - blobs[i].v.dx, nvy - blobs[i].v.dy) * 0.00005)
                    blobs[i].v = CGVector(dx: nvx, dy: nvy)
                    blobs[i].p.x += nvx * dtCG
                    blobs[i].p.y += nvy * dtCG
                }
                continue
            }

            let sp = hypot(blobs[i].v.dx, blobs[i].v.dy)

            // Courant lent, atténué quand la goutte a son propre élan.
            let xp = Double(blobs[i].p.x) + blobs[i].seed * 900.0
            let yp = Double(blobs[i].p.y) - blobs[i].seed * 700.0
            let tp = time + blobs[i].seed * 40.0
            let flowAngle = sin(xp * 0.0021 + tp * 0.13) * 1.7
                + cos(yp * 0.0017 - tp * 0.11) * 1.9
                + sin((xp + yp) * 0.0009 + tp * 0.07) * 2.1
            let drift = 20.0 * pow(60.0 / max(Double(blobs[i].r), 8.0), 0.25)
            let followBase = melting ? 0.2 : 0.45
            let follow = followBase * min(max(1.0 - Double(sp) / 220.0, 0.0), 1.0)
            let kFollow = CGFloat(min(1.0, follow * dt))
            blobs[i].v.dx += (CGFloat(cos(flowAngle) * drift) - blobs[i].v.dx) * kFollow
            blobs[i].v.dy += (CGFloat(sin(flowAngle) * drift) - blobs[i].v.dy) * kFollow

            // Vie de l'huile : billes détachées, frissons, éclatement des trop grosses flaques.
            if spontaneousShedding {
                if melting && blobs[i].r > 16 && rng.unit() < 0.9 * dt {
                    let ang = atan2(blobs[i].v.dy, blobs[i].v.dx) + rng.uniform(-1.3, 1.3)
                    sheds.append(PendingShed(
                        parentId: blobs[i].id,
                        radius: rng.uniform(3.5, 9.0),
                        angle: ang,
                        speed: rng.uniform(60.0, 230.0)
                    ))
                }
                if oil && blobs[i].r > 40 && rng.unit() < 0.12 * dt {
                    sheds.append(PendingShed(
                        parentId: blobs[i].id,
                        radius: rng.uniform(5.0, 12.0),
                        angle: rng.uniform(0.0, 2.0 * .pi),
                        speed: rng.uniform(70.0, 180.0)
                    ))
                }
            }
            if oil && rng.unit() < 0.08 * dt {
                blobs[i].jig += 0.07
            }
            if oil && blobs[i].r > 1.3 * blobBase && rng.unit() < 0.7 * dt {
                bursts.append((blobs[i].id, 0.45))
            }

            // Souris sans clic : poussée et frappe rapide.
            if !buttonDown, let m = mouse {
                let dx = blobs[i].p.x - m.x
                let dy = blobs[i].p.y - m.y
                let rawDist = hypot(dx, dy)
                let dist = rawDist > 0 ? rawDist : 1
                let reach = blobs[i].r + 40
                if dist < reach {
                    let fo = pow(1 - dist / reach, 1.5)
                    blobs[i].v.dx += (mouseVelocity.dx * 5 * fo + (dx / dist) * 120 * fo) * dtCG
                    blobs[i].v.dy += (mouseVelocity.dy * 5 * fo + (dy / dist) * 120 * fo) * dtCG
                    if mSpeed > 500 {
                        blobs[i].jig = min(0.35, blobs[i].jig + mSpeed * 0.00006 * fo)
                    }
                    if mSpeed > 1900 && dist < blobs[i].r * 0.8 && blobs[i].r > 14 && blobs[i].noMerge <= 0 {
                        bursts.append((blobs[i].id, 1.1))
                    }
                }
            }

            // Bords de l'écran : rebond amorti.
            let margin = blobs[i].r * 0.2
            if blobs[i].p.x < -margin && blobs[i].v.dx < 0 {
                blobs[i].jig += min(0.2, -blobs[i].v.dx / 2500)
                blobs[i].v.dx = -blobs[i].v.dx * 0.55
            }
            if blobs[i].p.x > W + margin && blobs[i].v.dx > 0 {
                blobs[i].jig += min(0.2, blobs[i].v.dx / 2500)
                blobs[i].v.dx = -blobs[i].v.dx * 0.55
            }
            if blobs[i].p.y < -margin && blobs[i].v.dy < 0 {
                blobs[i].jig += min(0.2, -blobs[i].v.dy / 2500)
                blobs[i].v.dy = -blobs[i].v.dy * 0.55
            }
            if blobs[i].p.y > H + margin && blobs[i].v.dy > 0 {
                blobs[i].jig += min(0.2, blobs[i].v.dy / 2500)
                blobs[i].v.dy = -blobs[i].v.dy * 0.55
            }

            let damp = sp > 260 ? 0.9 : 0.4
            let dampFactor = CGFloat(exp(-damp * dt))
            blobs[i].v.dx *= dampFactor
            blobs[i].v.dy *= dampFactor
            blobs[i].p.x += blobs[i].v.dx * dtCG
            blobs[i].p.y += blobs[i].v.dy * dtCG
        }

        for s in sheds {
            shed(parentId: s.parentId, radius: s.radius, angle: s.angle, speed: s.speed)
        }
        for (id, power) in bursts {
            burst(id: id, power: power)
        }

        guard oil || melting else { return }

        // Interactions par paires : choc, fusion, nappe, aimant.
        var crashSheds = [PendingShed]()
        var i = 0
        while i < blobs.count {
            if blobs[i].fixed || blobs[i].delay > 0 {
                i += 1
                continue
            }
            var j = i + 1
            var removedI = false
            while j < blobs.count {
                if blobs[j].fixed || blobs[j].delay > 0 {
                    j += 1
                    continue
                }
                let dx = blobs[j].p.x - blobs[i].p.x
                let dy = blobs[j].p.y - blobs[i].p.y
                let rawD = hypot(dx, dy)
                let d = rawD > 0 ? rawD : 1
                let ux = dx / d
                let uy = dy / d
                let approach = -((blobs[j].v.dx - blobs[i].v.dx) * ux + (blobs[j].v.dy - blobs[i].v.dy) * uy)

                let rSum = blobs[i].r + blobs[j].r
                let alreadyCrashing = blobs[i].crash > 0 && blobs[j].crash > 0

                // Choc rapide : collision inélastique, fenêtre de fusion, gerbe de billes.
                if !alreadyCrashing
                    && approach > 380
                    && d < 0.9 * rSum
                    && blobs[i].noMerge < 0.3
                    && blobs[j].noMerge < 0.3
                {
                    let areaA = blobs[i].r * blobs[i].r
                    let areaB = blobs[j].r * blobs[j].r
                    let vx = (blobs[i].v.dx * areaA + blobs[j].v.dx * areaB) / (areaA + areaB)
                    let vy = (blobs[i].v.dy * areaA + blobs[j].v.dy * areaB) / (areaA + areaB)
                    if !blobs[i].grabbed { blobs[i].v = CGVector(dx: vx, dy: vy) }
                    if !blobs[j].grabbed { blobs[j].v = CGVector(dx: vx, dy: vy) }
                    blobs[i].noMerge = 0
                    blobs[j].noMerge = 0
                    blobs[i].crash = 0.6
                    blobs[j].crash = 0.6

                    let bigId = blobs[i].r >= blobs[j].r ? blobs[i].id : blobs[j].id
                    let count = Int(floor(rng.uniform(2.0, 6.0)))
                    let baseAng = atan2(uy, ux)
                    for _ in 0..<count {
                        let side: CGFloat = rng.unit() < 0.5 ? 1 : -1
                        let ang = baseAng + side * (.pi * 0.5) + rng.uniform(-0.6, 0.6)
                        crashSheds.append(PendingShed(
                            parentId: bigId,
                            radius: rng.uniform(3.0, 7.0),
                            angle: ang,
                            speed: rng.uniform(220.0, 520.0)
                        ))
                    }
                    blobs[i].jig = min(0.4, blobs[i].jig + approach / 2500)
                    blobs[j].jig = min(0.4, blobs[j].jig + approach / 2500)
                }

                let rMin = min(blobs[i].r, blobs[j].r)
                let rMax = max(blobs[i].r, blobs[j].r)
                let ratio = rMin / rMax
                let crashingPair = blobs[i].crash > 0 && blobs[j].crash > 0
                let canMerge = ratio < 0.35 || crashingPair

                // Fusion.
                if d < 0.6 * rMax && blobs[i].noMerge <= 0 && blobs[j].noMerge <= 0 && canMerge {
                    let removed = mergePair(i: i, j: j, impact: max(0, approach))
                    blobs.remove(at: removed)
                    if removed == i {
                        removedI = true
                        break
                    }
                    continue
                }

                // Coalescence après un choc : tire les deux flaques l'une dans l'autre pendant la fenêtre de 0.6 s.
                if crashingPair && d < rSum {
                    let pull: CGFloat = 700 * dtCG
                    if !blobs[i].grabbed {
                        blobs[i].v.dx += ux * pull
                        blobs[i].v.dy += uy * pull
                    }
                    if !blobs[j].grabbed {
                        blobs[j].v.dx -= ux * pull
                        blobs[j].v.dy -= uy * pull
                    }
                }

                // Nappe : deux grosses qui se touchent sans choc se repoussent doucement.
                let touch = 0.9 * rSum
                if !canMerge && d < touch {
                    let push = 90 * (1 - d / touch) * dtCG
                    if !blobs[i].grabbed {
                        blobs[i].v.dx -= ux * push
                        blobs[i].v.dy -= uy * push
                    }
                    if !blobs[j].grabbed {
                        blobs[j].v.dx += ux * push
                        blobs[j].v.dy += uy * push
                    }
                }

                // Cohésion (mercure) : deux grosses voisines se collent en amas à lobes ronds sans fusionner.
                let reach = 0.2 * rSum + 14
                if !canMerge && d >= touch && d < touch + reach {
                    let pull = 45 * (1 - (d - touch) / reach) * dtCG
                    if !blobs[i].grabbed {
                        blobs[i].v.dx += ux * pull
                        blobs[i].v.dy += uy * pull
                    }
                    if !blobs[j].grabbed {
                        blobs[j].v.dx -= ux * pull
                        blobs[j].v.dy -= uy * pull
                    }
                }

                // Aimant : les petites billes sont attirées par les grosses.
                let range = 1.1 * rSum + 30
                if ratio < 0.6 && d < range {
                    let dd = max(d * d, 0.3 * rSum * rSum)
                    let fall = 1 - d / range
                    let fa = min(400, 240 * blobs[j].r * blobs[j].r / dd) * fall * dtCG
                    let fb = min(400, 240 * blobs[i].r * blobs[i].r / dd) * fall * dtCG
                    if !blobs[i].grabbed {
                        blobs[i].v.dx += ux * fa
                        blobs[i].v.dy += uy * fa
                    }
                    if !blobs[j].grabbed {
                        blobs[j].v.dx -= ux * fb
                        blobs[j].v.dy -= uy * fb
                    }
                }

                j += 1
            }
            if !removedI {
                i += 1
            }
        }

        for s in crashSheds {
            shed(parentId: s.parentId, radius: s.radius, angle: s.angle, speed: s.speed)
        }
    }

    @discardableResult
    func shed(parentId: UInt32, radius: CGFloat, angle: CGFloat, speed: CGFloat) -> Bool {
        guard blobs.count < shedCap && blobs.count < maxBlobs else { return false }
        guard let idx = blobs.firstIndex(where: { $0.id == parentId && !$0.fixed }) else { return false }
        let oldR = blobs[idx].r
        let remArea = oldR * oldR - radius * radius
        guard remArea >= 100 else { return false }

        let newR = sqrt(remArea)
        blobs[idx].r = newR
        blobs[idx].tr *= newR / oldR
        blobs[idx].jig = min(0.35, blobs[idx].jig + 0.05)

        let dirX = cos(angle)
        let dirY = sin(angle)
        let child = makeBlob(
            p: CGPoint(x: blobs[idx].p.x + dirX * newR * 0.85, y: blobs[idx].p.y + dirY * newR * 0.85),
            v: CGVector(dx: blobs[idx].v.dx + dirX * speed, dy: blobs[idx].v.dy + dirY * speed),
            r: radius,
            tr: radius,
            jig: 0.25,
            noMerge: 0.7
        )
        blobs.append(child)
        return true
    }

    /// Fusionne blobs[i] et blobs[j] ; renvoie l'indice de la goutte à retirer.
    private func mergePair(i: Int, j: Int, impact: CGFloat) -> Int {
        let a = blobs[i]
        let b = blobs[j]
        let survivorIdx: Int
        if a.grabbed {
            survivorIdx = i
        } else if b.grabbed {
            survivorIdx = j
        } else {
            survivorIdx = a.r >= b.r ? i : j
        }
        let otherIdx = survivorIdx == i ? j : i

        var s = blobs[survivorIdx]
        let o = blobs[otherIdx]
        let areaS = s.r * s.r
        let areaO = o.r * o.r
        let totalArea = areaS + areaO
        if !s.grabbed {
            s.p = CGPoint(
                x: (s.p.x * areaS + o.p.x * areaO) / totalArea,
                y: (s.p.y * areaS + o.p.y * areaO) / totalArea
            )
            s.v = CGVector(
                dx: (s.v.dx * areaS + o.v.dx * areaO) / totalArea,
                dy: (s.v.dy * areaS + o.v.dy * areaO) / totalArea
            )
        }
        let rSmall = min(s.r, o.r)
        let rBig = max(s.r, o.r)
        s.r = sqrt(totalArea)
        s.tr = sqrt(s.tr * s.tr + o.tr * o.tr)
        s.jig = min(0.4, s.jig + 0.05 + 0.3 * (rSmall / max(rBig, 1)) + impact / 2500)
        blobs[survivorIdx] = s
        return otherIdx
    }

    // MARK: Comportement des poissons

    private func stepFish(dt: Double, mouse: CGPoint?, mouseVelocity: CGVector) {
        let mSpeed = hypot(mouseVelocity.dx, mouseVelocity.dy)
        let dtCG = CGFloat(dt)

        for i in fish.indices {
            var f = fish[i]
            var dx: CGFloat = 0
            var dy: CGFloat = 0
            var turn: CGFloat = 2.2
            var accel: CGFloat = 2.5
            var snappedHome = false

            if phase == .reforming {
                let tx = f.home.x - f.p.x
                let ty = f.home.y - f.p.y
                let d = hypot(tx, ty)
                if d < 3 {
                    f.p = f.home
                    f.speed = 0
                    snappedHome = true
                } else {
                    dx = tx / d
                    dy = ty / d
                    turn = 10
                    accel = 8
                    f.target = min(max(2.5 * d, 30), 380)
                }
            } else {
                let wander = f.a + CGFloat(0.8 * sin(0.6 * time + f.seed) + 0.25 * sin(1.7 * time + 2.0 * f.seed))
                dx = cos(wander)
                dy = sin(wander)

                // Koïs libres sur tout l'écran : but tiré au hasard et rappel doux loin des bords.
                let W = geometry.screenSize.width
                let H = geometry.screenSize.height
                if time >= f.goalTime || hypot(f.goal.x - f.p.x, f.goal.y - f.p.y) < 80 {
                    let padX = min(CGFloat(80), W * 0.5)
                    let padY = min(CGFloat(80), H * 0.5)
                    let spanX = max(CGFloat(0), W - 2 * padX)
                    let spanY = max(CGFloat(0), H - 2 * padY)
                    f.goal = CGPoint(
                        x: padX + fishRng.uniform(CGFloat(0), spanX),
                        y: padY + fishRng.uniform(CGFloat(0), spanY)
                    )
                    f.goalTime = time + fishRng.uniform(8.0, 14.0)
                }
                let gx = f.goal.x - f.p.x
                let gy = f.goal.y - f.p.y
                let rawGd = hypot(gx, gy)
                let gd = rawGd > 0 ? rawGd : 1
                dx += (gx / gd) * 0.9
                dy += (gy / gd) * 0.9

                let margin: CGFloat = 70
                if f.p.x < margin {
                    dx += 3 * (margin - f.p.x) / margin
                } else if f.p.x > W - margin {
                    dx -= 3 * (f.p.x - (W - margin)) / margin
                }
                if f.p.y < margin {
                    dy += 3 * (margin - f.p.y) / margin
                } else if f.p.y > H - margin {
                    dy -= 3 * (f.p.y - (H - margin)) / margin
                }

                f.target = CGFloat(40.0 + 12.0 * sin(0.5 * time + f.seed))

                // Fuite devant la souris (douce sous 190 pt, panique sous 55 pt ou souris rapide sous 110 pt).
                if let m = mouse {
                    let mxd = f.p.x - m.x
                    let myd = f.p.y - m.y
                    let rawMd = hypot(mxd, myd)
                    let md = rawMd > 0 ? rawMd : 1
                    if md < 190 {
                        let k = 1 - md / 190
                        let panic = md < 55 || (mSpeed > 700 && md < 110)
                        let weight = panic ? 7 : 2.4 * k
                        dx += (mxd / md) * weight
                        dy += (myd / md) * weight
                        f.target = panic ? 320 : 32 + 140 * k
                        turn = panic ? 10 : 4
                        accel = panic ? 9 : 4
                        if panic {
                            f.scared = 0.8
                        }
                    }
                }

                // Écart entre poissons pour éviter le chevauchement des koïs.
                let sep = max(CGFloat(90), 0.85 * 2.6 * geometry.layout.ringD)
                for j in fish.indices where j != i {
                    let o = fish[j]
                    let ox = f.p.x - o.p.x
                    let oy = f.p.y - o.p.y
                    let rawOd = hypot(ox, oy)
                    let od = rawOd > 0 ? rawOd : 1
                    if od < sep {
                        let push = (sep - od) / 40
                        dx += (ox / od) * push
                        dy += (oy / od) * push
                    }
                }
            }

            if f.scared > 0 {
                f.scared = max(0, f.scared - dt)
                if !snappedHome {
                    f.target = max(f.target, 200)
                }
            }

            if !snappedHome {
                let want = atan2(dy, dx)
                let da = Self.wrapAngle(want - f.a)
                let maxTurn = turn * dtCG
                let dA = min(max(da, -maxTurn), maxTurn)
                f.a = Self.wrapAngle(f.a + dA)
                let targetBend = min(max((dA / CGFloat(max(dt, 0.001))) * 0.12, -0.5), 0.5)
                f.bend += (targetBend - f.bend) * CGFloat(min(1.0, 5.0 * dt))
                f.speed += (f.target - f.speed) * CGFloat(min(1.0, Double(accel) * dt))
                f.p.x += cos(f.a) * f.speed * dtCG
                f.p.y += sin(f.a) * f.speed * dtCG
            } else {
                f.bend += (0 - f.bend) * CGFloat(min(1.0, 5.0 * dt))
            }

            f.phase += dtCG * (4 + 0.05 * f.speed)

            // Clignement individuel (F19) : 0.15 s tous les 3 à 8 s.
            if f.blinkRemaining > 0 {
                f.blinkRemaining = max(0, f.blinkRemaining - dt)
            } else {
                f.nextBlink -= dt
                if f.nextBlink <= 0 {
                    f.blinkRemaining = 0.15
                    f.nextBlink = rng.uniform(3.0, 8.0)
                }
            }

            switch phase {
            case .melting:
                f.grow = CGFloat(Self.easeOut((phaseTime - 0.15) / 0.8))
            case .oil:
                f.grow = 1
            case .reforming:
                f.grow = CGFloat(1.0 - Self.ease((phaseTime - 0.9) / 0.4))
            case .finished:
                f.grow = 0
            }

            fish[i] = f
        }
    }

    // MARK: Glitch ASCII des koïs (phase C5)

    /// Phase active du glitch d'un koï : 0 rien, 1 entrée, 2 ASCII, 3 sortie, avec avancement u dans [0, 1].
    func glitchPhase(for f: PHFish) -> (phase: Int, u: Double) {
        guard f.glitchStart.isFinite else { return (0, 0) }
        let elapsed = time - f.glitchStart
        if elapsed < 0 { return (0, 0) }
        if elapsed < Self.glitchIn {
            return (1, elapsed / Self.glitchIn)
        }
        let h = f.glitchHold
        if elapsed < Self.glitchIn + h {
            return (2, h > 0 ? (elapsed - Self.glitchIn) / h : 1.0)
        }
        if elapsed < Self.glitchIn + h + Self.glitchOut {
            return (3, (elapsed - Self.glitchIn - h) / Self.glitchOut)
        }
        return (0, 0)
    }

    /// Efface tout glitch en cours ou prévu sur les koïs (utilisé par les contrôles et les états figés).
    func clearGlitches() {
        for i in fish.indices {
            fish[i].glitchStart = .infinity
            fish[i].glitchHold = 0
            fish[i].glitchSeed = 0
            fish[i].nextGlitch = .infinity
            fish[i].wasScared = false
            fish[i].lastGlitchEnd = -.infinity
        }
    }

    /// Impose un glitch sur un koï donné (pour les contrôles de rendu et l'état figé pause-9-glitch).
    func setGlitch(fishIndex: Int, start: Double, hold: Double, seed: UInt32) {
        guard fish.indices.contains(fishIndex) else { return }
        fish[fishIndex].glitchStart = start
        fish[fishIndex].glitchHold = hold
        fish[fishIndex].glitchSeed = seed
    }

    @discardableResult
    private func startGlitch(fishIndex i: Int, delay: Double = 0, holdScale: Double = 1.0) -> Bool {
        guard fish.indices.contains(i) else { return false }
        if fish[i].glitchStart.isFinite {
            let end = fish[i].glitchStart + Self.glitchIn + fish[i].glitchHold + Self.glitchOut
            if time < end {
                return false
            }
            fish[i].lastGlitchEnd = end
            fish[i].glitchStart = .infinity
        }
        fish[i].glitchStart = time + delay
        fish[i].glitchHold = Self.glitchHoldBase * holdScale * glitchRng.uniform(0.8, 1.25)
        fish[i].glitchSeed = UInt32(floor(glitchRng.uniform(0.0, 1_000_000.0)))
        return true
    }

    private func stepGlitch() {
        for i in fish.indices {
            if fish[i].glitchStart.isFinite {
                let end = fish[i].glitchStart + Self.glitchIn + fish[i].glitchHold + Self.glitchOut
                if time >= end {
                    fish[i].lastGlitchEnd = end
                    fish[i].glitchStart = .infinity
                }
            }
            let isScared = fish[i].scared > 0
            if glitchMode == .all && !isStill && !frozenStill && (phase == .melting || phase == .oil) {
                if fish[i].grow > 0.98 {
                    if !fish[i].nextGlitch.isFinite {
                        fish[i].nextGlitch = time + glitchRng.uniform(6.0, 14.0)
                    }
                    if time >= fish[i].nextGlitch {
                        startGlitch(fishIndex: i)
                        fish[i].nextGlitch = time + glitchRng.uniform(20.0, 45.0)
                    }
                }
                if isScared && !fish[i].wasScared && (time - fish[i].lastGlitchEnd >= 2.0) {
                    startGlitch(fishIndex: i)
                }
            }
            fish[i].wasScared = isScared
        }
    }

    // MARK: Helpers internes (création, tests isolés, mathématiques)

    private func allocateId() -> UInt32 {
        let id = nextId
        nextId &+= 1
        return id
    }

    private func makeBlob(
        id: UInt32? = nil,
        p: CGPoint,
        v: CGVector,
        r: CGFloat,
        tr: CGFloat,
        jig: CGFloat,
        noMerge: Double,
        delay: Double = 0,
        kick: CGVector = .zero,
        fixed: Bool = false,
        isLipAnchor: Bool = false
    ) -> PHBlob {
        let assignedId = id ?? allocateId()
        let seed = fixed ? 0.0 : rng.unit()
        let phi = fixed ? CGFloat(0) : rng.uniform(0.0, 2.0 * .pi)
        return PHBlob(
            id: assignedId,
            p: p,
            v: v,
            r: r,
            tr: tr,
            jig: jig,
            phi: phi,
            seed: seed,
            delay: delay,
            kick: kick,
            noMerge: noMerge,
            crash: 0,
            fixed: fixed,
            isLipAnchor: isLipAnchor,
            grabbed: false,
            home: p,
            reformStart: p,
            reformStartR: r,
            reformDelay: 0,
            reformArcSign: 1
        )
    }

    /// Installe un état d'huile contrôlé pour les tests unitaires de PHCheck.
    fileprivate func configureForCheck(
        blobs newBlobs: [(p: CGPoint, v: CGVector, r: CGFloat, noMerge: Double)],
        fish newFish: [(p: CGPoint, a: CGFloat, speed: CGFloat)] = [],
        includeAnchors: Bool = false
    ) {
        phase = .oil
        phaseTime = 0
        time = 0
        colAmt = 0
        sheen = 1
        labelsAlpha = 0
        grabbedId = nil
        var list = [PHBlob]()
        if includeAnchors {
            let u = geometry.u
            let L = geometry.layout
            list.append(makeBlob(
                p: geometry.anchorCenter,
                v: .zero,
                r: L.colW * 0.5 + 1,
                tr: L.colW * 0.5 + 1,
                jig: 0,
                noMerge: 0,
                fixed: true,
                isLipAnchor: false
            ))
            list.append(makeBlob(
                p: geometry.lipAnchorCenter,
                v: .zero,
                r: 34 * u,
                tr: 34 * u,
                jig: 0,
                noMerge: 0,
                fixed: true,
                isLipAnchor: true
            ))
        }
        list.append(contentsOf: newBlobs.map { spec in
            makeBlob(
                p: spec.p,
                v: spec.v,
                r: spec.r,
                tr: spec.r,
                jig: 0,
                noMerge: spec.noMerge
            )
        })
        blobs = list
        fish = newFish.enumerated().map { idx, spec in
            let provider = providers.indices.contains(idx) ? providers[idx] : .claude
            return PHFish(
                provider: provider,
                p: spec.p,
                a: Self.wrapAngle(spec.a),
                speed: spec.speed,
                target: 32,
                phase: 0,
                seed: Double(idx + 1) * 13.0,
                grow: 1,
                scared: 0,
                nextBlink: 5,
                blinkRemaining: 0,
                home: spec.p,
                bend: 0,
                goal: .zero,
                goalTime: 0
            )
        }
    }

    /// Fusionne directement deux gouttes par leurs indices (test unitaire d'aire).
    fileprivate func mergeForCheck(first i: Int, second j: Int, impact: CGFloat = 0) {
        let removed = mergePair(i: i, j: j, impact: impact)
        blobs.remove(at: removed)
    }

    // MARK: Fonctions mathématiques

    static func ease(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    static func easeOut(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        let inv = 1 - t
        return 1 - inv * inv * inv
    }

    static func easeInOutCubic(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        if t < 0.5 {
            return 4 * t * t * t
        }
        let u = -2 * t + 2
        return 1 - (u * u * u) * 0.5
    }

    static func wrapAngle(_ angle: CGFloat) -> CGFloat {
        var a = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if a > .pi { a -= 2 * .pi }
        if a <= -.pi { a += 2 * .pi }
        return a
    }

    static func sdBox(_ p: CGPoint, center: CGPoint, half: CGSize, radius: CGFloat) -> CGFloat {
        let qx = abs(p.x - center.x) - half.width + radius
        let qy = abs(p.y - center.y) - half.height + radius
        return hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - radius
    }

    static func smin(_ a: CGFloat, _ b: CGFloat, k: CGFloat) -> CGFloat {
        let h = max(k - abs(a - b), 0) / k
        return min(a, b) - h * h * k * 0.25
    }

    /// Hachage 32 bits identique à glHash dans design-glitch.js et dans le shader Metal.
    static func glHash(_ a: Int32, _ b: Int32, _ c: Int32) -> Double {
        var h = UInt32(bitPattern: a) &* 374_761_393
            &+ UInt32(bitPattern: b) &* 668_265_263
            &+ UInt32(bitPattern: c) &* 1_274_126_177
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Double(h ^ (h >> 16)) / 4_294_967_296.0
    }
}

// MARK: - Contrôles automatiques (--pause-check)

enum PHCheck {
    private static let dt: Double = 1.0 / 30.0
    private static let defaultProviders: [ProviderID] = [.codex, .claude, .antigravity, .copilot, .cursor]

    static func run() -> Int32 {
        let checks: [(String, () -> String?)] = [
            ("fonte", checkFonte),
            ("aire-detachement", checkAireDetachement),
            ("aire-eclatement", checkAireEclatement),
            ("aire-fusion", checkAireFusion),
            ("flaques-stables", checkFlaquesStables),
            ("aimant", checkAimant),
            ("nappe", checkNappe),
            ("choc", checkChoc),
            ("clic-eclat", checkClicEclat),
            ("frappe", checkFrappe),
            ("lancer", checkLancer),
            ("poissons-libres", checkPoissonsLibres),
            ("fuite-panique", checkFuitePanique),
            ("fuite-douce", checkFuiteDouce),
            ("poisson-droit", checkPoissonDroit),
            ("reformation", checkReformation),
            ("bord-gauche", checkBordGauche),
            ("determinisme", checkDeterminisme),
            ("nature-morte", checkNatureMorte),
            ("cout-pas", checkCoutPas),
            ("mercure", checkMercure),
            ("tuiles-identiques", PHRenderer.tilesMatchFullScreen),
            ("glitch-declencheurs", checkGlitchDeclencheurs),
            ("glitch-rendu", PHRenderer.checkGlitchRender),
            ("charge-depart", checkChargeDepart),
            ("charge-niveaux", checkChargeNiveaux),
            ("plafond-fonte", checkPlafondFonte),
            ("plafond-montee", checkPlafondMontee),
            ("kois-fonte", checkKoisFonte),
            ("kois-reformation", checkKoisReformation),
        ]

        var okCount = 0
        var failCount = 0
        for (name, fn) in checks {
            if let error = fn() {
                print("échec \(name) : \(error)")
                failCount += 1
            } else {
                print("ok \(name)")
                okCount += 1
            }
        }
        let failLabel = failCount == 1 ? "échec" : "échecs"
        print("pause-check : \(okCount) ok, \(failCount) \(failLabel)")
        return failCount == 0 ? 0 : 1
    }

    private static func makeSim(
        edge: DockEdge = .right,
        seed: UInt64 = 42,
        still: Bool = false,
        screen: CGSize = CGSize(width: 1512, height: 982),
        glitchesEnabled: Bool = true
    ) -> PHSimulation {
        let layout = EdgeLayout(s: 0.9, n: defaultProviders.count, edge: edge, sessions: true)
        let geom = PHGeometry.virtual(screen: screen, layout: layout)
        return PHSimulation(
            geometry: geom,
            providers: defaultProviders,
            seed: seed,
            still: still,
            glitchesEnabled: glitchesEnabled
        )
    }

    private static func mobileArea(_ sim: PHSimulation) -> Double {
        sim.blobs.reduce(0.0) { acc, b in
            b.fixed ? acc : acc + Double(b.r * b.r)
        }
    }

    private static func relativeDiff(_ a: Double, _ b: Double) -> Double {
        abs(a - b) / max(a, 1e-9)
    }

    private static func advance(_ sim: PHSimulation, seconds: Double, mouse: CGPoint? = nil, velocity: CGVector = .zero, buttonDown: Bool = false) {
        let steps = Int((seconds / dt).rounded())
        for _ in 0..<steps {
            sim.step(dt: dt, mouse: mouse, mouseVelocity: velocity, buttonDown: buttonDown)
        }
    }

    // Koïs seuls (pause-koi) : aucune goutte après la fonte, un koï par service sorti de son anneau.
    private static func checkKoisFonte() -> String? {
        let layout = EdgeLayout(s: 0.9, n: defaultProviders.count, edge: .right, sessions: true)
        let sim = PHSimulation(geometry: PHGeometry.virtual(screen: CGSize(width: 1512, height: 982), layout: layout),
                               providers: defaultProviders, seed: 42, koiOnly: true)
        sim.melt()
        advance(sim, seconds: 2.8 + 3.0)
        let moved = sim.fish.filter { hypot($0.p.x - $0.home.x, $0.p.y - $0.home.y) > 20 }.count
        guard sim.phase == .oil, sim.blobs.isEmpty, sim.fish.count == defaultProviders.count, moved > 0, sim.sheen == 0 else {
            return "phase=\(sim.phase), gouttes=\(sim.blobs.count), koïs=\(sim.fish.count), sortis=\(moved), reflet=\(sim.sheen)"
        }
        return nil
    }

    // Koïs seuls (pause-koi) : la reformation ramène les koïs et finit en finished, colonne pleine.
    private static func checkKoisReformation() -> String? {
        let layout = EdgeLayout(s: 0.9, n: defaultProviders.count, edge: .left, sessions: true)
        let sim = PHSimulation(geometry: PHGeometry.virtual(screen: CGSize(width: 1512, height: 982), layout: layout),
                               providers: defaultProviders, seed: 7, koiOnly: true)
        sim.melt()
        advance(sim, seconds: 2.8 + 8.0)
        sim.reform()
        advance(sim, seconds: 2.0)
        guard sim.phase == .finished, sim.blobs.isEmpty, sim.colAmt == 1 else {
            return "phase=\(sim.phase), gouttes=\(sim.blobs.count), colonne=\(sim.colAmt)"
        }
        return nil
    }

    // 1. fonte : 2,8 s après melt(), phase oil, 8 à 64 gouttes
    private static func checkFonte() -> String? {
        let sim = makeSim()
        sim.melt()
        advance(sim, seconds: 2.8)
        let n = sim.blobs.count
        guard sim.phase == .oil, (8...64).contains(n) else {
            return "phase=\(sim.phase), gouttes=\(n)"
        }
        return nil
    }

    // 2. aire-detachement : somme des r^2 conservée à 0,1 % près
    private static func checkAireDetachement() -> String? {
        let sim = makeSim()
        sim.configureForCheck(blobs: [(CGPoint(x: 756, y: 491), .zero, 80, 0)])
        let before = mobileArea(sim)
        let ok = sim.shed(parentId: sim.blobs[0].id, radius: 10, angle: 0.4, speed: 120)
        let after = mobileArea(sim)
        let err = relativeDiff(before, after)
        guard ok && sim.blobs.count == 2 && err <= 0.001 else {
            return "ok=\(ok), gouttes=\(sim.blobs.count), écart=\(String(format: "%.5f", err * 100))%"
        }
        return nil
    }

    // 3. aire-eclatement : somme des r^2 conservée à 0,1 % près
    private static func checkAireEclatement() -> String? {
        let sim = makeSim()
        sim.configureForCheck(blobs: [(CGPoint(x: 756, y: 491), .zero, 100, 0)])
        let before = mobileArea(sim)
        sim.burst(id: sim.blobs[0].id, power: 1)
        let after = mobileArea(sim)
        let err = relativeDiff(before, after)
        guard sim.blobs.count >= 2 && err <= 0.001 else {
            return "morceaux=\(sim.blobs.count), écart=\(String(format: "%.5f", err * 100))%"
        }
        return nil
    }

    // 4. aire-fusion : somme des r^2 conservée à 0,1 % près
    private static func checkAireFusion() -> String? {
        let sim = makeSim()
        sim.configureForCheck(blobs: [
            (CGPoint(x: 750, y: 491), CGVector(dx: 10, dy: 0), 100, 0),
            (CGPoint(x: 770, y: 491), CGVector(dx: -20, dy: 0), 35, 0),
        ])
        let before = mobileArea(sim)
        sim.mergeForCheck(first: 0, second: 1, impact: 50)
        let after = mobileArea(sim)
        let err = relativeDiff(before, after)
        guard sim.blobs.count == 1 && err <= 0.001 else {
            return "gouttes=\(sim.blobs.count), écart=\(String(format: "%.5f", err * 100))%"
        }
        return nil
    }

    // 5. flaques-stables : 60 s d'huile sans souris : 25 à 56 gouttes > 0.5 base, aucune > 1.6 base, 64 au plus
    private static func checkFlaquesStables() -> String? {
        let sim = makeSim()
        sim.melt()
        advance(sim, seconds: 2.8 + 60.0)
        let mobile = sim.blobs.filter { !$0.fixed }
        let big = mobile.filter { $0.r > 0.5 * sim.blobBase }.count
        let maxR = mobile.map(\.r).max() ?? 0
        let maxLimit = 1.6 * sim.blobBase
        let total = sim.blobs.count
        let detail = "grosses=\(big) (base=\(String(format: "%.2f", sim.blobBase))), maxR=\(String(format: "%.2f", maxR)) (seuil=\(String(format: "%.2f", maxLimit))), mobiles=\(mobile.count), total=\(total)"
        if ProcessInfo.processInfo.environment["AIQUOTAEDGE_PAUSE_LOG"] == "1",
           let data = "pause-huile : flaques-stables \(detail)\n".data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
        guard (25...56).contains(big), maxR <= maxLimit, total <= 64 else {
            return detail
        }
        return nil
    }

    // 6. aimant : bille à l'échelle près d'une flaque immobile (r <= 1.2 base) : fondue < 3 s, jig > 0
    private static func checkAimant() -> String? {
        let sim = makeSim()
        sim.spontaneousShedding = false
        let rBig = min(CGFloat(120), 1.2 * sim.blobBase)
        let scale = rBig / 120.0
        let rSmall = 8.0 * scale
        let gap = 40.0 * scale
        sim.configureForCheck(blobs: [
            (CGPoint(x: 756, y: 491), .zero, rBig, 0),
            (CGPoint(x: 756 + rBig + rSmall + gap, y: 491), .zero, rSmall, 0),
        ])
        let puddleId = sim.blobs[0].id
        var mergedAt: Double?
        let steps = Int((3.0 / dt).rounded())
        for stepIndex in 1...steps {
            sim.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
            if sim.blobs.count == 1 {
                mergedAt = Double(stepIndex) * dt
                break
            }
        }
        guard let t = mergedAt, let puddle = sim.blobs.first(where: { $0.id == puddleId }), puddle.jig > 0 else {
            return "gouttes=\(sim.blobs.count), temps=\(mergedAt.map { String(format: "%.2f", $0) } ?? "non"), jig=\(sim.blobs.first?.jig ?? 0), rBig=\(String(format: "%.2f", rBig)), rSmall=\(String(format: "%.2f", rSmall)), gap=\(String(format: "%.2f", gap))"
        }
        guard t < 3.0 else {
            return "fusion trop lente : \(String(format: "%.2f", t)) s"
        }
        return nil
    }

    // 7. nappe : deux flaques (r <= 1.2 base) qui se touchent sans vitesse : toujours deux après 10 s
    private static func checkNappe() -> String? {
        let sim = makeSim()
        sim.spontaneousShedding = false
        let r = min(CGFloat(120), 1.2 * sim.blobBase)
        let halfDist = 0.75 * r
        sim.configureForCheck(blobs: [
            (CGPoint(x: 756 - halfDist, y: 491), .zero, r, 0),
            (CGPoint(x: 756 + halfDist, y: 491), .zero, r, 0),
        ])
        advance(sim, seconds: 10.0)
        guard sim.blobs.count == 2 else {
            return "gouttes=\(sim.blobs.count) après 10 s (r=\(String(format: "%.2f", r)))"
        }
        return nil
    }

    // 8. choc : deux flaques (r <= 1.2 base) lancées l'une vers l'autre à 300 pt/s : une seule < 1 s, >= 2 billes de plus
    private static func checkChoc() -> String? {
        let sim = makeSim()
        sim.spontaneousShedding = false
        let r = min(CGFloat(100), 1.2 * sim.blobBase)
        let halfDist = r + 10
        sim.configureForCheck(blobs: [
            (CGPoint(x: 756 - halfDist, y: 491), CGVector(dx: 300, dy: 0), r, 0),
            (CGPoint(x: 756 + halfDist, y: 491), CGVector(dx: -300, dy: 0), r, 0),
        ])
        var mergedTime: Double?
        var smallCount = 0
        let steps = Int((1.0 / dt).rounded())
        for stepIndex in 1...steps {
            sim.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
            let big = sim.blobs.filter { $0.r > 50 }.count
            let small = sim.blobs.filter { $0.r <= 50 }.count
            if big == 1 {
                mergedTime = Double(stepIndex) * dt
                smallCount = small
                break
            }
        }
        guard let t = mergedTime, t < 1.0, smallCount >= 2 else {
            let big = sim.blobs.filter { $0.r > 50 }.count
            let small = sim.blobs.filter { $0.r <= 50 }.count
            return "grosses=\(big), billes=\(small), temps=\(mergedTime.map { String(format: "%.2f", $0) } ?? "non"), r=\(String(format: "%.2f", r))"
        }
        return nil
    }

    // 9. clic-eclat : burst(power: 1) sur une flaque (r <= 1.2 base) : 2 à 10 morceaux
    private static func checkClicEclat() -> String? {
        let sim = makeSim()
        let r = min(CGFloat(100), 1.2 * sim.blobBase)
        sim.configureForCheck(blobs: [(CGPoint(x: 756, y: 491), .zero, r, 0)])
        sim.burst(id: sim.blobs[0].id, power: 1)
        let n = sim.blobs.count
        guard (2...10).contains(n) else {
            return "morceaux=\(n) (r=\(String(format: "%.2f", r)))"
        }
        return nil
    }

    // 10. frappe : traversée horizontale (-150 à +150 pt) à 2200 pt/s -> éclatement ; à 1200 pt/s -> pas d'éclatement et vitesse > 50 pt/s
    private static func checkFrappe() -> String? {
        let center = CGPoint(x: 756, y: 491)
        let startX = center.x - 150
        let endX = center.x + 150

        let simFast = makeSim()
        simFast.spontaneousShedding = false
        let r = min(CGFloat(100), 1.2 * simFast.blobBase)
        simFast.configureForCheck(blobs: [(center, .zero, r, 0)])
        let fastSpeed: CGFloat = 2200
        let fastSteps = Int(ceil(Double(endX - startX) / (Double(fastSpeed) * dt)))
        for stepIndex in 0...fastSteps {
            let x = startX + fastSpeed * CGFloat(Double(stepIndex) * dt)
            simFast.step(
                dt: dt,
                mouse: CGPoint(x: x, y: center.y),
                mouseVelocity: CGVector(dx: fastSpeed, dy: 0),
                buttonDown: false
            )
        }
        guard simFast.blobs.count >= 2 else {
            return "2200 pt/s : pas d'éclatement (gouttes=\(simFast.blobs.count), r=\(String(format: "%.2f", r)))"
        }

        let simMid = makeSim()
        simMid.spontaneousShedding = false
        simMid.configureForCheck(blobs: [(center, .zero, r, 0)])
        let midSpeed: CGFloat = 1200
        let midSteps = Int(ceil(Double(endX - startX) / (Double(midSpeed) * dt)))
        for stepIndex in 0...midSteps {
            let x = startX + midSpeed * CGFloat(Double(stepIndex) * dt)
            simMid.step(
                dt: dt,
                mouse: CGPoint(x: x, y: center.y),
                mouseVelocity: CGVector(dx: midSpeed, dy: 0),
                buttonDown: false
            )
            if simMid.blobs.count != 1 {
                return "1200 pt/s : éclatement au pas \(stepIndex) (gouttes=\(simMid.blobs.count), r=\(String(format: "%.2f", r)))"
            }
        }
        let speed = hypot(simMid.blobs[0].v.dx, simMid.blobs[0].v.dy)
        guard speed > 50 else {
            return "1200 pt/s : gouttes=\(simMid.blobs.count), vitesse=\(String(format: "%.1f", speed)), r=\(String(format: "%.2f", r))"
        }
        return nil
    }

    // 11. lancer : attrape, souris à 800 pt/s, relâchement : vitesse entre 830 et 1010 pt/s
    private static func checkLancer() -> String? {
        let sim = makeSim()
        sim.spontaneousShedding = false
        let start = CGPoint(x: 756, y: 491)
        sim.configureForCheck(blobs: [(start, .zero, 80, 0)])
        guard let id = sim.pick(at: start) else {
            return "pick a renvoyé nil"
        }
        sim.grab(id: id, offset: .zero)
        let vel = CGVector(dx: 800, dy: 0)
        for stepIndex in 1...3 {
            let pos = CGPoint(x: start.x + vel.dx * CGFloat(Double(stepIndex) * dt), y: start.y)
            sim.step(dt: dt, mouse: pos, mouseVelocity: vel, buttonDown: true)
        }
        sim.release(velocity: vel)
        sim.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
        guard let b = sim.blobs.first(where: { $0.id == id }) else {
            return "goutte disparue après relâchement"
        }
        let speed = hypot(b.v.dx, b.v.dy)
        guard (830...1010).contains(speed) else {
            return "vitesse=\(String(format: "%.1f", speed)) pt/s"
        }
        return nil
    }

    // 12. poissons-libres : fonte 2,8 s puis 30 s sans souris :
    // 100 % des pas dans geometry.screenFrame, >= 25 % hors de l'huile (sdf > 0),
    // distance maximale au départ >= 25 % de la largeur de l'écran.
    private static func checkPoissonsLibres() -> String? {
        let sim = makeSim()
        sim.melt()
        let startPositions = sim.fish.map(\.home)
        advance(sim, seconds: 2.8)
        let steps = Int((30.0 / dt).rounded())
        let bounds = sim.geometry.screenFrame
        let minTravel = 0.25 * sim.geometry.screenSize.width
        var inBoundsCount = Array(repeating: 0, count: sim.fish.count)
        var outsideOilCount = Array(repeating: 0, count: sim.fish.count)
        var maxDist = Array(repeating: CGFloat(0), count: sim.fish.count)

        for _ in 0..<steps {
            sim.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
            for idx in sim.fish.indices {
                let p = sim.fish[idx].p
                if bounds.contains(p) {
                    inBoundsCount[idx] += 1
                }
                if sim.sdf(p) > 0 {
                    outsideOilCount[idx] += 1
                }
                let dist = hypot(p.x - startPositions[idx].x, p.y - startPositions[idx].y)
                if dist > maxDist[idx] {
                    maxDist[idx] = dist
                }
            }
        }

        let summary = sim.fish.indices.map { idx -> String in
            let f = sim.fish[idx]
            let inPct = Double(inBoundsCount[idx]) * 100.0 / Double(steps)
            let outPct = Double(outsideOilCount[idx]) * 100.0 / Double(steps)
            let distPct = Double(maxDist[idx]) * 100.0 / Double(sim.geometry.screenSize.width)
            return "\(f.provider.rawValue):ecran=\(String(format: "%.0f", inPct))%,horsHuile=\(String(format: "%.1f", outPct))%,dist=\(String(format: "%.0f", maxDist[idx]))pt(\(String(format: "%.1f", distPct))%)"
        }.joined(separator: " ")

        if ProcessInfo.processInfo.environment["AIQUOTAEDGE_PAUSE_LOG"] == "1",
           let data = "pause-huile : poissons-libres \(summary)\n".data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }

        let allInBounds = inBoundsCount.allSatisfy { $0 == steps }
        let allOutsideOil = outsideOilCount.allSatisfy { Double($0) / Double(steps) >= 0.25 }
        let allTraveled = maxDist.allSatisfy { $0 >= minTravel }
        guard allInBounds && allOutsideOil && allTraveled else {
            return "seuil ecran=100%, horsHuile>=25%, dist>=\(String(format: "%.0f", minTravel))pt [\(summary)]"
        }
        return nil
    }

    // 13. fuite-panique : souris immobile à 30 pt d'un poisson : distance > 110 pt après 0,5 s
    private static func checkFuitePanique() -> String? {
        let sim = makeSim()
        sim.spontaneousShedding = false
        let fishStart = CGPoint(x: 756, y: 491)
        let mousePos = CGPoint(x: 756 + 30, y: 491)
        sim.configureForCheck(
            blobs: [(fishStart, .zero, 300, 0)],
            fish: [(fishStart, .pi, 32)]
        )
        advance(sim, seconds: 0.5, mouse: mousePos, velocity: .zero, buttonDown: false)
        let dist = hypot(sim.fish[0].p.x - mousePos.x, sim.fish[0].p.y - mousePos.y)
        guard dist > 110 else {
            return "distance=\(String(format: "%.1f", dist)) pt après 0,5 s"
        }
        return nil
    }

    // 14. fuite-douce : souris immobile à 150 pt : vitesse entre 40 et 180 pt/s, distance accrue après 0,5 s
    private static func checkFuiteDouce() -> String? {
        let sim = makeSim()
        sim.spontaneousShedding = false
        let fishStart = CGPoint(x: 756, y: 491)
        let mousePos = CGPoint(x: 756 + 150, y: 491)
        sim.configureForCheck(
            blobs: [(fishStart, .zero, 350, 0)],
            fish: [(fishStart, .pi * 0.5, 32)]
        )
        advance(sim, seconds: 0.5, mouse: mousePos, velocity: .zero, buttonDown: false)
        let f = sim.fish[0]
        let dist = hypot(f.p.x - mousePos.x, f.p.y - mousePos.y)
        guard (40...180).contains(f.speed) && dist > 150 else {
            return "vitesse=\(String(format: "%.1f", f.speed)) pt/s, distance=\(String(format: "%.1f", dist)) pt"
        }
        return nil
    }

    // 15. poisson-droit (F20) : 60 s d'huile avec souris en cercle : angle brut, bornage de tilt, miroir et couverture > 0.7
    private static func checkPoissonDroit() -> String? {
        let sim = makeSim()
        sim.melt()
        advance(sim, seconds: 2.8)
        let steps = Int((60.0 / dt).rounded())
        let cx: CGFloat = 756
        let cy: CGFloat = 491
        let radius: CGFloat = 300
        let omega: CGFloat = 1.4
        let halfPi = CGFloat.pi * 0.5
        var stepsOverClamp = 0
        var maxAbsRaw: CGFloat = 0

        for stepIndex in 0..<steps {
            let t = CGFloat(Double(stepIndex) * dt)
            let ang = omega * t
            let m = CGPoint(x: cx + cos(ang) * radius, y: cy + sin(ang) * radius)
            let mv = CGVector(dx: -sin(ang) * radius * omega, dy: cos(ang) * radius * omega)
            sim.step(dt: dt, mouse: m, mouseVelocity: mv, buttonDown: false)

            var hadOverClamp = false
            for f in sim.fish {
                if f.a <= -.pi || f.a > .pi {
                    return "angle hors (-pi, pi] : \(f.a)"
                }
                let raw = f.facingLeft ? PHSimulation.wrapAngle(f.a - .pi) : f.a
                if raw <= -halfPi || raw > halfPi {
                    return "miroir incohérent : facingLeft=\(f.facingLeft), a=\(f.a), raw=\(raw)"
                }
                let expectedTilt = min(max(raw, -0.7), 0.7)
                if f.tilt != expectedTilt {
                    return "tilt=\(f.tilt), attendu=\(expectedTilt) (raw=\(raw))"
                }
                let absRaw = abs(raw)
                if absRaw > maxAbsRaw {
                    maxAbsRaw = absRaw
                }
                if absRaw > 0.7 {
                    hadOverClamp = true
                }
            }
            if hadOverClamp {
                stepsOverClamp += 1
            }
        }
        guard stepsOverClamp >= 1 else {
            return "aucun angle brut de valeur absolue > 0.7 observé sur 60 s (max=\(String(format: "%.3f", maxAbsRaw)) rad)"
        }
        return nil
    }

    // 16. reformation (F1) : 60 s d'huile puis reform() et 1,82 s : phase finished, gouttes < 0,5 pt, 5 poissons à croissance 0
    private static func checkReformation() -> String? {
        let sim = makeSim()
        sim.melt()
        advance(sim, seconds: 2.8 + 60.0)
        sim.reform()
        // 55 pas de 1/30 s = 1,833 s (plus petit multiple de dt atteignant 1,82 s, dépassement de 0,013 s).
        let steps = Int((1.82 / dt).rounded())
        for _ in 0..<steps {
            sim.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
        }
        guard sim.phase == .finished else {
            return "phase=\(sim.phase) (phaseTime=\(String(format: "%.3f", sim.phaseTime)))"
        }
        let mobileBlobs = sim.blobs.filter { !$0.fixed }
        guard !mobileBlobs.isEmpty else {
            return "aucune goutte mobile après reformation"
        }
        let maxErr = mobileBlobs
            .map { hypot($0.p.x - $0.home.x, $0.p.y - $0.home.y) }
            .max() ?? .infinity
        guard sim.fish.count == 5 else {
            return "poissons=\(sim.fish.count) (attendu 5)"
        }
        let allZeroGrow = sim.fish.allSatisfy { $0.grow == 0 }
        guard maxErr < 0.5 && allZeroGrow else {
            let maxGrow = sim.fish.map(\.grow).max() ?? 0
            return "écart max gouttes=\(String(format: "%.3f", maxErr)) pt, croissance max=\(maxGrow)"
        }
        return nil
    }

    // 17. bord-gauche : fonte au bord gauche, gouttes de départ à moins de L.colW du bord gauche
    private static func checkBordGauche() -> String? {
        let sim = makeSim(edge: .left)
        sim.melt()
        let colW = sim.geometry.layout.colW
        let badStart = sim.blobs.filter { !$0.fixed && ($0.p.x < 0 || $0.p.x >= colW) }
        guard badStart.isEmpty else {
            return "\(badStart.count) gouttes hors [0, \(String(format: "%.1f", colW))["
        }
        advance(sim, seconds: 2.8)
        guard sim.phase == .oil && (8...64).contains(sim.blobs.count) else {
            return "phase=\(sim.phase), gouttes=\(sim.blobs.count)"
        }
        return nil
    }

    // 18. determinisme : deux simulations de même graine, positions identiques au bit près à 10 s
    private static func checkDeterminisme() -> String? {
        let a = makeSim(seed: 42)
        let b = makeSim(seed: 42)
        a.melt()
        b.melt()
        advance(a, seconds: 10.0)
        advance(b, seconds: 10.0)
        guard a.blobs.count == b.blobs.count && a.fish.count == b.fish.count else {
            return "effectifs différents : blobs \(a.blobs.count)/\(b.blobs.count), fish \(a.fish.count)/\(b.fish.count)"
        }
        for (ba, bb) in zip(a.blobs, b.blobs) {
            if ba.p.x.bitPattern != bb.p.x.bitPattern || ba.p.y.bitPattern != bb.p.y.bitPattern {
                return "divergence goutte \(ba.id) : \(ba.p) vs \(bb.p)"
            }
        }
        for (fa, fb) in zip(a.fish, b.fish) {
            if fa.p.x.bitPattern != fb.p.x.bitPattern || fa.p.y.bitPattern != fb.p.y.bitPattern {
                return "divergence poisson \(fa.provider.rawValue) : \(fa.p) vs \(fb.p)"
            }
        }
        return nil
    }

    // 19. nature-morte : mode still, positions identiques entre 1 s et 10 s
    private static func checkNatureMorte() -> String? {
        let sim = makeSim(still: true)
        sim.melt()
        advance(sim, seconds: 1.0)
        let snapBlobs = sim.blobs.map(\.p)
        let snapFish = sim.fish.map(\.p)
        advance(sim, seconds: 9.0)
        guard sim.blobs.count == snapBlobs.count && sim.fish.count == snapFish.count else {
            return "effectif modifié en mode still"
        }
        for (p1, p2) in zip(snapBlobs, sim.blobs.map(\.p)) {
            if p1.x.bitPattern != p2.x.bitPattern || p1.y.bitPattern != p2.y.bitPattern {
                return "goutte déplacée en mode still : \(p1) -> \(p2)"
            }
        }
        for (p1, p2) in zip(snapFish, sim.fish.map(\.p)) {
            if p1.x.bitPattern != p2.x.bitPattern || p1.y.bitPattern != p2.y.bitPattern {
                return "poisson déplacé en mode still : \(p1) -> \(p2)"
            }
        }
        guard sim.blobs.count >= 8 && sim.fish.allSatisfy({ $0.grow == 1 }) else {
            return "état initial still invalide (gouttes=\(sim.blobs.count))"
        }
        return nil
    }

    // 20. cout-pas : moyenne d'un step avec 64 gouttes et 5 poissons < 0,5 ms (DispatchTime)
    private static func checkCoutPas() -> String? {
        let sim = makeSim()
        sim.spontaneousShedding = false
        var benchBlobs: [(p: CGPoint, v: CGVector, r: CGFloat, noMerge: Double)] = []
        var rng = PHRandom(seed: 1234)
        for idx in 0..<64 {
            let x = rng.uniform(80.0, 1432.0)
            let y = rng.uniform(80.0, 902.0)
            let r: CGFloat = idx < 14 ? rng.uniform(60.0, 100.0) : rng.uniform(6.0, 16.0)
            benchBlobs.append((CGPoint(x: x, y: y), CGVector(dx: rng.uniform(-30.0, 30.0), dy: rng.uniform(-30.0, 30.0)), r, 100))
        }
        let benchFish: [(p: CGPoint, a: CGFloat, speed: CGFloat)] = (0..<5).map { idx in
            (CGPoint(x: 300 + CGFloat(idx) * 200, y: 491), CGFloat(idx), 40)
        }
        sim.configureForCheck(blobs: benchBlobs, fish: benchFish)

        // Chauffe courte puis mesure sur 300 pas avec 64 gouttes et 5 poissons.
        for _ in 0..<10 {
            sim.step(dt: dt, mouse: CGPoint(x: 756, y: 491), mouseVelocity: CGVector(dx: 120, dy: -80), buttonDown: false)
        }
        let iterations = 300
        let t0 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            sim.step(dt: dt, mouse: CGPoint(x: 756, y: 491), mouseVelocity: CGVector(dx: 120, dy: -80), buttonDown: false)
        }
        let t1 = DispatchTime.now().uptimeNanoseconds
        let avgMs = Double(t1 - t0) / 1_000_000.0 / Double(iterations)
        guard sim.blobs.count == 64 && sim.fish.count == 5 && avgMs < 0.5 else {
            return "moyenne=\(String(format: "%.3f", avgMs)) ms (gouttes=\(sim.blobs.count), poissons=\(sim.fish.count))"
        }
        return nil
    }

    // 21. mercure : (a) fonte 2,8 s : étalement >= 45 % largeur et >= 45 % hauteur (écran habituel et 3072 x 1728 pt) ;
    // (b) puis 30 s d'huile : >= 35 gouttes mobiles, max r <= 1.6 base, couverture entre 0,22 et 0,42 ;
    // (c) huile, ancres seules + deux gouttes r = 0.9 base à touch + reach / 2 : après 1,5 s, deux ids présents et distance réduite.
    private static func checkMercure() -> String? {
        let sim = makeSim()
        let W = sim.geometry.screenSize.width
        let H = sim.geometry.screenSize.height

        // (a) Fonte en éventail sur 2,8 s (écran virtuel habituel et 3072 x 1728 pt).
        sim.melt()
        advance(sim, seconds: 2.8)
        let mobileA = sim.blobs.filter { !$0.fixed }
        let minX = mobileA.map(\.p.x).min() ?? 0
        let maxX = mobileA.map(\.p.x).max() ?? 0
        let minY = mobileA.map(\.p.y).min() ?? 0
        let maxY = mobileA.map(\.p.y).max() ?? 0
        let spanXRatio = (maxX - minX) / W
        let spanYRatio = (maxY - minY) / H

        let sim6K = makeSim(screen: CGSize(width: 3072, height: 1728))
        let W6K = sim6K.geometry.screenSize.width
        let H6K = sim6K.geometry.screenSize.height
        sim6K.melt()
        advance(sim6K, seconds: 2.8)
        let mobile6K = sim6K.blobs.filter { !$0.fixed }
        let minX6K = mobile6K.map(\.p.x).min() ?? 0
        let maxX6K = mobile6K.map(\.p.x).max() ?? 0
        let minY6K = mobile6K.map(\.p.y).min() ?? 0
        let maxY6K = mobile6K.map(\.p.y).max() ?? 0
        let spanX6K = (maxX6K - minX6K) / W6K
        let spanY6K = (maxY6K - minY6K) / H6K

        // (b) 30 s d'huile.
        advance(sim, seconds: 30.0)
        let mobileB = sim.blobs.filter { !$0.fixed }
        let countB = mobileB.count
        let maxRB = mobileB.map(\.r).max() ?? 0
        let maxLimit = 1.6 * sim.blobBase
        let coverage = mobileB.reduce(0.0) { acc, b in
            acc + Double.pi * Double(b.r * b.r)
        } / Double(W * H)

        // (c) Cohésion sans fusion de deux grosses voisines.
        let simC = makeSim()
        let rC = 0.9 * simC.blobBase
        let rSumC = 2 * rC
        let touchC = 0.9 * rSumC
        let reachC = 0.2 * rSumC + 14
        let d0 = touchC + reachC * 0.5
        simC.configureForCheck(
            blobs: [
                (CGPoint(x: 756 - d0 * 0.5, y: 491), .zero, rC, 0),
                (CGPoint(x: 756 + d0 * 0.5, y: 491), .zero, rC, 0),
            ],
            includeAnchors: true
        )
        let mobileC0 = simC.blobs.filter { !$0.fixed }
        let id1 = mobileC0[0].id
        let id2 = mobileC0[1].id
        advance(simC, seconds: 1.5)
        let b1 = simC.blobs.first(where: { $0.id == id1 })
        let b2 = simC.blobs.first(where: { $0.id == id2 })
        let d1: CGFloat? = {
            guard let p1 = b1?.p, let p2 = b2?.p else { return nil }
            return hypot(p2.x - p1.x, p2.y - p1.y)
        }()

        let d1Text = d1.map { String(format: "%.2f", $0) } ?? "absent"
        let detail = "base=\(String(format: "%.2f", sim.blobBase)) eventail(spanX=\(String(format: "%.1f", spanXRatio * 100))%,spanY=\(String(format: "%.1f", spanYRatio * 100))%) eventail6K(spanX=\(String(format: "%.1f", spanX6K * 100))%,spanY=\(String(format: "%.1f", spanY6K * 100))%) huile30s(mobiles=\(countB),maxR=\(String(format: "%.2f", maxRB))/\(String(format: "%.2f", maxLimit)),couv=\(String(format: "%.3f", coverage))) cohesion(r=\(String(format: "%.2f", rC)),d0=\(String(format: "%.2f", d0)),d1=\(d1Text))"

        if ProcessInfo.processInfo.environment["AIQUOTAEDGE_PAUSE_LOG"] == "1",
           let data = "pause-huile : mercure \(detail)\n".data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }

        guard !mobileA.isEmpty && spanXRatio >= 0.45 && spanYRatio >= 0.45
            && !mobile6K.isEmpty && spanX6K >= 0.45 && spanY6K >= 0.45 else {
            return "étalement insuffisant : \(detail)"
        }
        guard countB >= 35 && maxRB <= maxLimit && (0.22...0.42).contains(coverage) else {
            return "huile 30 s hors tolérance : \(detail)"
        }
        guard let distAfter = d1, distAfter < d0 else {
            return "cohésion en échec : \(detail)"
        }
        return nil
    }

    // 23. glitch-declencheurs :
    // (a) fonte puis 2 s : les 5 koïs ont glitchStart à 1.4 + 0.25 i (± 1e-6) ;
    // (b) 120 s d'huile sans souris : chaque koï a glitché entre 2 et 6 fois, jamais deux glitchs qui se chevauchent ;
    // (c) souris posée sur un koï : glitch lancé au même pas ; reposée 1 s après la fin : rien avant 2 s ;
    // (d) reform() : un glitch par koï, échelle 0,25 ;
    // (e) still (et sans glitch) : aucun glitch en 60 s ;
    // (f) mêmes temps de glitch pour la même graine, positions gouttes et koïs identiques à 1e-9 près avec et sans glitch.
    private static func checkGlitchDeclencheurs() -> String? {
        // (a) Fonte puis 2 s.
        let sim = makeSim(seed: 42)
        sim.melt()
        advance(sim, seconds: 2.0)
        guard sim.fish.count == 5 else {
            return "(a) poissons=\(sim.fish.count) (attendu 5)"
        }
        var meltStarts: [Double] = []
        for i in 0..<5 {
            let expected = 1.4 + 0.25 * Double(i)
            let actual = sim.fish[i].glitchStart
            meltStarts.append(actual)
            if !actual.isFinite || abs(actual - expected) > 1e-6 {
                return "(a) koï \(i) glitchStart=\(actual) (attendu \(expected))"
            }
        }

        // (b) Finir la fonte (0,8 s restant) puis 120 s d'huile sans souris.
        advance(sim, seconds: 0.8)
        let oilSteps = Int((120.0 / dt).rounded())
        var counts = [Int](repeating: 0, count: 5)
        var lastSeenStart = sim.fish.map(\.glitchStart)
        var lastSeenEnd = sim.fish.map { f -> Double in
            f.glitchStart.isFinite
                ? f.glitchStart + PHSimulation.glitchIn + f.glitchHold + PHSimulation.glitchOut
                : -.infinity
        }
        for _ in 0..<oilSteps {
            sim.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
            for i in 0..<5 {
                let s = sim.fish[i].glitchStart
                if s.isFinite && s != lastSeenStart[i] {
                    if s < lastSeenEnd[i] - 1e-9 {
                        return "(b) chevauchement koï \(i) : début \(String(format: "%.3f", s)) < fin précédente \(String(format: "%.3f", lastSeenEnd[i]))"
                    }
                    counts[i] += 1
                    lastSeenStart[i] = s
                    lastSeenEnd[i] = s + PHSimulation.glitchIn + sim.fish[i].glitchHold + PHSimulation.glitchOut
                }
            }
        }
        for i in 0..<5 {
            if !(2...6).contains(counts[i]) {
                return "(b) koï \(i) : \(counts[i]) glitchs en 120 s (attendu 2..6, tous=\(counts))"
            }
        }

        // (c) Panique devant la souris + délai de 2 s après la fin.
        let simC = makeSim(seed: 42)
        simC.spontaneousShedding = false
        simC.configureForCheck(
            blobs: [(CGPoint(x: 756, y: 491), .zero, 200, 0)],
            fish: [(CGPoint(x: 756, y: 491), 0, 40)]
        )
        simC.step(dt: dt, mouse: simC.fish[0].p, mouseVelocity: .zero, buttonDown: false)
        let panicStart = simC.fish[0].glitchStart
        guard panicStart.isFinite && abs(panicStart - simC.time) <= 1e-9 else {
            return "(c) glitch non lancé au même pas sur panique : start=\(panicStart), t=\(simC.time)"
        }
        let firstEnd = panicStart + PHSimulation.glitchIn + simC.fish[0].glitchHold + PHSimulation.glitchOut
        // Avancer sans souris jusqu'à 1 s après la fin du premier glitch.
        while simC.time < firstEnd + 1.0 - 1e-9 {
            simC.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
        }
        guard !simC.fish[0].glitchStart.isFinite && simC.fish[0].scared == 0 else {
            return "(c) état inattendu à fin+1s : start=\(simC.fish[0].glitchStart), scared=\(simC.fish[0].scared)"
        }
        // Reposer la souris 1 s après la fin : panique oui, mais aucun glitch avant 2 s.
        simC.step(dt: dt, mouse: simC.fish[0].p, mouseVelocity: .zero, buttonDown: false)
        guard simC.fish[0].scared > 0 else {
            return "(c) panique attendue à fin+1s"
        }
        guard !simC.fish[0].glitchStart.isFinite else {
            return "(c) glitch relancé trop tôt à fin+1s (start=\(simC.fish[0].glitchStart), fin=\(firstEnd))"
        }
        // Attendre que la panique retombe et qu'au moins 2 s se soient écoulées depuis firstEnd.
        while simC.time < firstEnd + 2.05 || simC.fish[0].scared > 0 || simC.fish[0].wasScared {
            simC.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
            if simC.time < firstEnd + 2.0 - 1e-9 && simC.fish[0].glitchStart.isFinite {
                return "(c) glitch inattendu avant 2 s (t=\(simC.time), start=\(simC.fish[0].glitchStart))"
            }
        }
        // Reposer la souris au-delà de 2 s : un nouveau glitch part.
        simC.step(dt: dt, mouse: simC.fish[0].p, mouseVelocity: .zero, buttonDown: false)
        guard simC.fish[0].glitchStart.isFinite && abs(simC.fish[0].glitchStart - simC.time) <= 1e-9 else {
            return "(c) glitch attendu après 2 s : start=\(simC.fish[0].glitchStart), t=\(simC.time)"
        }

        // (d) reform() : un glitch par koï, échelle 0,25.
        let simD = makeSim(seed: 42)
        simD.melt()
        advance(simD, seconds: 6.0)
        simD.reform()
        let tRef = simD.time
        let minHold = PHSimulation.glitchHoldBase * 0.25 * 0.8 - 1e-9
        let maxHold = PHSimulation.glitchHoldBase * 0.25 * 1.25 + 1e-9
        for i in 0..<5 {
            let expectedStart = tRef + 0.06 * Double(i)
            let actualStart = simD.fish[i].glitchStart
            let hold = simD.fish[i].glitchHold
            if !actualStart.isFinite || abs(actualStart - expectedStart) > 1e-6 {
                return "(d) reform koï \(i) start=\(actualStart) (attendu \(expectedStart))"
            }
            if hold < minHold || hold > maxHold {
                return "(d) reform koï \(i) hold=\(String(format: "%.3f", hold)) hors [\(String(format: "%.3f", minHold)), \(String(format: "%.3f", maxHold))]"
            }
        }

        // (e) still (et glitchesEnabled=false) : aucun glitch en 60 s.
        let simStill = makeSim(seed: 42, still: true)
        for _ in 0..<Int((60.0 / dt).rounded()) {
            simStill.step(dt: dt, mouse: simStill.fish.first?.p, mouseVelocity: .zero, buttonDown: false)
            if simStill.fish.contains(where: { $0.glitchStart.isFinite }) {
                return "(e) glitch déclenché en mode still"
            }
        }
        let simOff = makeSim(seed: 42, glitchesEnabled: false)
        simOff.melt()
        for _ in 0..<Int((60.0 / dt).rounded()) {
            simOff.step(dt: dt, mouse: simOff.fish.first?.p, mouseVelocity: .zero, buttonDown: false)
            if simOff.fish.contains(where: { $0.glitchStart.isFinite }) {
                return "(e) glitch déclenché alors que glitchesEnabled=false"
            }
        }
        simOff.reform()
        if simOff.fish.contains(where: { $0.glitchStart.isFinite }) {
            return "(e) glitch déclenché à reform() alors que glitchesEnabled=false"
        }

        // (f) Déterminisme des temps de glitch et indépendance des positions (avec et sans glitch).
        let simF1 = makeSim(seed: 42, glitchesEnabled: true)
        let simF2 = makeSim(seed: 42, glitchesEnabled: true)
        let simF3 = makeSim(seed: 42, glitchesEnabled: false)
        simF1.melt()
        simF2.melt()
        simF3.melt()
        var starts1 = [[Double]](repeating: [], count: 5)
        var starts2 = [[Double]](repeating: [], count: 5)
        var prev1 = [Double](repeating: .infinity, count: 5)
        var prev2 = [Double](repeating: .infinity, count: 5)
        for _ in 0..<Int((30.0 / dt).rounded()) {
            simF1.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
            simF2.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
            simF3.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
            for i in 0..<5 {
                let s1 = simF1.fish[i].glitchStart
                if s1.isFinite && s1 != prev1[i] {
                    starts1[i].append(s1)
                    prev1[i] = s1
                }
                let s2 = simF2.fish[i].glitchStart
                if s2.isFinite && s2 != prev2[i] {
                    starts2[i].append(s2)
                    prev2[i] = s2
                }
            }
        }
        guard starts1 == starts2 else {
            return "(f) temps de glitch non déterministes : \(starts1) vs \(starts2)"
        }
        guard simF1.blobs.count == simF3.blobs.count && simF1.fish.count == simF3.fish.count else {
            return "(f) effectifs modifiés avec/sans glitch"
        }
        for (ba, bb) in zip(simF1.blobs, simF3.blobs) {
            if abs(Double(ba.p.x - bb.p.x)) > 1e-9 || abs(Double(ba.p.y - bb.p.y)) > 1e-9 {
                return "(f) décalage goutte \(ba.id) : \(ba.p) vs \(bb.p)"
            }
        }
        for (fa, fb) in zip(simF1.fish, simF3.fish) {
            if abs(Double(fa.p.x - fb.p.x)) > 1e-9 || abs(Double(fa.p.y - fb.p.y)) > 1e-9 {
                return "(f) décalage koï \(fa.provider.rawValue) : \(fa.p) vs \(fb.p)"
            }
        }

        if ProcessInfo.processInfo.environment["AIQUOTAEDGE_PAUSE_LOG"] == "1" {
            let meltText = meltStarts.map { String(format: "%.2f", $0) }.joined(separator: ",")
            let countsText = zip(defaultProviders, counts).map { "\($0.0.rawValue)=\($0.1)" }.joined(separator: " ")
            let msg = "pause-huile : glitch-declencheurs fonte=[\(meltText)] huile120s=[\(countsText)]\n"
            if let data = msg.data(using: .utf8) {
                try? FileHandle.standardError.write(contentsOf: data)
            }
        }
        return nil
    }

    // 25. charge-depart : règles de niveau de départ sans écran (D6, F2) et AIQUOTAEDGE_PAUSE_LEVEL
    private static func checkChargeDepart() -> String? {
        let pixels6K = 6144.0 * 3456.0
        let lvlM46K = PHLoad.startLevel(
            supportsApple9: true,
            pixels: pixels6K,
            reducedMotion: false,
            lowPowerMode: false,
            thermalState: .nominal
        )
        guard lvlM46K == 0 else {
            return "M4 + 6K (21,2 M px) : niveau \(lvlM46K) (attendu 0)"
        }

        let lvlOver22M = PHLoad.startLevel(
            supportsApple9: true,
            pixels: 25_000_000.0,
            reducedMotion: false,
            lowPowerMode: false,
            thermalState: .nominal
        )
        guard lvlOver22M == 1 else {
            return "apple9 + 25 M px : niveau \(lvlOver22M) (attendu 1)"
        }

        let lvlM1 = PHLoad.startLevel(
            supportsApple9: false,
            pixels: 2560.0 * 1600.0,
            reducedMotion: false,
            lowPowerMode: false,
            thermalState: .nominal
        )
        guard lvlM1 == 1 else {
            return "non-apple9 (M1) : niveau \(lvlM1) (attendu 1)"
        }

        let lvlReduced = PHLoad.startLevel(
            supportsApple9: true,
            pixels: pixels6K,
            reducedMotion: true,
            lowPowerMode: false,
            thermalState: .nominal
        )
        let lvlLowPower = PHLoad.startLevel(
            supportsApple9: true,
            pixels: pixels6K,
            reducedMotion: false,
            lowPowerMode: true,
            thermalState: .nominal
        )
        let lvlSerious = PHLoad.startLevel(
            supportsApple9: true,
            pixels: pixels6K,
            reducedMotion: false,
            lowPowerMode: false,
            thermalState: .serious
        )
        let lvlCritical = PHLoad.startLevel(
            supportsApple9: true,
            pixels: pixels6K,
            reducedMotion: false,
            lowPowerMode: false,
            thermalState: .critical
        )
        guard lvlReduced == 4 && lvlLowPower == 4 && lvlSerious == 4 && lvlCritical == 4 else {
            return "départ niveau 4 en échec : reduced=\(lvlReduced), lowPower=\(lvlLowPower), serious=\(lvlSerious), critical=\(lvlCritical)"
        }

        guard PHLoad.forcedLevelFromEnvironment(["AIQUOTAEDGE_PAUSE_LEVEL": "2"]) == 2,
              PHLoad.forcedLevelFromEnvironment(["AIQUOTAEDGE_PAUSE_LEVEL": "0"]) == 0,
              PHLoad.forcedLevelFromEnvironment(["AIQUOTAEDGE_PAUSE_LEVEL": "9"]) == nil,
              PHLoad.forcedLevelFromEnvironment(["AIQUOTAEDGE_PAUSE_LEVEL": "abc"]) == nil,
              PHLoad.forcedLevelFromEnvironment([:]) == nil
        else {
            return "lecture AIQUOTAEDGE_PAUSE_LEVEL invalide"
        }
        return nil
    }

    // 26. charge-niveaux : montée GPU / intervalle / thermique, descente 20 s, niveau 4 définitif, échec mesure GPU
    private static func checkChargeNiveaux() -> String? {
        let stepDt = 0.1
        let expected = 1.0 / 30.0

        // (a) Montée sur moyenne GPU > 2,0 ms sur 2 s, au plus un niveau toutes les 2 s.
        let loadGPU = PHLoad(startLevel: 0, startTime: 0)
        var t = 0.0
        for _ in 0..<19 {
            loadGPU.recordGPUDurationMs(2.5, at: t)
            if let ch = loadGPU.recordFrame(now: t, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal) {
                return "(a) montée trop tôt à t=\(String(format: "%.2f", t)) s : \(ch.logLine)"
            }
            t += stepDt
        }
        // À t = 2.0 s : montée 0 -> 1.
        t = 2.0
        loadGPU.recordGPUDurationMs(2.5, at: t)
        let ch1 = loadGPU.recordFrame(now: t, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal)
        guard ch1?.from == 0 && ch1?.to == 1 && loadGPU.level == 1 else {
            return "(a) montée 0->1 attendue à 2,0 s (niveau=\(loadGPU.level))"
        }
        // Pendant les 1,9 s suivantes : pas de seconde montée.
        for k in 1...19 {
            let tk = 2.0 + Double(k) * stepDt
            loadGPU.recordGPUDurationMs(2.5, at: tk)
            if let ch = loadGPU.recordFrame(now: tk, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal) {
                return "(a) seconde montée trop tôt à t=\(String(format: "%.2f", tk)) s : \(ch.logLine)"
            }
        }
        loadGPU.recordGPUDurationMs(2.5, at: 4.0)
        let ch2 = loadGPU.recordFrame(now: 4.0, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal)
        guard ch2?.from == 1 && ch2?.to == 2 && loadGPU.level == 2 else {
            return "(a) montée 1->2 attendue à 4,0 s (niveau=\(loadGPU.level))"
        }

        // (b) Montée sur intervalle > 1,5x l'intervalle visé sur 2 s (même avec GPU bas).
        let loadSlow = PHLoad(startLevel: 0, startTime: 0)
        for k in 0...20 {
            let tk = Double(k) * stepDt
            loadSlow.recordGPUDurationMs(0.3, at: tk)
            _ = loadSlow.recordFrame(now: tk, frameInterval: expected * 1.8, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal)
        }
        guard loadSlow.level == 1 else {
            return "(b) montée cadence lente attendue (niveau=\(loadSlow.level))"
        }

        // (c) Descente après 20 s sous 0,8 ms et .nominal, jamais sous le niveau de départ (1).
        let loadCool = PHLoad(startLevel: 1, startTime: 0)
        for k in 0...20 {
            let tk = Double(k) * stepDt
            loadCool.recordGPUDurationMs(2.4, at: tk)
            _ = loadCool.recordFrame(now: tk, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal)
        }
        guard loadCool.level == 2 else {
            return "(c) précondition niveau 2 non atteinte (niveau=\(loadCool.level))"
        }
        // 19,5 s sous 0,8 ms : encore au niveau 2.
        for k in 1...195 {
            let tk = 2.0 + Double(k) * stepDt
            loadCool.recordGPUDurationMs(0.5, at: tk)
            _ = loadCool.recordFrame(now: tk, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal)
        }
        guard loadCool.level == 2 else {
            return "(c) descente trop tôt avant 20 s (niveau=\(loadCool.level))"
        }
        // Atteindre 20,1 s depuis la première mesure fraîche (t = 2,1 -> 22,1 s).
        for k in 196...205 {
            let tk = 2.0 + Double(k) * stepDt
            loadCool.recordGPUDurationMs(0.5, at: tk)
            _ = loadCool.recordFrame(now: tk, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal)
        }
        guard loadCool.level == 1 else {
            return "(c) descente 2->1 attendue après 20 s (niveau=\(loadCool.level))"
        }
        // Encore 25 s sous 0,4 ms : jamais sous le niveau de départ 1.
        for k in 1...250 {
            let tk = 22.5 + Double(k) * stepDt
            loadCool.recordGPUDurationMs(0.4, at: tk)
            _ = loadCool.recordFrame(now: tk, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal)
        }
        guard loadCool.level == 1 else {
            return "(c) descendu sous le niveau de départ 1 (niveau=\(loadCool.level))"
        }

        // (d) Thermique : .fair monte d'un cran, .serious saute au 3, .critical au 4 (définitif).
        let loadFair = PHLoad(startLevel: 0, startTime: 0)
        for k in 0...20 {
            let tk = Double(k) * stepDt
            _ = loadFair.recordFrame(now: tk, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .fair)
        }
        guard loadFair.level == 1 else {
            return "(d) .fair attendu au niveau 1 (niveau=\(loadFair.level))"
        }

        let loadTherm = PHLoad(startLevel: 0, startTime: 0)
        let chSerious = loadTherm.recordFrame(now: 0.0, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .serious)
        guard chSerious?.to == 3 && loadTherm.level == 3 else {
            return "(d) .serious attendu immédiatement au niveau 3 (niveau=\(loadTherm.level))"
        }
        let chCrit = loadTherm.recordFrame(now: 0.1, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .critical)
        guard chCrit?.to == 4 && loadTherm.level == 4 else {
            return "(d) .critical attendu immédiatement au niveau 4 (niveau=\(loadTherm.level))"
        }
        for k in 1...300 {
            let tk = 0.1 + Double(k) * stepDt
            loadTherm.recordGPUDurationMs(0.2, at: tk)
            _ = loadTherm.recordFrame(now: tk, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal)
        }
        guard loadTherm.level == 4 else {
            return "(d) niveau 4 doit rester définitif (niveau=\(loadTherm.level))"
        }

        // (e) Niveau imposé par AIQUOTAEDGE_PAUSE_LEVEL : immuable.
        let loadForced = PHLoad(startLevel: 0, forcedLevel: 1, startTime: 0)
        for k in 0...30 {
            let tk = Double(k) * stepDt
            loadForced.recordGPUDurationMs(5.0, at: tk)
            _ = loadForced.recordFrame(now: tk, frameInterval: expected * 3.0, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .critical)
        }
        guard loadForced.level == 1 else {
            return "(e) niveau imposé 1 modifié (niveau=\(loadForced.level))"
        }

        // (f) Absence totale de temps GPU : le niveau reste où il est (ni montée GPU ni descente).
        let loadNoGPU = PHLoad(startLevel: 0, startTime: 0)
        // Monter au niveau 1 via .fair puis repasser en .nominal sans aucune mesure GPU.
        for k in 0...20 {
            _ = loadNoGPU.recordFrame(now: Double(k) * stepDt, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .fair)
        }
        guard loadNoGPU.level == 1 else {
            return "(f) précondition niveau 1 non atteinte (niveau=\(loadNoGPU.level))"
        }
        for k in 1...300 {
            let tk = 2.0 + Double(k) * stepDt
            if let ch = loadNoGPU.recordFrame(now: tk, frameInterval: expected, expectedInterval: expected, stepMs: 0.1, sortMs: 0.1, thermalState: .nominal) {
                return "(f) changement sans mesure GPU : \(ch.logLine)"
            }
        }
        guard loadNoGPU.level == 1 else {
            return "(f) niveau modifié sans mesure GPU (niveau=\(loadNoGPU.level))"
        }

        return nil
    }

    // 27. plafond-fonte : countN = min(..., plafond - 10) selon le niveau (54 / 38 / 22), blobBase recalculé (couverture 36 %)
    private static func checkPlafondFonte() -> String? {
        // Panneau haut (8 services, sans sessions) pour dépasser 54 gouttes brutes à la fonte.
        let tallLayout = EdgeLayout(s: 0.9, n: 8, edge: .right, sessions: false)
        let tallGeom = PHGeometry.virtual(screen: CGSize(width: 1512, height: 982), layout: tallLayout)

        func runMelt(level: Int) -> (sim: PHSimulation, mobileAtMelt: Int) {
            let cfg = PHLoadConfig.forLevel(level)
            let sim = PHSimulation(
                geometry: tallGeom,
                providers: defaultProviders,
                seed: 42,
                still: false,
                glitchesEnabled: cfg.glitchMode != .none,
                maxBlobs: cfg.maxBlobs
            )
            sim.applyLoadSettings(
                maxBlobs: cfg.maxBlobs,
                shedCap: cfg.shedCap,
                spontaneousShedding: cfg.spontaneousShedding,
                glitchMode: cfg.glitchMode
            )
            sim.melt()
            let mobile = sim.blobs.filter { !$0.fixed }.count
            return (sim, mobile)
        }

        let r0 = runMelt(level: 0)
        let r1 = runMelt(level: 1)
        let r3 = runMelt(level: 3)

        guard r0.mobileAtMelt == 54 && r0.sim.blobs.count <= 64 else {
            return "niveau 0 : mobiles=\(r0.mobileAtMelt) (attendu 54), total=\(r0.sim.blobs.count)"
        }
        guard r1.mobileAtMelt == 38 && r1.sim.blobs.count <= 48 else {
            return "niveau 1 : mobiles=\(r1.mobileAtMelt) (attendu 38), total=\(r1.sim.blobs.count)"
        }
        guard r3.mobileAtMelt == 22 && r3.sim.blobs.count <= 32 else {
            return "niveau 3 : mobiles=\(r3.mobileAtMelt) (attendu 22), total=\(r3.sim.blobs.count)"
        }

        // Vérifie que la couverture 36 % est conservée (countN * blobBase^2 identique à 0,1 % près).
        let area0 = Double(r0.mobileAtMelt) * Double(r0.sim.blobBase * r0.sim.blobBase)
        let area1 = Double(r1.mobileAtMelt) * Double(r1.sim.blobBase * r1.sim.blobBase)
        let area3 = Double(r3.mobileAtMelt) * Double(r3.sim.blobBase * r3.sim.blobBase)
        guard r1.sim.blobBase > r0.sim.blobBase && r3.sim.blobBase > r1.sim.blobBase else {
            return "blobBase non croissant : n0=\(r0.sim.blobBase), n1=\(r1.sim.blobBase), n3=\(r3.sim.blobBase)"
        }
        guard relativeDiff(area0, area1) <= 0.001 && relativeDiff(area0, area3) <= 0.001 else {
            return "couverture 36 % non conservée : a0=\(area0), a1=\(area1), a3=\(area3)"
        }

        // Après 15 s d'huile au niveau 3 (billes spontanées coupées), le plafond de 32 gouttes tient.
        advance(r3.sim, seconds: 2.8 + 15.0)
        guard r3.sim.blobs.count <= 32 else {
            return "niveau 3 après 15 s : total=\(r3.sim.blobs.count) > 32"
        }
        return nil
    }

    // 28. plafond-montee : fusion des plus petites gouttes jusqu'au plafond à la montée + glitch par niveau
    private static func checkPlafondMontee() -> String? {
        let tallLayout = EdgeLayout(s: 0.9, n: 8, edge: .right, sessions: false)
        let tallGeom = PHGeometry.virtual(screen: CGSize(width: 1512, height: 982), layout: tallLayout)
        let sim = PHSimulation(geometry: tallGeom, providers: defaultProviders, seed: 42, still: false, maxBlobs: 64)
        sim.melt()
        advance(sim, seconds: 2.8 + 10.0)

        let beforeCount = sim.blobs.count
        guard beforeCount > 48 else {
            return "précondition niveau 0 : seulement \(beforeCount) gouttes (attendu > 48)"
        }
        let areaBefore = mobileArea(sim)
        let anchorsBefore = sim.blobs.filter(\.fixed).count

        // Montée 0 -> 1 : fusion jusqu'à 48 gouttes, aire conservée.
        let cfg1 = PHLoadConfig.forLevel(1)
        sim.applyLoadSettings(
            maxBlobs: cfg1.maxBlobs,
            shedCap: cfg1.shedCap,
            spontaneousShedding: cfg1.spontaneousShedding,
            glitchMode: cfg1.glitchMode
        )
        let areaAfter1 = mobileArea(sim)
        guard sim.blobs.count <= 48 && sim.blobs.filter(\.fixed).count == anchorsBefore else {
            return "montée niveau 1 : total=\(sim.blobs.count), ancres=\(sim.blobs.filter(\.fixed).count)"
        }
        guard relativeDiff(areaBefore, areaAfter1) <= 0.001 else {
            return "montée niveau 1 : aire non conservée (écart \(String(format: "%.4f", relativeDiff(areaBefore, areaAfter1) * 100))%)"
        }

        // Montée 1 -> 3 : fusion jusqu'à 32 gouttes, aire conservée, billes spontanées coupées.
        let cfg3 = PHLoadConfig.forLevel(3)
        sim.applyLoadSettings(
            maxBlobs: cfg3.maxBlobs,
            shedCap: cfg3.shedCap,
            spontaneousShedding: cfg3.spontaneousShedding,
            glitchMode: cfg3.glitchMode
        )
        let areaAfter3 = mobileArea(sim)
        guard sim.blobs.count <= 32 && sim.blobs.filter(\.fixed).count == anchorsBefore else {
            return "montée niveau 3 : total=\(sim.blobs.count), ancres=\(sim.blobs.filter(\.fixed).count)"
        }
        guard relativeDiff(areaBefore, areaAfter3) <= 0.001 else {
            return "montée niveau 3 : aire non conservée (écart \(String(format: "%.4f", relativeDiff(areaBefore, areaAfter3) * 100))%)"
        }

        // Niveau 3 : aucun glitch au hasard ni en panique, mais la reformation en déclenche.
        sim.clearGlitches()
        for _ in 0..<Int((40.0 / dt).rounded()) {
            sim.step(dt: dt, mouse: sim.fish.first?.p, mouseVelocity: .zero, buttonDown: false)
            if sim.blobs.count > 32 {
                return "niveau 3 : dépassement du plafond (\(sim.blobs.count) > 32)"
            }
            if sim.fish.contains(where: { $0.glitchStart.isFinite }) {
                return "niveau 3 : glitch hasard ou panique déclenché en huile"
            }
        }
        sim.reform()
        guard sim.fish.allSatisfy({ $0.glitchStart.isFinite }) else {
            return "niveau 3 : glitch de reformation non déclenché"
        }

        // Niveau 4 : aucun glitch à la fonte ni à la reformation.
        let sim4 = makeSim(seed: 42)
        let cfg4 = PHLoadConfig.forLevel(4)
        sim4.applyLoadSettings(
            maxBlobs: cfg4.maxBlobs,
            shedCap: cfg4.shedCap,
            spontaneousShedding: cfg4.spontaneousShedding,
            glitchMode: cfg4.glitchMode
        )
        sim4.melt()
        advance(sim4, seconds: 3.0)
        if sim4.fish.contains(where: { $0.glitchStart.isFinite }) {
            return "niveau 4 : glitch déclenché à la fonte"
        }
        sim4.reform()
        if sim4.fish.contains(where: { $0.glitchStart.isFinite }) {
            return "niveau 4 : glitch déclenché à la reformation"
        }

        return nil
    }
}
