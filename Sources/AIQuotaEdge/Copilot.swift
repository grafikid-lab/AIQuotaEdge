import Foundation

/// Copilot : quota mensuel de requêtes premium, lu par la CLI GitHub (`gh api`).
/// Pas de jeton manipulé ici : `gh` s'authentifie lui-même.
enum CopilotProvider {
    static let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]

    struct Reading {
        let state: ProviderState
        let plan: String?
    }

    static func fetch() async -> Reading {
        guard let gh = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return Reading(state: .unavailable("CLI GitHub (gh) introuvable : installe-la puis lance « gh auth login »."), plan: nil)
        }
        do {
            let data = try await AntigravityProvider.run(gh, ["api", "/copilot_internal/user"], timeout: 30, label: "gh api")
            return parse(data)
        } catch {
            return Reading(state: .unavailable(error.localizedDescription), plan: nil)
        }
    }

    /// Champs lus : `access_type_sku`, `copilot_plan`, `quota_reset_date(_utc)`,
    /// `quota_snapshots.premium_interactions` (`percent_remaining` ou `remaining` / `entitlement`, `unlimited`).
    static func parse(_ data: Data) -> Reading {
        let text = String(data: data, encoding: .utf8) ?? ""
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let why = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "gh n'a rien renvoyé : vérifie la connexion avec « gh auth status »."
                : text.contains("401") || text.lowercased().contains("auth")
                ? "gh n'est pas connecté à GitHub : lance « gh auth login »."
                : "Réponse de GitHub illisible."
            return Reading(state: .unavailable(why), plan: nil)
        }
        // Erreur de l'API GitHub, renvoyée en JSON (« Bad credentials », « Not Found »…).
        if let message = o["message"] as? String, o["copilot_plan"] == nil, o["quota_snapshots"] == nil {
            let m = message.lowercased()
            let why = m.contains("credential") || m.contains("auth") || (o["status"] as? String) == "401"
                ? "gh n'est pas connecté à GitHub (ou sa connexion a expiré) : lance « gh auth login »."
                : m.contains("not found")
                ? "Pas d'abonnement Copilot actif sur le compte GitHub connecté à gh."
                : "GitHub a répondu : \(message.prefix(120))"
            return Reading(state: .unavailable(why), plan: nil)
        }
        let plan = (o["copilot_plan"] as? String).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        let snapshots = o["quota_snapshots"] as? [String: Any] ?? [:]
        let sku = o["access_type_sku"] as? String ?? ""
        guard let premium = snapshots["premium_interactions"] as? [String: Any] else {
            let why = sku == "no_access" || snapshots.isEmpty
                ? "Pas d'abonnement Copilot actif sur le compte GitHub connecté à gh."
                : "GitHub ne renvoie pas de quota de requêtes premium pour ce compte."
            return Reading(state: .unavailable(why), plan: sku == "no_access" ? nil : plan)
        }
        if premium["unlimited"] as? Bool == true {
            return Reading(state: .noLimits("Requêtes premium illimitées sur ce forfait."), plan: plan)
        }
        var used: Double?
        if let pr = number(premium["percent_remaining"]) {
            used = 100 - pr
        } else if let rem = number(premium["remaining"]), let ent = number(premium["entitlement"]), ent > 0 {
            used = (ent - rem) / ent * 100
        }
        guard let used else {
            return Reading(state: .unavailable("Quota Copilot présent mais sans pourcentage lisible."), plan: plan)
        }
        let reset = (o["quota_reset_date_utc"] as? String).flatMap(parseISO)
            ?? (o["quota_reset_date"] as? String).flatMap(parseDay)
        let month = QuotaWindow(label: "mois", usedPercent: used, resetsAt: reset)
        return Reading(state: .ok(Usage(short: nil, long: month, plan: plan, measuredAt: Date())), plan: plan)
    }

    private static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private static func parseDay(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(s.prefix(10)))
    }
}

/// Cursor : seul le forfait est lisible localement (clé non secrète de state.vscdb).
/// La consommation n'est pas enregistrée sur la machine.
enum CursorProvider {
    static let database = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb").path

    static func fetch() async -> CopilotProvider.Reading {
        guard FileManager.default.fileExists(atPath: database) else {
            return .init(state: .unavailable("Cursor n'est pas installé ou n'a jamais été ouvert sur ce Mac."), plan: nil)
        }
        var plan: String?
        if let data = try? await AntigravityProvider.run(
            "/usr/bin/sqlite3",
            ["-readonly", database, "select value from ItemTable where key = 'cursorAuth/stripeMembershipType';"],
            timeout: 10, label: "sqlite3"),
           let v = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
            plan = v.prefix(1).uppercased() + v.dropFirst()
        }
        return .init(state: .noLimits("Limites non lisibles : Cursor ne les enregistre pas sur ce Mac."), plan: plan)
    }
}
