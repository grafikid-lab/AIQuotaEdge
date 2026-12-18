import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

/// Image pré-rendue d'une pièce du poisson et son rectangle en points autour de son pivot.
struct PHFishSprite {
    let image: CGImage
    let rect: CGRect
}

/// Jeu complet d'images pré-rendues pour un poisson kawaii (un jeu par service et par pause).
struct PHFishParts {
    let provider: ProviderID
    let ringD: CGFloat
    let len: CGFloat
    let height: CGFloat
    let haloColor: CGColor
    let bodyEllipseRect: CGRect

    let tail: PHFishSprite
    let tailPivot: CGPoint

    let body: PHFishSprite

    let fin: PHFishSprite
    let finPivot: CGPoint

    let eyeOpen: PHFishSprite
    let eyeBlink: PHFishSprite
    let eyeScared: PHFishSprite

    let mouthSmile: PHFishSprite
    let mouthScared: PHFishSprite

    let medallion: PHFishSprite
}

/// Dessin en Core Graphics des pièces des poissons kawaii et composition pour les états figés.
@MainActor
enum PHFishPainter {
    private static let renderScale: CGFloat = 2.0
    private static let sRGB: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Génère une fois par service toutes les images à 2 pixels par point.
    /// Rend nil (et écrit une erreur sur stderr) si le contexte bitmap échoue, sans jamais arrêter l'app.
    static func parts(
        for id: ProviderID,
        color: Color,
        gradient: Bool,
        percent: Double?,
        available: Bool,
        layout: EdgeLayout
    ) -> PHFishParts? {
        let D = layout.ringD
        let len = 1.8 * D
        let h = 1.15 * D
        let useGradient = (id == .antigravity && gradient)

        let base = sRGBComponents(of: color)
        let dark = mix(base, toward: (0, 0, 0), factor: 0.35)
        let light = mix(base, toward: (1, 1, 1), factor: 0.45)

        let agyBlue: (CGFloat, CGFloat, CGFloat) = (66.0 / 255.0, 133.0 / 255.0, 244.0 / 255.0)
        let haloRGB = useGradient ? agyBlue : base
        let irisRGB = useGradient ? agyBlue : mix(base, toward: (0, 0, 0), factor: 0.10)

        let darkColor = cgColor(dark, alpha: 1)
        let baseColor = cgColor(base, alpha: 1)
        let lightColor = cgColor(light, alpha: 1)
        let haloColor = cgColor(haloRGB, alpha: 1)
        let irisColor = cgColor(irisRGB, alpha: 0.55)
        let featureColor = cgColor((26.0 / 255.0, 18.0 / 255.0, 32.0 / 255.0), alpha: 1) // #1A1220
        let cheekColor = cgColor((1.0, 110.0 / 255.0, 150.0 / 255.0), alpha: 0.45)
        let highlightColor = cgColor((1, 1, 1), alpha: 0.28)
        let whiteColor = cgColor((1, 1, 1), alpha: 1)

        // 1. Queue en éventail, pivot (-0.36 len, 0).
        let tailPivot = CGPoint(x: -0.36 * len, y: 0)
        let tailRect = CGRect(
            x: -0.2 * len - 10,
            y: -0.36 * h - 10,
            width: 0.2 * len + 26,
            height: 0.72 * h + 20
        )
        let tailSprite = makeSprite(rect: tailRect) { ctx in
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 6, y: 0))
            path.addQuadCurve(to: CGPoint(x: -0.2 * len, y: -0.36 * h), control: CGPoint(x: -0.06 * len, y: -0.12 * h))
            path.addQuadCurve(to: CGPoint(x: -0.2 * len, y: 0.36 * h), control: CGPoint(x: -0.13 * len, y: 0))
            path.addQuadCurve(to: CGPoint(x: 6, y: 0), control: CGPoint(x: -0.06 * len, y: 0.12 * h))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.setFillColor(darkColor)
            ctx.setStrokeColor(darkColor)
            ctx.setLineWidth(7)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.drawPath(using: .fillStroke)
        }

        // 2, 3, 4, 7. Corps : nageoire dorsale, ellipse du corps, reflet du dos, joue.
        let bodyEllipseRect = CGRect(x: -0.42 * len, y: -0.5 * h, width: 0.84 * len, height: h)
        let bodyRect = CGRect(
            x: -0.42 * len - 6,
            y: -0.80 * h - 4,
            width: 0.84 * len + 12,
            height: 1.30 * h + 10
        )
        let bodySprite = makeSprite(rect: bodyRect) { ctx in
            // Nageoire dorsale
            let dorsal = CGMutablePath()
            dorsal.move(to: CGPoint(x: -0.16 * len, y: -0.42 * h))
            dorsal.addQuadCurve(to: CGPoint(x: 0.1 * len, y: -0.44 * h), control: CGPoint(x: -0.04 * len, y: -0.78 * h))
            dorsal.closeSubpath()
            ctx.addPath(dorsal)
            ctx.setFillColor(darkColor)
            ctx.fillPath()

            // Corps en ellipse avec dégradé radial ou linéaire (Antigravity)
            ctx.saveGState()
            ctx.addEllipse(in: bodyEllipseRect)
            ctx.clip()
            if useGradient {
                let stops: [CGColor] = [
                    cgColor((66.0 / 255.0, 133.0 / 255.0, 244.0 / 255.0), alpha: 1),  // #4285F4
                    cgColor((52.0 / 255.0, 168.0 / 255.0, 83.0 / 255.0), alpha: 1),   // #34A853
                    cgColor((251.0 / 255.0, 188.0 / 255.0, 4.0 / 255.0), alpha: 1),   // #FBBC04
                    cgColor((234.0 / 255.0, 67.0 / 255.0, 53.0 / 255.0), alpha: 1),   // #EA4335
                ]
                let locations: [CGFloat] = [0.0, 1.0 / 3.0, 2.0 / 3.0, 1.0]
                if let grad = CGGradient(colorsSpace: sRGB, colors: stops as CFArray, locations: locations) {
                    ctx.drawLinearGradient(
                        grad,
                        start: CGPoint(x: 0.42 * len, y: -0.5 * h),
                        end: CGPoint(x: -0.42 * len, y: 0.5 * h),
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                    )
                }
            } else {
                let stops: [CGColor] = [lightColor, baseColor, darkColor]
                let locations: [CGFloat] = [0.0, 0.55, 1.0]
                if let grad = CGGradient(colorsSpace: sRGB, colors: stops as CFArray, locations: locations) {
                    ctx.drawRadialGradient(
                        grad,
                        startCenter: CGPoint(x: 0.05 * len, y: -0.22 * h),
                        startRadius: 2,
                        endCenter: .zero,
                        endRadius: 0.5 * len,
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                    )
                }
            }
            ctx.restoreGState()

            // Reflet du dos
            ctx.saveGState()
            ctx.translateBy(x: 0.06 * len, y: -0.33 * h)
            ctx.rotate(by: -0.15)
            ctx.setFillColor(highlightColor)
            ctx.fillEllipse(in: CGRect(x: -0.17 * len, y: -0.07 * h, width: 0.34 * len, height: 0.14 * h))
            ctx.restoreGState()

            // Joue rose
            ctx.setFillColor(cheekColor)
            ctx.fillEllipse(in: CGRect(
                x: 0.25 * len - 0.05 * len,
                y: 0.16 * h - 0.05 * h,
                width: 0.10 * len,
                height: 0.10 * h
            ))
        }

        // 5. Nageoire latérale, pivot (0.12 len, 0.3 h).
        let finPivot = CGPoint(x: 0.12 * len, y: 0.3 * h)
        let finRect = CGRect(
            x: -0.14 * len - 4,
            y: -0.07 * h - 4,
            width: 0.18 * len + 8,
            height: 0.14 * h + 8
        )
        let finSprite = makeSprite(rect: finRect) { ctx in
            ctx.setFillColor(darkColor)
            ctx.fillEllipse(in: CGRect(x: -0.05 * len - 0.09 * len, y: -0.07 * h, width: 0.18 * len, height: 0.14 * h))
        }

        // 6. Yeux (ouvert, fermé, peur), centrés autour de (0.25 len, -0.08 h).
        let ex = 0.25 * len
        let ey = -0.08 * h
        let eyeHalfW = 0.07 * len + 6
        let eyeHalfH = max(0.08 * len, 0.10 * h) + 6
        let eyeRect = CGRect(x: ex - eyeHalfW, y: ey - eyeHalfH, width: eyeHalfW * 2, height: eyeHalfH * 2)

        let eyeOpen = makeSprite(rect: eyeRect) { ctx in
            let rx = 0.062 * len
            let ry = 0.08 * len
            ctx.setFillColor(featureColor)
            ctx.fillEllipse(in: CGRect(x: ex - rx, y: ey - ry, width: rx * 2, height: ry * 2))

            let irx = 0.045 * len
            let iry = 0.03 * len
            ctx.setFillColor(irisColor)
            ctx.fillEllipse(in: CGRect(x: ex - irx, y: ey + 0.035 * len - iry, width: irx * 2, height: iry * 2))

            ctx.setFillColor(whiteColor)
            let r1 = 0.026 * len
            ctx.fillEllipse(in: CGRect(x: ex - 0.018 * len - r1, y: ey - 0.028 * len - r1, width: r1 * 2, height: r1 * 2))
            let r2 = 0.011 * len
            ctx.fillEllipse(in: CGRect(x: ex + 0.022 * len - r2, y: ey + 0.03 * len - r2, width: r2 * 2, height: r2 * 2))
        }

        let eyeBlink = makeSprite(rect: eyeRect) { ctx in
            let rx = 0.062 * len
            let ry = 0.08 * len * 0.15
            ctx.setFillColor(featureColor)
            ctx.fillEllipse(in: CGRect(x: ex - rx, y: ey - ry, width: rx * 2, height: ry * 2))
        }

        let eyeScared = makeSprite(rect: eyeRect) { ctx in
            ctx.setStrokeColor(featureColor)
            ctx.setLineWidth(2.6)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: ex - 0.05 * len, y: ey - 0.1 * h))
            ctx.addLine(to: CGPoint(x: ex + 0.03 * len, y: ey))
            ctx.addLine(to: CGPoint(x: ex - 0.05 * len, y: ey + 0.1 * h))
            ctx.strokePath()
        }

        // 8. Bouches (sourire, peur).
        let mouthRect = CGRect(
            x: 0.30 * len,
            y: 0.04 * h - 0.04 * len - 4,
            width: 0.14 * len,
            height: 0.04 * h + 0.08 * len + 8
        )

        let mouthSmile = makeSprite(rect: mouthRect) { ctx in
            ctx.setStrokeColor(featureColor)
            ctx.setLineWidth(1.6)
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.addArc(
                center: CGPoint(x: 0.36 * len, y: 0.04 * h),
                radius: 0.028 * len,
                startAngle: 0.3,
                endAngle: .pi - 0.3,
                clockwise: false
            )
            ctx.strokePath()
        }

        let mouthScared = makeSprite(rect: mouthRect) { ctx in
            ctx.setStrokeColor(featureColor)
            ctx.setLineWidth(1.6)
            ctx.setLineCap(.round)
            let r = 0.018 * len
            ctx.strokeEllipse(in: CGRect(x: 0.37 * len - r, y: 0.08 * h - r, width: r * 2, height: r * 2))
        }

        // Gommette : disque d'encre de rayon D/2 + 1 pt + anneau réel UsageRing.
        let medallionSprite = makeMedallion(
            id: id,
            color: color,
            gradient: useGradient,
            percent: percent,
            available: available,
            layout: layout
        )

        guard let tailSprite,
              let bodySprite,
              let finSprite,
              let eyeOpen,
              let eyeBlink,
              let eyeScared,
              let mouthSmile,
              let mouthScared,
              let medallionSprite
        else {
            return nil
        }

        return PHFishParts(
            provider: id,
            ringD: D,
            len: len,
            height: h,
            haloColor: haloColor,
            bodyEllipseRect: bodyEllipseRect,
            tail: tailSprite,
            tailPivot: tailPivot,
            body: bodySprite,
            fin: finSprite,
            finPivot: finPivot,
            eyeOpen: eyeOpen,
            eyeBlink: eyeBlink,
            eyeScared: eyeScared,
            mouthSmile: mouthSmile,
            mouthScared: mouthScared,
            medallion: medallionSprite
        )
    }

    /// Compose un poisson et sa gommette dans un contexte Core Graphics en repère haut-gauche (+y vers le bas).
    static func draw(_ fish: PHFish, parts: PHFishParts, in ctx: CGContext) {
        let g = fish.grow
        let left = fish.facingLeft
        let flip: CGFloat = left ? -1 : 1
        let rot = fish.tilt

        if g > 0.01 {
            ctx.saveGState()
            ctx.translateBy(x: fish.p.x, y: fish.p.y)
            ctx.rotate(by: rot)
            ctx.scaleBy(x: flip, y: 1)
            let sq = 0.05 * sin(fish.phase) + (fish.scared > 0 ? 0.06 : 0)
            ctx.scaleBy(x: g * (1 + sq), y: g * (1 - 0.8 * sq))

            // 1. Queue en éventail
            let wig = sin(fish.phase) * (0.28 + min(fish.speed, 300) / 700)
            ctx.saveGState()
            ctx.translateBy(x: parts.tailPivot.x, y: parts.tailPivot.y)
            ctx.rotate(by: wig)
            drawSprite(parts.tail, in: ctx)
            ctx.restoreGState()

            // 2, 3, 4, 7. Corps avec halo
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 18, color: parts.haloColor)
            drawSprite(parts.body, in: ctx)
            ctx.restoreGState()

            // 5. Nageoire latérale
            let finRot = 0.5 + 0.45 * sin(1.3 * fish.phase)
            ctx.saveGState()
            ctx.translateBy(x: parts.finPivot.x, y: parts.finPivot.y)
            ctx.rotate(by: finRot)
            drawSprite(parts.fin, in: ctx)
            ctx.restoreGState()

            // 6. Œil
            let eye: PHFishSprite
            if fish.scared > 0 {
                eye = parts.eyeScared
            } else if fish.isBlinking {
                eye = parts.eyeBlink
            } else {
                eye = parts.eyeOpen
            }
            drawSprite(eye, in: ctx)

            // 8. Bouche
            drawSprite(fish.scared > 0 ? parts.mouthScared : parts.mouthSmile, in: ctx)

            ctx.restoreGState()
        }

        // Gommette : toujours droite, jamais retournée ni inclinée.
        let ms = 1 - 0.22 * g
        let medOffset = -0.1 * parts.len * g * flip
        let wx = fish.p.x + cos(rot) * medOffset
        let wy = fish.p.y + sin(rot) * medOffset
        let mr = parts.medallion.rect
        let dest = CGRect(
            x: wx + mr.minX * ms,
            y: wy + mr.minY * ms,
            width: mr.width * ms,
            height: mr.height * ms
        )
        drawTopDown(parts.medallion.image, in: dest, ctx: ctx)
    }

    // MARK: Rendu des sprites

    /// Dessine une image CGImage (ligne 0 = haut) à l'endroit dans un contexte inversé (+y vers le bas).
    static func drawTopDown(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        ctx.restoreGState()
    }

    private static func drawSprite(_ sprite: PHFishSprite, in ctx: CGContext) {
        drawTopDown(sprite.image, in: sprite.rect, ctx: ctx)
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
            PauseHuile.logError("contexte bitmap du poisson impossible (\(pxW)x\(pxH))")
            return nil
        }
        // Repère haut-gauche (+y vers le bas), centré sur alignedRect.origin.
        ctx.scaleBy(x: renderScale, y: renderScale)
        ctx.translateBy(x: 0, y: alignedRect.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -alignedRect.minX, y: -alignedRect.minY)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        draw(ctx)

        guard let image = ctx.makeImage() else {
            PauseHuile.logError("image bitmap du poisson impossible (\(pxW)x\(pxH))")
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

    // MARK: Couleurs sRGB

    private static func sRGBComponents(of color: Color) -> (CGFloat, CGFloat, CGFloat) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return (ns.redComponent, ns.greenComponent, ns.blueComponent)
    }

    private static func mix(
        _ a: (CGFloat, CGFloat, CGFloat),
        toward b: (CGFloat, CGFloat, CGFloat),
        factor t: CGFloat
    ) -> (CGFloat, CGFloat, CGFloat) {
        (
            a.0 + (b.0 - a.0) * t,
            a.1 + (b.1 - a.1) * t,
            a.2 + (b.2 - a.2) * t
        )
    }

    private static func cgColor(_ rgb: (CGFloat, CGFloat, CGFloat), alpha: CGFloat) -> CGColor {
        CGColor(colorSpace: sRGB, components: [rgb.0, rgb.1, rgb.2, alpha])
            ?? CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: alpha)
    }
}

