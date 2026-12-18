import AppKit
import CoreGraphics
import Foundation
import Metal
import SwiftUI
import simd

// MARK: - Shader Metal (source exacte du plan, § Shader Metal)

enum PHShader {
    static let source: String = """
#include <metal_stdlib>
using namespace metal;
struct Params { float4 view; float4 col; float4 lip; float4 amt; };
// view : x temps (s), y pixels par point, z nombre de gouttes, w u = s / 0.9
// col, lip : centre x, y ; demi-largeur, demi-hauteur (pt, haut-gauche)
// amt : x colAmt, y sheen, z signe de l'ombre (+1 bord droit, -1 bord gauche), w ombre (= colAmt)
static float sdBox(float2 p, float2 b, float r) { float2 q = abs(p) - b + r; return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r; }
static float smin(float a, float b, float k) { float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * k * 0.25; }
static float colField(float2 p, constant Params &P) {
  float u = P.view.w;
  if (P.amt.x <= 0.001) return 1e5;
  float dc = sdBox(p - P.col.xy, P.col.zw, 27.0 * u);
  float dl = sdBox(p - P.lip.xy, P.lip.zw, 7.0 * u);
  return smin(dc, dl, 26.0 * u) + (1.0 - P.amt.x) * 140.0 * u;
}
// b : x, y, rayon, amplitude sin 3θ ; wob : amplitude cos 2θ (calculées côté CPU)
static float blobTerm(float d, float2 p, float4 b, float wob, float k) {
  float2 q = p - b.xy; float l = length(q);
  if (l - b.z * 1.5 - k > d) return d;          // trop loin : sans effet sur le résultat
  float rr = b.z;
  if (b.w != 0.0 || wob != 0.0) {
    float2 v = q / max(l, 1e-3);
    float s3 = 3.0 * v.y - 4.0 * v.y * v.y * v.y;
    float c2 = v.x * v.x - v.y * v.y;
    rr *= 1.0 + s3 * b.w + c2 * wob;
  }
  return smin(d, l - rr, k);
}
static float4 shade(float2 p, float d, constant Params &P) {
  float t = P.view.x, ppp = P.view.y, u = P.view.w, sheen = P.amt.y;
  float tt = clamp(-d / (22.0 * u), 0.0, 1.0);
  float h = sqrt(1.0 - (1.0 - tt) * (1.0 - tt));
  float g = 22.0 * u * 0.55 * ppp;
  float3 n = normalize(float3(-dfdx(h) * g, -dfdy(h) * g, 1.0));   // dérivées avant tout retour
  float sh = 0.0;
  if (P.amt.w > 0.01) { float ds = colField(p - float2(-4.0 * u * P.amt.z, 10.0 * u), P); sh = 0.45 * P.amt.w * (1.0 - smoothstep(-8.0 * u, 20.0 * u, ds)); }
  float a = 1.0 - smoothstep(-0.7 / ppp, 0.7 / ppp, d);
  if (a <= 0.0 && sh <= 0.002) return float4(0.0);
  float3 Ld = normalize(float3(-0.55, -0.65, 0.9));                // lumière du haut à gauche, y vers le bas
  float spec = pow(max(dot(n, normalize(Ld + float3(0, 0, 1))), 0.0), 70.0);
  float rim = (1.0 - tt) * (1.0 - tt);
  float drift = 0.18 * sin(t * 0.35 + p.x * 0.004 + p.y * 0.003);
  float3 film = 0.5 + 0.5 * cos(6.2831 * (float3(0.0, 0.33, 0.67) + (1.0 - tt) * 1.4 + drift + t * 0.02));
  float m = sin(p.x * 0.011 + sin(p.y * 0.009 + t * 0.35) * 2.2 + t * 0.18) * sin(p.y * 0.008 - t * 0.13 + sin(p.x * 0.006) * 1.6);
  float3 film2 = 0.5 + 0.5 * cos(6.2831 * (float3(0.0, 0.33, 0.67) + m * 0.7 + t * 0.03));
  float3 col = float3(0.035, 0.035, 0.04) + film * rim * 0.42 * sheen + film2 * 0.06 * smoothstep(0.35, 1.0, abs(m)) * tt * sheen + float3(spec) * 0.65 * sheen;
  float alpha = a * mix(1.0, 0.95, sheen);
  return float4(col * alpha, alpha + (1.0 - alpha) * sh);
}
struct VOut { float4 position [[position]]; uint tile [[flat]]; };
// Plein écran (référence, phase C ; AIQUOTAEDGE_PAUSE_TILES=0 ensuite)
vertex VOut full_vertex(uint vid [[vertex_id]]) {
  const float2 q[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
  VOut o; o.position = float4(q[vid], 0, 1); o.tile = 0; return o;
}
fragment float4 full_fragment(VOut in [[stage_in]], constant Params &P [[buffer(0)]],
                              constant float4 *blobs [[buffer(1)]], constant float *wob [[buffer(2)]]) {
  float2 p = in.position.xy / P.view.y;
  float k = 40.0 * P.view.w;
  float d = colField(p, P);
  int n = int(P.view.z);
  for (int i = 0; i < n; i++) d = blobTerm(d, p, blobs[i], wob[i], k);
  return shade(p, d, P);
}
// Tuiles (phase D) : une instance par tuile non vide, liste de gouttes par tuile
vertex VOut tile_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                        constant float4 *rects [[buffer(3)]], constant float2 &screenPt [[buffer(4)]]) {
  const float2 q[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
  float4 r = rects[iid];
  float2 pt = r.xy + q[vid] * r.zw;
  float2 ndc = float2(pt.x / screenPt.x * 2.0 - 1.0, 1.0 - pt.y / screenPt.y * 2.0);
  VOut o; o.position = float4(ndc, 0, 1); o.tile = iid; return o;
}
fragment float4 tile_fragment(VOut in [[stage_in]], constant Params &P [[buffer(0)]],
                              constant float4 *blobs [[buffer(1)]], constant float *wob [[buffer(2)]],
                              constant uint2 *ranges [[buffer(5)]], constant ushort *index [[buffer(6)]]) {
  float2 p = in.position.xy / P.view.y;
  float k = 40.0 * P.view.w;
  float d = colField(p, P);
  uint2 rg = ranges[in.tile];
  for (uint j = rg.x; j < rg.x + rg.y; j++) { ushort i = index[j]; d = blobTerm(d, p, blobs[i], wob[i], k); }
  return shade(p, d, P);
}
"""
}

