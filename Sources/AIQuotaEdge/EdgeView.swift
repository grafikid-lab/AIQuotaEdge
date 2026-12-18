import AppKit
import SwiftUI

/// Géométrie du panneau, partagée entre le dessin et le test de survol.
/// Coordonnées locales SwiftUI (origine en haut à gauche). On calcule tout
/// comme si le panneau était collé au bord droit, puis `mx` miroite pour le bord gauche.
struct EdgeLayout {
    let s: CGFloat
    let n: Int
    let edge: DockEdge
    /// Anneau des sessions en tête de colonne.
    var sessions: Bool = false

    var isTop: Bool { edge == .top }

    var colW: CGFloat { 88 * s }
    var ringD: CGFloat { 56 * s }
    var ringStroke: CGFloat { 5 * s }
    var rowH: CGFloat { 90 * s }
    var padV: CGFloat { 14 * s }
    var lip: CGFloat { 56 * s }          // longueur de la lèvre qui longe le bord
    var lipW: CGFloat { 14 * s }
    var bubbleW: CGFloat { 258 * s }
    var bubbleH: CGFloat { 132 * s }
    var overlap: CGFloat { 34 * s }
    var bleed: CGFloat { 44 * s }        // dessin au-delà du bord de l'écran
    var goo: CGFloat { 14 * s }
    /// Marges transparentes de la fenêtre pour que l'ombre portée (rayon 18, 10 vers le bas)
    /// ne soit pas coupée : côté intérieur, haut, bas.
    var shadowSide: CGFloat { 48 * s }
    var shadowTop: CGFloat { 30 * s }
    var shadowBottom: CGFloat { 50 * s }

    /// Réglages : petite roue discrète au pied de la colonne.
    var gearRowH: CGFloat { 34 * s }
    var gearD: CGFloat { 30 * s }

    // Sessions
    var listW: CGFloat { 326 * s }
    var listRowH: CGFloat { 38 * s }
    /// Titre puis filtre par logiciel.
    var listHeaderH: CGFloat { 26 * s + 34 * s }
    var listPad: CGFloat { 16 * s }
    /// Rangée de l'anneau des sessions et filet sous elle.
    var topBlock: CGFloat { sessions ? rowH + 12 * s : 0 }

    var colTop: CGFloat { shadowTop + lip }
    var colH: CGFloat { padV * 2 + topBlock + CGFloat(max(n, 1)) * rowH + gearRowH }
    var width: CGFloat {
        if isTop {
            return max(barLen + 2 * (endMargin + lip), bubbleW + 2 * endMargin, sessions ? listW + 2 * endMargin : 0)
        }
        return max(bubbleW, sessions ? listW : 0) - overlap + colW + shadowSide
    }
    var height: CGFloat {
        if isTop { return colW + max(bubbleH, sessions ? listH(rows: topListRows) : 0) + shadowBottom }
        return colTop + colH + lip + shadowBottom
    }
    var retractDistance: CGFloat { colW - 14 * s }
    /// Déplacement du panneau rentré : vers le bord.
    var retractOffset: CGSize {
        switch edge {
        case .right: return CGSize(width: retractDistance, height: 0)
        case .left: return CGSize(width: -retractDistance, height: 0)
        case .top: return CGSize(width: 0, height: -retractDistance)
        }
    }

    // Barre du haut : anneaux en ligne sous la barre des menus, bulle et liste descendent dessous.
    // L'épaisseur de la barre est colW ; anneau et chiffre y tiennent l'un sous l'autre.
    /// Pas entre deux anneaux le long de la barre.
    var pitch: CGFloat { 80 * s }
    var gearSlot: CGFloat { 40 * s }
    /// Marge de la fenêtre aux deux bouts (ombre).
    var endMargin: CGFloat { 40 * s }
    /// Hauteur du centre des anneaux sous le bord.
    var ringY: CGFloat { 33 * s }
    /// Lignes de sessions que la liste peut montrer sous la barre.
    var topListRows: Int { 10 }
    var sessSlot: CGFloat { sessions ? pitch + 12 * s : 0 }
    var barLen: CGFloat { padV * 2 + sessSlot + CGFloat(max(n, 1)) * pitch + gearSlot }
    var barX: CGFloat { (width - barLen) / 2 }
    private func alongTop(_ row: Double) -> CGFloat { barX + padV + sessSlot + pitch * CGFloat(row) + pitch / 2 }
    /// Largeur de la case d'un anneau (cible de clic, cadre du chiffre).
    var itemW: CGFloat { isTop ? pitch : colW }