// MARK: - Calques animés d'un poisson kawaii à l'écran

/// Monte les images pré-rendues d'un poisson en calques Core Animation dans un conteneur inversé
/// (isGeometryFlipped = true). Par image, seules les transformations et les images d'œil / bouche changent.
@MainActor
final class PHFishLayer {
    private enum EyeState {
        case open
        case blink
        case scared
    }

    let provider: ProviderID
    /// Calque racine du poisson (corps animé puis gommette droite par-dessus).
    let layer = CALayer()

    private let parts: PHFishParts
    private let bodyRoot = CALayer()
    private let tailPivot = CALayer()
    private let haloLayer = CALayer()
    private let bodyLayer = CALayer()
    private let finPivot = CALayer()
    private let eyeLayer = CALayer()
    private let mouthLayer = CALayer()
    private let medallionLayer = CALayer()

    private var eyeState: EyeState = .open
    private var mouthScared = false

    init(parts: PHFishParts) {
        self.provider = parts.provider
        self.parts = parts

        layer.bounds = .zero
        layer.anchorPoint = .zero
        layer.position = .zero
        layer.masksToBounds = false

        bodyRoot.bounds = .zero
        bodyRoot.anchorPoint = .zero
        bodyRoot.position = .zero
        bodyRoot.masksToBounds = false
        bodyRoot.isHidden = true

        // 1. Queue en éventail autour de son pivot.
        tailPivot.bounds = .zero
        tailPivot.anchorPoint = .zero
        tailPivot.position = parts.tailPivot
        tailPivot.masksToBounds = false
        let tailSpriteLayer = Self.makeSpriteLayer(parts.tail)
        tailPivot.addSublayer(tailSpriteLayer)
        bodyRoot.addSublayer(tailPivot)

        // 2. Halo dédié sous le corps (shadowPath = ellipse du corps, flou fixe sans calcul CPU par image).
        haloLayer.bounds = .zero
        haloLayer.anchorPoint = .zero
        haloLayer.position = .zero
        haloLayer.masksToBounds = false
        haloLayer.shadowPath = CGPath(ellipseIn: parts.bodyEllipseRect, transform: nil)
        haloLayer.shadowColor = parts.haloColor
        haloLayer.shadowRadius = 9
        haloLayer.shadowOpacity = 1
        haloLayer.shadowOffset = .zero
        bodyRoot.addSublayer(haloLayer)

        // 3. Corps (nageoire dorsale, dégradé, reflet du dos, joue).
        Self.configureSpriteLayer(bodyLayer, with: parts.body)
        bodyRoot.addSublayer(bodyLayer)

        // 4. Nageoire latérale autour de son pivot.
        finPivot.bounds = .zero
        finPivot.anchorPoint = .zero
        finPivot.position = parts.finPivot
        finPivot.masksToBounds = false
        let finSpriteLayer = Self.makeSpriteLayer(parts.fin)
        finPivot.addSublayer(finSpriteLayer)
        bodyRoot.addSublayer(finPivot)

        // 5. Œil (ouvert, clignement ou peur par échange d'image).
        Self.configureSpriteLayer(eyeLayer, with: parts.eyeOpen)
        bodyRoot.addSublayer(eyeLayer)

        // 6. Bouche (sourire ou peur par échange d'image).
        Self.configureSpriteLayer(mouthLayer, with: parts.mouthSmile)
        bodyRoot.addSublayer(mouthLayer)

        layer.addSublayer(bodyRoot)

        // 7. Gommette : au-dessus du poisson, toujours droite, centrée sur son point d'attache.
        medallionLayer.bounds = CGRect(origin: .zero, size: parts.medallion.rect.size)
        medallionLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        medallionLayer.contents = parts.medallion.image
        medallionLayer.contentsScale = 2.0
        medallionLayer.contentsGravity = .resize
        layer.addSublayer(medallionLayer)
    }

