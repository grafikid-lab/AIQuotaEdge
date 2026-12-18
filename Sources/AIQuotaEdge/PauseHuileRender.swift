import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Metal
import SwiftUI
import simd

// MARK: - Shader Metal (source exacte du plan, Phase C4)

enum PHShader {
    static let source: String = """
#include <metal_stdlib>
using namespace metal;
struct Params { float4 view; float4 col; float4 lip; float4 amt; float4 look; };
// view : x temps (s), y pixels par point, z nombre de gouttes, w u = s / 0.9
// col, lip : centre x, y ; demi-largeur, demi-hauteur (pt, haut-gauche)
// amt : x colAmt, y sheen, z signe de l'ombre (+1 bord droit, -1 bord gauche), w ombre (= colAmt)
// look : réservé (0 partout depuis C4 : plus de veines)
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
// ws, rs : poids et rayons cumulés des gouttes proches (rayon local pour le bombé)
static float blobTerm(float d, float2 p, float4 b, float wob, float k, thread float &ws, thread float &rs) {
  float2 q = p - b.xy; float l = length(q);
  if (l - b.z * 1.5 - k > d) return d;          // trop loin : sans effet sur le résultat
  float rr = b.z;
  if (b.w != 0.0 || wob != 0.0) {
    float2 v = q / max(l, 1e-3);
    float s3 = 3.0 * v.y - 4.0 * v.y * v.y * v.y;
    float c2 = v.x * v.x - v.y * v.y;
    rr *= 1.0 + s3 * b.w + c2 * wob;
  }
  float w = exp(-max(l - rr, 0.0) / k);       // 1 dans la goutte, décroît au-dehors
  ws += w; rs += w * b.z;
  return smin(d, l - rr, k);
}
// Mercure (phase C4) : perles de laque noire bombées, liseré argent, sans or ni veines
static float4 shade(float2 p, float d, float rLoc, constant Params &P) {
  float ppp = P.view.y, u = P.view.w, sheen = P.amt.y;
  float depth = clamp(0.85 * rLoc, 3.0 * u, 32.0 * u);   // bombé de 32u, réduit sur les petites billes
  float tt = clamp(-d / depth, 0.0, 1.0);
  float h = sqrt(1.0 - (1.0 - tt) * (1.0 - tt));
  // Normale : pente de h calculée au pixel, gradient de d (lent) pris au quad : pas de blocs de 2 px dans les reflets
  float2 gd = float2(dfdx(d), dfdy(d)) * ppp; float gl = length(gd);   // dérivées avant tout retour
  float slope = tt < 1.0 ? min((1.0 - tt) / max(h, 1e-4), 12.0) : 0.0;
  slope *= smoothstep(0.3, 0.8, gl);                                // sommet d'une petite bille : gradient nul, pas de croix
  float3 n = normalize(float3(gd * (0.55 * slope), 1.0));
  float dOff = gl > 1e-4 ? d - dot(gd / gl, float2(7.0, 12.0) * u) : d;
  float sh = 0.0;
  if (P.amt.w > 0.01) { float ds = colField(p - float2(-4.0 * u * P.amt.z, 10.0 * u), P); sh = 0.45 * P.amt.w * (1.0 - smoothstep(-8.0 * u, 20.0 * u, ds)); }
  if (d > 0.0) sh = max(sh, 0.62 * sheen * (1.0 - smoothstep(-8.0 * u, 34.0 * u, dOff)));   // ombre portée vers le bas à droite
  float a = 1.0 - smoothstep(-0.7 / ppp, 0.7 / ppp, d);
  if (quad_all(a <= 0.0 && sh <= 0.002)) return float4(0.0);       // quad entier vide
  float3 Ld = normalize(float3(-0.55, -0.65, 0.9));                // lumière du haut à gauche, y vers le bas
  float nh = max(dot(n, normalize(Ld + float3(0, 0, 1))), 0.0);
  float edge = smoothstep(-1.9, -0.7, d) * (1.0 - smoothstep(-0.7, 0.45, d));   // liseré, en points
  float2 n2 = n.xy / max(length(n.xy), 1e-3);
  float facing = dot(n2, normalize(Ld.xy));
  float zone = smoothstep(0.015, 0.06, tt) * (1.0 - smoothstep(0.16, 0.34, tt));
  float crescent = zone * smoothstep(0.55, 0.93, facing);
  float back = zone * smoothstep(0.75, 0.97, -facing) * 0.25;      // reflet secondaire en contre-jour
  float3 col = mix(float3(0.035, 0.035, 0.04), float3(0.008, 0.007, 0.006), sheen)   // encre du panneau au repos
    + float3(1.0) * crescent * 0.9 * sheen
    + float3(0.85, 0.8, 0.75) * back * sheen
    + float3(1.0, 0.97, 0.92) * pow(nh, 220.0) * 1.1 * sheen
    + float3(0.8, 0.75, 0.7) * pow(nh, 10.0) * 0.045 * sheen
    + float3(0.62, 0.62, 0.66) * 0.55 * edge * sheen;              // liseré argent discret
  return float4(col * a, a + (1.0 - a) * sh);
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
  float k = 16.0 * P.view.w;                // raccord serré : amas à lobes ronds
  float d = colField(p, P);
  float ws = 0.0, rs = 0.0;
  int n = int(P.view.z);
  for (int i = 0; i < n; i++) {
    d = blobTerm(d, p, blobs[i], wob[i], k, ws, rs);
  }
  return shade(p, d, ws > 1e-3 ? rs / ws : 1e5, P);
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
  float k = 16.0 * P.view.w;                // raccord serré : amas à lobes ronds
  float d = colField(p, P);
  float ws = 0.0, rs = 0.0;
  uint2 rg = ranges[in.tile];
  for (uint j = rg.x; j < rg.x + rg.y; j++) {
    ushort i = index[j]; d = blobTerm(d, p, blobs[i], wob[i], k, ws, rs);
  }
  return shade(p, d, ws > 1e-3 ? rs / ws : 1e5, P);
}
// Koïs (phase C2) : bande de triangles par pose, texture prémultipliée, mélange « over »
struct KoiVert { float2 pos; float2 uv; };      // pos : points de l'écran, haut-gauche ; uv : texture (ombre : -1 à 1)
struct KoiOut { float4 position [[position]]; float2 uv; };
vertex KoiOut koi_vertex(uint vid [[vertex_id]], constant KoiVert *v [[buffer(0)]], constant float2 &screenPt [[buffer(4)]]) {
  float2 pt = v[vid].pos;
  KoiOut o; o.position = float4(pt.x / screenPt.x * 2.0 - 1.0, 1.0 - pt.y / screenPt.y * 2.0, 0, 1); o.uv = v[vid].uv; return o;
}
// look : x opacité, y 0 texture du koï, 1 ombre douce (ellipse noire 42 % au centre, nulle au bord)
fragment float4 koi_fragment(KoiOut in [[stage_in]], texture2d<float> tex [[texture(0)]], constant float2 &look [[buffer(0)]]) {
  constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
  if (look.y > 0.5) return float4(0.0, 0.0, 0.0, 0.42 * look.x * max(1.0 - length(in.uv), 0.0));
  return tex.sample(s, in.uv) * look.x;
}
// Glitch ASCII des koïs (phase C5) : bandes décalées, caractères vert d'eau sur la grille de l'écran et barres cyan
struct GlitchParams {
  float4 box;     // x0, y0, bw, bh (pt)
  int4 grid;      // cols, rows, phase (1 entrée, 2 ASCII, 3 sortie), réservé
  float4 fx;      // asc, shake, grow, ppp
  int4 timing;    // step (floor 20 t), tick (floor 12 t), jitTick (floor 8 t), graine
};
static float glHash(int a, int b, int c) {
  uint h = uint(a) * 374761393u + uint(b) * 668265263u + uint(c) * 1274126177u;
  h = (h ^ (h >> 13u)) * 1274126177u;
  return float(h ^ (h >> 16u)) * (1.0 / 4294967296.0);
}
fragment float4 glitch_fragment(KoiOut in [[stage_in]],
                                texture2d<float> koiTex [[texture(0)]],
                                texture2d<float> atlasTex [[texture(1)]],
                                constant GlitchParams &G [[buffer(0)]]) {
  constexpr sampler sLin(filter::linear, address::clamp_to_edge);
  float bw = G.box.z, bh = G.box.w;
  float2 loc = in.uv * float2(bw, bh);
  int r = clamp(int(floor(loc.y / 8.0)), 0, G.grid.y - 1);
  int gy = int(round(G.box.y / 8.0)) + r;
  int step = G.timing.x;
  int tick = G.timing.y;
  int jitTick = G.timing.z;
  int sd = G.timing.w;
  float4 out = float4(0.0);

  if (glHash(gy, step, sd) >= G.fx.x) {
    // Bande de l'illustration décalée horizontalement
    float off = (glHash(gy, step, sd + 7) - 0.5) * 36.0 * G.fx.y;
    float sx = loc.x - off;
    if (sx >= 0.0 && sx < bw) {
      out = koiTex.sample(sLin, float2(sx / bw, loc.y / bh));
    }
  } else {
    // Ligne de caractères ; saut occasionnel d'une case (± 5 pt)
    float jit = glHash(gy, jitTick, sd + 3) < 0.04
      ? 5.0 * (glHash(gy, step, 9) < 0.5 ? -1.0 : 1.0)
      : 0.0;
    float jx = loc.x - jit;
    if (jx >= 0.0 && jx < bw) {
      int c = int(floor(jx / 5.0));
      if (c >= 0 && c < G.grid.x) {
        const float2 samples[4] = {
          float2(0.3, 0.3), float2(0.7, 0.3),
          float2(0.3, 0.7), float2(0.7, 0.7)
        };
        float4 best = float4(0.0);
        for (int si = 0; si < 4; si++) {
          float2 suv = float2((float(c) + samples[si].x) * 5.0 / bw,
                              (float(r) + samples[si].y) * 8.0 / bh);
          float4 sp = koiTex.sample(sLin, suv);
          if (sp.a > best.a) best = sp;
        }
        if (best.a >= 0.2) {
          int gx = int(round(G.box.x / 5.0)) + c;
          float h = glHash(gx, gy, tick + sd);
          if (h >= 0.05) {
            float3 rgb = clamp(best.rgb / max(best.a, 1e-4), 0.0, 1.0);
            float lum = 0.3 * rgb.r + 0.59 * rgb.g + 0.11 * rgb.b;
            int baseIdx, setLen;
            if (lum > 0.7) { baseIdx = 0; setLen = 8; }
            else if (lum > 0.4) { baseIdx = 8; setLen = 12; }
            else { baseIdx = 20; setLen = 8; }
            int chOffset = min(int(floor(glHash(gx, gy, tick * 3 + sd) * float(setLen))), setLen - 1);
            int chIdx = baseIdx + chOffset;
            float cellU = (jx - float(c) * 5.0) / 5.0;
            float cellV = (loc.y - float(r) * 8.0) / 8.0;
            float cellW = max(5.0 * G.fx.w, 1.0);
            float padU = 0.5 / cellW;
            float atlasU = (float(chIdx) + clamp(cellU, padU, 1.0 - padU)) / 28.0;
            float cov = atlasTex.sample(sLin, float2(atlasU, clamp(cellV, 0.0, 1.0))).r;
            float tMix = h > 0.85 ? 1.0 : 0.3;
            float3 mint = float3(175.0, 240.0, 215.0) / 255.0;
            float3 col = mix(mint, rgb, tMix);
            float alpha = best.a * G.fx.z * cov;
            out = float4(col * alpha, alpha);
          }
        }
      }
    }
  }

  // Barres cyan ou blanc bleuté par-dessus les bandes et les caractères
  int phase = G.grid.z;
  int nb = (phase == 2) ? (glHash(step, 1, sd) < 0.08 ? 1 : 0) : (2 + int(floor(3.0 * G.fx.y)));
  for (int k = 0; k < nb; k++) {
    float bx = glHash(k, step, sd + 13) * bw * 0.7;
    float by = glHash(k, step, sd + 11) * bh;
    float w = 12.0 + glHash(k, step, sd + 17) * 46.0;
    float h = 2.0 + glHash(k, step, sd + 19) * 4.0;
    if (loc.x >= bx && loc.x < bx + w && loc.y >= by && loc.y < by + h) {
      bool isCyan = glHash(k, step, sd + 23) < 0.7;
      float3 bCol = isCyan ? float3(70.0, 215.0, 225.0) / 255.0 : float3(235.0, 250.0, 255.0) / 255.0;
      float bA = isCyan ? 0.85 : 0.80;
      out = float4(bCol * bA, bA) + out * (1.0 - bA);
    }
  }
  return out;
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
    /// Durée CPU du tri des tuiles de la dernière image (ms), hors attente du sémaphore GPU.
    private(set) var lastSortMs: Double = 0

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
        let t0 = DispatchTime.now().uptimeNanoseconds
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

        // Passe 1a : activation des tuiles pouvant contenir un pixel visible ou son ombre portée (1.5 r + 56u + 1).
        // Passe 1b : affectation des gouttes aux tuiles actives avec portée élargie (1.5 r + 72u)
        // afin de couvrir le chaînage de smin et l'ombre portée sans activer de tuiles vides.
        let k = 16.0 * u
        let shadowPad = 40.0 * u
        for i in 0..<blobCount {
            let b = sim.blobs[i]
            let activeReach = 1.5 * b.r + k + shadowPad + 1.0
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
            let listReach = 1.5 * b.r + 2.0 * k + shadowPad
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
        let tWaitStart = DispatchTime.now().uptimeNanoseconds
        inflightSemaphore.wait()
        let tWaitEnd = DispatchTime.now().uptimeNanoseconds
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

        let t1 = DispatchTime.now().uptimeNanoseconds
        let cpuPart1 = tWaitStart >= t0 ? (tWaitStart - t0) : 0
        let cpuPart2 = t1 >= tWaitEnd ? (t1 - tWaitEnd) : 0
        lastSortMs = Double(cpuPart1 + cpuPart2) / 1_000_000.0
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
    var look: SIMD4<Float>
}

/// Sommet d'un bandeau de koï ou de son ombre (aligné sur KoiVert dans le shader).
struct PHKoiVert {
    var pos: SIMD2<Float>
    var uv: SIMD2<Float>
}

/// Jeu des trois poses mipmappées d'un koï pour un service.
struct PHKoiTextureSet {
    let gauche: MTLTexture
    let centre: MTLTexture
    let droite: MTLTexture
}

/// Paramètres du fragment shader glitch_fragment (alignés sur GlitchParams).
struct PHGlitchParams {
    var box: SIMD4<Float>
    var grid: SIMD4<Int32>
    var fx: SIMD4<Float>
    var timing: SIMD4<Int32>
}

/// Grille écran d'un koï en glitch (carré de côté 1.25 Lk arrondi aux cases de 5 x 8 pt).
struct PHGlitchGrid {
    let x0: Float
    let y0: Float
    let cols: Int
    let rows: Int
    let bw: Float
    let bh: Float

    var rect: CGRect {
        CGRect(x: CGFloat(x0), y: CGFloat(y0), width: CGFloat(bw), height: CGFloat(bh))
    }
}

/// Compile le shader Metal à l'exécution et encode le rendu de l'encre et des koïs dans la même passe.
final class PHRenderer {
    static let maxBlobs = 64
    private static let koiSections = 24
    private static let glitchChars = "@#%0B8&$01()[]{}<>?5+=:;*-~."
    private static let sRGB: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    let device: MTLDevice
    let fullPipeline: MTLRenderPipelineState
    let tilePipeline: MTLRenderPipelineState
    let koiPipeline: MTLRenderPipelineState
    let glitchPipeline: MTLRenderPipelineState?
    let tiles: PHTiles

    /// Rendu en tuiles actif par défaut ; AIQUOTAEDGE_PAUSE_TILES=0 force le plein écran.
    var useTiles: Bool
    /// Durée CPU du tri des tuiles lors du dernier appel encode (ms, 0 en plein écran).
    private(set) var lastSortMs: Double = 0

    private var blobBytes = [SIMD4<Float>](repeating: .zero, count: maxBlobs)
    private var wobBytes = [Float](repeating: 0, count: maxBlobs)

    private var koiTextures: [ProviderID: PHKoiTextureSet] = [:]
    private var glitchTextures: [ProviderID: MTLTexture] = [:]
    private var glyphAtlas: MTLTexture?
    private var glyphAtlasPPP: CGFloat = 0
    private var koiBodyVerts = [PHKoiVert](repeating: PHKoiVert(pos: .zero, uv: .zero), count: (koiSections + 1) * 2)
    private var koiShadowVerts = [PHKoiVert](repeating: PHKoiVert(pos: .zero, uv: .zero), count: 4)
    private var glitchQuadVerts = [PHKoiVert](repeating: PHKoiVert(pos: .zero, uv: .zero), count: 4)

    init?(device: MTLDevice) {
        self.device = device
        self.tiles = PHTiles(device: device)
        self.useTiles = ProcessInfo.processInfo.environment["AIQUOTAEDGE_PAUSE_TILES"] != "0"
        do {
            let library = try device.makeLibrary(source: PHShader.source, options: nil)
            guard let fullV = library.makeFunction(name: "full_vertex"),
                  let fullF = library.makeFunction(name: "full_fragment"),
                  let tileV = library.makeFunction(name: "tile_vertex"),
                  let tileF = library.makeFunction(name: "tile_fragment"),
                  let koiV = library.makeFunction(name: "koi_vertex"),
                  let koiF = library.makeFunction(name: "koi_fragment")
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

            let koiDesc = MTLRenderPipelineDescriptor()
            koiDesc.vertexFunction = koiV
            koiDesc.fragmentFunction = koiF
            koiDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
            koiDesc.colorAttachments[0].isBlendingEnabled = true
            koiDesc.colorAttachments[0].rgbBlendOperation = .add
            koiDesc.colorAttachments[0].alphaBlendOperation = .add
            koiDesc.colorAttachments[0].sourceRGBBlendFactor = .one
            koiDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
            koiDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            koiDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

            self.fullPipeline = try device.makeRenderPipelineState(descriptor: fullDesc)
            self.tilePipeline = try device.makeRenderPipelineState(descriptor: tileDesc)
            self.koiPipeline = try device.makeRenderPipelineState(descriptor: koiDesc)

            if let glitchF = library.makeFunction(name: "glitch_fragment") {
                let glitchDesc = MTLRenderPipelineDescriptor()
                glitchDesc.vertexFunction = koiV
                glitchDesc.fragmentFunction = glitchF
                glitchDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
                glitchDesc.colorAttachments[0].isBlendingEnabled = true
                glitchDesc.colorAttachments[0].rgbBlendOperation = .add
                glitchDesc.colorAttachments[0].alphaBlendOperation = .add
                glitchDesc.colorAttachments[0].sourceRGBBlendFactor = .one
                glitchDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
                glitchDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                glitchDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
                do {
                    self.glitchPipeline = try device.makeRenderPipelineState(descriptor: glitchDesc)
                } catch {
                    Self.writeShaderError("glitch : \(error.localizedDescription)")
                    self.glitchPipeline = nil
                }
            } else {
                Self.writeShaderError("fonction glitch_fragment introuvable")
                self.glitchPipeline = nil
            }
        } catch {
            Self.writeShaderError(error.localizedDescription)
            return nil
        }
    }

    /// Charge une fois les textures mipmappées des koïs demandés depuis le paquet d'application.
    func loadKoiTextures(for providers: [ProviderID], commandQueue: MTLCommandQueue) {
        koiTextures.removeAll(keepingCapacity: true)
        var toMipmap: [MTLTexture] = []
        toMipmap.reserveCapacity(providers.count * 3)

        for id in providers {
            guard let gauche = loadSingleKoiTexture(provider: id, pose: "gauche"),
                  let centre = loadSingleKoiTexture(provider: id, pose: "centre"),
                  let droite = loadSingleKoiTexture(provider: id, pose: "droite")
            else {
                Self.writeKoiMissingError(id)
                continue
            }
            koiTextures[id] = PHKoiTextureSet(gauche: gauche, centre: centre, droite: droite)
            toMipmap.append(gauche)
            toMipmap.append(centre)
            toMipmap.append(droite)
        }

        if !toMipmap.isEmpty,
           let cmd = commandQueue.makeCommandBuffer(),
           let blit = cmd.makeBlitCommandEncoder() {
            for tex in toMipmap {
                blit.generateMipmaps(for: tex)
            }
            blit.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
        }
    }

    /// Libère les textures des koïs, les textures hors écran du glitch et l'atlas en fin de pause.
    func releaseKoiTextures() {
        koiTextures.removeAll()
        glitchTextures.removeAll()
        glyphAtlas = nil
        glyphAtlasPPP = 0
    }

    /// Indique si le corps illustré du koï est disponible pour ce service.
    func hasKoi(for provider: ProviderID) -> Bool {
        koiTextures[provider] != nil
    }

    private func loadSingleKoiTexture(provider: ProviderID, pose: String) -> MTLTexture? {
        let subdir = "pause-huile/koi/\(provider.rawValue)"
        guard let url = Bundle.main.url(forResource: pose, withExtension: "png", subdirectory: subdir),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else {
            return nil
        }

        let w = cgImage.width
        let h = cgImage.height
        guard w > 0 && h > 0 else { return nil }

        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * h)
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: Self.sRGB,
                      bitmapInfo: bitmapInfo.rawValue
                  )
            else {
                return false
            }
            ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: w,
            height: h,
            mipmapped: true
        )
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }

        var uploaded = false
        pixels.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                tex.replace(
                    region: MTLRegionMake2D(0, 0, w, h),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: bytesPerRow
                )
                uploaded = true
            }
        }
        return uploaded ? tex : nil
    }

    /// Calcule le carré calé sur la grille de l'écran (cases de 5 x 8 pt) autour d'un koï en glitch.
    static func glitchGrid(for f: PHFish, layout: EdgeLayout) -> PHGlitchGrid {
        let Lk = Float(2.6 * layout.ringD)
        let S = 1.25 * Lk
        let cw: Float = 5.0
        let ch: Float = 8.0
        let x0 = floor((Float(f.p.x) - S * 0.5) / cw) * cw
        let y0 = floor((Float(f.p.y) - S * 0.5) / ch) * ch
        let cols = Int(ceil(S / cw)) + 1
        let rows = Int(ceil(S / ch)) + 1
        return PHGlitchGrid(
            x0: x0,
            y0: y0,
            cols: cols,
            rows: rows,
            bw: Float(cols) * cw,
            bh: Float(rows) * ch
        )
    }

    private struct PreparedGlitch {
        let texture: MTLTexture
        let atlas: MTLTexture
        let grid: PHGlitchGrid
        let phase: Int
        let u: Float
    }

    /// Encode les passes hors écran des koïs en glitch puis la passe principale (encre et koïs).
    func encode(
        pass: MTLRenderPassDescriptor,
        commandBuffer: MTLCommandBuffer,
        sim: PHSimulation,
        pixelsPerPoint: CGFloat,
        useTiles overrideTiles: Bool? = nil
    ) {
        // Passes hors écran des koïs en glitch avant d'ouvrir la passe principale.
        let preparedGlitches = prepareGlitches(
            commandBuffer: commandBuffer,
            sim: sim,
            pixelsPerPoint: pixelsPerPoint
        )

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
            amt: SIMD4<Float>(Float(sim.colAmt), Float(sim.sheen), Float(sim.geometry.shadowSign), Float(sim.colAmt)),
            look: SIMD4<Float>(0, 0, 0, 0)
        )

        let renderScreenSize: CGSize
        if let tex = pass.colorAttachments[0].texture, pixelsPerPoint > 0 {
            renderScreenSize = CGSize(
                width: CGFloat(tex.width) / pixelsPerPoint,
                height: CGFloat(tex.height) / pixelsPerPoint
            )
        } else {
            renderScreenSize = sim.geometry.screenSize
        }
        var screenPt = SIMD2<Float>(Float(renderScreenSize.width), Float(renderScreenSize.height))

        let drawTiled = overrideTiles ?? self.useTiles
        var encodedOil = false
        if drawTiled,
           let prepared = tiles.prepare(
               sim: sim,
               blobCount: count,
               screenSize: renderScreenSize,
               commandBuffer: commandBuffer
           ) {
            screenPt = prepared.screenPt
            if prepared.nonEmptyCount > 0 {
                encoder.setRenderPipelineState(tilePipeline)
                encoder.setVertexBuffer(prepared.slot.rects, offset: 0, index: 3)
                encoder.setVertexBytes(&screenPt, length: MemoryLayout<SIMD2<Float>>.stride, index: 4)
                encoder.setFragmentBytes(&params, length: MemoryLayout<PHParams>.stride, index: 0)
                if bindOilFragmentArrays(encoder: encoder) {
                    encoder.setFragmentBuffer(prepared.slot.ranges, offset: 0, index: 5)
                    encoder.setFragmentBuffer(prepared.slot.indices, offset: 0, index: 6)
                    encoder.drawPrimitives(
                        type: .triangleStrip,
                        vertexStart: 0,
                        vertexCount: 4,
                        instanceCount: prepared.nonEmptyCount
                    )
                }
            }
            encodedOil = true
            lastSortMs = tiles.lastSortMs
        }

        if !encodedOil {
            lastSortMs = 0
            encoder.setRenderPipelineState(fullPipeline)
            encoder.setFragmentBytes(&params, length: MemoryLayout<PHParams>.stride, index: 0)
            if bindOilFragmentArrays(encoder: encoder) {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }

        // Koïs dessinés dans la même passe après l'huile (ombre puis corps, ou glitch ASCII).
        encodeKois(
            encoder: encoder,
            sim: sim,
            screenPt: &screenPt,
            pixelsPerPoint: pixelsPerPoint,
            glitches: preparedGlitches
        )
        encoder.endEncoding()
    }

    /// Rend hors écran le corps seul de chaque koï actuellement en glitch dans une texture dédiée.
    private func prepareGlitches(
        commandBuffer: MTLCommandBuffer,
        sim: PHSimulation,
        pixelsPerPoint: CGFloat
    ) -> [ProviderID: PreparedGlitch] {
        guard glitchPipeline != nil, !koiTextures.isEmpty, !sim.fish.isEmpty else { return [:] }

        var active: [(PHFish, Int, Double)] = []
        for f in sim.fish {
            guard Float(f.grow) >= 0.02, koiTextures[f.provider] != nil else { continue }
            let gl = sim.glitchPhase(for: f)
            if gl.phase > 0 {
                active.append((f, gl.phase, gl.u))
            }
        }
        guard !active.isEmpty else { return [:] }
        guard let atlas = ensureGlyphAtlas(pixelsPerPoint: pixelsPerPoint) else { return [:] }

        let Lk = Float(2.6 * sim.geometry.layout.ringD)
        let ppp = max(pixelsPerPoint, 1.0)
        var out: [ProviderID: PreparedGlitch] = [:]
        out.reserveCapacity(active.count)

        for (f, phase, u) in active {
            guard let set = koiTextures[f.provider] else { continue }
            let grid = Self.glitchGrid(for: f, layout: sim.geometry.layout)
            let pxW = max(1, Int(ceil(CGFloat(grid.bw) * ppp)))
            let pxH = max(1, Int(ceil(CGFloat(grid.bh) * ppp)))
            guard let offTex = ensureGlitchTexture(for: f.provider, width: pxW, height: pxH) else {
                continue
            }

            let offPass = MTLRenderPassDescriptor()
            offPass.colorAttachments[0].texture = offTex
            offPass.colorAttachments[0].loadAction = .clear
            offPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            offPass.colorAttachments[0].storeAction = .store

            guard let offEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: offPass) else {
                continue
            }
            var offScreenPt = SIMD2<Float>(grid.bw, grid.bh)
            offEncoder.setRenderPipelineState(koiPipeline)
            offEncoder.setVertexBytes(&offScreenPt, length: MemoryLayout<SIMD2<Float>>.stride, index: 4)

            let g = Float(f.grow)
            let k = 0.45 + 0.55 * g
            let theta = Float(f.a) + Float.pi * 0.5
            let cosT = cos(theta)
            let sinT = sin(theta)
            let fx = Float(f.p.x) - grid.x0
            let fy = Float(f.p.y) - grid.y0

            encodeKoiBody(
                encoder: offEncoder,
                fish: f,
                set: set,
                fx: fx,
                fy: fy,
                g: g,
                k: k,
                cosT: cosT,
                sinT: sinT,
                Lk: Lk
            )
            offEncoder.endEncoding()

            out[f.provider] = PreparedGlitch(
                texture: offTex,
                atlas: atlas,
                grid: grid,
                phase: phase,
                u: Float(u)
            )
        }
        return out
    }

    private func ensureGlitchTexture(for provider: ProviderID, width: Int, height: Int) -> MTLTexture? {
        if let existing = glitchTextures[provider], existing.width == width, existing.height == height {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        glitchTextures[provider] = tex
        return tex
    }

    private func ensureGlyphAtlas(pixelsPerPoint: CGFloat) -> MTLTexture? {
        let ppp = max(pixelsPerPoint, 1.0)
        if let existing = glyphAtlas, abs(glyphAtlasPPP - ppp) < 1e-3 {
            return existing
        }
        guard let built = makeGlyphAtlas(pixelsPerPoint: ppp) else { return nil }
        glyphAtlas = built
        glyphAtlasPPP = ppp
        return built
    }

    /// Rend l'atlas des 28 caractères en r8Unorm (une ligne de cases de 5 ppp x 8 ppp) par Core Text.
    private func makeGlyphAtlas(pixelsPerPoint: CGFloat) -> MTLTexture? {
        let chars = Array(Self.glitchChars)
        let count = chars.count
        let cellW = max(1, Int((5.0 * pixelsPerPoint).rounded()))
        let cellH = max(1, Int((8.0 * pixelsPerPoint).rounded()))
        let atlasW = cellW * count
        let atlasH = cellH

        var pixels = [UInt8](repeating: 0, count: atlasW * atlasH)
        let graySpace = CGColorSpaceCreateDeviceGray()
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, 8.0 * pixelsPerPoint, nil)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let white = CGColor(colorSpace: graySpace, components: [1.0, 1.0]) ?? CGColor(gray: 1.0, alpha: 1.0)

        let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: atlasW,
                      height: atlasH,
                      bitsPerComponent: 8,
                      bytesPerRow: atlasW,
                      space: graySpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  )
            else {
                return false
            }
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: atlasW, height: atlasH))
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setShouldSmoothFonts(false)
            ctx.textMatrix = .identity

            let baselineY = (CGFloat(cellH) - (ascent - descent)) * 0.5
            for (idx, ch) in chars.enumerated() {
                let attrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
                ]
                let attrStr = NSAttributedString(string: String(ch), attributes: attrs)
                let line = CTLineCreateWithAttributedString(attrStr)
                let adv = CTLineGetTypographicBounds(line, nil, nil, nil)
                let cellX = CGFloat(idx * cellW)
                let drawX = cellX + (CGFloat(cellW) - CGFloat(adv)) * 0.5

                ctx.saveGState()
                ctx.clip(to: CGRect(x: cellX, y: 0, width: CGFloat(cellW), height: CGFloat(cellH)))
                ctx.textPosition = CGPoint(x: drawX, y: baselineY)
                CTLineDraw(line, ctx)
                ctx.restoreGState()
            }
            return true
        }
        guard drawn else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm,
            width: atlasW,
            height: atlasH,
            mipmapped: false
        )
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }

        var uploaded = false
        pixels.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                tex.replace(
                    region: MTLRegionMake2D(0, 0, atlasW, atlasH),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: atlasW
                )
                uploaded = true
            }
        }
        return uploaded ? tex : nil
    }

    private func bindOilFragmentArrays(encoder: MTLRenderCommandEncoder) -> Bool {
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
        return hasBlobs && hasWob
    }

    private func encodeKois(
        encoder: MTLRenderCommandEncoder,
        sim: PHSimulation,
        screenPt: inout SIMD2<Float>,
        pixelsPerPoint: CGFloat,
        glitches: [ProviderID: PreparedGlitch]
    ) {
        guard !koiTextures.isEmpty, !sim.fish.isEmpty else { return }
        guard sim.fish.contains(where: { $0.grow >= 0.02 && koiTextures[$0.provider] != nil }) else { return }

        let Lk = Float(2.6 * sim.geometry.layout.ringD)
        let step = Int32(floor(sim.time * 20.0))
        let tick = Int32(floor(sim.time * 12.0))
        let jitTick = Int32(floor(sim.time * 8.0))
        let ppp = Float(max(pixelsPerPoint, 1.0))

        var boundGlitchPipeline: Bool?

        for f in sim.fish {
            let g = Float(f.grow)
            guard g >= 0.02, let set = koiTextures[f.provider] else { continue }

            if let gl = glitches[f.provider], let gPipe = glitchPipeline {
                if boundGlitchPipeline != true {
                    encoder.setRenderPipelineState(gPipe)
                    encoder.setVertexBytes(&screenPt, length: MemoryLayout<SIMD2<Float>>.stride, index: 4)
                    boundGlitchPipeline = true
                }

                let grid = gl.grid
                let x0 = grid.x0
                let y0 = grid.y0
                let x1 = x0 + grid.bw
                let y1 = y0 + grid.bh
                glitchQuadVerts[0] = PHKoiVert(pos: SIMD2<Float>(x0, y0), uv: SIMD2<Float>(0, 0))
                glitchQuadVerts[1] = PHKoiVert(pos: SIMD2<Float>(x1, y0), uv: SIMD2<Float>(1, 0))
                glitchQuadVerts[2] = PHKoiVert(pos: SIMD2<Float>(x0, y1), uv: SIMD2<Float>(0, 1))
                glitchQuadVerts[3] = PHKoiVert(pos: SIMD2<Float>(x1, y1), uv: SIMD2<Float>(1, 1))

                let asc: Float = gl.phase == 1 ? gl.u : (gl.phase == 2 ? 1.0 : 1.0 - gl.u)
                let shake: Float = gl.phase == 2 ? 0.0 : sin(Float.pi * gl.u)
                var gParams = PHGlitchParams(
                    box: SIMD4<Float>(x0, y0, grid.bw, grid.bh),
                    grid: SIMD4<Int32>(Int32(grid.cols), Int32(grid.rows), Int32(gl.phase), 0),
                    fx: SIMD4<Float>(asc, shake, g, ppp),
                    timing: SIMD4<Int32>(step, tick, jitTick, Int32(bitPattern: f.glitchSeed))
                )

                encoder.setFragmentTexture(gl.texture, index: 0)
                encoder.setFragmentTexture(gl.atlas, index: 1)
                encoder.setFragmentBytes(&gParams, length: MemoryLayout<PHGlitchParams>.stride, index: 0)
                glitchQuadVerts.withUnsafeBytes { raw in
                    if let base = raw.baseAddress, raw.count > 0 {
                        encoder.setVertexBytes(base, length: raw.count, index: 0)
                        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                    }
                }
                continue
            }

            if boundGlitchPipeline != false {
                encoder.setRenderPipelineState(koiPipeline)
                encoder.setVertexBytes(&screenPt, length: MemoryLayout<SIMD2<Float>>.stride, index: 4)
                boundGlitchPipeline = false
            }

            let k = 0.45 + 0.55 * g
            let theta = Float(f.a) + Float.pi * 0.5
            let cosT = cos(theta)
            let sinT = sin(theta)
            let fx = Float(f.p.x)
            let fy = Float(f.p.y)

            // 1. Ombre douce sous le poisson (décalage vers le bas à droite, lumière du haut à gauche).
            let shadowCx = fx + k * 0.04 * Lk
            let shadowCy = fy + k * 0.07 * Lk
            let hx = k * 0.21 * Lk
            let hy = k * 0.5 * Lk
            let ux = SIMD2<Float>(cosT, sinT)
            let uy = SIMD2<Float>(-sinT, cosT)
            let center = SIMD2<Float>(shadowCx, shadowCy)

            koiShadowVerts[0] = PHKoiVert(pos: center - hx * ux - hy * uy, uv: SIMD2<Float>(-1, -1))
            koiShadowVerts[1] = PHKoiVert(pos: center + hx * ux - hy * uy, uv: SIMD2<Float>(1, -1))
            koiShadowVerts[2] = PHKoiVert(pos: center - hx * ux + hy * uy, uv: SIMD2<Float>(-1, 1))
            koiShadowVerts[3] = PHKoiVert(pos: center + hx * ux + hy * uy, uv: SIMD2<Float>(1, 1))

            var shadowLook = SIMD2<Float>(g, 1.0)
            encoder.setFragmentTexture(set.centre, index: 0)
            encoder.setFragmentBytes(&shadowLook, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            koiShadowVerts.withUnsafeBytes { raw in
                if let base = raw.baseAddress, raw.count > 0 {
                    encoder.setVertexBytes(base, length: raw.count, index: 0)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
            }

            // 2. Corps ondulé : pose centre puis pose de virage (gauche ou droite) par-dessus.
            encodeKoiBody(
                encoder: encoder,
                fish: f,
                set: set,
                fx: fx,
                fy: fy,
                g: g,
                k: k,
                cosT: cosT,
                sinT: sinT,
                Lk: Lk
            )
        }
    }

    private func encodeKoiBody(
        encoder: MTLRenderCommandEncoder,
        fish f: PHFish,
        set: PHKoiTextureSet,
        fx: Float,
        fy: Float,
        g: Float,
        k: Float,
        cosT: Float,
        sinT: Float,
        Lk: Float
    ) {
        let speed = Float(f.speed)
        let phase = Float(f.phase)
        let bend = Float(f.bend)
        let amp = 0.045 + 0.07 * min(speed, 320.0) / 320.0 + (f.scared > 0 ? 0.03 : 0.0)

        let centreAspect = Float(set.centre.width) / Float(max(set.centre.height, 1))
        fillKoiBodyVertices(
            fx: fx,
            fy: fy,
            k: k,
            cosT: cosT,
            sinT: sinT,
            Lk: Lk,
            width: Lk * centreAspect,
            amp: amp,
            phase: phase,
            bend: bend
        )

        var centreLook = SIMD2<Float>(g, 0.0)
        encoder.setFragmentTexture(set.centre, index: 0)
        encoder.setFragmentBytes(&centreLook, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        drawKoiBodyStrip(encoder: encoder)

        let b = min(max(2.2 * bend, -1.0), 1.0)
        if abs(b) > 0.02 {
            let sideTex = b < 0 ? set.gauche : set.droite
            let sideAspect = Float(sideTex.width) / Float(max(sideTex.height, 1))
            if abs(sideAspect - centreAspect) > 1e-4 {
                fillKoiBodyVertices(
                    fx: fx,
                    fy: fy,
                    k: k,
                    cosT: cosT,
                    sinT: sinT,
                    Lk: Lk,
                    width: Lk * sideAspect,
                    amp: amp,
                    phase: phase,
                    bend: bend
                )
            }
            var sideLook = SIMD2<Float>(g * abs(b), 0.0)
            encoder.setFragmentTexture(sideTex, index: 0)
            encoder.setFragmentBytes(&sideLook, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            drawKoiBodyStrip(encoder: encoder)
        }
    }

    private func fillKoiBodyVertices(
        fx: Float,
        fy: Float,
        k: Float,
        cosT: Float,
        sinT: Float,
        Lk: Float,
        width: Float,
        amp: Float,
        phase: Float,
        bend: Float
    ) {
        let halfW = width * 0.5
        let invN = 1.0 / Float(Self.koiSections)
        for j in 0...Self.koiSections {
            let s = Float(j) * invN
            let s2 = s * s
            let lateral = amp * s2 * sin(1.25 * phase - 4.6 * s) - 0.55 * bend * s2
            let y = -0.32 * Lk + s * Lk
            let o = 0.55 * Lk * lateral
            let lx = o - halfW
            let rx = o + halfW
            let lp = SIMD2<Float>(
                fx + k * (lx * cosT - y * sinT),
                fy + k * (lx * sinT + y * cosT)
            )
            let rp = SIMD2<Float>(
                fx + k * (rx * cosT - y * sinT),
                fy + k * (rx * sinT + y * cosT)
            )
            koiBodyVerts[j * 2] = PHKoiVert(pos: lp, uv: SIMD2<Float>(0, s))
            koiBodyVerts[j * 2 + 1] = PHKoiVert(pos: rp, uv: SIMD2<Float>(1, s))
        }
    }

    private func drawKoiBodyStrip(encoder: MTLRenderCommandEncoder) {
        koiBodyVerts.withUnsafeBytes { raw in
            if let base = raw.baseAddress, raw.count > 0 {
                encoder.setVertexBytes(base, length: raw.count, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: koiBodyVerts.count)
            }
        }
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

    /// Contrôle du rendu glitch ASCII sur l'état 2 (plein écran et en tuiles) :
    /// (a) pixels hors du carré du koï 0 identiques (écart 0/255) ;
    /// (b) dans le carré, au moins 150 pixels vert d'eau (G > R + 30 et G > 120) ;
    /// (c) aucune erreur Metal.
    static func checkGlitchRender() -> String? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let renderer = PHRenderer(device: device)
        else {
            return "Metal indisponible"
        }
        guard renderer.glitchPipeline != nil else {
            return "pipeline glitch_fragment absent"
        }

        let providers: [ProviderID] = [.codex, .claude, .antigravity, .copilot, .cursor]
        renderer.loadKoiTextures(for: providers, commandQueue: queue)
        defer { renderer.releaseKoiTextures() }
        guard renderer.hasKoi(for: providers[0]) else {
            return "textures koï absentes pour \(providers[0].rawValue)"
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
        let layout = EdgeLayout(s: 0.9, n: providers.count, edge: .right, sessions: true)
        let geom = PHGeometry.virtual(screen: screenSize, layout: layout, retracted: false)
        let sim = PHSimulation(geometry: geom, providers: providers, seed: 42, still: false, glitchesEnabled: false)
        sim.melt()
        let steps = Int(((2.8 + 20.0) / dt).rounded())
        for _ in 0..<steps {
            sim.step(dt: dt, mouse: nil, mouseVelocity: .zero, buttonDown: false)
        }
        guard !sim.fish.isEmpty else {
            return "aucun koï dans la simulation"
        }

        let grid = Self.glitchGrid(for: sim.fish[0], layout: layout)
        let minPxX = max(0, Int(floor(CGFloat(grid.x0) * scale)))
        let maxPxX = min(pxW, Int(ceil(CGFloat(grid.x0 + grid.bw) * scale)))
        let minPxY = max(0, Int(floor(CGFloat(grid.y0) * scale)))
        let maxPxY = min(pxH, Int(ceil(CGFloat(grid.y0 + grid.bh) * scale)))

        let bytesPerRow = pxW * 4
        let byteCount = bytesPerRow * pxH
        var baseBytes = [UInt8](repeating: 0, count: byteCount)
        var glitchBytes = [UInt8](repeating: 0, count: byteCount)
        let logDiag = ProcessInfo.processInfo.environment["AIQUOTAEDGE_PAUSE_LOG"] == "1"

        func renderBytes(tiled: Bool, into dest: inout [UInt8]) -> String? {
            guard let cmd = queue.makeCommandBuffer() else { return "commandBuffer impossible" }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            renderer.encode(pass: pass, commandBuffer: cmd, sim: sim, pixelsPerPoint: scale, useTiles: tiled)
            cmd.commit()
            cmd.waitUntilCompleted()
            if let err = cmd.error {
                return "erreur Metal : \(err.localizedDescription)"
            }
            if cmd.status != .completed {
                return "statut Metal inattendu : \(cmd.status.rawValue)"
            }
            texture.getBytes(
                &dest,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, pxW, pxH),
                mipmapLevel: 0
            )
            return nil
        }

        let modes: [(String, Bool)] = [("plein-ecran", false), ("tuiles", true)]
        for (modeLabel, tiled) in modes {
            sim.clearGlitches()
            if let err = renderBytes(tiled: tiled, into: &baseBytes) {
                return "\(modeLabel) (sans glitch) : \(err)"
            }
            // Phase 2 (ASCII) au milieu du maintien.
            sim.setGlitch(
                fishIndex: 0,
                start: sim.time - PHSimulation.glitchIn - 0.5 * PHSimulation.glitchHoldBase,
                hold: PHSimulation.glitchHoldBase,
                seed: 4242
            )
            if let err = renderBytes(tiled: tiled, into: &glitchBytes) {
                return "\(modeLabel) (avec glitch) : \(err)"
            }

            var maxOutDiff = 0
            var outDiffPixels = 0
            var worstX = 0
            var worstY = 0
            var mintPixels = 0

            for y in 0..<pxH {
                let rowOff = y * bytesPerRow
                let inY = y >= minPxY && y < maxPxY
                for x in 0..<pxW {
                    let off = rowOff + x * 4
                    if inY && x >= minPxX && x < maxPxX {
                        let g = Int(glitchBytes[off + 1])
                        let r = Int(glitchBytes[off + 2])
                        if g > r + 30 && g > 120 {
                            mintPixels += 1
                        }
                    } else {
                        let d0 = abs(Int(baseBytes[off]) - Int(glitchBytes[off]))
                        let d1 = abs(Int(baseBytes[off + 1]) - Int(glitchBytes[off + 1]))
                        let d2 = abs(Int(baseBytes[off + 2]) - Int(glitchBytes[off + 2]))
                        let d3 = abs(Int(baseBytes[off + 3]) - Int(glitchBytes[off + 3]))
                        let localMax = max(max(d0, d1), max(d2, d3))
                        if localMax > 0 {
                            outDiffPixels += 1
                            if localMax > maxOutDiff {
                                maxOutDiff = localMax
                                worstX = x
                                worstY = y
                            }
                        }
                    }
                }
            }

            if logDiag {
                let msg = "pause-huile : glitch-rendu \(modeLabel) · vertEau \(mintPixels) px · ecartHorsCarre \(maxOutDiff)/255 (\(outDiffPixels) px) · carre=(\(Int(grid.x0)),\(Int(grid.y0)),\(Int(grid.bw)),\(Int(grid.bh)))\n"
                if let data = msg.data(using: .utf8) {
                    try? FileHandle.standardError.write(contentsOf: data)
                }
            }

            if maxOutDiff > 0 {
                return "\(modeLabel) : écart hors carré \(maxOutDiff)/255 (\(outDiffPixels) px, pire en (\(worstX), \(worstY)), carré px [\(minPxX)..\(maxPxX), \(minPxY)..\(maxPxY)])"
            }
            if mintPixels < 150 {
                return "\(modeLabel) : seulement \(mintPixels) pixels vert d'eau dans le carré (seuil 150)"
            }
        }

        return nil
    }

    private static func writeShaderError(_ message: String) {
        if let data = "pause-huile : shader : \(message)\n".data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }

    private static func writeKoiMissingError(_ provider: ProviderID) {
        if let data = "pause-huile : koï absent \(provider.rawValue)\n".data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }
}

// MARK: - Suivi de la charge et niveaux du mode dégradé (Phase G, D6)

/// Réglages effectifs d'un niveau du mode dégradé (0 à 4).
struct PHLoadConfig: Equatable {
    let level: Int
    let activeFPS: Int
    let idleFPS: Int
    let pixelsPerPoint: CGFloat
    let maxBlobs: Int
    let shedCap: Int
    let spontaneousShedding: Bool
    let glitchMode: PHGlitchMode
    let isStill: Bool

    static func forLevel(_ level: Int, stillPixelsPerPoint: CGFloat = 1.0) -> PHLoadConfig {
        switch level {
        case ...0:
            return PHLoadConfig(
                level: 0,
                activeFPS: 60,
                idleFPS: 30,
                pixelsPerPoint: 1.0,
                maxBlobs: 64,
                shedCap: 52,
                spontaneousShedding: true,
                glitchMode: .all,
                isStill: false
            )
        case 1:
            return PHLoadConfig(
                level: 1,
                activeFPS: 30,
                idleFPS: 30,
                pixelsPerPoint: 1.0,
                maxBlobs: 48,
                shedCap: 40,
                spontaneousShedding: true,
                glitchMode: .all,
                isStill: false
            )
        case 2:
            return PHLoadConfig(
                level: 2,
                activeFPS: 20,
                idleFPS: 20,
                pixelsPerPoint: 0.5,
                maxBlobs: 48,
                shedCap: 40,
                spontaneousShedding: true,
                glitchMode: .all,
                isStill: false
            )
        case 3:
            return PHLoadConfig(
                level: 3,
                activeFPS: 15,
                idleFPS: 15,
                pixelsPerPoint: 0.5,
                maxBlobs: 32,
                shedCap: 28,
                spontaneousShedding: false,
                glitchMode: .transitionsOnly,
                isStill: false
            )
        default:
            return PHLoadConfig(
                level: 4,
                activeFPS: 0,
                idleFPS: 0,
                pixelsPerPoint: stillPixelsPerPoint,
                maxBlobs: 64,
                shedCap: 52,
                spontaneousShedding: false,
                glitchMode: .none,
                isStill: true
            )
        }
    }
}

/// Changement de niveau décidé par PHLoad, avec la raison journalisée.
struct PHLevelChange: Equatable {
    let from: Int
    let to: Int
    let reason: String

    var logLine: String {
        "niveau \(from) -> \(to) (\(reason))"
    }
}

/// Descriptif machine écrit au début de chaque pause sous AIQUOTAEDGE_PAUSE_LOG=1.
struct PHMachineInfo: Equatable {
    let deviceName: String
    let familyName: String
    let pixels: Double
    let startLevel: Int

    var pixelsText: String {
        String(format: "%.1f M", pixels / 1_000_000.0)
    }

    var logLine: String {
        "machine \(deviceName) · famille \(familyName) · pixels \(pixelsText) · départ \(startLevel)"
    }
}

/// Mesure la charge GPU, les intervalles entre images et l'état thermique, et pilote les niveaux 0 à 4.
final class PHLoad {
    static let gpuEscalationThresholdMs: Double = 2.0
    static let gpuDeescalationThresholdMs: Double = 0.8
    static let frameIntervalRatioThreshold: Double = 1.5
    static let escalationWindowSeconds: Double = 2.0
    static let deescalationWindowSeconds: Double = 20.0
    static let maxPixelsForLevel0: Double = 22_000_000.0

    let startLevel: Int
    let forcedLevel: Int?
    private(set) var level: Int

    /// Densité conservée si une pause en cours monte au niveau 4 (1.0 pour un départ direct au niveau 4).
    private var stillPixelsPerPoint: CGFloat

    private let gpuLock = NSLock()
    private var pendingGPUSamples: [(time: Double, ms: Double)] = []

    private var gpuWindow: [(time: Double, ms: Double)] = []
    private var intervalWindow: [(time: Double, ratio: Double)] = []
    private var windowStartTime: Double?
    private var lastTransitionTime: Double?
    private var coolSince: Double?

    private var logStartTime: Double
    private var logFrameCount: Int = 0
    private var logGPUSumMs: Double = 0
    private var logGPUCount: Int = 0
    private var logStepSumMs: Double = 0
    private var logStepCount: Int = 0
    private var logSortSumMs: Double = 0
    private var logSortCount: Int = 0

    var config: PHLoadConfig {
        PHLoadConfig.forLevel(level, stillPixelsPerPoint: stillPixelsPerPoint)
    }

    init(startLevel: Int, forcedLevel: Int? = nil, startTime: Double = CACurrentMediaTime()) {
        let clampedStart = min(max(startLevel, 0), 4)
        let clampedForced = forcedLevel.map { min(max($0, 0), 4) }
        let initial = clampedForced ?? clampedStart
        self.startLevel = clampedStart
        self.forcedLevel = clampedForced
        self.level = initial
        self.stillPixelsPerPoint = initial == 4 ? 1.0 : PHLoadConfig.forLevel(initial).pixelsPerPoint
        self.logStartTime = startTime
    }

    /// Niveau de départ selon la famille GPU, les pixels de l'écran et les conditions système (D6, F2).
    @MainActor
    static func startLevel(device: MTLDevice, screen: NSScreen) -> Int {
        let pixels = screenPixelCount(screen)
        return startLevel(
            supportsApple9: device.supportsFamily(.apple9),
            pixels: pixels,
            reducedMotion: Motion.reduced,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermalState: ProcessInfo.processInfo.thermalState
        )
    }

    /// Version pure du calcul de niveau de départ, vérifiable sans écran dans --pause-check.
    static func startLevel(
        supportsApple9: Bool,
        pixels: Double,
        reducedMotion: Bool,
        lowPowerMode: Bool,
        thermalState: ProcessInfo.ThermalState
    ) -> Int {
        if reducedMotion || lowPowerMode || thermalState == .serious || thermalState == .critical {
            return 4
        }
        if supportsApple9 && pixels <= maxPixelsForLevel0 {
            return 0
        }
        return 1
    }

    /// Plus haute famille GPU Apple gérée parmi .apple7 à .apple10 (audit V18).
    static func highestAppleFamily(device: MTLDevice) -> String {
        if device.supportsFamily(.apple10) { return "apple10" }
        if device.supportsFamily(.apple9) { return "apple9" }
        if device.supportsFamily(.apple8) { return "apple8" }
        if device.supportsFamily(.apple7) { return "apple7" }
        return "inconnue"
    }

    /// Nombre total de pixels physiques de l'écran (points x backingScaleFactor).
    @MainActor
    static func screenPixelCount(_ screen: NSScreen) -> Double {
        let scale = max(screen.backingScaleFactor, 1.0)
        return Double(screen.frame.width * scale) * Double(screen.frame.height * scale)
    }

    @MainActor
    static func machineInfo(device: MTLDevice, screen: NSScreen, startLevel: Int) -> PHMachineInfo {
        PHMachineInfo(
            deviceName: device.name,
            familyName: highestAppleFamily(device: device),
            pixels: screenPixelCount(screen),
            startLevel: startLevel
        )
    }

    /// Lit AIQUOTAEDGE_PAUSE_LEVEL si présent dans 0..4, sinon nil.
    static func forcedLevelFromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Int? {
        guard let raw = env["AIQUOTAEDGE_PAUSE_LEVEL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let value = Int(raw),
              (0...4).contains(value)
        else {
            return nil
        }
        return value
    }

    /// Libellé lisible de l'état thermique pour les journaux.
    static func thermalStateName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "modéré"
        case .serious: return "sérieux"
        case .critical: return "critique"
        @unknown default: return "inconnu"
        }
    }

    /// Enregistre le temps GPU réel d'un commandBuffer via addCompletedHandler.
    /// Un échec ou une mesure absente est ignoré sans interrompre la pause.
    func attachCompletedHandler(to commandBuffer: MTLCommandBuffer) {
        commandBuffer.addCompletedHandler { [weak self] cb in
            guard cb.status == .completed else { return }
            let start = cb.gpuStartTime
            let end = cb.gpuEndTime
            guard start > 0, end > start else { return }
            let ms = (end - start) * 1000.0
            guard ms.isFinite, ms >= 0, ms < 10_000.0 else { return }
            self?.recordGPUDurationMs(ms, at: CACurrentMediaTime())
        }
    }

    /// Ajoute une mesure de temps GPU en millisecondes (thread-safe).
    func recordGPUDurationMs(_ ms: Double, at now: Double) {
        guard ms.isFinite, ms >= 0, ms < 10_000.0, now.isFinite else { return }
        gpuLock.lock()
        pendingGPUSamples.append((time: now, ms: ms))
        gpuLock.unlock()
    }

    /// Réinitialise les fenêtres glissantes après une pause du rendu (inactivité, veille ou verrouillage).
    func resetTimingAfterPause(at now: Double) {
        drainPendingGPUSamples(recordInWindow: false)
        gpuWindow.removeAll(keepingCapacity: true)
        intervalWindow.removeAll(keepingCapacity: true)
        windowStartTime = now
        coolSince = nil
    }

    /// Enregistre une image rendue et évalue les règles de montée et de descente.
    func recordFrame(
        now: Double,
        frameInterval: Double?,
        expectedInterval: Double?,
        stepMs: Double,
        sortMs: Double,
        thermalState: ProcessInfo.ThermalState
    ) -> PHLevelChange? {
        if windowStartTime == nil {
            windowStartTime = now
        }
        if lastTransitionTime == nil {
            lastTransitionTime = now
        }

        drainPendingGPUSamples(recordInWindow: true)

        logFrameCount += 1
        if stepMs.isFinite && stepMs >= 0 {
            logStepSumMs += stepMs
            logStepCount += 1
        }
        if sortMs.isFinite && sortMs >= 0 {
            logSortSumMs += sortMs
            logSortCount += 1
        }

        if let dt = frameInterval, let expected = expectedInterval,
           dt.isFinite, expected.isFinite, dt > 0, expected > 0 {
            intervalWindow.append((time: now, ratio: dt / expected))
        }

        let cutoff = now - Self.escalationWindowSeconds
        if !gpuWindow.isEmpty {
            gpuWindow.removeAll { $0.time < cutoff }
        }
        if !intervalWindow.isEmpty {
            intervalWindow.removeAll { $0.time < cutoff }
        }

        return evaluate(at: now, thermalState: thermalState)
    }

    /// Consomme les accumulateurs des 5 dernières secondes et formate la ligne de mesure de l'audit.
    func consumeLogLine(
        now: Double,
        blobCount: Int,
        thermalState: ProcessInfo.ThermalState
    ) -> String {
        drainPendingGPUSamples(recordInWindow: true)
        let elapsed = max(now - logStartTime, 0.001)
        let gpuText = logGPUCount > 0 ? String(format: "%.2f ms", logGPUSumMs / Double(logGPUCount)) : "n/d"
        let stepText = logStepCount > 0 ? String(format: "%.2f ms", logStepSumMs / Double(logStepCount)) : "0.00 ms"
        let sortText = logSortCount > 0 ? String(format: "%.2f ms", logSortSumMs / Double(logSortCount)) : "0.00 ms"
        let fps = Int((Double(logFrameCount) / elapsed).rounded())
        let therm = Self.thermalStateName(thermalState)

        logStartTime = now
        logFrameCount = 0
        logGPUSumMs = 0
        logGPUCount = 0
        logStepSumMs = 0
        logStepCount = 0
        logSortSumMs = 0
        logSortCount = 0

        return "gpu \(gpuText) · pas \(stepText) · tri \(sortText) · gouttes \(blobCount) · i/s \(fps) · niveau \(level) · thermique \(therm)"
    }

    private func drainPendingGPUSamples(recordInWindow: Bool) {
        gpuLock.lock()
        if pendingGPUSamples.isEmpty {
            gpuLock.unlock()
            return
        }
        let batch = pendingGPUSamples
        pendingGPUSamples.removeAll(keepingCapacity: true)
        gpuLock.unlock()

        for sample in batch {
            logGPUSumMs += sample.ms
            logGPUCount += 1
            if recordInWindow {
                if let start = windowStartTime, sample.time < start {
                    continue
                }
                gpuWindow.append(sample)
            }
        }
    }

    private func evaluate(at now: Double, thermalState: ProcessInfo.ThermalState) -> PHLevelChange? {
        if forcedLevel != nil || level >= 4 {
            return nil
        }

        // Sauts thermiques immédiats selon le tableau de l'audit.
        if thermalState == .critical && level < 4 {
            return applyTransition(to: 4, reason: "thermique critique", at: now)
        }
        if thermalState == .serious && level < 3 {
            return applyTransition(to: 3, reason: "thermique sérieux", at: now)
        }

        let gpuAvg: Double? = gpuWindow.isEmpty
            ? nil
            : gpuWindow.reduce(0.0) { $0 + $1.ms } / Double(gpuWindow.count)
        let ratioAvg: Double? = intervalWindow.isEmpty
            ? nil
            : intervalWindow.reduce(0.0) { $0 + $1.ratio } / Double(intervalWindow.count)

        let windowReady = windowStartTime.map { now - $0 >= Self.escalationWindowSeconds - 1e-9 } ?? false
        let canEscalate = lastTransitionTime.map { now - $0 >= Self.escalationWindowSeconds - 1e-9 } ?? false

        if canEscalate {
            if windowReady, let avg = gpuAvg, avg > Self.gpuEscalationThresholdMs {
                return applyTransition(
                    to: level + 1,
                    reason: String(format: "gpu %.2f ms", avg),
                    at: now
                )
            }
            if windowReady, let rAvg = ratioAvg, rAvg > Self.frameIntervalRatioThreshold {
                return applyTransition(
                    to: level + 1,
                    reason: "cadence lente",
                    at: now
                )
            }
            if thermalState == .fair || thermalState == .serious {
                let label = thermalState == .serious ? "thermique sérieux" : "thermique modéré"
                return applyTransition(to: level + 1, reason: label, at: now)
            }
        }

        // Descente d'un niveau après 20 s sous 0,8 ms et .nominal, jamais sous le niveau de départ.
        if level > startLevel {
            let gpuCool = gpuAvg.map { $0 < Self.gpuDeescalationThresholdMs } ?? false
            let intervalCool = ratioAvg.map { $0 <= Self.frameIntervalRatioThreshold } ?? true
            if thermalState == .nominal && gpuCool && intervalCool {
                if let since = coolSince {
                    if now - since >= Self.deescalationWindowSeconds - 1e-9 {
                        return applyTransition(
                            to: level - 1,
                            reason: "gpu < 0.8 ms et nominal 20 s",
                            at: now
                        )
                    }
                } else {
                    coolSince = now
                }
            } else {
                coolSince = nil
            }
        } else {
            coolSince = nil
        }

        return nil
    }

    private func applyTransition(to newLevel: Int, reason: String, at now: Double) -> PHLevelChange {
        let clamped = min(max(newLevel, startLevel), 4)
        let old = level
        if old < 4 {
            stillPixelsPerPoint = PHLoadConfig.forLevel(old).pixelsPerPoint
        }
        level = clamped
        lastTransitionTime = now
        windowStartTime = now
        coolSince = nil
        gpuWindow.removeAll(keepingCapacity: true)
        intervalWindow.removeAll(keepingCapacity: true)
        return PHLevelChange(from: old, to: clamped, reason: reason)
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
        renderer.loadKoiTextures(for: providers, commandQueue: queue)
        defer { renderer.releaseKoiTextures() }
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

        func makeSim(edge: DockEdge = .right, retracted: Bool = false, still: Bool = false, koiOnly: Bool = false) -> PHSimulation {
            let layout = edge == .right ? rightLayout : leftLayout
            let geom = PHGeometry.virtual(screen: screenSize, layout: layout, retracted: retracted)
            return PHSimulation(geometry: geom, providers: providers, seed: seed, still: still, glitchesEnabled: false, koiOnly: koiOnly)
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
                hasKoi: { renderer.hasKoi(for: $0) },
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

        // 9. Glitch : état 2 avec le koï 0 en entrée (u = 0,5) et le koï 1 en ASCII.
        do {
            let sim = makeSim()
            sim.melt()
            advance(sim, seconds: 2.8 + 20.0)
            sim.setGlitch(
                fishIndex: 0,
                start: sim.time - 0.5 * PHSimulation.glitchIn,
                hold: PHSimulation.glitchHoldBase,
                seed: 4242
            )
            sim.setGlitch(
                fishIndex: 1,
                start: sim.time - PHSimulation.glitchIn - 0.5 * PHSimulation.glitchHoldBase,
                hold: PHSimulation.glitchHoldBase,
                seed: 7331
            )
            renderScene(name: "pause-9-glitch", sim: sim, showHalo: true)
        }

        // 10. Koïs seuls (pause-koi) : 8 s après la fonte, sans mercure.
        do {
            let sim = makeSim(koiOnly: true)
            sim.melt()
            advance(sim, seconds: 2.8 + 8.0)
            renderScene(name: "pause-10-kois", sim: sim, showHalo: true)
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
        hasKoi: (ProviderID) -> Bool,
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

        // 4. Gommettes (les koïs sont déjà rendus dans la même passe Metal que l'huile).
        for f in sim.fish {
            if let p = parts[f.provider] {
                PHFishPainter.draw(f, parts: p, hasKoi: hasKoi(f.provider), in: ctx)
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