// MARK: - Découpage en tuiles (48 pt, sans allocation par image, anneau de 3 tampons F17)

/// Calcule les tuiles non vides de 48 pt et remplit un anneau de 3 tampons Metal réutilisés.
final class PHTiles {
    static let tileSize: CGFloat = 48
    static let ringCount = 3

    struct Slot {
        let rects: MTLBuffer
        let ranges: MTLBuffer
        let indices: MTLBuffer
    }

    struct Prepared {
        let slot: Slot
        let nonEmptyCount: Int
        let totalTiles: Int
        let screenPt: SIMD2<Float>
    }

    private struct TileBounds {
        var minX: Int
        var maxX: Int
        var minY: Int
        var maxY: Int

        static let empty = TileBounds(minX: 1, maxX: 0, minY: 1, maxY: 0)
        var isValid: Bool { minX <= maxX && minY <= maxY }
    }

    private let device: MTLDevice
    private let inflightSemaphore = DispatchSemaphore(value: ringCount)
    private var slots: [Slot] = []
    private var capacityTiles: Int = 0
    private var ringIndex: Int = 0

    // Tableaux réutilisés d'une image à l'autre (aucune allocation par image).
    private var tileActive: [UInt8] = []
    private var tileBlobCounts: [UInt16] = []
    private var tileOffsets: [UInt32] = []
    private var blobBounds: [TileBounds] = Array(repeating: .empty, count: PHRenderer.maxBlobs)

    private(set) var lastNonEmptyCount: Int = 0
    private(set) var lastTotalTiles: Int = 0

    init(device: MTLDevice) {
        self.device = device
    }

    /// Prépare les tampons de tuiles pour l'image courante dans le prochain emplacement de l'anneau.
    func prepare(
        sim: PHSimulation,
        blobCount: Int,
        screenSize: CGSize,
        commandBuffer: MTLCommandBuffer
    ) -> Prepared? {
        guard screenSize.width > 0 && screenSize.height > 0 else { return nil }
        let cols = max(1, Int(ceil(screenSize.width / Self.tileSize)))
        let rows = max(1, Int(ceil(screenSize.height / Self.tileSize)))
        let totalTiles = cols * rows

        guard ensureCapacity(totalTiles: totalTiles) else { return nil }

        for cell in 0..<totalTiles {
            tileActive[cell] = 0
            tileBlobCounts[cell] = 0
        }

        let u = sim.geometry.u

        // Tant que colAmt > 0, activer les tuiles de la colonne et de la lèvre élargies de 140u (dissolution) et 30u (ombre).
        if sim.colAmt > 0.001 {
            let margin = (140.0 + 30.0) * u
            markRect(sim.geometry.columnRect.insetBy(dx: -margin, dy: -margin), cols: cols, rows: rows)
            markRect(sim.geometry.lipRect.insetBy(dx: -margin, dy: -margin), cols: cols, rows: rows)
        }

        // Passe 1a : activation des tuiles pouvant contenir un pixel visible (influence 1.5 r + 40u + 1 pt).
        // Passe 1b : affectation des gouttes aux seules tuiles actives avec portée élargie (1.5 r + 80u)
        // afin de couvrir le chaînage de smin entre plusieurs gouttes voisines sans activer de tuiles vides.
        let k = 40.0 * u
        for i in 0..<blobCount {
            let b = sim.blobs[i]
            let activeReach = 1.5 * b.r + k + 1.0
            let activeBounds = computeBounds(
                minX: b.p.x - activeReach,
                maxX: b.p.x + activeReach,
                minY: b.p.y - activeReach,
                maxY: b.p.y + activeReach,
                cols: cols,
                rows: rows
            )
            if activeBounds.isValid {
                for ty in activeBounds.minY...activeBounds.maxY {
                    let row = ty * cols
                    for tx in activeBounds.minX...activeBounds.maxX {
                        tileActive[row + tx] = 1
                    }
                }
            }
        }

        for i in 0..<blobCount {
            let b = sim.blobs[i]
            let listReach = 1.5 * b.r + 2.0 * k
            let bounds = computeBounds(
                minX: b.p.x - listReach,
                maxX: b.p.x + listReach,
                minY: b.p.y - listReach,
                maxY: b.p.y + listReach,
                cols: cols,
                rows: rows
            )
            blobBounds[i] = bounds
            if bounds.isValid {
                for ty in bounds.minY...bounds.maxY {
                    let row = ty * cols
                    for tx in bounds.minX...bounds.maxX {
                        let cell = row + tx
                        if tileActive[cell] != 0 {
                            tileBlobCounts[cell] &+= 1
                        }
                    }
                }
            }
        }

        // Synchronisation de l'anneau de 3 tampons (F17) : libéré à la fin du commandBuffer.
        inflightSemaphore.wait()
        let sem = inflightSemaphore
        commandBuffer.addCompletedHandler { _ in
            sem.signal()
        }
        let slot = slots[ringIndex]
        ringIndex = (ringIndex + 1) % Self.ringCount

        let rectsPtr = slot.rects.contents().bindMemory(to: SIMD4<Float>.self, capacity: capacityTiles)
        let rangesPtr = slot.ranges.contents().bindMemory(to: SIMD2<UInt32>.self, capacity: capacityTiles)
        let indicesPtr = slot.indices.contents().bindMemory(to: UInt16.self, capacity: capacityTiles * PHRenderer.maxBlobs)

        let screenW = Float(screenSize.width)
        let screenH = Float(screenSize.height)
        let tileF = Float(Self.tileSize)

        // Somme préfixée : émet les rectangles et plages des tuiles non vides.
        var nonEmpty = 0
        var cursor: UInt32 = 0
        for ty in 0..<rows {
            let y0 = Float(ty) * tileF
            let h = min(tileF, screenH - y0)
            let row = ty * cols
            for tx in 0..<cols {
                let cell = row + tx
                if tileActive[cell] != 0 {
                    let x0 = Float(tx) * tileF
                    let w = min(tileF, screenW - x0)
                    let n = UInt32(tileBlobCounts[cell])
                    rectsPtr[nonEmpty] = SIMD4<Float>(x0, y0, w, h)
                    rangesPtr[nonEmpty] = SIMD2<UInt32>(cursor, n)
                    tileOffsets[cell] = cursor
                    cursor += n
                    nonEmpty += 1
                }
            }
        }

        // Passe 2 : remplit les indices UInt16 dans l'ordre exact des gouttes (0 ..< blobCount).
        for i in 0..<blobCount {
            let bounds = blobBounds[i]
            if bounds.isValid {
                let blobIdx = UInt16(i)
                for ty in bounds.minY...bounds.maxY {
                    let row = ty * cols
                    for tx in bounds.minX...bounds.maxX {
                        let cell = row + tx
                        if tileActive[cell] != 0 {
                            let pos = Int(tileOffsets[cell])
                            indicesPtr[pos] = blobIdx
                            tileOffsets[cell] = UInt32(pos + 1)
                        }
                    }
                }
            }
        }

        lastNonEmptyCount = nonEmpty
        lastTotalTiles = totalTiles

        return Prepared(
            slot: slot,
            nonEmptyCount: nonEmpty,
            totalTiles: totalTiles,
            screenPt: SIMD2<Float>(screenW, screenH)
        )
    }