    /// Met à jour les transformations et expressions du poisson sans animation implicite Core Animation.
    func update(_ fish: PHFish) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let g = fish.grow
        let flip: CGFloat = fish.facingLeft ? -1 : 1
        let rot = fish.tilt

        if g > 0.01 {
            bodyRoot.isHidden = false
            let sq = 0.05 * sin(fish.phase) + (fish.scared > 0 ? 0.06 : 0)
            bodyRoot.position = fish.p
            let rotated = CATransform3DMakeRotation(rot, 0, 0, 1)
            bodyRoot.transform = CATransform3DScale(rotated, flip * g * (1 + sq), g * (1 - 0.8 * sq), 1)

            let wig = sin(fish.phase) * (0.28 + min(fish.speed, 300) / 700)
            tailPivot.transform = CATransform3DMakeRotation(wig, 0, 0, 1)

            let finRot = 0.5 + 0.45 * sin(1.3 * fish.phase)
            finPivot.transform = CATransform3DMakeRotation(finRot, 0, 0, 1)

            let nextEye: EyeState = fish.scared > 0 ? .scared : (fish.isBlinking ? .blink : .open)
            if nextEye != eyeState {
                eyeState = nextEye
                switch nextEye {
                case .open: eyeLayer.contents = parts.eyeOpen.image
                case .blink: eyeLayer.contents = parts.eyeBlink.image
                case .scared: eyeLayer.contents = parts.eyeScared.image
                }
            }

            let nextMouthScared = fish.scared > 0
            if nextMouthScared != mouthScared {
                mouthScared = nextMouthScared
                mouthLayer.contents = nextMouthScared ? parts.mouthScared.image : parts.mouthSmile.image
            }
        } else {
            bodyRoot.isHidden = true
        }

        let ms = 1 - 0.22 * g
        let medOffset = -0.1 * parts.len * g * flip
        let wx = fish.p.x + cos(rot) * medOffset
        let wy = fish.p.y + sin(rot) * medOffset
        medallionLayer.position = CGPoint(x: wx, y: wy)
        medallionLayer.transform = CATransform3DMakeScale(ms, ms, 1)
    }

    private static func makeSpriteLayer(_ sprite: PHFishSprite) -> CALayer {
        let l = CALayer()
        configureSpriteLayer(l, with: sprite)
        return l
    }

    private static func configureSpriteLayer(_ layer: CALayer, with sprite: PHFishSprite) {
        layer.frame = sprite.rect
        layer.contents = sprite.image
        layer.contentsScale = 2.0
        layer.contentsGravity = .resize
    }
}
