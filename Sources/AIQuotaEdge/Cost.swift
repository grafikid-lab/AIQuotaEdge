import Foundation

/// Tarif API en dollars par million de tokens.
struct Price {
    var input: Double
    var output: Double
    var cacheRead: Double
    var cacheWrite5m: Double
    var cacheWrite1h: Double
}

/// Tarifs publics vérifiés (voir README, section Coût). Un modèle absent n'est pas compté :
/// il apparaît dans `unpriced` pour que l'écart reste visible.
enum Pricing {
    static let claude: [String: Price] = [
        // $/MTok : entrée, sortie, lecture cache, écriture cache 5 min (1,25x), 1 h (2x)
        "claude-fable-5-2": Price(input: 8, output: 40, cacheRead: 0.20, cacheWrite5m: 10, cacheWrite1h: 16),
        "claude-opus-5-5": Price(input: 4, output: 20, cacheRead: 0.20, cacheWrite5m: 5, cacheWrite1h: 8),
        "claude-opus-5": Price(input: 5, output: 25, cacheRead: 0.50, cacheWrite5m: 6.25, cacheWrite1h: 10),
        "claude-sonnet-5-5": Price(input: 2, output: 10, cacheRead: 0.10, cacheWrite5m: 2.5, cacheWrite1h: 4),
        // Haiku 5.5 : tarif des prompts jusqu'à 100K tokens (au-delà 0,50 / 2,50)
        "claude-haiku-5-5": Price(input: 0.10, output: 0.50, cacheRead: 0.01, cacheWrite5m: 0.125, cacheWrite1h: 0.20),
    ]

    /// Tarifs OpenAI (developers.openai.com/api/docs/pricing, palier court ≤ 272K tokens d'entrée,
    /// toujours le cas ici : fenêtre de contexte Codex 258K). Écriture cache = rétention 30 min.
    /// `codex-auto-review` (relecteur interne de Codex) n'a pas de tarif public : non compté.
    static let openai: [String: Price] = [
        "gpt-6.3-astra": Price(input: 8, output: 40, cacheRead: 0.40, cacheWrite5m: 10, cacheWrite1h: 10),
        "gpt-5.6-luna": Price(input: 0.20, output: 1.20, cacheRead: 0.02, cacheWrite5m: 0.25, cacheWrite1h: 0.25),
    ]
}

struct CostEstimate: Equatable {
    var dollars: Double
    var since: Date
    var unpriced: Set<String>
}

// MARK: - Claude Code

/// Additionne le coût des messages assistant de ~/.claude/projects depuis `since`.
/// Les messages sont dédoublonnés par identifiant (une session reprise recopie l'historique).
/// Lecture incrémentale : un fichier déjà lu n'est relu qu'à partir de son ancienne taille.
final class ClaudeCostScanner {
    static let shared = ClaudeCostScanner()
    private let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    private var offsets: [String: UInt64] = [:]
    private var messages: [String: (Date, Double, String)] = [:]   // id -> (date, coût, modèle)
    private let lock = NSLock()

    func estimate(since: Date) -> CostEstimate {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        let horizon = since.addingTimeInterval(-86400)
        if let en = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) {
            for case let url as URL in en where url.pathExtension == "jsonl" {
                let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                guard let mod = v?.contentModificationDate, mod >= horizon,
                      let size = v?.fileSize.map(UInt64.init) else { continue }
                let start = offsets[url.path] ?? 0
                if size == start { continue }
                offsets[url.path] = read(url, from: size < start ? 0 : start)
            }
        }
        var total = 0.0
        var unpriced = Set<String>()
        for (_, (d, c, m)) in messages where d >= since {
            if c < 0 { unpriced.insert(m) } else { total += c }
        }
        messages = messages.filter { $0.value.0 >= horizon }
        return CostEstimate(dollars: total, since: since, unpriced: unpriced)
    }

    /// Lit les lignes complètes à partir de `offset` ; renvoie la position après la dernière ligne complète.
    private func read(_ url: URL, from offset: UInt64) -> UInt64 {
        guard let h = try? FileHandle(forReadingFrom: url) else { return offset }
        defer { try? h.close() }
        try? h.seek(toOffset: offset)
        guard let data = try? h.readToEnd(), !data.isEmpty else { return offset }
        guard let lastNL = data.lastIndex(of: 0x0A) else { return offset }
        let complete = data[data.startIndex...lastNL]
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in complete.split(separator: 0x0A) {
            // filtre rapide avant le décodage JSON
            guard line.count > 200, line.range(of: Data("\"usage\"".utf8)) != nil,
                  line.range(of: Data("\"assistant\"".utf8)) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  (obj["type"] as? String) == "assistant",
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any],
                  let model = msg["model"] as? String,
                  let ts = (obj["timestamp"] as? String).flatMap({ iso.date(from: $0) }) else { continue }
            let id = (msg["id"] as? String) ?? "\(url.lastPathComponent)#\(ts.timeIntervalSince1970)"
            messages[id] = (ts, cost(usage, model: model), model)
        }
        return offset + UInt64(complete.count)
    }

    /// Coût en dollars, ou -1 si le modèle n'a pas de tarif connu.
    private func cost(_ u: [String: Any], model: String) -> Double {
        if model.hasPrefix("<") { return 0 }   // messages synthétiques
        guard let p = Pricing.claude[model] else { return -1 }
        func n(_ k: String) -> Double { (u[k] as? NSNumber)?.doubleValue ?? 0 }
        let creation = n("cache_creation_input_tokens")
        var w1h = 0.0, w5m = creation
        if let cc = u["cache_creation"] as? [String: Any] {
            w1h = (cc["ephemeral_1h_input_tokens"] as? NSNumber)?.doubleValue ?? 0
            w5m = (cc["ephemeral_5m_input_tokens"] as? NSNumber)?.doubleValue ?? max(0, creation - w1h)
        }
        let dollars = n("input_tokens") * p.input
            + n("output_tokens") * p.output
            + n("cache_read_input_tokens") * p.cacheRead
            + w5m * p.cacheWrite5m
            + w1h * p.cacheWrite1h
        return dollars / 1_000_000
    }
}

