import AppKit
import SwiftUI

/// `AIQuotaEdge --promo <sortie.mp4>` : rend la vidéo de présentation image par image
/// (vrais composants du panneau, valeurs de démonstration) et l'encode avec ffmpeg.
@MainActor
enum Promo {
    static let W: CGFloat = 1920, H: CGFloat = 1080
    static let fps = 30.0, duration = 24.0

    static let ids: [ProviderID] = [.codex, .claude, .antigravity, .copilot]
    static let L = EdgeLayout(s: 1.7, n: ids.count, edge: .right)

    // MARK: Données de démonstration

    static let now = Date()
    static func win(_ label: String, _ p: Double, hours: Double) -> QuotaWindow {
        QuotaWindow(label: label, usedPercent: p, resetsAt: now.addingTimeInterval(hours * 3600))
    }
    static let states: [ProviderID: ProviderState] = [
        .codex: .ok(Usage(short: win("5 h", 18, hours: 2.3), long: win("7 j", 42, hours: 77), plan: "Plus", measuredAt: now.addingTimeInterval(-60))),
        .claude: .ok(Usage(short: win("5 h", 64, hours: 1.2), long: win("7 j", 37, hours: 98), plan: "Max", measuredAt: now.addingTimeInterval(-60))),
        .antigravity: .ok(Usage(short: win("5 h", 23, hours: 3.4), long: win("7 j", 51, hours: 95), plan: "Gemini", measuredAt: now.addingTimeInterval(-60))),
        .copilot: .ok(Usage(short: nil, long: win("mois", 31, hours: 14 * 24), plan: "Pro", measuredAt: now.addingTimeInterval(-60))),
    ]
    static let plans: [ProviderID: String] = [.codex: "Plus", .claude: "Max", .antigravity: "Pro", .copilot: "Pro"]
    static let costs: [ProviderID: CostEstimate] = [
        .claude: CostEstimate(dollars: 212.4, since: now.addingTimeInterval(-3 * 86400), unpriced: []),
        .codex: CostEstimate(dollars: 38.7, since: now.addingTimeInterval(-3 * 86400), unpriced: []),
    ]

    // MARK: Rendu et encodage

    static func run(to output: String) async {
        let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let ffmpeg else { print("ffmpeg introuvable"); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-y", "-loglevel", "error",
                       "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(Int(W))x\(Int(H))", "-r", "\(Int(fps))", "-i", "-",
                       "-c:v", "libx264", "-preset", "slow", "-crf", "17", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
                       output]
        let pipe = Pipe()
        p.standardInput = pipe
        do { try p.run() } catch { print("ffmpeg : \(error)"); return }

        let total = Int(duration * fps)
        let bytesPerRow = Int(W) * 4
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        for f in 0..<total {
            let t = Double(f) / fps
            let r = ImageRenderer(content: PromoFrame(t: t).environment(\.colorScheme, .dark))
            r.scale = 1
            guard let img = r.cgImage,
                  let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { print("échec image \(f)"); continue }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
            if let d = ctx.data {
                pipe.fileHandleForWriting.write(Data(bytes: d, count: bytesPerRow * Int(H)))
            }
            if f % 60 == 0 { print("image \(f)/\(total)") }
        }
        try? pipe.fileHandleForWriting.close()
        p.waitUntilExit()
        print(p.terminationStatus == 0 ? "écrit \(output)" : "ffmpeg a échoué (\(p.terminationStatus))")
    }

    // MARK: Courbes