    func mx(_ x: CGFloat) -> CGFloat { edge == .right ? x : width - x }
    func mr(_ r: CGRect) -> CGRect {
        edge == .right ? r : CGRect(x: width - r.maxX, y: r.minY, width: r.width, height: r.height)
    }

    // Formes, en repère « bord droit » avant miroir.
    var colX: CGFloat { width - colW / 2 }
    var columnR: CGRect { CGRect(x: width - colW, y: colTop, width: colW + bleed, height: colH) }
    var lipR: CGRect { CGRect(x: width - lipW, y: colTop - lip, width: lipW + bleed, height: colH + lip * 2) }
    var gearCenterR: CGPoint { CGPoint(x: colX, y: colTop + colH - padV - gearRowH / 2 + 4 * s) }
    /// Centre de l'anneau des sessions : ancre de la liste et zone de survol.
    var sessCenterR: CGPoint { CGPoint(x: colX, y: colTop + padV + ringD / 2 + 4 * s) }
    var sessHitR: CGFloat { ringD / 2 + 8 * s }
    var dividerY: CGFloat { colTop + padV + rowH + 2 * s }
    /// Lignes que la liste peut montrer dans la hauteur du panneau.
    var maxListRows: Int { isTop ? topListRows : max(1, Int((height - shadowTop - shadowBottom - listHeaderH - listPad * 2) / listRowH)) }
    func listH(rows: Int) -> CGFloat { listPad * 2 + listHeaderH + CGFloat(max(rows, 1)) * listRowH }
    func listR(rows: Int, progress: Double) -> CGRect {
        let h = listH(rows: rows)
        let y = min(max(sessCenterR.y - 40 * s, shadowTop), height - h - shadowBottom)
        let w = listW * CGFloat(progress)
        let maxX = width - colW + overlap
        return CGRect(x: maxX - w, y: y, width: w, height: h)
    }
    func ringCenterR(_ i: Int) -> CGPoint {
        CGPoint(x: colX, y: colTop + padV + topBlock + rowH * CGFloat(i) + ringD / 2 + 4 * s)
    }
    func bubbleR(row: Double, progress: Double) -> CGRect {
        let cy = colTop + padV + topBlock + rowH * CGFloat(row) + ringD / 2 + 4 * s
        let y = min(max(cy - bubbleH / 2, shadowTop), height - bubbleH - shadowBottom)
        let w = bubbleW * CGFloat(progress)
        let maxX = width - colW + overlap
        return CGRect(x: maxX - w, y: y, width: w, height: bubbleH)
    }

    // Formes prêtes à dessiner : miroir pour la gauche, barre pour le haut.
    var column: CGRect {
        isTop ? CGRect(x: barX, y: -bleed, width: barLen, height: colW + bleed) : mr(columnR)
    }
    var lipRect: CGRect {
        isTop ? CGRect(x: barX - lip, y: -bleed, width: barLen + lip * 2, height: lipW + bleed) : mr(lipR)
    }
    var gearCenter: CGPoint {
        isTop ? CGPoint(x: barX + barLen - padV - gearSlot / 2, y: ringY + 1 * s)
            : CGPoint(x: mx(gearCenterR.x), y: gearCenterR.y)
    }
    /// L'anneau des sessions se dessine 13 points sous ce centre, comme dans la colonne.
    var sessCenter: CGPoint {
        isTop ? CGPoint(x: barX + padV + pitch / 2, y: ringY - 12 * s) : CGPoint(x: mx(sessCenterR.x), y: sessCenterR.y)
    }
    func list(rows: Int, progress: Double) -> CGRect {
        guard isTop else { return mr(listR(rows: rows, progress: progress)) }
        let w = listW - overlap
        let x = min(max(sessCenter.x - 44 * s, endMargin), width - endMargin - w)
        return CGRect(x: x, y: colW - overlap, width: w, height: (listH(rows: rows) + overlap) * CGFloat(progress))
    }
    func ringCenter(_ i: Int) -> CGPoint {
        if isTop { return CGPoint(x: alongTop(Double(i)), y: ringY) }
        let p = ringCenterR(i); return CGPoint(x: mx(p.x), y: p.y)
    }
    func bubble(row: Double, progress: Double) -> CGRect {
        guard isTop else { return mr(bubbleR(row: row, progress: progress)) }
        let w = bubbleW - overlap
        let x = min(max(alongTop(row) - w / 2, endMargin), width - endMargin - w)
        return CGRect(x: x, y: colW - overlap, width: w, height: (bubbleH + overlap) * CGFloat(progress))
    }
    var retractSign: CGFloat { edge == .right ? 1 : -1 }