    private func ensureCapacity(totalTiles: Int) -> Bool {
        if totalTiles <= capacityTiles && slots.count == Self.ringCount {
            return true
        }
        let rectsLen = totalTiles * MemoryLayout<SIMD4<Float>>.stride
        let rangesLen = totalTiles * MemoryLayout<SIMD2<UInt32>>.stride
        let indicesLen = totalTiles * PHRenderer.maxBlobs * MemoryLayout<UInt16>.stride

        var newSlots: [Slot] = []
        newSlots.reserveCapacity(Self.ringCount)
        for _ in 0..<Self.ringCount {
            guard let rects = device.makeBuffer(length: rectsLen, options: .storageModeShared),
                  let ranges = device.makeBuffer(length: rangesLen, options: .storageModeShared),
                  let indices = device.makeBuffer(length: indicesLen, options: .storageModeShared)
            else {
                return false
            }
            newSlots.append(Slot(rects: rects, ranges: ranges, indices: indices))
        }

        tileActive = [UInt8](repeating: 0, count: totalTiles)
        tileBlobCounts = [UInt16](repeating: 0, count: totalTiles)
        tileOffsets = [UInt32](repeating: 0, count: totalTiles)
        slots = newSlots
        capacityTiles = totalTiles
        return true
    }

    private func markRect(_ rect: CGRect, cols: Int, rows: Int) {
        let bounds = computeBounds(
            minX: rect.minX,
            maxX: rect.maxX,
            minY: rect.minY,
            maxY: rect.maxY,
            cols: cols,
            rows: rows
        )
        guard bounds.isValid else { return }
        for ty in bounds.minY...bounds.maxY {
            let row = ty * cols
            for tx in bounds.minX...bounds.maxX {
                tileActive[row + tx] = 1
            }
        }
    }

    private func computeBounds(
        minX: CGFloat,
        maxX: CGFloat,
        minY: CGFloat,
        maxY: CGFloat,
        cols: Int,
        rows: Int
    ) -> TileBounds {
        let rawMinX = Int(floor(minX / Self.tileSize))
        let rawMaxX = Int(floor(maxX / Self.tileSize))
        let rawMinY = Int(floor(minY / Self.tileSize))
        let rawMaxY = Int(floor(maxY / Self.tileSize))
        if rawMaxX < 0 || rawMinX >= cols || rawMaxY < 0 || rawMinY >= rows {
            return .empty
        }
        return TileBounds(
            minX: max(0, rawMinX),
            maxX: min(cols - 1, rawMaxX),
            minY: max(0, rawMinY),
            maxY: min(rows - 1, rawMaxY)
        )
    }
}

// MARK: - Paramètres uniformes et moteur de rendu Metal

struct PHParams {
    var view: SIMD4<Float>
    var col: SIMD4<Float>
    var lip: SIMD4<Float>
    var amt: SIMD4<Float>
}

