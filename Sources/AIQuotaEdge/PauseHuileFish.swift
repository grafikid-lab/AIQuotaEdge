import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

/// Image pré-rendue d'une gommette et son rectangle en points autour de son centre.
struct PHFishSprite {
    let image: CGImage
    let rect: CGRect
}

/// Ressources pré-rendues d'un service pour la transition gommette / koï (une fois par pause).
struct PHFishParts {
    let provider: ProviderID
    let ringD: CGFloat
    let hasPercent: Bool
    let medallion: PHFishSprite
}

/// Rendu en Core Graphics de la gommette (anneau du panneau) et composition pour les états figés.
/// Les corps des koïs sont dessinés directement dans la passe Metal (phase C2).
@MainActor
enum PHFishPainter {
    private static let renderScale: CGFloat = 2.0
    private static let sRGB: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Génère une fois par service la gommette (anneau du panneau) à 2 pixels par point.
    /// Rend nil (et écrit une erreur sur stderr) si le contexte bitmap échoue, sans jamais arrêter l'app.
    static func parts(
        for id: ProviderID,
        color: Color,
        gradient: Bool,
        percent: Double?,
        available: Bool,
        layout: EdgeLayout
    ) -> PHFishParts? {
        let useGradient = (id == .antigravity && gradient)
        guard let medallionSprite = makeMedallion(
            id: id,
            color: color,
            gradient: useGradient,
            percent: percent,
            available: available,
            layout: layout
        ) else {
            return nil
        }

        return PHFishParts(
            provider: id,
            ringD: layout.ringD,
            hasPercent: percent != nil,
            medallion: medallionSprite
        )
    }

    /// Compose la gommette d'un poisson dans un contexte Core Graphics en repère haut-gauche (+y vers le bas).
    static func draw(_ fish: PHFish, parts: PHFishParts, hasKoi: Bool = true, in ctx: CGContext) {
        let g = fish.grow
        let alpha: CGFloat = hasKoi ? max(0, 1 - g) * (parts.hasPercent ? 1.0 : 0.5) : 1.0
        guard alpha > 0.001 else { return }

        let ms = 1 - 0.3 * g
        let mr = parts.medallion.rect
        let dest = CGRect(
            x: fish.p.x + mr.minX * ms,
            y: fish.p.y + mr.minY * ms,
            width: mr.width * ms,
            height: mr.height * ms
        )
        ctx.saveGState()
        ctx.setAlpha(alpha)
        drawTopDown(parts.medallion.image, in: dest, ctx: ctx)
        ctx.restoreGState()
    }

    // MARK: Rendu de la gommette

    /// Dessine une image CGImage (ligne 0 = haut) à l'endroit dans un contexte inversé (+y vers le bas).
    static func drawTopDown(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        ctx.restoreGState()
    }

    private static func makeSprite(rect: CGRect, draw: (CGContext) -> Void) -> PHFishSprite? {
        let pxW = max(1, Int(ceil(rect.width * renderScale)))
        let pxH = max(1, Int(ceil(rect.height * renderScale)))
        let alignedRect = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: CGFloat(pxW) / renderScale,
            height: CGFloat(pxH) / renderScale
        )
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            PauseHuile.logError("contexte bitmap de la gommette impossible (\(pxW)x\(pxH))")
            return nil
        }
        ctx.scaleBy(x: renderScale, y: renderScale)
        ctx.translateBy(x: 0, y: alignedRect.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -alignedRect.minX, y: -alignedRect.minY)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        draw(ctx)

        guard let image = ctx.makeImage() else {
            PauseHuile.logError("image bitmap de la gommette impossible (\(pxW)x\(pxH))")
            return nil
        }
        return PHFishSprite(image: image, rect: alignedRect)
    }

    private static func makeMedallion(
        id: ProviderID,
        color: Color,
        gradient: Bool,
        percent: Double?,
        available: Bool,
        layout: EdgeLayout
    ) -> PHFishSprite? {
        let size = ceil(layout.ringD + 4)
        let fraction = (percent ?? 0) / 100.0
        let style: AnyShapeStyle
        if id == .antigravity && gradient {
            style = AnyShapeStyle(AngularGradient(
                colors: Prefs.antigravityStops,
                center: .center,
                startAngle: .degrees(0),
                endAngle: .degrees(360 * max(fraction, 0.05))
            ))
        } else {
            style = AnyShapeStyle(color)
        }

        let view = ZStack {
            Circle()
                .fill(panelInk)
                .frame(width: layout.ringD + 2, height: layout.ringD + 2)
            UsageRing(id: id, percent: percent, available: available, style: style, layout: layout)
        }
        .frame(width: size, height: size)
        .transaction { $0.animation = nil }
        .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: view)
        renderer.scale = renderScale
        let rect = CGRect(x: -size * 0.5, y: -size * 0.5, width: size, height: size)
        if let cg = renderer.cgImage {
            return PHFishSprite(image: cg, rect: rect)
        }
        // Repli de secours si ImageRenderer renvoie nil.
        return makeSprite(rect: rect) { ctx in
            let r = layout.ringD * 0.5 + 1
            ctx.setFillColor(cgColor((0.035, 0.035, 0.04), alpha: 1))
            ctx.fillEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        }
    }

    private static func cgColor(_ rgb: (CGFloat, CGFloat, CGFloat), alpha: CGFloat) -> CGColor {
        CGColor(colorSpace: sRGB, components: [rgb.0, rgb.1, rgb.2, alpha])
            ?? CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: alpha)
    }
}

// MARK: - Calque de la gommette au-dessus de la vue Metal

/// Calque Core Animation réduit à la seule gommette (toujours droite, centrée sur f.p).
/// S'efface quand le koï se forme et revient pendant la reformation (reste visible si l'image du koï manque).
@MainActor
final class PHFishLayer {
    let provider: ProviderID
    let layer = CALayer()

    private let parts: PHFishParts
    private let hasKoi: Bool
    private let medallionLayer = CALayer()

    init(parts: PHFishParts, hasKoi: Bool = true) {
        self.provider = parts.provider
        self.parts = parts
        self.hasKoi = hasKoi

        layer.bounds = .zero
        layer.anchorPoint = .zero
        layer.position = .zero
        layer.masksToBounds = false

        medallionLayer.bounds = CGRect(origin: .zero, size: parts.medallion.rect.size)
        medallionLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        medallionLayer.contents = parts.medallion.image
        medallionLayer.contentsScale = 2.0
        medallionLayer.contentsGravity = .resize
        layer.addSublayer(medallionLayer)
    }

    /// Met à jour position, échelle et opacité de la gommette sans animation implicite Core Animation.
    func update(_ fish: PHFish) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let g = fish.grow
        let alpha: CGFloat = hasKoi ? max(0, 1 - g) * (parts.hasPercent ? 1.0 : 0.5) : 1.0
        if alpha <= 0.001 {
            medallionLayer.isHidden = true
            return
        }

        let ms = 1 - 0.3 * g
        medallionLayer.isHidden = false
        medallionLayer.opacity = Float(alpha)
        medallionLayer.position = fish.p
        medallionLayer.transform = CATransform3DMakeScale(ms, ms, 1)
    }
}