    /// Coin haut-gauche du contenu d'une bulle ou de la liste : la forme déborde de `overlap` sur la colonne.
    func contentOrigin(_ b: CGRect) -> CGPoint {
        switch edge {
        case .right: return CGPoint(x: b.minX, y: b.minY)
        case .left: return CGPoint(x: b.minX + overlap, y: b.minY)
        case .top: return CGPoint(x: b.minX, y: b.minY + overlap)
        }
    }
    var listAnchor: UnitPoint { edge == .right ? .topTrailing : edge == .left ? .topLeading : .top }
    var bubbleAnchor: UnitPoint { edge == .right ? .trailing : edge == .left ? .leading : .top }

    var dividerCenter: CGPoint {
        isTop ? CGPoint(x: barX + padV + pitch + 6 * s, y: ringY + 1 * s) : CGPoint(x: sessCenter.x, y: dividerY)
    }
    var dividerSize: CGSize { isTop ? CGSize(width: 1, height: 36 * s) : CGSize(width: 36 * s, height: 1) }

    /// Repère du panneau rentré pour l'anneau centré en `c`, dans la bande restée visible.
    func marker(at c: CGPoint) -> CGPoint {
        isTop ? CGPoint(x: c.x, y: colW - 7 * s) : CGPoint(x: mx(width - colW + 7 * s), y: c.y + 13 * s)
    }
    var markerSize: CGSize { isTop ? CGSize(width: 18 * s, height: 3 * s) : CGSize(width: 3 * s, height: 18 * s) }

    // Survol
    /// Distance du point au bord de l'écran.
    func edgeDistance(_ p: CGPoint) -> CGFloat {
        switch edge {
        case .right: return abs(width - p.x)
        case .left: return abs(p.x)
        case .top: return abs(p.y)
        }
    }
    /// Le point est-il dans l'étendue de `r` le long du bord ?
    func alongInside(_ r: CGRect, _ p: CGPoint) -> Bool {
        isTop ? (p.x > r.minX && p.x < r.maxX) : (p.y > r.minY && p.y < r.maxY)
    }
    /// Le point est-il dans la case de l'anneau `i` ?
    func inRow(_ i: Int, _ p: CGPoint) -> Bool {
        let c = ringCenter(i)
        return isTop ? abs(p.x - c.x) < pitch / 2 : abs(p.y - (c.y + 13 * s)) < rowH / 2
    }
}

/// État d'interaction du panneau (survol, rétraction, glisser).
@MainActor
final class PanelState: ObservableObject {
    @Published var hovered: ProviderID?
    @Published var retracted = false
    @Published var openHover = false
    /// Glisser vertical en cours : la bulle reste ouverte et suit le panneau.
    @Published var dragging = false
    /// Survol de la pastille des sessions : la liste s'ouvre.
    @Published var sessionsHovered = false
    @Published var hoveredSessionRow: String?
    /// Dernière ligne survolée : le surlignage s'efface sur place au lieu de remonter en haut.
    @Published var lastSessionRow: String?
    @Published var gearHovered = false
    /// « + N autres » déplié : la liste défile, jusqu'à 20 sessions.
    @Published var sessionsExpanded = false
    /// Liste des sessions épinglée (clic sur l'anneau des sessions) : reste ouverte, panneau compris.
    @Published var sessionsPinned = UserDefaults.standard.bool(forKey: "sessionsPinned") {
        didSet { UserDefaults.standard.set(sessionsPinned, forKey: "sessionsPinned") }
    }
    /// Vrai juste après un glisser, pour que le relâchement n'ouvre pas l'app de l'anneau.
    var suppressTap = false
    var shown: ProviderID? { hovered }
}

// MARK: - Mouvement

/// Langage de mouvement : ressorts amortis façon système, retours de survol courts, sorties plus
/// rapides que les entrées. « Réduire les animations » (Accessibilité) : fondus courts, sans
/// déplacement, ni échelle, ni flou.
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static func spring(_ response: Double, _ damping: Double) -> Animation {
        reduced ? .easeOut(duration: 0.15) : .spring(response: response, dampingFraction: damping)
    }
    /// Retour de survol : immédiat, sans rebond.
    static let hover: Animation = .easeOut(duration: 0.16)
    /// Contenu qui arrive une fois la forme sortie.
    static var contentIn: Animation { reduced ? .easeOut(duration: 0.15) : .easeOut(duration: 0.26).delay(0.1) }
    static let contentOut: Animation = .easeOut(duration: 0.08)
    /// Chiffres qui changent.
    static var value: Animation { spring(0.5, 0.9) }
}