/// Compile le shader Metal à l'exécution et encode le rendu en tuiles (ou plein écran) de l'encre.
final class PHRenderer {
    static let maxBlobs = 64

    let device: MTLDevice
    let fullPipeline: MTLRenderPipelineState
    let tilePipeline: MTLRenderPipelineState
    let tiles: PHTiles

    /// Rendu en tuiles actif par défaut ; AIQUOTAEDGE_PAUSE_TILES=0 force le plein écran.
    var useTiles: Bool

    private var blobBytes = [SIMD4<Float>](repeating: .zero, count: maxBlobs)
    private var wobBytes = [Float](repeating: 0, count: maxBlobs)

    init?(device: MTLDevice) {
        self.device = device
        self.tiles = PHTiles(device: device)
        self.useTiles = ProcessInfo.processInfo.environment["AIQUOTAEDGE_PAUSE_TILES"] != "0"
        do {
            let library = try device.makeLibrary(source: PHShader.source, options: nil)
            guard let fullV = library.makeFunction(name: "full_vertex"),
                  let fullF = library.makeFunction(name: "full_fragment"),
                  let tileV = library.makeFunction(name: "tile_vertex"),
                  let tileF = library.makeFunction(name: "tile_fragment")
            else {
                Self.writeShaderError("fonctions vertex/fragment introuvables")
                return nil
            }

            let fullDesc = MTLRenderPipelineDescriptor()
            fullDesc.vertexFunction = fullV
            fullDesc.fragmentFunction = fullF
            fullDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
            fullDesc.colorAttachments[0].isBlendingEnabled = false

            let tileDesc = MTLRenderPipelineDescriptor()
            tileDesc.vertexFunction = tileV
            tileDesc.fragmentFunction = tileF
            tileDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
            tileDesc.colorAttachments[0].isBlendingEnabled = false

            self.fullPipeline = try device.makeRenderPipelineState(descriptor: fullDesc)
            self.tilePipeline = try device.makeRenderPipelineState(descriptor: tileDesc)
        } catch {
            Self.writeShaderError(error.localizedDescription)
            return nil
        }
    }