    static func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
    static func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double { clamp((t - a) / (b - a)) }
    static func easeInOut(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
    static func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
    /// Ressort amorti identique à celui de l'app (réponse, amortissement), de 0 vers 1.
    static func spring(_ dt: Double, response: Double, damping: Double) -> Double {
        guard dt > 0 else { return 0 }
        let w = 2 * Double.pi / response, wd = w * sqrt(1 - damping * damping)
        return 1 - exp(-damping * w * dt) * (cos(wd * dt) + damping * w / wd * sin(wd * dt))
    }
    static func lerp(_ a: CGFloat, _ b: CGFloat, _ x: Double) -> CGFloat { a + (b - a) * CGFloat(x) }
    static func lerp(_ a: CGPoint, _ b: CGPoint, _ x: Double) -> CGPoint { CGPoint(x: lerp(a.x, b.x, x), y: lerp(a.y, b.y, x)) }

    // MARK: Chorégraphie

    /// Position du panneau dans l'image.
    static func panelOrigin(_ t: Double) -> CGPoint {
        let slide = (1 - easeOut(ramp(t, 0.5, 1.5))) * Double(L.width + 60)
        let drag = -230 * easeInOut(ramp(t, 18.0, 19.3))
        return CGPoint(x: W - L.width + CGFloat(slide), y: (H - L.height) / 2 + 40 + CGFloat(drag))
    }

    /// Ligne suivie par la bulle (fractionnaire pendant le glissement d'une rangée à l'autre).
    static func bubbleRow(_ t: Double) -> Double {
        let moves: [(Double, Double)] = [(9.8, 0), (11.5, 3), (13.0, 2)]
        var row = 1.0
        for (start, target) in moves where t >= start {
            row += (target - row) * spring(t - start, response: 0.38, damping: 0.86)
        }
        return row
    }

    static func bubbleProgress(_ t: Double) -> Double {
        if t < 16.6 { return spring(t - 4.0, response: 0.42, damping: 0.78) }
        return max(0, 1 - easeOut(ramp(t, 16.6, 16.85)))
    }

    static func textOpacity(_ t: Double) -> Double {
        let row = bubbleRow(t)
        let between = clamp(1 - abs(row - row.rounded()) * 4)
        let open = ramp(t, 4.12, 4.36)
        let close = t < 16.6 ? 1 : 0.0
        return open * between * close
    }

    enum CursorKind { case arrow, pointing, open, closed }

    static func ring(_ i: Int, _ t: Double) -> CGPoint {
        let o = panelOrigin(t), c = L.ringCenter(i)
        return CGPoint(x: o.x + c.x, y: o.y + c.y)
    }

    static func nameTarget(row: Int, _ t: Double) -> CGPoint {
        let o = panelOrigin(t), b = L.bubble(row: Double(row), progress: 1)
        return CGPoint(x: o.x + b.minX + 15 * L.s + 48 * L.s, y: o.y + b.minY + 12 * L.s + 10 * L.s)
    }

    static func gripTarget(_ t: Double) -> CGPoint {
        let o = panelOrigin(t), c = L.ringCenter(2)
        return CGPoint(x: o.x + c.x - L.colW * 0.4, y: o.y + c.y + L.rowH * 0.5)
    }

    static func cursor(_ t: Double) -> (CGPoint, CursorKind, Double) {
        let start = CGPoint(x: 980, y: 1180)
        let keys: [(Double, CGPoint)] = [
            (3.0, start), (4.0, ring(1, t)), (9.4, ring(1, t)), (10.0, ring(0, t)), (11.0, ring(0, t)),
            (11.7, ring(3, t)), (12.5, ring(3, t)), (13.2, ring(2, t)), (13.8, ring(2, t)),
            (14.6, nameTarget(row: 2, t)), (16.3, nameTarget(row: 2, t)), (17.2, gripTarget(t)),
            (20.6, gripTarget(t)), (21.6, CGPoint(x: 1500, y: 1180)),
        ]
        var p = keys[0].1
        for k in 0..<(keys.count - 1) {
            let (t0, a) = keys[k], (t1, b) = keys[k + 1]
            if t >= t0 { p = lerp(a, b, easeInOut(ramp(t, t0, t1))) }
        }
        var kind = CursorKind.arrow
        if t >= 14.5 && t < 16.4 { kind = .pointing }
        if t >= 17.1 && t < 21.0 { kind = .open }
        if t >= 17.9 && t < 19.5 { kind = .closed }
        let alpha = ramp(t, 3.0, 3.3) * (1 - ramp(t, 21.2, 21.6))
        return (p, kind, alpha)
    }

    struct Caption { let start, end: Double; let title, sub: String }
    static let captions: [Caption] = [
        Caption(start: 0.3, end: 2.9, title: "AI Quota Edge", sub: "Tes quotas d'agents de code, collés au bord de l'écran."),
        Caption(start: 3.2, end: 6.4, title: "Survole un anneau", sub: "Fenêtre de 5 h, semaine, et l'heure de remise à zéro."),
        Caption(start: 6.6, end: 9.3, title: "Combien vaut ta semaine ?", sub: "Le coût au tarif API, calculé en local à partir de tes tokens."),
        Caption(start: 9.5, end: 13.7, title: "Tous tes agents", sub: "Codex, Claude Code, Antigravity et Copilot."),
        Caption(start: 13.9, end: 16.5, title: "Un clic sur le nom", sub: "L'app du service s'ouvre."),
        Caption(start: 16.8, end: 20.7, title: "Il gêne ?", sub: "Attrape le noir et glisse-le le long du bord."),
    ]
}

// MARK: - Une image

private struct PromoFrame: View {
    let t: Double
    typealias P = Promo