/// Le contenu se pose : léger flou qui se dissipe et échelle 0,97 vers 1, ancrée côté colonne.
private struct Settle: ViewModifier {
    let active: Bool
    let anchor: UnitPoint
    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .blur(radius: active ? 4 : 0)
            .scaleEffect(active ? 0.97 : 1, anchor: anchor)
    }
}

extension AnyTransition {
    static func settle(from anchor: UnitPoint) -> AnyTransition {
        let arrive: AnyTransition = Motion.reduced ? .opacity
            : .modifier(active: Settle(active: true, anchor: anchor), identity: Settle(active: false, anchor: anchor))
        return .asymmetric(insertion: arrive.animation(Motion.contentIn),
                           removal: .opacity.animation(Motion.contentOut))
    }
}

let panelInk = Color(.sRGB, red: 0.035, green: 0.035, blue: 0.04)
let panelInkRaised = Color(.sRGB, red: 0.10, green: 0.10, blue: 0.11)
let inkSecondary = Color(.sRGB, red: 0.62, green: 0.62, blue: 0.66)

// MARK: - Fond organique

/// Formes noires fusionnées par flou + seuil : les jonctions deviennent des congés concaves,
/// et la bulle sort de la colonne comme une goutte.
struct GooBackground: View, Animatable {
    var layout: EdgeLayout
    var bubbleRow: Double
    var bubbleProgress: Double
    var listRows: Int = 0
    var listProgress: Double = 0

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, Double> {
        get { AnimatablePair(AnimatablePair(bubbleRow, bubbleProgress), listProgress) }
        set { bubbleRow = newValue.first.first; bubbleProgress = newValue.first.second; listProgress = newValue.second }
    }

    var body: some View {
        let L = layout
        Canvas { ctx, _ in
            ctx.translateBy(x: L.edge == .left ? L.bleed : 0, y: L.isTop ? L.bleed : 0)
            ctx.addFilter(.alphaThreshold(min: 0.5, color: panelInk))
            ctx.addFilter(.blur(radius: L.goo))
            ctx.drawLayer { l in
                let fill = GraphicsContext.Shading.color(.black)
                l.fill(Path(roundedRect: L.column, cornerRadius: 30 * L.s), with: fill)
                l.fill(Path(roundedRect: L.lipRect, cornerRadius: L.lipW), with: fill)
                if L.sessions {
                    if listProgress > 0.01 {
                        let b = L.list(rows: listRows, progress: listProgress)
                        l.fill(Path(roundedRect: b, cornerRadius: min(24 * L.s, min(b.width, b.height) / 2)), with: fill)
                    }
                }
                if bubbleProgress > 0.01 {
                    let b = L.bubble(row: bubbleRow, progress: bubbleProgress)
                    l.fill(Path(roundedRect: b, cornerRadius: min(28 * L.s, min(b.width, b.height) / 2)), with: fill)
                }
            }
        }
        .frame(width: L.width + (L.isTop ? 0 : L.bleed), height: L.height + (L.isTop ? L.bleed : 0))
        .offset(x: L.edge == .left ? -L.bleed : 0, y: L.isTop ? -L.bleed : 0)
        .shadow(color: .black.opacity(0.45), radius: 18 * L.s, x: L.isTop ? 0 : -4 * L.s * L.retractSign, y: 10 * L.s)
        .allowsHitTesting(false)
    }
}

// MARK: - Anneau

struct UsageRing: View {
    let id: ProviderID
    let percent: Double?
    let available: Bool
    /// Service sans pourcentage lisible : anneau complet, de la même épaisseur que les autres,
    /// un peu estompé (actif, sans plafond connu) ; le chiffre dessous n'est pas un pourcentage.
    var unlimited = false
    let style: AnyShapeStyle
    let layout: EdgeLayout

    var body: some View {
        let L = layout
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.11), lineWidth: L.ringStroke)
            if unlimited {
                Circle()
                    .stroke(style, lineWidth: L.ringStroke)
                    .opacity(0.6)
            } else if let p = percent {
                Circle()
                    .trim(from: 0, to: max(0.012, p / 100))
                    .stroke(style, style: StrokeStyle(lineWidth: L.ringStroke, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.spring(response: 0.7, dampingFraction: 0.85), value: p)
            }
            ProviderMark(id: id, lineWidth: 1.7)
                .frame(width: L.ringD * 0.44, height: L.ringD * 0.44)
        }
        .frame(width: L.ringD - L.ringStroke, height: L.ringD - L.ringStroke)
    }
}

