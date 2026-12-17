import AppKit
import SwiftUI

/// `AIQuotaEdge --icon <dossier>` : dessine l'icône (1024 px et déclinaisons) puis quitte.
/// Motif : la goutte d'encre collée au bord, trois anneaux et la bulle qui en sort.
@MainActor
enum AppIconRenderer {
    static func run(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for px in [16, 32, 64, 128, 256, 512, 1024] {
            let r = ImageRenderer(content: AppIconView().frame(width: 1024, height: 1024))
            r.scale = CGFloat(px) / 1024
            guard let cg = r.cgImage else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/icon_\(px).png"))
        }
        print("écrit \(dir)")
    }
}

struct AppIconView: View {
    var body: some View {
        // Gabarit macOS : forme de 824 px centrée dans 1024, coins arrondis continus.
        let shape = RoundedRectangle(cornerRadius: 186, style: .continuous)
        ZStack {
            shape
                .fill(LinearGradient(colors: [Color(hex: "#24494A"), Color(hex: "#0F1A1C")],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Canvas { ctx, _ in
                let ink = Color(.sRGB, red: 0.035, green: 0.035, blue: 0.04)
                ctx.drawLayer { l in
                    l.addFilter(.alphaThreshold(min: 0.5, color: ink))
                    l.addFilter(.blur(radius: 26))
                    l.drawLayer { g in
                        let fill = GraphicsContext.Shading.color(.black)
                        // colonne collée au bord droit, qui déborde pour se fondre dans le bord
                        g.fill(Path(roundedRect: CGRect(x: 560, y: 120, width: 400, height: 584), cornerRadius: 120), with: fill)
                        // bulle qui sort vers la gauche au niveau de l'anneau du milieu
                        g.fill(Path(roundedRect: CGRect(x: 92, y: 300, width: 560, height: 224), cornerRadius: 96), with: fill)
                    }
                }
                // anneaux : violet (Codex), saumon (Claude), dégradé (Antigravity)
                let cx: CGFloat = 692, d: CGFloat = 134, w: CGFloat = 32
                let rings: [(CGFloat, GraphicsContext.Shading, Double)] = [
                    (232, .color(Color(hex: "#A78BFA")), 0.32),
                    (412, .color(Color(hex: "#D97757")), 0.68),
                    (592, .conicGradient(Gradient(stops: Prefs.antigravityStops.enumerated().map {
                        Gradient.Stop(color: $0.element, location: 0.55 * Double($0.offset) / Double(Prefs.antigravityStops.count - 1))
                    }), center: .zero, angle: .zero), 0.55),
                ]
                for (cy, shading, frac) in rings {
                    ctx.stroke(Path(ellipseIn: CGRect(x: cx - d / 2, y: cy - d / 2, width: d, height: d)),
                               with: .color(.white.opacity(0.16)), lineWidth: w)
                    ctx.drawLayer { l in
                        l.translateBy(x: cx, y: cy)
                        l.rotate(by: .degrees(-90))
                        var a = Path()
                        a.addArc(center: .zero, radius: d / 2, startAngle: .zero, endAngle: .degrees(360 * frac), clockwise: false)
                        l.stroke(a, with: shading, style: StrokeStyle(lineWidth: w, lineCap: .round))
                    }
                }
                // contenu de la bulle : un grand chiffre et une ligne de légende
                let white = GraphicsContext.Shading.color(.white)
                ctx.fill(Path(roundedRect: CGRect(x: 164, y: 352, width: 250, height: 66), cornerRadius: 33), with: white)
                ctx.fill(Path(roundedRect: CGRect(x: 164, y: 446, width: 330, height: 30), cornerRadius: 15),
                         with: .color(.white.opacity(0.5)))
            }
            .frame(width: 824, height: 824)
            .clipShape(shape)
        }
        .frame(width: 824, height: 824)
        .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
        .frame(width: 1024, height: 1024)
    }
}
