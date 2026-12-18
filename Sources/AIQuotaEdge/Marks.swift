import SwiftUI

/// Glyphes dessinés à la main, un par service, au trait blanc.
/// Ce sont des évocations géométriques, pas les logos officiels.
struct ProviderMark: View {
    let id: ProviderID
    var lineWidth: CGFloat = 1.8

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            ZStack {
                switch id {
                case .codex: KnotMark(lineWidth: lineWidth * s / 24)
                case .claude: BurstMark(lineWidth: lineWidth * 1.15 * s / 24)
                case .antigravity: ArchMark(lineWidth: lineWidth * s / 24)
                case .copilot: PanesMark()
                case .cursor: CubeMark(lineWidth: lineWidth * s / 24)
                case .vibe: BlockMMark()
                }
            }
            .frame(width: s, height: s)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Le M de Mistral, en blanc comme les autres logos (le dégradé va dans l'anneau) : cinq rangées
/// de carrés, la rangée du bas élargie d'un carré de chaque côté (l'empattement).
private struct BlockMMark: View {
    /// Colonnes pleines de chaque rangée, sur une grille de 7 (le corps du M occupe 1 à 5).
    private static let rows: [[Int]] = [[1, 5], [1, 2, 4, 5], [1, 2, 3, 4, 5], [1, 3, 5], [0, 1, 2, 4, 5, 6]]
    var body: some View {
        Canvas { ctx, size in
            let c = min(size.width, size.height) / 7
            let o = CGPoint(x: (size.width - c * 7) / 2, y: (size.height - c * 5) / 2)
            var path = Path()
            for (y, row) in Self.rows.enumerated() {
                for x in row {
                    // Un rien plus large que la case : pas de fil sombre entre deux carrés voisins.
                    path.addRect(CGRect(x: o.x + CGFloat(x) * c, y: o.y + CGFloat(y) * c, width: c + 0.4, height: c + 0.4))
                }
            }
            ctx.fill(path, with: .color(.white))
        }
    }
}

/// Six maillons entrelacés autour du centre.
private struct KnotMark: View {
    let lineWidth: CGFloat
    var body: some View {
        Canvas { ctx, size in
            let s = size.width
            let c = CGPoint(x: s / 2, y: s / 2)
            for k in 0..<6 {
                let a = Double(k) * .pi / 3
                var t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: a)
                let link = Path(roundedRect: CGRect(x: -s * 0.06, y: -s * 0.46, width: s * 0.22, height: s * 0.40),
                                cornerRadius: s * 0.11)
                if let p = link.cgPath.copy(using: &t) {
                    ctx.stroke(Path(p), with: .color(.white), lineWidth: lineWidth)
                }
            }
        }
    }
}

/// Étoile à douze rayons de longueurs alternées.
private struct BurstMark: View {
    let lineWidth: CGFloat
    var body: some View {
        Canvas { ctx, size in
            let s = size.width
            let c = CGPoint(x: s / 2, y: s / 2)
            let lengths: [CGFloat] = [0.46, 0.36, 0.42, 0.33, 0.45, 0.38, 0.44, 0.34, 0.41, 0.37, 0.46, 0.35]
            var p = Path()
            for (i, l) in lengths.enumerated() {
                let a = Double(i) * .pi / 6 + 0.12
                let r0 = s * 0.07, r1 = s * l
                p.move(to: CGPoint(x: c.x + cos(a) * r0, y: c.y + sin(a) * r0))
                p.addLine(to: CGPoint(x: c.x + cos(a) * r1, y: c.y + sin(a) * r1))
            }
            ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        }
    }
}

/// Arche qui s'élève sur deux pieds.
private struct ArchMark: View {
    let lineWidth: CGFloat
    var body: some View {
        Canvas { ctx, size in
            let s = size.width
            var arch = Path()
            arch.move(to: CGPoint(x: s * 0.10, y: s * 0.86))
            arch.addCurve(to: CGPoint(x: s * 0.50, y: s * 0.10),
                          control1: CGPoint(x: s * 0.26, y: s * 0.70),
                          control2: CGPoint(x: s * 0.34, y: s * 0.10))
            arch.addCurve(to: CGPoint(x: s * 0.90, y: s * 0.86),
                          control1: CGPoint(x: s * 0.66, y: s * 0.10),
                          control2: CGPoint(x: s * 0.74, y: s * 0.70))
            ctx.stroke(arch, with: .color(.white), style: StrokeStyle(lineWidth: lineWidth * 1.25, lineCap: .round, lineJoin: .round))
            // deux pieds qui s'écartent du sol
            for (x0, x1) in [(0.10, 0.02), (0.90, 0.98)] {
                var foot = Path()
                foot.move(to: CGPoint(x: s * x0, y: s * 0.86))
                foot.addLine(to: CGPoint(x: s * x1, y: s * 0.86))
                ctx.stroke(foot, with: .color(.white), style: StrokeStyle(lineWidth: lineWidth * 1.25, lineCap: .round))
            }
        }
    }
}

/// Logo Copilot 2026 (Microsoft), en blanc comme les autres (le dégradé va dans l'anneau) :
/// deux pavés arrondis et penchés, symétriques, séparés par une bande vide. Tracés du SVG de
/// Wikimedia Commons (Microsoft-copilot-2026-seeklogo.svg, logo simple versé au domaine public),
/// ramenés à un carré de côté 1.
private struct PanesMark: View {
    private enum Op { case move(CGPoint), line(CGPoint), curve(CGPoint, CGPoint, CGPoint), close }
    private static func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
    private static let shapes: [[Op]] = [
        [.move(p(0.6789, 0.2265)), .line(p(0.6689, 0.2667)), .line(p(0.5722, 0.2667)),
         .curve(p(0.4206, 0.3850), p(0.5005, 0.2667), p(0.4380, 0.3155)), .line(p(0.3331, 0.7353)),
         .line(p(0.1582, 0.7353)), .curve(p(0.0067, 0.5412), p(0.0566, 0.7353), p(-0.0180, 0.6398)),
         .line(p(0.0945, 0.1901)), .curve(p(0.2965, 0.0324), p(0.1176, 0.0974), p(0.2009, 0.0324)),
         .line(p(0.5274, 0.0324)), .curve(p(0.6789, 0.2265), p(0.6290, 0.0324), p(0.7036, 0.1279)), .close],
        [.move(p(0.3230, 0.7755)), .line(p(0.3331, 0.7353)), .line(p(0.4298, 0.7353)),
         .curve(p(0.5813, 0.6170), p(0.5015, 0.7353), p(0.5639, 0.6865)), .line(p(0.6689, 0.2667)),
         .line(p(0.8437, 0.2667)), .curve(p(0.9953, 0.4608), p(0.9453, 0.2667), p(1.0199, 0.3622)),
         .line(p(0.9075, 0.8118)), .curve(p(0.7054, 0.9696), p(0.8843, 0.9045), p(0.8010, 0.9696)),
         .line(p(0.4745, 0.9696)), .curve(p(0.3230, 0.7755), p(0.3729, 0.9696), p(0.2984, 0.8741)), .close],
    ]
    var body: some View {
        Canvas { ctx, size in
            let k = min(size.width, size.height) * 0.92
            let o = CGPoint(x: (size.width - k) / 2, y: (size.height - k) / 2)
            func m(_ q: CGPoint) -> CGPoint { CGPoint(x: o.x + q.x * k, y: o.y + q.y * k) }
            var path = Path()
            for shape in Self.shapes {
                for op in shape {
                    switch op {
                    case .move(let q): path.move(to: m(q))
                    case .line(let q): path.addLine(to: m(q))
                    case .curve(let q, let c1, let c2): path.addCurve(to: m(q), control1: m(c1), control2: m(c2))
                    case .close: path.closeSubpath()
                    }
                }
            }
            ctx.fill(path, with: .color(.white))
        }
    }
}

/// Cube vu en perspective isométrique : un hexagone et ses trois arêtes vers le centre.
private struct CubeMark: View {
    let lineWidth: CGFloat
    var body: some View {
        Canvas { ctx, size in
            let s = size.width
            let c = CGPoint(x: s / 2, y: s / 2)
            let r = s * 0.44
            let pts = (0..<6).map { k -> CGPoint in
                let a = Double(k) * .pi / 3 - .pi / 2
                return CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
            }
            var p = Path()
            p.addLines(pts + [pts[0]])
            p.closeSubpath()
            for k in [1, 3, 5] {
                p.move(to: c)
                p.addLine(to: pts[k])
            }
            ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
    }
}