    /// Encode une passe de rendu (en tuiles par défaut, ou plein écran si demandé) pour l'état courant.
    func encode(
        pass: MTLRenderPassDescriptor,
        commandBuffer: MTLCommandBuffer,
        sim: PHSimulation,
        pixelsPerPoint: CGFloat,
        useTiles overrideTiles: Bool? = nil
    ) {
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        let count = min(sim.blobs.count, Self.maxBlobs)
        let waves = sim.waveAmplitudes()
        for i in 0..<count {
            let b = sim.blobs[i]
            let w = waves[i]
            blobBytes[i] = SIMD4<Float>(Float(b.p.x), Float(b.p.y), Float(b.r), w.w3)
            wobBytes[i] = w.wob
        }

        var params = PHParams(
            view: SIMD4<Float>(Float(sim.time), Float(pixelsPerPoint), Float(count), Float(sim.geometry.u)),
            col: sim.geometry.columnParams,
            lip: sim.geometry.lipParams,
            amt: SIMD4<Float>(Float(sim.colAmt), Float(sim.sheen), Float(sim.geometry.shadowSign), Float(sim.colAmt))
        )

        let drawTiled = overrideTiles ?? self.useTiles
        if drawTiled {
            let renderScreenSize: CGSize
            if let tex = pass.colorAttachments[0].texture, pixelsPerPoint > 0 {
                renderScreenSize = CGSize(
                    width: CGFloat(tex.width) / pixelsPerPoint,
                    height: CGFloat(tex.height) / pixelsPerPoint
                )
            } else {
                renderScreenSize = sim.geometry.screenSize
            }
            if let prepared = tiles.prepare(
                sim: sim,
                blobCount: count,
                screenSize: renderScreenSize,
                commandBuffer: commandBuffer
            ) {
                if prepared.nonEmptyCount > 0 {
                    var screenPt = prepared.screenPt
                    encoder.setRenderPipelineState(tilePipeline)
                    encoder.setVertexBuffer(prepared.slot.rects, offset: 0, index: 3)
                    encoder.setVertexBytes(&screenPt, length: MemoryLayout<SIMD2<Float>>.stride, index: 4)
                    encoder.setFragmentBytes(&params, length: MemoryLayout<PHParams>.stride, index: 0)
                    var hasBlobs = false
                    blobBytes.withUnsafeBytes { raw in
                        if let base = raw.baseAddress, raw.count > 0 {
                            encoder.setFragmentBytes(base, length: raw.count, index: 1)
                            hasBlobs = true
                        }
                    }
                    var hasWob = false
                    wobBytes.withUnsafeBytes { raw in
                        if let base = raw.baseAddress, raw.count > 0 {
                            encoder.setFragmentBytes(base, length: raw.count, index: 2)
                            hasWob = true
                        }
                    }
                    encoder.setFragmentBuffer(prepared.slot.ranges, offset: 0, index: 5)
                    encoder.setFragmentBuffer(prepared.slot.indices, offset: 0, index: 6)
                    if hasBlobs && hasWob {
                        encoder.drawPrimitives(
                            type: .triangleStrip,
                            vertexStart: 0,
                            vertexCount: 4,
                            instanceCount: prepared.nonEmptyCount
                        )
                    }
                }
                encoder.endEncoding()
                return
            }
        }

        encoder.setRenderPipelineState(fullPipeline)
        encoder.setFragmentBytes(&params, length: MemoryLayout<PHParams>.stride, index: 0)
        var hasBlobs = false
        blobBytes.withUnsafeBytes { raw in
            if let base = raw.baseAddress, raw.count > 0 {
                encoder.setFragmentBytes(base, length: raw.count, index: 1)
                hasBlobs = true
            }
        }
        var hasWob = false
        wobBytes.withUnsafeBytes { raw in
            if let base = raw.baseAddress, raw.count > 0 {
                encoder.setFragmentBytes(base, length: raw.count, index: 2)
                hasWob = true
            }
        }
        if hasBlobs && hasWob {
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
    }

    /// Contrôle d'identité tuiles / plein écran sur les états 2 et 4 de --pause-snapshot (écart <= 1/255 par canal).
    static func tilesMatchFullScreen() -> String? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let renderer = PHRenderer(device: device)
        else {
            return "Metal indisponible"
        }

        let screenSize = CGSize(width: 1512, height: 982)
        let scale: CGFloat = 2.0
        let pxW = Int(screenSize.width * scale)
        let pxH = Int(screenSize.height * scale)

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: pxW,
            height: pxH,
            mipmapped: false
        )
        texDesc.usage = [.renderTarget]
        texDesc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: texDesc) else {
            return "création de texture Metal impossible"
        }

        let dt = 1.0 / 30.0
        let providers: [ProviderID] = [.codex, .claude, .antigravity, .copilot, .cursor]
        let layout = EdgeLayout(s: 0.9, n: providers.count, edge: .right, sessions: true)

        func makeBaseSim() -> PHSimulation {
            let geom = PHGeometry.virtual(screen: screenSize, layout: layout, retracted: false)
            return PHSimulation(geometry: geom, providers: providers, seed: 42, still: false)
        }

        func advance(_ sim: PHSimulation, seconds: Double) {
            let steps = Int((seconds / dt).rounded())
            for _ in 0..<steps {
                sim.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
            }
        }

        // État 2 : 20 s d'huile.
        let sim2 = makeBaseSim()
        sim2.melt()
        advance(sim2, seconds: 2.8 + 20.0)

        // État 4 : 0,25 s après un clic court sur la plus grosse flaque.
        let sim4 = makeBaseSim()
        sim4.melt()
        advance(sim4, seconds: 2.8 + 20.0)
        if let biggest = sim4.blobs.filter({ !$0.fixed }).max(by: { $0.r < $1.r }) {
            sim4.burst(id: biggest.id, power: 1)
        }
        advance(sim4, seconds: 0.25)

        let bytesPerRow = pxW * 4
        let byteCount = bytesPerRow * pxH
        var fullBytes = [UInt8](repeating: 0, count: byteCount)
        var tileBytes = [UInt8](repeating: 0, count: byteCount)
        let logDiag = ProcessInfo.processInfo.environment["AIQUOTAEDGE_PAUSE_LOG"] == "1"

        func renderBytes(sim: PHSimulation, tiled: Bool, into dest: inout [UInt8]) -> Bool {
            guard let cmd = queue.makeCommandBuffer() else { return false }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            renderer.encode(pass: pass, commandBuffer: cmd, sim: sim, pixelsPerPoint: scale, useTiles: tiled)
            cmd.commit()
            cmd.waitUntilCompleted()
            texture.getBytes(
                &dest,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, pxW, pxH),
                mipmapLevel: 0
            )
            return true
        }

        let cases: [(String, PHSimulation)] = [("etat-2-huile", sim2), ("etat-4-eclat", sim4)]
        for (label, sim) in cases {
            guard renderBytes(sim: sim, tiled: false, into: &fullBytes),
                  renderBytes(sim: sim, tiled: true, into: &tileBytes)
            else {
                return "\(label) : échec du rendu Metal"
            }

            if renderer.tiles.lastNonEmptyCount == 0 {
                return "\(label) : aucune tuile non vide émise"
            }

            var maxDiff = 0
            var diffPixels = 0
            var worstX = 0
            var worstY = 0
            for y in 0..<pxH {
                let rowOff = y * bytesPerRow
                for x in 0..<pxW {
                    let off = rowOff + x * 4
                    let d0 = abs(Int(fullBytes[off]) - Int(tileBytes[off]))
                    let d1 = abs(Int(fullBytes[off + 1]) - Int(tileBytes[off + 1]))
                    let d2 = abs(Int(fullBytes[off + 2]) - Int(tileBytes[off + 2]))
                    let d3 = abs(Int(fullBytes[off + 3]) - Int(tileBytes[off + 3]))
                    let localMax = max(max(d0, d1), max(d2, d3))
                    if localMax > 0 {
                        diffPixels += 1
                        if localMax > maxDiff {
                            maxDiff = localMax
                            worstX = x
                            worstY = y
                        }
                    }
                }
            }

            if logDiag {
                let msg = "pause-huile : tuiles-identiques \(label) · ecart max \(maxDiff)/255 · px differents \(diffPixels) · tuiles \(renderer.tiles.lastNonEmptyCount)/\(renderer.tiles.lastTotalTiles)\n"
                if let data = msg.data(using: .utf8) {
                    try? FileHandle.standardError.write(contentsOf: data)
                }
            }

            if maxDiff > 1 {
                return "\(label) : écart max \(maxDiff)/255 (\(diffPixels) px différents, pire en (\(worstX), \(worstY)))"
            }
        }

        return nil
    }

    private static func writeShaderError(_ message: String) {
        if let data = "pause-huile : shader : \(message)\n".data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }
}