    var body: some View {
        // Rapproché sur le panneau pendant la démonstration, plus serré sur la ligne de coût.
        let base = 0.22 * P.easeInOut(P.ramp(t, 3.0, 3.9)) * (1 - P.easeInOut(P.ramp(t, 20.6, 21.3)))
        let cost = 0.2 * P.easeInOut(P.ramp(t, 6.6, 7.3)) * (1 - P.easeInOut(P.ramp(t, 8.7, 9.4)))
        let zoom = 1 + base + cost
        let o = P.panelOrigin(t)
        let rest = P.panelOrigin(3)   // position posée, avant le glisser : ancre fixe du zoom
        let b = P.L.bubble(row: 1, progress: 1)
        let anchor = UnitPoint(x: (rest.x + b.midX + 60) / P.W, y: (rest.y + b.midY) / P.H)
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Desk()
                PromoPanel(t: t).offset(x: o.x, y: o.y)
                cursorView
                ripple
            }
            .frame(width: P.W, height: P.H, alignment: .topLeading)
            .scaleEffect(zoom, anchor: anchor)
            captions
            endCard
            Text("Valeurs de démonstration")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
                .position(x: 150, y: P.H - 34)
                .opacity(1 - P.ramp(t, 20.8, 21.2))
        }
        .frame(width: P.W, height: P.H, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder private var cursorView: some View {
        let (p, kind, alpha) = P.cursor(t)
        let c: NSCursor = switch kind {
        case .arrow: .arrow
        case .pointing: .pointingHand
        case .open: .openHand
        case .closed: .closedHand
        }
        let k: CGFloat = 2.2
        let size = c.image.size
        Image(nsImage: c.image)
            .resizable()
            .interpolation(.high)
            .frame(width: size.width * k, height: size.height * k)
            .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
            .position(x: p.x - c.hotSpot.x * k + size.width * k / 2, y: p.y - c.hotSpot.y * k + size.height * k / 2)
            .opacity(alpha)
    }

    @ViewBuilder private var ripple: some View {
        let x = P.ramp(t, 15.2, 15.65)
        let p = P.nameTarget(row: 2, t)
        Circle()
            .stroke(Color(hex: "#4285F4"), lineWidth: 4)
            .frame(width: 16 + 90 * x, height: 16 + 90 * x)
            .position(p)
            .opacity(x > 0 && x < 1 ? (1 - x) * 0.9 : 0)
    }

    @ViewBuilder private var captions: some View {
        ForEach(Array(P.captions.enumerated()), id: \.offset) { i, c in
            let a = P.ramp(t, c.start, c.start + 0.35) * (1 - P.ramp(t, c.end - 0.3, c.end))
            VStack(alignment: .leading, spacing: 18) {
                Text(c.title)
                    .font(.system(size: i == 0 ? 92 : 68, weight: .bold))
                    .tracking(i == 0 ? -1.5 : -1)
                    .foregroundStyle(.white)
                Text(c.sub)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 820, alignment: .leading)
            }
            .frame(width: 900, alignment: .leading)
            .position(x: 170 + 450, y: 520 + 16 * (1 - a))
            .opacity(a)
        }
    }

