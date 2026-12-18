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
                case .copilot: GogglesMark(lineWidth: lineWidth * s / 24)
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

/// Le M de Mistral : cinq rangées de carrés en dégradé (jaune en haut, rouge en bas), la rangée
/// du bas élargie d'un carré de chaque côté (l'empattement). Couleurs fixes, quel que soit le fond.
private struct BlockMMark: View {
    /// Colonnes pleines de chaque rangée, sur une grille de 7 (le corps du M occupe 1 à 5).
    private static let rows: [(cols: [Int], hex: String)] = [
        ([1, 5], "#FFD800"),
        ([1, 2, 4, 5], "#FFAF00"),
        ([1, 2, 3, 4, 5], "#FF8205"),
        ([1, 3, 5], "#FA500F"),
        ([0, 1, 2, 4, 5, 6], "#E10500")
    ]
    var body: some View {
        Canvas { ctx, size in
            let c = min(size.width, size.height) * 0.86 / 7
            let o = CGPoint(x: (size.width - c * 7) / 2, y: (size.height - c * 5) / 2)
            for (y, row) in Self.rows.enumerated() {
                var path = Path()
                for x in row.cols {
                    // Un rien plus large que la case : pas de fil clair entre deux carrés voisins.
                    path.addRect(CGRect(x: o.x + CGFloat(x) * c, y: o.y + CGFloat(y) * c, width: c + 0.5, height: c + 0.5))
                }
                ctx.fill(path, with: .color(Color(hex: row.hex)))
            }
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

/// Deux verres arrondis reliés par un pont, comme des lunettes de pilote.
private struct GogglesMark: View {
    let lineWidth: CGFloat
    var body: some View {
        Canvas { ctx, size in
            let s = size.width
            var p = Path()
            for x in [0.06, 0.54] {
                p.addRoundedRect(in: CGRect(x: s * x, y: s * 0.28, width: s * 0.40, height: s * 0.34),
                                 cornerSize: CGSize(width: s * 0.14, height: s * 0.14))
            }
            p.move(to: CGPoint(x: s * 0.46, y: s * 0.40))
            p.addLine(to: CGPoint(x: s * 0.54, y: s * 0.40))
            // deux petits yeux
            for x in [0.22, 0.70] {
                p.move(to: CGPoint(x: s * x, y: s * 0.40))
                p.addLine(to: CGPoint(x: s * x, y: s * 0.50))
                p.move(to: CGPoint(x: s * (x + 0.08), y: s * 0.40))
                p.addLine(to: CGPoint(x: s * (x + 0.08), y: s * 0.50))
            }
            // menton
            p.move(to: CGPoint(x: s * 0.24, y: s * 0.74))
            p.addQuadCurve(to: CGPoint(x: s * 0.76, y: s * 0.74), control: CGPoint(x: s * 0.50, y: s * 0.90))
            ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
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
