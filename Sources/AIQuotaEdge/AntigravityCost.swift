import Foundation
import SQLite3

/// Additionne le coût des générations Antigravity (CLI `agy` et éditeur) depuis `since`.
///
/// Chaque conversation est une base SQLite de `~/.gemini/antigravity*/conversations`. Le format
/// est interne à Google (protobuf sans schéma publié) ; les champs lus ont été vérifiés contre
/// `agy -p --output-format json` :
/// - `gen_metadata.data` › 1 › 4 : 2 entrée hors cache, 3 sortie (réflexion comprise), 5 lu en cache ;
///   › 1 › 19 : nom du modèle ; › 4 : identifiant de l'exécution (le tour).
/// - `steps.metadata` › 1 › 1 : date (secondes) ; › 12 : identifiant de l'exécution.
/// Une génération est datée par la dernière étape de son exécution. Une génération interrompue
/// garde le bloc 1 › 4 sans compteur : elle ne coûte rien. Si plus de la moitié des générations
/// n'ont même plus ce bloc, le format a changé : pas d'estimation plutôt qu'un chiffre faux.
final class AntigravityCostScanner {
    static let shared = AntigravityCostScanner()

    struct Generation { var date: Date; var model: String; var input, output, cacheRead: Double }
    private var cache: [String: (size: Int, mod: Date, gens: [Generation], total: Int, unknown: Int)] = [:]
    private let lock = NSLock()

    private var roots: [URL] {
        let gemini = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
        return ["antigravity-cli/conversations", "antigravity/conversations"].map { gemini.appendingPathComponent($0) }
    }

    /// Format non reconnu : 0 $ avec un motif dans `unpriced`, que la bulle affiche comme tarif inconnu.
    func estimate(since: Date) -> CostEstimate {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        let horizon = since.addingTimeInterval(-86400)
        var seen = Set<String>()
        for root in roots {
            let files = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
            for url in files where url.pathExtension == "db" {
                let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                // La base écrit dans son journal WAL : sa date est la plus récente des deux.
                let wal = URL(fileURLWithPath: url.path + "-wal")
                let walMod = (try? wal.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                guard let mod = [v?.contentModificationDate, walMod].compactMap({ $0 }).max(), mod >= horizon,
                      let size = v?.fileSize else { continue }
                seen.insert(url.path)
                if let c = cache[url.path], c.size == size, c.mod == mod { continue }
                let r = Self.read(url, fallback: mod)
                cache[url.path] = (size, mod, r.gens, r.total, r.unknown)
            }
        }
        cache = cache.filter { seen.contains($0.key) }
        let total = cache.values.reduce(0) { $0 + $1.total }
        let unknown = cache.values.reduce(0) { $0 + $1.unknown }
        if total > 0, unknown * 2 > total {
            return CostEstimate(dollars: 0, since: since, unpriced: ["format Antigravity non reconnu"])
        }
        var dollars = 0.0
        var unpriced = Set<String>()
        for (_, entry) in cache {
            for g in entry.gens where g.date >= since {
                guard let p = PriceList.shared.price(g.model) else { unpriced.insert(g.model.isEmpty ? "modèle inconnu" : g.model); continue }
                dollars += (g.input * p.input + g.output * p.output + g.cacheRead * p.cacheRead) / 1_000_000
            }
        }
        return CostEstimate(dollars: dollars, since: since, unpriced: unpriced)
    }

    /// Lecture seule et immuable : la base de l'outil n'est jamais verrouillée ni modifiée.
    private static func read(_ url: URL, fallback: Date) -> (gens: [Generation], total: Int, unknown: Int) {
        var db: OpaquePointer?
        let uri = "file:\(url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path)?immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db); return ([], 0, 0)
        }
        defer { sqlite3_close(db) }

        // Date de chaque exécution : sa dernière étape.
        var lastStep: [String: Date] = [:]
        for blob in rows(db, "select metadata from steps") {
            let m = Proto(blob)
            guard let exec = m.string(12), let secs = m.message(1)?.varint(1), secs > 1_600_000_000 else { continue }
            let d = Date(timeIntervalSince1970: Double(secs))
            if d > lastStep[exec] ?? .distantPast { lastStep[exec] = d }
        }

        var out: [Generation] = []
        var total = 0, unknown = 0
        for blob in rows(db, "select data from gen_metadata") {
            total += 1
            let m = Proto(blob)
            guard let inner = m.message(1), let usage = inner.message(4) else { unknown += 1; continue }
            guard let input = usage.varint(2), let output = usage.varint(3) else { continue }
            let cached = usage.varint(5) ?? 0
            guard input < 1_000_000_000, output < 1_000_000_000, cached < 1_000_000_000 else { continue }
            let date = m.string(4).flatMap { lastStep[$0] } ?? fallback
            out.append(Generation(date: date, model: inner.string(19) ?? "", input: Double(input),
                                  output: Double(output), cacheRead: Double(cached)))
        }
        return (out, total, unknown)
    }

    private static func rows(_ db: OpaquePointer?, _ sql: String) -> [Data] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [Data] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let n = Int(sqlite3_column_bytes(stmt, 0))
            if n > 0, let p = sqlite3_column_blob(stmt, 0) { out.append(Data(bytes: p, count: n)) }
        }
        return out
    }
}

/// Lecteur protobuf minimal : premier champ d'un numéro donné, sans schéma.
struct Proto {
    let data: Data
    init(_ d: Data) { data = d }

    private enum Value { case varint(UInt64), bytes(Data) }

    private func first(_ field: Int) -> Value? {
        var i = data.startIndex
        func varint() -> UInt64? {
            var r: UInt64 = 0, shift: UInt64 = 0
            while i < data.endIndex, shift < 64 {
                let b = data[i]; i += 1
                r |= UInt64(b & 0x7f) << shift
                if b < 0x80 { return r }
                shift += 7
            }
            return nil
        }
        while i < data.endIndex {
            guard let key = varint() else { return nil }
            let f = Int(key >> 3), type = key & 7
            switch type {
            case 0:
                guard let v = varint() else { return nil }
                if f == field { return .varint(v) }
            case 1: i += 8
            case 5: i += 4
            case 2:
                guard let n = varint(), n <= UInt64(data.endIndex - i) else { return nil }
                let end = i + Int(n)
                if f == field { return .bytes(data[i..<end]) }
                i = end
            default: return nil
            }
        }
        return nil
    }

    func varint(_ f: Int) -> UInt64? { if case .varint(let v)? = first(f) { return v }; return nil }
    func message(_ f: Int) -> Proto? { if case .bytes(let d)? = first(f) { return Proto(Data(d)) }; return nil }
    func string(_ f: Int) -> String? {
        guard case .bytes(let d)? = first(f), d.count < 512 else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