// MARK: - Formatage

extension Fmt {
    static func dollars(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.numberStyle = .decimal
        f.minimumFractionDigits = v < 100 ? 2 : 0
        f.maximumFractionDigits = v < 100 ? 2 : 0
        return "\(f.string(from: NSNumber(value: v)) ?? "0")\(nbsp)$"
    }
}

// MARK: - Codex

/// Additionne le coût des tokens Codex depuis `since`, à partir des événements `token_count`
/// (compteurs cumulés par session : on prend l'écart entre deux événements, au tarif du modèle en cours).
final class CodexCostScanner {
    static let shared = CodexCostScanner()
    private let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")

    struct Delta { var date: Date; var model: String; var input: Double; var cached: Double; var written: Double; var output: Double }
    private var cache: [String: (size: Int, deltas: [Delta])] = [:]
    private let lock = NSLock()

    func estimate(since: Date) -> CostEstimate {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        let horizon = since.addingTimeInterval(-86400)
        var seen = Set<String>()
        if let en = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) {
            for case let url as URL in en where url.pathExtension == "jsonl" {
                let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                guard let mod = v?.contentModificationDate, mod >= horizon, let size = v?.fileSize else { continue }
                seen.insert(url.path)
                if cache[url.path]?.size == size { continue }
                cache[url.path] = (size, parse(url))
            }
        }
        cache = cache.filter { seen.contains($0.key) }
        var total = 0.0
        var unpriced = Set<String>()
        for (_, entry) in cache {
            for d in entry.deltas where d.date >= since {
                guard let p = Pricing.openai[d.model] else { unpriced.insert(d.model); continue }
                total += (max(0, d.input - d.cached - d.written) * p.input + d.cached * p.cacheRead
                          + d.written * p.cacheWrite5m + d.output * p.output) / 1_000_000
            }
        }
        return CostEstimate(dollars: total, since: since, unpriced: unpriced)
    }

    private func parse(_ url: URL) -> [Delta] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var model = "inconnu"
        var prev: (Double, Double, Double, Double)?
        var out: [Delta] = []
        let tc = Data("\"turn_context\"".utf8), tk = Data("\"token_count\"".utf8)
        for line in data.split(separator: 0x0A) {
            let isTurn = line.range(of: tc) != nil
            let isCount = !isTurn && line.range(of: tk) != nil
            guard isTurn || isCount,
                  let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any] else { continue }
            if isTurn {
                if let m = payload["model"] as? String { model = m }
                continue
            }
            guard let info = payload["info"] as? [String: Any],
                  let t = info["total_token_usage"] as? [String: Any],
                  let ts = (obj["timestamp"] as? String).flatMap({ iso.date(from: $0) }) else { continue }
            func n(_ k: String) -> Double { (t[k] as? NSNumber)?.doubleValue ?? 0 }
            // cached et written sont inclus dans input ; reasoning est inclus dans output
            let cur = (n("input_tokens"), n("cached_input_tokens"), n("cache_write_input_tokens"), n("output_tokens"))
            var d = cur
            if let p = prev, cur.0 >= p.0, cur.3 >= p.3 {
                d = (cur.0 - p.0, max(0, cur.1 - p.1), max(0, cur.2 - p.2), cur.3 - p.3)
            }
            prev = cur
            if d.0 + d.3 > 0 {
                out.append(Delta(date: ts, model: model, input: d.0, cached: d.1, written: d.2, output: d.3))
            }
        }
        return out
    }
}