    @ViewBuilder private var endCard: some View {
        let a = P.ramp(t, 21.0, 21.5)
        VStack(alignment: .leading, spacing: 22) {
            Text("AI Quota Edge")
                .font(.system(size: 104, weight: .bold))
                .tracking(-2)
                .foregroundStyle(.white)
            Text("Gratuit et open source, pour macOS 14 et plus.")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
            Text("github.com/grafikid-lab/AIQuotaEdge")
                .font(.system(size: 32, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(hex: "#D97757"))
                .padding(.top, 10)
        }
        .frame(width: 1100, alignment: .leading)
        .position(x: 170 + 550, y: 520 + 16 * (1 - a))
        .opacity(a)
    }
}

/// Fond d'écran sombre avec une fenêtre de travail estompée, pour situer le panneau.
private struct Desk: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(hex: "#1C3A3C"), Color(hex: "#0E1517"), Color(hex: "#2A4A48")],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RoundedRectangle(cornerRadius: 22)
                .fill(Color.white.opacity(0.035))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.07), lineWidth: 1.5))
                .frame(width: 1180, height: 860)
                .offset(x: 90, y: 110)
            HStack(spacing: 12) {
                ForEach(["#FF5F57", "#FEBC2E", "#28C840"], id: \.self) { c in
                    Circle().fill(Color(hex: c).opacity(0.55)).frame(width: 16, height: 16)
                }
            }
            .offset(x: 118, y: 134)
        }
        .frame(width: Promo.W, height: Promo.H, alignment: .topLeading)
    }
}

/// Le panneau, recomposé avec les composants de l'app mais piloté par le temps.
private struct PromoPanel: View {
    let t: Double
    typealias P = Promo

    var body: some View {
        let L = P.L
        let row = P.bubbleRow(t)
        let progress = P.bubbleProgress(t)
        let shown = P.ids[min(max(Int(row.rounded()), 0), P.ids.count - 1)]
        let b = L.bubble(row: row, progress: 1)
        let hover = t >= 14.5 && t < 16.4
        ZStack(alignment: .topLeading) {
            GooBackground(layout: L, bubbleRow: row, bubbleProgress: progress)

            DetailBubble(id: shown, state: P.states[shown] ?? .loading,
                         plan: P.plans[shown] ?? "",
                         detail: shown == .antigravity ? "Gemini" : nil,
                         color: shown == .antigravity ? Color(hex: "#4285F4") : Color(hex: shown.defaultColorHex),
                         cost: P.costs[shown], openName: shown.name, s: L.s,
                         openHover: hover && shown == .antigravity,
                         onOpen: {}, onOpenHover: { _ in })
                .frame(width: L.bubbleW - L.overlap, height: L.bubbleH, alignment: .topLeading)
                .offset(x: b.minX, y: b.minY)
                .opacity(P.textOpacity(t))

            ForEach(Array(P.ids.enumerated()), id: \.element) { i, id in
                let c = L.ringCenter(i)
                let pct = P.states[id]?.usage?.long?.effectivePercent ?? 0
                VStack(spacing: 7 * L.s) {
                    UsageRing(id: id, percent: pct * P.easeOut(P.ramp(t, 1.0 + Double(i) * 0.12, 2.2 + Double(i) * 0.12)),
                              available: true, style: style(id, pct / 100), layout: L)
                    Text(Fmt.percent(pct))
                        .font(.system(size: 14 * L.s, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                .frame(width: L.colW)
                .position(x: c.x, y: c.y + 13 * L.s)
            }

            Image(systemName: "gearshape")
                .font(.system(size: 19 * L.s, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .position(L.gearCenter)
        }
        .frame(width: L.width, height: L.height, alignment: .topLeading)
    }

    private func style(_ id: ProviderID, _ fraction: Double) -> AnyShapeStyle {
        if id == .antigravity {
            return AnyShapeStyle(AngularGradient(colors: Prefs.antigravityStops, center: .center,
                                                 startAngle: .degrees(0), endAngle: .degrees(360 * fraction)))
        }
        if id == .copilot {
            return AnyShapeStyle(AngularGradient(colors: Prefs.copilotStops, center: .center,
                                                 startAngle: .degrees(0), endAngle: .degrees(360 * fraction)))
        }
        return AnyShapeStyle(Color(hex: id.defaultColorHex))
    }
}
