import Foundation
import SwiftUI

enum ProviderID: String, CaseIterable, Identifiable, Codable {
    case codex, claude, antigravity, copilot, cursor, vibe
    var id: String { rawValue }

    var name: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .copilot: return "Copilot"
        case .cursor: return "Cursor"
        case .vibe: return "Vibe"
        }
    }

    var defaultPlan: String {
        switch self {
        case .codex: return "Plus"
        case .claude: return "Max"
        case .antigravity: return "Pro"
        // lus sur la machine (gh, Cursor) : rien à supposer par défaut
        case .copilot, .cursor, .vibe: return ""
        }
    }

    var defaultColorHex: String {
        switch self {
        case .codex: return "#A78BFA"          // violet
        case .claude: return "#D97757"         // orange saumon de Claude
        case .antigravity: return "#4285F4"    // bleu dominant du logo ; dégradé par défaut
        case .copilot: return "#F2598A"        // rose du logo Copilot 2026 ; dégradé par défaut
        case .cursor: return "#F2F2F2"         // logo noir : blanc sur l'encre
        case .vibe: return "#FA520F"           // orange Mistral
        }
    }

    /// Anciennes couleurs par défaut : remplacées par celles de la marque si l'utilisateur ne les a pas changées.
    var legacyColorHex: String? {
        switch self {
        case .claude: return "#FF5A5F"
        case .antigravity: return "#34E5B0"
        case .copilot: return "#3FB950"
        default: return nil
        }
    }

    /// Ce qu'ouvre un clic sur le nom dans la bulle : une app (.app) ou une URL.
    var defaultOpenTarget: String {
        switch self {
        case .codex: return "/Applications/ChatGPT.app"
        case .claude: return "/Applications/Claude.app"
        case .antigravity: return "/Applications/Antigravity.app"
        case .copilot: return "https://github.com/settings/copilot"
        case .cursor: return "/Applications/Cursor.app"
        case .vibe: return "/Applications/Vibe.app"
        }
    }

    var sourceDescription: String {
        switch self {
        case .codex: return "Limites demandées à codex app-server ; coût lu dans ~/.codex/sessions"
        case .claude: return "Limites demandées à Claude Code (/usage) ; coût lu dans ~/.claude/projects"
        case .antigravity: return "agy usage --json (CLI Antigravity) ; coût lu dans ~/.gemini/antigravity*/conversations"
        case .copilot: return "gh api /copilot_internal/user (compte GitHub connecté à gh)"
        case .cursor: return "Forfait lu dans Cursor (state.vscdb) ; coût lu dans ~/.cursor/projects (réponses qui notent leurs tokens)"
        case .vibe: return "Forfait et tokens lus dans ~/.vibe (budget non lisible sur le Mac)"
        }
    }

    /// Services dont AIQuotaEdge estime le coût en équivalent API.
    var hasCostEstimate: Bool { self != .copilot && self != .vibe }
}

/// Une fenêtre de quota : 5 h, 7 jours, ou le quota d'un modèle.
struct QuotaWindow: Equatable {
    var label: String
    var usedPercent: Double
    var resetsAt: Date?

    /// La fenêtre est passée : le chiffre enregistré ne vaut plus.
    var isExpired: Bool {
        guard let r = resetsAt else { return false }
        return r < Date()
    }

    /// Valeur à afficher : 0 si la fenêtre est réinitialisée depuis la mesure.
    var effectivePercent: Double { isExpired ? 0 : min(max(usedPercent, 0), 100) }
}

struct Usage: Equatable {
    var short: QuotaWindow?
    var long: QuotaWindow?
    var plan: String?
    var measuredAt: Date?

    /// Range deux fenêtres par durée : une fenêtre d'au moins 7 jours est la longue, même seule
    /// (Codex Pro n'a que la fenêtre hebdomadaire, renvoyée en « primary »).
    static func arranged(_ a: QuotaWindow?, minutesA: Int?, _ b: QuotaWindow?, minutesB: Int?)
        -> (short: QuotaWindow?, long: QuotaWindow?) {
        let week = 7 * 1440
        if b == nil, let a, let m = minutesA, m >= week { return (nil, a) }
        if a == nil, let b, let m = minutesB, m < week { return (b, nil) }
        return (a, b)
    }
}

enum ProviderState: Equatable {
    case loading
    case ok(Usage)
    /// Le service marche, mais aucun pourcentage n'est lisible (clé API, Cursor, Vibe) :
    /// l'anneau montre la consommation de la semaine à la place.
    case noLimits(String)
    case unavailable(String)

    var usage: Usage? {
        if case .ok(let u) = self { return u }
        return nil
    }

    var isNoLimits: Bool {
        if case .noLimits = self { return true }
        return false
    }
}

enum RingMetric: String, CaseIterable, Identifiable {
    case short, long, highest
    var id: String { rawValue }
    var label: String {
        switch self {
        case .short: return "Fenêtre courte (5 h)"
        case .long: return "Fenêtre hebdomadaire"
        case .highest: return "La plus consommée des deux"
        }
    }
}

enum DockEdge: String, CaseIterable, Identifiable {
    case right, left, top
    var id: String { rawValue }
    var label: String {
        switch self {
        case .right: return "Droite"
        case .left: return "Gauche"
        case .top: return "Haut"
        }
    }
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt32(s, radix: 16) ?? 0xFFFFFF
        self.init(.sRGB,
                  red: Double((v >> 16) & 0xFF) / 255,
                  green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255)
    }

    var hexString: String {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X",
                      Int(round(ns.redComponent * 255)),
                      Int(round(ns.greenComponent * 255)),
                      Int(round(ns.blueComponent * 255)))
    }
}

// MARK: - Formatage

enum Fmt {
    static let nbsp = "\u{202F}"

    static func percent(_ v: Double) -> String {
        "\(Int(v.rounded()))\(nbsp)%"
    }

    /// « 2 h 10 », « 38 min », « 3 j 4 h »
    static func countdown(to date: Date, from now: Date = Date()) -> String {
        let s = max(0, Int(date.timeIntervalSince(now)))
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return h > 0 ? "\(d) j \(h) h" : "\(d) j" }
        if h > 0 { return m > 0 ? "\(h) h \(String(format: "%02d", m))" : "\(h) h" }
        return "\(max(m, 1)) min"
    }

    static func age(of date: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(date))
        if s < 60 { return "à l'instant" }
        if s < 3600 { return "il y a \(s / 60) min" }
        if s < 86400 { return "il y a \(s / 3600) h" }
        return "il y a \(s / 86400) j"
    }

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "HH:mm"
        return f
    }()

    static let dayClock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEE HH:mm"
        return f
    }()

    static func resetMoment(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? clock.string(from: date) : dayClock.string(from: date)
    }
}