// MARK: - États figés hors écran (--pause-snapshot <dossier>)

@MainActor
enum PHSnapshot {
    private static let dt: Double = 1.0 / 30.0
    private static let scale: CGFloat = 2.0
    private static let seed: UInt64 = 42
    private static let screenSize = CGSize(width: 1512, height: 982)
    private static let sRGB: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private struct SampleService {
        let id: ProviderID
        let percent: Double?
        let available: Bool
        let gradient: Bool

        var color: Color { Color(hex: id.defaultColorHex) }
        var label: String {
            if let p = percent, available { return Fmt.percent(p) }
            return "\u{2014}"
        }
    }

    private static let sampleServices: [SampleService] = [
        SampleService(id: .codex, percent: 10, available: true, gradient: false),
        SampleService(id: .claude, percent: 39, available: true, gradient: false),
        SampleService(id: .antigravity, percent: 36, available: true, gradient: true),
        SampleService(id: .copilot, percent: nil, available: false, gradient: false),
        SampleService(id: .cursor, percent: nil, available: false, gradient: false),
    ]

    static func run(to dir: String) async {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let renderer = PHRenderer(device: device)
        else {
            if let data = "pause-huile : Metal indisponible pour --pause-snapshot\n".data(using: .utf8) {
                try? FileHandle.standardError.write(contentsOf: data)
            }
            exit(1)
        }

        let pxW = Int(screenSize.width * scale)
        let pxH = Int(screenSize.height * scale)
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: pxW,
            height: pxH,
            mipmapped: false
        )
        texDesc.usage = [.renderTarget]
        texDesc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: texDesc) else {
            exit(1)
        }

        let providers = sampleServices.map(\.id)
        let sessions = makeSampleSessions()
        let labelItems = sampleServices.map { PHLabelItem(id: $0.id, label: $0.label, available: $0.available) }

        let rightLayout = EdgeLayout(s: 0.9, n: providers.count, edge: .right, sessions: true)
        let leftLayout = EdgeLayout(s: 0.9, n: providers.count, edge: .left, sessions: true)

        let rightParts = makeParts(layout: rightLayout)
        let leftParts = makeParts(layout: leftLayout)
        let rightAnchorImage = renderSessionRing(sessions: sessions, layout: rightLayout)
        let leftAnchorImage = renderSessionRing(sessions: sessions, layout: leftLayout)
        let rightLabelsImage = renderLabels(layout: rightLayout, items: labelItems)
        let leftLabelsImage = renderLabels(layout: leftLayout, items: labelItems)

        func makeSim(edge: DockEdge = .right, retracted: Bool = false, still: Bool = false) -> PHSimulation {
            let layout = edge == .right ? rightLayout : leftLayout
            let geom = PHGeometry.virtual(screen: screenSize, layout: layout, retracted: retracted)
            return PHSimulation(geometry: geom, providers: providers, seed: seed, still: still)
        }

        func advance(_ sim: PHSimulation, seconds: Double, mouse: CGPoint? = nil, velocity: CGVector = .zero) {
            let steps = Int((seconds / dt).rounded())
            for _ in 0..<steps {
                sim.step(dt: dt, mouse: mouse, mouseVelocity: velocity, buttonDown: false)
            }
        }

        func renderScene(name: String, sim: PHSimulation, showHalo: Bool) {
            let edge = sim.geometry.layout.edge
            let parts = edge == .right ? rightParts : leftParts
            let anchorImage = edge == .right ? rightAnchorImage : leftAnchorImage
            let labelsImage = edge == .right ? rightLabelsImage : leftLabelsImage

            guard let oilImage = renderOil(sim: sim, renderer: renderer, queue: queue, texture: texture) else {
                print("échec rendu \(name)")
                return
            }

            guard let finalImage = composeScene(
                sim: sim,
                oilImage: oilImage,
                labelsImage: labelsImage,
                parts: parts,
                anchorImage: anchorImage,
                showHalo: showHalo
            ) else {
                print("échec composition \(name)")
                return
            }

            let path = "\(dir)/\(name).png"
            if writePNG(finalImage, to: path) {
                print("écrit \(path)")
            } else {
                print("échec écriture \(path)")
            }
        }

        // 0. Repos : colAmt = 1, sheen = 0, gommettes à la taille des anneaux, libellés pleins.
        do {
            let sim = makeSim()
            renderScene(name: "pause-0-repos", sim: sim, showHalo: false)
        }

        // 1. Fonte : 0,8 s après melt().
        do {
            let sim = makeSim()
            sim.melt()
            advance(sim, seconds: 0.8)
            renderScene(name: "pause-1-fonte", sim: sim, showHalo: true)
        }

        // 2. Huile : 20 s d'huile.
        do {
            let sim = makeSim()
            sim.melt()
            advance(sim, seconds: 2.8 + 20.0)
            renderScene(name: "pause-2-huile", sim: sim, showHalo: true)
        }

        // 3. Peur : 20 s d'huile, souris à 30 pt du poisson Claude Code depuis 0,3 s.
        do {
            let sim = makeSim()
            sim.melt()
            advance(sim, seconds: 2.8 + 20.0)
            let mousePos: CGPoint
            if let claude = sim.fish.first(where: { $0.provider == .claude }) {
                mousePos = CGPoint(x: claude.p.x + 30, y: claude.p.y)
            } else {
                mousePos = CGPoint(x: screenSize.width * 0.5, y: screenSize.height * 0.5)
            }
            advance(sim, seconds: 0.3, mouse: mousePos)
            renderScene(name: "pause-3-peur", sim: sim, showHalo: true)
        }

        // 4. Éclat : 0,25 s après un clic court sur la plus grosse flaque.
        do {
            let sim = makeSim()
            sim.melt()
            advance(sim, seconds: 2.8 + 20.0)
            if let biggest = sim.blobs.filter({ !$0.fixed }).max(by: { $0.r < $1.r }) {
                sim.burst(id: biggest.id, power: 1)
            }
            advance(sim, seconds: 0.25)
            renderScene(name: "pause-4-eclat", sim: sim, showHalo: true)
        }

        // 5. Reformation : 1,0 s après reform().
        do {
            let sim = makeSim()
            sim.melt()
            advance(sim, seconds: 2.8 + 20.0)
            sim.reform()
            advance(sim, seconds: 1.0)
            renderScene(name: "pause-5-reforme", sim: sim, showHalo: false)
        }

        // 6. Bord gauche : 20 s d'huile au bord gauche.
        do {
            let sim = makeSim(edge: .left)
            sim.melt()
            advance(sim, seconds: 2.8 + 20.0)
            renderScene(name: "pause-6-gauche", sim: sim, showHalo: true)
        }

        // 7. Nature morte : mode still.
        do {
            let sim = makeSim(still: true)
            renderScene(name: "pause-7-nature-morte", sim: sim, showHalo: true)
        }

        // 8. Panneau rentré : 0,8 s après melt(), panneau rentré (F9).
        do {
            let sim = makeSim(retracted: true)
            sim.melt()
            advance(sim, seconds: 0.8)
            renderScene(name: "pause-8-rentre", sim: sim, showHalo: true)
        }
    }

    // MARK: Préparation des ressources

    private static func makeParts(layout: EdgeLayout) -> [ProviderID: PHFishParts] {
        var out: [ProviderID: PHFishParts] = [:]
        for sv in sampleServices {
            if let p = PHFishPainter.parts(
                for: sv.id,
                color: sv.color,
                gradient: sv.gradient,
                percent: sv.percent,
                available: sv.available,
                layout: layout
            ) {
                out[sv.id] = p
            }
        }
        return out
    }

    private static func makeSampleSessions() -> [AgentSession] {
        let now = Date()
        let phases: [AgentSession.Phase] = [.waiting, .waiting, .working, .working, .working, .idle, .idle]
        return phases.enumerated().map { idx, phase in
            AgentSession(
                id: "pause-sample-\(idx)",
                tool: idx % 2 == 0 ? .claude : .codex,
                name: "Session \(idx + 1)",
                folder: nil,
                phase: phase,
                since: now,
                host: .terminal,
                action: .none
            )
        }
    }

    private static func renderLabels(layout: EdgeLayout, items: [PHLabelItem]) -> CGImage? {
        let view = PHLabelsView(layout: layout, items: items, alpha: 1.0)
            .transaction { $0.animation = nil }
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        return renderer.cgImage
    }

    private static func renderSessionRing(sessions: [AgentSession], layout: EdgeLayout) -> (image: CGImage, size: CGSize)? {
        let size = CGSize(width: layout.colW, height: ceil(layout.ringD + 4))
        let view = SessionRingMark(sessions: sessions, layout: layout)
            .frame(width: size.width, height: size.height)
            .transaction { $0.animation = nil }
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let cg = renderer.cgImage else { return nil }
        return (cg, size)
    }

    // MARK: Rendu Metal hors écran et lecture

    private static func renderOil(
        sim: PHSimulation,
        renderer: PHRenderer,
        queue: MTLCommandQueue,
        texture: MTLTexture
    ) -> CGImage? {
        guard let cmd = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store

        renderer.encode(pass: pass, commandBuffer: cmd, sim: sim, pixelsPerPoint: scale)
        cmd.commit()
        cmd.waitUntilCompleted()

        let w = texture.width
        let h = texture.height
        let bytesPerRow = w * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * h)
        texture.getBytes(
            &bytes,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, w, h),
            mipmapLevel: 0
        )

        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: sRGB,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: Composition finale (fond, encre, libellés, poissons, anneau d'ancrage)

    private static func composeScene(
        sim: PHSimulation,
        oilImage: CGImage,
        labelsImage: CGImage?,
        parts: [ProviderID: PHFishParts],
        anchorImage: (image: CGImage, size: CGSize)?,
        showHalo: Bool
    ) -> CGImage? {
        let pxW = Int(screenSize.width * scale)
        let pxH = Int(screenSize.height * scale)
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: bitmapInfo.rawValue
        ) else { return nil }

        // Repère haut-gauche en points (+y vers le bas).
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: screenSize.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // 1. Fond : dégradé sombre, halos et deux fenêtres factices.
        drawBackdrop(in: ctx, size: screenSize)

        // 2. Encre Metal.
        PHFishPainter.drawTopDown(oilImage, in: CGRect(origin: .zero, size: screenSize), ctx: ctx)

        // 3. Libellés du panneau (pourcentages, roue, filet).
        if sim.labelsAlpha > 0.001, let labelsImage {
            let panelRect = sim.geometry.toScreen(
                CGRect(origin: .zero, size: CGSize(width: sim.geometry.layout.width, height: sim.geometry.layout.height))
            )
            ctx.saveGState()
            ctx.setAlpha(sim.labelsAlpha)
            PHFishPainter.drawTopDown(labelsImage, in: panelRect, ctx: ctx)
            ctx.restoreGState()
        }

        // 4. Poissons et gommettes.
        for f in sim.fish {
            if let p = parts[f.provider] {
                PHFishPainter.draw(f, parts: p, in: ctx)
            }
        }

        // 5. Anneau d'ancrage et son halo.
        let center = sim.geometry.anchorCenter
        if let anchorImage {
            let rect = CGRect(
                x: center.x - anchorImage.size.width * 0.5,
                y: center.y - anchorImage.size.height * 0.5,
                width: anchorImage.size.width,
                height: anchorImage.size.height
            )
            PHFishPainter.drawTopDown(anchorImage.image, in: rect, ctx: ctx)
        }

        if showHalo {
            let L = sim.geometry.layout
            let u = sim.geometry.u
            let radius: CGFloat
            let opacity: CGFloat
            if sim.isStill {
                radius = L.ringD * 0.5 + 5 * u
                opacity = 0.3
            } else {
                let pulse = 0.5 + 0.5 * sin(2.2 * sim.time)
                radius = L.ringD * 0.5 + 5 * u + 2 * u * CGFloat(pulse)
                opacity = 0.12 + 0.25 * CGFloat(pulse)
            }
            ctx.saveGState()
            ctx.setStrokeColor(hexCGColor(0xF5A524, alpha: opacity))
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }

    private static func drawBackdrop(in ctx: CGContext, size: CGSize) {
        let W = size.width
        let H = size.height

        // Base #0d1c1d
        ctx.setFillColor(hexCGColor(0x0D1C1D, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))

        // Halo 1 : #1f4446 à (18 %, 12 %)
        drawRadialHalo(
            in: ctx,
            center: CGPoint(x: W * 0.18, y: H * 0.12),
            rx: 720,
            ry: 480,
            colorHex: 0x1F4446
        )

        // Halo 2 : #1b3b3d à (80 %, 90 %)
        drawRadialHalo(
            in: ctx,
            center: CGPoint(x: W * 0.80, y: H * 0.90),
            rx: 540,
            ry: 420,
            colorHex: 0x1B3B3D
        )

        // Deux fenêtres factices #1a1c21 à coins de 12 pt
        drawMockWindow(
            in: ctx,
            rect: CGRect(x: W * 0.06, y: H * 0.16, width: W * 0.52, height: H * 0.58),
            lineCount: 16
        )
        drawMockWindow(
            in: ctx,
            rect: CGRect(x: W * 0.30, y: H * 0.58, width: W * 0.40, height: H * 0.30),
            lineCount: 7
        )
    }

    private static func drawRadialHalo(in ctx: CGContext, center: CGPoint, rx: CGFloat, ry: CGFloat, colorHex: UInt32) {
        let colors: [CGColor] = [hexCGColor(colorHex, alpha: 1), hexCGColor(colorHex, alpha: 0)]
        let locations: [CGFloat] = [0, 1]
        guard let grad = CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: locations) else { return }
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1, y: ry / rx)
        ctx.drawRadialGradient(
            grad,
            startCenter: .zero,
            startRadius: 0,
            endCenter: .zero,
            endRadius: rx,
            options: []
        )
        ctx.restoreGState()
    }

    private static func drawMockWindow(in ctx: CGContext, rect: CGRect, lineCount: Int) {
        let rounded = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)

        // Ombre portée et fond #1a1c21
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: sRGBColor(0, 0, 0, 0.45))
        ctx.addPath(rounded)
        ctx.setFillColor(hexCGColor(0x1A1C21, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()

        // Contenu découpé aux coins arrondis : barre de titre et lignes de code discrètes
        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.clip()

        let barRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 30)
        ctx.setFillColor(hexCGColor(0x23262C, alpha: 1))
        ctx.fill(barRect)

        let dots: [UInt32] = [0xFF5F57, 0xFEBC2E, 0x28C840]
        for (idx, hex) in dots.enumerated() {
            let cx = rect.minX + 18 + CGFloat(idx) * 20
            let cy = rect.minY + 15
            ctx.setFillColor(hexCGColor(hex, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: cx - 6, y: cy - 6, width: 12, height: 12))
        }

        // Lignes de texte factices très sobres pour le contraste des reflets
        let barColor = sRGBColor(0.78, 0.80, 0.83, 0.14)
        let accentColor = sRGBColor(0.51, 0.67, 1.0, 0.18)
        let widths: [CGFloat] = [0.22, 0.48, 0.36, 0.62, 0.44, 0.28, 0.55, 0.40]
        for i in 0..<lineCount {
            let y = rect.minY + 46 + CGFloat(i) * 22
            if y + 8 > rect.maxY - 12 { break }
            let indent: CGFloat = (i % 4 == 0) ? 0 : ((i % 4 == 3) ? 18 : 36)
            let w = (rect.width - 60) * widths[i % widths.count]
            ctx.setFillColor(i % 5 == 0 ? accentColor : barColor)
            let linePath = CGPath(roundedRect: CGRect(x: rect.minX + 18 + indent, y: y, width: min(w, rect.width - 36 - indent), height: 7), cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
            ctx.addPath(linePath)
            ctx.fillPath()
        }
        ctx.restoreGState()

        // Bordure discrète blanc 7 %
        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.setStrokeColor(sRGBColor(1, 1, 1, 0.07))
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func sRGBColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(colorSpace: sRGB, components: [r, g, b, a]) ?? CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private static func hexCGColor(_ hex: UInt32, alpha: CGFloat) -> CGColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return sRGBColor(r, g, b, alpha)
    }

    private static func writePNG(_ image: CGImage, to path: String) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            return true
        } catch {
            return false
        }
    }
}