// MARK: - Bulle de détail

struct DetailBubble: View {
    let id: ProviderID
    let state: ProviderState
    let plan: String
    /// Précision affichée en pied de bulle (groupe de modèles suivi pour Antigravity).
    let detail: String?
    let color: Color
    let cost: CostEstimate?
    var tokens: TokenCount? = nil
    let openName: String
    let s: CGFloat
    let openHover: Bool
    let onOpen: () -> Void
    let onOpenHover: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            switch state {
            case .loading:
                HStack(alignment: .top, spacing: 0) {
                    placeholder("5 h").frame(maxWidth: .infinity, alignment: .leading)
                    placeholder("7 j").frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 9 * s)
                Text("Lecture en cours…")
                    .font(.system(size: 10 * s))
                    .foregroundStyle(inkSecondary.opacity(0.75))
                    .padding(.top, 9 * s)
            case .unavailable(let why):
                Text(why)
                    .font(.system(size: 11 * s))
                    .foregroundStyle(inkSecondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8 * s)
            case .noLimits(let why):
                // Pas de pourcentage : la consommation de la semaine prend la place des fenêtres.
                weekFigure.padding(.top, 9 * s)
                Text(why)
                    .font(.system(size: 10 * s))
                    .foregroundStyle(inkSecondary.opacity(0.85))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 7 * s)
            case .ok(let u):
                HStack(alignment: .top, spacing: 0) {
                    if let w = u.short { stat(w).frame(maxWidth: .infinity, alignment: .leading) }
                    if let w = u.long { stat(w).frame(maxWidth: .infinity, alignment: .leading) }
                }
                .padding(.top, 9 * s)
                costLine
                    .padding(.top, 9 * s)
                if let m = u.measuredAt {
                    Text(footer(m))
                        .font(.system(size: 10 * s))
                        .foregroundStyle(inkSecondary.opacity(0.75))
                        .padding(.top, 5 * s)
                }
            }
        }
        .padding(.horizontal, 19 * s)
        .padding(.vertical, 15 * s)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 6 * s) {
            Button(action: onOpen) {
                HStack(alignment: .firstTextBaseline, spacing: 5 * s) {
                    Text(id.name)
                        .font(.system(size: 13.5 * s, weight: .semibold))
                        .foregroundStyle(.white)
                        .underline(openHover, color: color.opacity(0.7))
                        .fixedSize()
                        .layoutPriority(1)
                    if !plan.isEmpty {
                        Text(plan)
                            .font(.system(size: 11 * s, weight: .medium))
                            .foregroundStyle(inkSecondary)
                            .lineLimit(1)
                    }
                    Image(systemName: openHover ? "arrow.up.forward.app.fill" : "arrow.up.forward.app")
                        .font(.system(size: 11 * s, weight: .semibold))
                        .foregroundStyle(color)
                        .contentTransition(.symbolEffect(.replace))
                        .offset(x: openHover && !Motion.reduced ? 1.5 * s : 0, y: openHover && !Motion.reduced ? -1.5 * s : 0)
                        .animation(Motion.spring(0.28, 0.8), value: openHover)
                        .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in
                onOpenHover(inside)
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            .onDisappear {
                // La bulle peut se fermer sous le pointeur : rendre le curseur normal.
                if openHover { NSCursor.pop(); onOpenHover(false) }
            }
            .help("Ouvrir \(openName)")
            .accessibilityLabel("Ouvrir \(openName)")
            Spacer(minLength: 4 * s)
        }
        .frame(height: 20 * s)
    }

    private func stat(_ w: QuotaWindow) -> some View {
        VStack(alignment: .leading, spacing: 1 * s) {
            Text(Fmt.percent(w.effectivePercent))
                .font(.system(size: 20 * s, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .tracking(-0.3 * s)
            Text(caption(w))
                .font(.system(size: 10 * s, weight: .medium))
                .foregroundStyle(inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    /// Période du coût : la semaine du forfait quand sa fenêtre hebdomadaire est connue,
    /// sinon les 7 derniers jours (même règle que UsageStore.weekStart).
    private var period: String {
        if let w = state.usage?.long, w.resetsAt != nil, !w.isExpired { return "cette semaine" }
        return "sur 7 jours"
    }

    /// Paiement à l'usage : le coût affiché est facturé, ce n'est plus un équivalent.
    private var billed: Bool {
        guard case .noLimits = state else { return false }
        return id == .claude || id == .codex
    }

    /// Chiffre principal d'un service sans pourcentage : coût, sinon tokens.
    @ViewBuilder private var weekFigure: some View {
        VStack(alignment: .leading, spacing: 1 * s) {
            if let c = cost, c.dollars > 0 || c.unpriced.isEmpty {
                Text("≈ \(Fmt.dollars(c.dollars))")
                    .font(.system(size: 20 * s, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                Text(period + (c.unpriced.isEmpty ? "" : ", partiel"))
            } else if let t = tokens {
                Text("\(Fmt.tokens(t.tokens)) tokens")
                    .font(.system(size: 20 * s, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                Text(period + ", tarif non public")
            } else {
                Text("—")
                    .font(.system(size: 20 * s, weight: .semibold))
                    .foregroundStyle(inkSecondary.opacity(0.5))
                Text(id.hasCostEstimate ? "coût en calcul…" : "consommation non lisible")
            }
        }
        .font(.system(size: 10 * s, weight: .medium))
        .foregroundStyle(inkSecondary)
        .help(tokens != nil && cost == nil
              ? "Tokens notés par \(id.name) dans ses sessions des 7 derniers jours. Le modèle peut varier : pas de tarif fiable pour un coût."
              : costHelp)
    }

    @ViewBuilder private var costLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5 * s) {
            if let c = cost, c.unpriced.isEmpty || c.dollars > 0 {
                Text("≈ \(Fmt.dollars(c.dollars))")
                    .font(.system(size: 13 * s, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                Text(period + (c.unpriced.isEmpty ? "" : ", partiel"))
                    .font(.system(size: 10 * s, weight: .medium))
                    .foregroundStyle(inkSecondary)
            } else {
                Text(cost == nil ? costUnavailable : "Coût : tarif inconnu")
                    .font(.system(size: 10 * s, weight: .medium))
                    .foregroundStyle(inkSecondary)
            }
        }
        .lineLimit(1)
        .help(costHelp)
    }

    private var costUnavailable: String {
        id.hasCostEstimate ? "Coût en calcul…" : "Coût non disponible"
    }

    private var costHelp: String {
        guard let c = cost else {
            return id.hasCostEstimate
                ? "Estimation à partir des tokens enregistrés localement."
                : "\(id.name) ne garde pas de compteur de tokens lisible sur ce Mac : pas d'estimation possible."
        }
        var t = billed
            ? "Coût au tarif API public des tokens depuis le \(Fmt.resetMoment(c.since)) : c'est ce que ta clé API facture."
            : "Équivalent API : tokens depuis le \(Fmt.resetMoment(c.since)), au tarif API public. Le forfait ne facture pas ce montant."
        if !c.unpriced.isEmpty { t += " Non comptés (tarif inconnu) : \(c.unpriced.sorted().joined(separator: ", "))." }
        return t
    }

    private func placeholder(_ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1 * s) {
            Text("—")
                .font(.system(size: 20 * s, weight: .semibold))
                .foregroundStyle(inkSecondary.opacity(0.5))
            Text(label)
                .font(.system(size: 10 * s, weight: .medium))
                .foregroundStyle(inkSecondary)
        }
    }

    private func footer(_ m: Date) -> String {
        if let d = detail { return "\(d) · mesuré \(Fmt.age(of: m))" }
        return "Mesuré \(Fmt.age(of: m))"
    }

    private func caption(_ w: QuotaWindow) -> String {
        guard let r = w.resetsAt else { return w.label }
        if w.isExpired { return "\(w.label) · remis à zéro" }
        return "\(w.label) · \(Fmt.countdown(to: r))"
    }
}

// MARK: - Panneau complet

struct EdgeView: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var store: UsageStore
    @ObservedObject var panel: PanelState
    @ObservedObject var sessions: SessionStore = .shared
    let openSettings: () -> Void

    var body: some View {
        let ids = prefs.activeProviders
        let L = EdgeLayout(s: prefs.scale, n: ids.count, edge: prefs.edge, sessions: prefs.showSessions)
        let shownIndex = panel.shown.flatMap { ids.firstIndex(of: $0) }
        let progress: Double = (shownIndex != nil && !panel.retracted) ? 1 : 0
        // Liste épinglée : elle reste ouverte, la bulle d'un anneau survolé passe par-dessus.
        let listOpen = L.sessions && (panel.sessionsHovered || panel.sessionsPinned) && !panel.retracted
        let listRows = SessionList.layout(sessions.sessions, maxRows: L.maxListRows, pinned: prefs.pinnedSessions,
                                          expanded: panel.sessionsExpanded).visibleRows
        // Barre du haut rentrée : seul son pied reste visible, là où sont les chiffres ; on ne garde que les repères.
        let hideContent = L.isTop && panel.retracted

        ZStack(alignment: .topLeading) {
            GooBackground(layout: L, bubbleRow: Double(shownIndex ?? lastRow(ids)), bubbleProgress: progress,
                          listRows: listRows, listProgress: listOpen ? 1 : 0)
                .animation(Motion.spring(0.42, 0.8), value: progress)
                .animation(Motion.spring(0.38, 0.88), value: shownIndex)
                .animation(Motion.spring(0.42, 0.82), value: listOpen)

            // Liste des sessions
            if listOpen {
                let b = L.list(rows: listRows, progress: 1)
                SessionList(sessions: sessions.sessions, all: sessions.all, hidden: prefs.hiddenHosts,
                            pinned: panel.sessionsPinned,
                            onToggleHost: { prefs.setHost($0.id, visible: prefs.hiddenHosts.contains($0.id)) },
                            onUnpin: { panel.sessionsPinned = false; panel.sessionsHovered = false; panel.sessionsExpanded = false },
                            pinnedIDs: prefs.pinnedSessions, expanded: panel.sessionsExpanded,
                            onPin: { prefs.togglePin($0.id) },
                            onToggleExpanded: { panel.sessionsExpanded.toggle() },
                            maxRows: L.maxListRows, hideNames: prefs.hideSessionNames,
                            s: L.s, onOpen: { sessions.open($0) }, hoveredRow: panel.hoveredSessionRow,
                            highlightRow: panel.lastSessionRow,
                            onRowHover: {
                                panel.hoveredSessionRow = $0
                                if let r = $0 { panel.lastSessionRow = r }
                                panel.openHover = $0 != nil
                            })
                    .frame(width: L.listW - L.overlap, height: L.listH(rows: listRows), alignment: .topLeading)
                    .offset(x: L.contentOrigin(b).x, y: L.contentOrigin(b).y)
                    .transition(.settle(from: L.listAnchor))
            }

            // Sessions : anneau en tête de colonne, filet avant les services
            if L.sessions {
                SessionRingMark(sessions: sessions.sessions, layout: L)
                    .contentShape(Rectangle())
                    .onTapGesture { panel.sessionsPinned.toggle() }
                    .help(panel.sessionsPinned ? "Désépingler la liste" : "Épingler la liste ouverte")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(panel.sessionsPinned ? "Désépingle la liste des sessions" : "Garde la liste des sessions ouverte")
                    .position(x: L.sessCenter.x, y: L.sessCenter.y + 13 * L.s)
                    .opacity(hideContent ? 0 : 1)
                Rectangle().fill(Color.white.opacity(0.09))
                    .frame(width: L.dividerSize.width, height: L.dividerSize.height)
                    .position(L.dividerCenter)
                    .opacity(hideContent ? 0 : 1)
            }

            // Bulle
            if let i = shownIndex, let id = panel.shown {
                let b = L.bubble(row: Double(i), progress: 1)
                DetailBubble(id: id, state: store.state(id),
                             plan: store.plan(id),
                             detail: id == .antigravity ? store.state(id).usage?.plan : nil,
                             color: prefs.color(id),
                             cost: store.costs[id], tokens: store.tokens[id], openName: prefs.openTargetName(id), s: L.s,
                             openHover: panel.openHover,
                             onOpen: { prefs.open(id) },
                             onOpenHover: { panel.openHover = $0 })
                    .frame(width: L.bubbleW - L.overlap, height: L.bubbleH, alignment: .topLeading)
                    // Au-dessus de la liste épinglée : carte opaque qui la masque proprement.
                    .background {
                        if listOpen {
                            // Coins arrondis côté opposé au bord, bord droit collé à la colonne.
                            let r = 18 * L.s
                            UnevenRoundedRectangle(cornerRadii: .init(
                                topLeading: L.edge == .left ? 0 : L.isTop ? 0 : r, bottomLeading: L.edge == .left ? 0 : r,
                                bottomTrailing: L.edge == .right ? 0 : r, topTrailing: L.edge == .left ? r : 0),
                                style: .continuous)
                                .fill(panelInk)
                                .shadow(color: .black.opacity(0.45), radius: 14 * L.s, x: 0, y: 6 * L.s)
                                .padding(L.edge == .right ? .trailing : L.edge == .left ? .leading : .top, -L.overlap)
                        }
                    }
                    .offset(x: L.contentOrigin(b).x, y: L.contentOrigin(b).y)
                    .transition(.settle(from: L.bubbleAnchor))
                    .id(id)
            }

            // Anneaux
            ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                let c = L.ringCenter(i)
                let st = store.state(id)
                let pct = store.ringPercent(id)
                // Survol : l'anneau visé grossit à peine, les autres s'effacent un peu (mise au point).
                let focused = panel.hovered == id && !panel.retracted
                let dimmed = panel.hovered != nil && !focused && !panel.retracted
                VStack(spacing: 7 * L.s) {
                    UsageRing(id: id, percent: pct, available: st.usage != nil || st.isNoLimits, unlimited: st.isNoLimits,
                              style: prefs.ringStyle(id, fraction: st.isNoLimits ? 1 : (pct ?? 0) / 100), layout: L)
                        .scaleEffect(focused && !Motion.reduced ? 1.06 : 1)
                    Text(label(st, pct, id))
                        .font(.system(size: (st.isNoLimits ? 12 : 14) * L.s, weight: .semibold).monospacedDigit())
                        .foregroundStyle(st.usage != nil ? Color.white : st.isNoLimits ? Color.white.opacity(0.8) : inkSecondary)
                        .contentTransition(.numericText(value: pct ?? 0))
                        .animation(Motion.value, value: pct)
                }
                .opacity(hideContent ? 0 : dimmed ? 0.62 : 1)
                .animation(Motion.spring(0.3, 0.86), value: panel.hovered)
                .frame(width: L.itemW)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !panel.suppressTap else { return }
                    prefs.open(id)
                }
                .position(x: c.x, y: c.y + 13 * L.s)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(st.isNoLimits ? "\(id.name) : \(label(st, pct, id)) sur la semaine, sans limite lisible"
                                    : "\(id.name) : \(label(st, pct, id)) utilisés")
                .accessibilityHint("Ouvre \(prefs.openTargetName(id))")
                .accessibilityAddTraits(.isButton)
            }

            // Réglages : petite roue au pied de la colonne, discrète
            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13 * L.s, weight: .medium))
                    .foregroundStyle(.white.opacity(panel.gearHovered ? 0.85 : 0.42))
                    .frame(width: L.gearD, height: L.gearD)
                    .background(Circle().fill(Color.white.opacity(panel.gearHovered ? 0.07 : 0)))
                    .contentShape(Circle())
                    .animation(Motion.hover, value: panel.gearHovered)
            }
            .buttonStyle(GearStyle())
            .onHover { panel.gearHovered = $0 }
            .position(L.gearCenter)
            .opacity(hideContent ? 0 : 1)
            .help("Réglages")
            .accessibilityLabel("Réglages")

            // Repères visibles quand le panneau est rentré
            ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                Capsule()
                    .fill(prefs.ringStyle(id, fraction: 1))
                    .frame(width: L.markerSize.width, height: L.markerSize.height)
                    .position(L.marker(at: L.ringCenter(i)))
                    .opacity(panel.retracted ? 1 : 0)
                    .animation(Motion.hover.delay(panel.retracted ? 0.18 : 0), value: panel.retracted)
            }
            // Panneau rentré : repère orange tant qu'une session t'attend
            if L.sessions {
                Capsule()
                    .fill(SessionInk.waiting)
                    .frame(width: L.markerSize.width, height: L.markerSize.height)
                    .position(L.marker(at: L.sessCenter))
                    .opacity(panel.retracted && !sessions.waiting.isEmpty ? 1 : 0)
            }
        }
        .frame(width: L.width, height: L.height, alignment: .topLeading)
        .offset(panel.retracted ? L.retractOffset : .zero)
        .animation(Motion.spring(0.45, 0.88), value: panel.retracted)
        .environment(\.colorScheme, .dark)
    }

    private func lastRow(_ ids: [ProviderID]) -> Int { max(0, ids.count / 2) }

    private func label(_ st: ProviderState, _ pct: Double?, _ id: ProviderID) -> String {
        switch st {
        case .loading: return "…"
        case .unavailable: return "—"
        case .noLimits:
            // Sous l'anneau : la consommation de la semaine, coût sinon tokens.
            if let c = store.costs[id], c.dollars > 0 { return "≈" + Fmt.compactDollars(c.dollars) }
            if let t = store.tokens[id] { return Fmt.tokens(t.tokens) }
            return "—"
        case .ok: return pct.map(Fmt.percent) ?? "—"
        }
    }
}

private struct GearStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(Color.white.opacity(configuration.isPressed ? 0.12 : 0)))
            .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.92 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
