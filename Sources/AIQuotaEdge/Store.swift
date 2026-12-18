import Foundation
import SwiftUI
import Combine
import AppKit

/// Réglages persistés dans UserDefaults.
@MainActor
final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let d = UserDefaults.standard

    @Published var edge: DockEdge { didSet { d.set(edge.rawValue, forKey: "edge") } }
    @Published var verticalPosition: Double { didSet { d.set(verticalPosition, forKey: "verticalPosition") } }
    /// Position le long du bord haut : 0 = gauche, 1 = droite.
    @Published var horizontalPosition: Double { didSet { d.set(horizontalPosition, forKey: "horizontalPosition") } }
    @Published var scale: Double { didSet { d.set(scale, forKey: "scale") } }
    @Published var screenIndex: Int { didSet { d.set(screenIndex, forKey: "screenIndex") } }
    @Published var autoRetract: Bool { didSet { d.set(autoRetract, forKey: "autoRetract") } }
    @Published var ringMetric: RingMetric { didSet { d.set(ringMetric.rawValue, forKey: "ringMetric") } }
    @Published var refreshSeconds: Double { didSet { d.set(refreshSeconds, forKey: "refreshSeconds") } }
    @Published var panelVisible: Bool { didSet { d.set(panelVisible, forKey: "panelVisible") } }
    @Published var enabled: [ProviderID: Bool] { didSet { save(enabled.mapValues { $0 as Any }, "enabled") } }
    @Published var colors: [ProviderID: String] { didSet { save(colors.mapValues { $0 as Any }, "colors") } }
    @Published var plans: [ProviderID: String] { didSet { save(plans.mapValues { $0 as Any }, "plans") } }
    @Published var openTargets: [ProviderID: String] { didSet { save(openTargets.mapValues { $0 as Any }, "openTargets") } }
    /// Groupe Antigravity suivi ; vide = le plus consommé.
    @Published var antigravityModel: String { didSet { d.set(antigravityModel, forKey: "antigravityModel") } }
    /// Anneau Antigravity en dégradé (couleurs du logo) ; faux dès qu'une couleur unie est choisie.
    @Published var antigravityGradient: Bool { didSet { d.set(antigravityGradient, forKey: "antigravityGradient") } }
    /// Pastille des sessions actives sous les anneaux.
    @Published var showSessions: Bool { didSet { d.set(showSessions, forKey: "showSessions") } }
    /// Liste des sessions sans noms ni dossiers (partage d'écran).
    @Published var hideSessionNames: Bool { didSet { d.set(hideSessionNames, forKey: "hideSessionNames") } }
    /// Ne lister que les sessions en travail ou en attente (et les épinglées).
    @Published var sessionsActiveOnly: Bool { didSet { d.set(sessionsActiveOnly, forKey: "sessionsActiveOnly") } }
    /// Sessions inactives gardées si leur dernière activité date de moins de N heures.
    @Published var sessionWindowHours: Int { didSet { d.set(sessionWindowHours, forKey: "sessionWindowHours") } }
    /// Logiciels dont les sessions ne sont pas listées (identifiants de `SessionHost`).
    @Published var hiddenHosts: Set<String> { didSet { d.set(Array(hiddenHosts), forKey: "hiddenHosts") } }
    /// Sessions épinglées en tête de liste (identifiants de session).
    @Published var pinnedSessions: Set<String> { didSet { d.set(Array(pinnedSessions), forKey: "pinnedSessions") } }
    /// Logiciels déjà vus, par identifiant : ce sont eux que les réglages proposent de masquer.
    @Published private(set) var knownHosts: [String: String] { didSet { d.set(knownHosts, forKey: "knownHosts") } }

    private init() {
        edge = DockEdge(rawValue: d.string(forKey: "edge") ?? "") ?? .right
        verticalPosition = d.object(forKey: "verticalPosition") as? Double ?? 0.5
        horizontalPosition = d.object(forKey: "horizontalPosition") as? Double ?? 0.5
        scale = d.object(forKey: "scale") as? Double ?? 0.9
        screenIndex = d.object(forKey: "screenIndex") as? Int ?? 0
        autoRetract = d.object(forKey: "autoRetract") as? Bool ?? false
        ringMetric = RingMetric(rawValue: d.string(forKey: "ringMetric") ?? "") ?? .short
        refreshSeconds = d.object(forKey: "refreshSeconds") as? Double ?? 60
        panelVisible = d.object(forKey: "panelVisible") as? Bool ?? true
        antigravityModel = d.string(forKey: "antigravityModel") ?? ""
        antigravityGradient = d.object(forKey: "antigravityGradient") as? Bool ?? true
        showSessions = d.object(forKey: "showSessions") as? Bool ?? true
        hideSessionNames = d.object(forKey: "hideSessionNames") as? Bool ?? false
        sessionsActiveOnly = d.object(forKey: "sessionsActiveOnly") as? Bool ?? false
        sessionWindowHours = d.object(forKey: "sessionWindowHours") as? Int ?? 12
        hiddenHosts = Set(d.stringArray(forKey: "hiddenHosts") ?? [])
        pinnedSessions = Set(d.stringArray(forKey: "pinnedSessions") ?? [])
        // Anciennes entrées de la 1.5 : l'app elle-même et l'ancien « terminal » non reconnu.
        let hosts = (d.dictionary(forKey: "knownHosts") as? [String: String] ?? [:])
            .filter { k, _ in k != "terminal" && k != "self" && k != Bundle.main.bundleIdentifier
                && !SessionHost.defaults.contains { $0.id == k } }
        d.set(hosts, forKey: "knownHosts")
        knownHosts = hosts
        let e = d.dictionary(forKey: "enabled") ?? [:]
        let c = d.dictionary(forKey: "colors") ?? [:]
        let p = d.dictionary(forKey: "plans") ?? [:]
        let o = d.dictionary(forKey: "openTargets") ?? [:]
        var en: [ProviderID: Bool] = [:], co: [ProviderID: String] = [:], pl: [ProviderID: String] = [:], op: [ProviderID: String] = [:]
        for id in ProviderID.allCases {
            en[id] = e[id.rawValue] as? Bool ?? true
            let stored = c[id.rawValue] as? String
            co[id] = stored == nil || stored == id.legacyColorHex ? id.defaultColorHex : stored!
            pl[id] = p[id.rawValue] as? String ?? id.defaultPlan
            op[id] = o[id.rawValue] as? String ?? id.defaultOpenTarget
        }
        enabled = en; colors = co; plans = pl; openTargets = op
    }

    func noteHosts(_ hosts: [SessionHost]) {
        var k = knownHosts
        for h in hosts where k[h.id] != h.label { k[h.id] = h.label }
        if k != knownHosts { knownHosts = k }
    }

    func togglePin(_ session: String) {
        if pinnedSessions.contains(session) { pinnedSessions.remove(session); return }
        // Borne : les épingles de sessions disparues ne s'accumulent pas sans fin.
        if pinnedSessions.count >= 40, let any = pinnedSessions.first { pinnedSessions.remove(any) }
        pinnedSessions.insert(session)
    }

    func setHost(_ id: String, visible: Bool) {
        if visible { hiddenHosts.remove(id) } else { hiddenHosts.insert(id) }
    }

    private func save(_ dict: [ProviderID: Any], _ key: String) {
        d.set(Dictionary(uniqueKeysWithValues: dict.map { ($0.key.rawValue, $0.value) }), forKey: key)
    }

    var activeProviders: [ProviderID] { ProviderID.allCases.filter { enabled[$0] ?? true } }
    func color(_ id: ProviderID) -> Color { Color(hex: colors[id] ?? id.defaultColorHex) }

    /// Couleurs du logo Antigravity, du sommet aux pieds.
    static let antigravityStops: [Color] = [Color(hex: "#EA4335"), Color(hex: "#FBBC04"),
                                            Color(hex: "#34A853"), Color(hex: "#4285F4")]

    /// Dégradé du logo Mistral, du jaune au rouge.
    static let mistralStops: [Color] = ["#FFD800", "#FFAF00", "#FF8205", "#FA500F", "#E10500"].map { Color(hex: $0) }

    /// Dégradé du logo Copilot 2026 : bleu, vert, jaune du pavé du haut, puis orange, rose, violet de celui du bas.
    static let copilotStops: [Color] = ["#109DF2", "#AAD445", "#FFD400", "#FFB152", "#F2598A", "#8C48FF"].map { Color(hex: $0) }

    /// Remplissage de l'arc : dégradé étalé sur la longueur utilisée, sinon la couleur unie.
    /// Vibe et Copilot prennent le dégradé de leur logo tant que leur couleur n'a pas été changée.
    func ringStyle(_ id: ProviderID, fraction: Double) -> AnyShapeStyle {
        let brand: [Color]? = id == .vibe ? Self.mistralStops : id == .copilot ? Self.copilotStops : nil
        if let brand, (colors[id] ?? id.defaultColorHex).uppercased() == id.defaultColorHex {
            return AnyShapeStyle(AngularGradient(colors: brand, center: .center,
                                                 startAngle: .degrees(0), endAngle: .degrees(360 * max(fraction, 0.05))))
        }
        guard id == .antigravity, antigravityGradient else { return AnyShapeStyle(color(id)) }
        return AnyShapeStyle(AngularGradient(colors: Self.antigravityStops, center: .center,
                                             startAngle: .degrees(0), endAngle: .degrees(360 * max(fraction, 0.05))))
    }

    /// Ouvre l'app ou l'URL associée au service.
    func open(_ id: ProviderID) {
        let t = openTargets[id] ?? id.defaultOpenTarget
        if t.hasPrefix("http://") || t.hasPrefix("https://"), let u = URL(string: t) {
            NSWorkspace.shared.open(u)
        } else {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: t), configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func openTargetName(_ id: ProviderID) -> String {
        let t = openTargets[id] ?? id.defaultOpenTarget
        if t.hasPrefix("http") { return URL(string: t)?.host ?? t }
        return (t as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
    }

    func resetAppearance() {
        edge = .right; verticalPosition = 0.5; horizontalPosition = 0.5; scale = 0.9; autoRetract = false
        for id in ProviderID.allCases { colors[id] = id.defaultColorHex }
        antigravityGradient = true
    }
}

/// État des fournisseurs, rafraîchi périodiquement.
@MainActor
final class UsageStore: ObservableObject {
    static let shared = UsageStore()

    @Published private(set) var states: [ProviderID: ProviderState] = [:]
    @Published private(set) var lastRefresh: Date?
    /// Groupes Antigravity vus lors de la dernière lecture (pour le sélecteur des réglages).
    @Published private(set) var antigravityGroups: [AntigravityGroup] = []
    /// Coût équivalent API depuis le début de la fenêtre hebdomadaire.
    @Published private(set) var costs: [ProviderID: CostEstimate] = [:]
    /// Tokens de la semaine quand aucun tarif ne donne de coût (Vibe).
    @Published private(set) var tokens: [ProviderID: TokenCount] = [:]
    /// Forfait lu sur la machine quand l'usage ne l'est pas (Copilot, Cursor, Vibe).
    @Published private(set) var detectedPlans: [ProviderID: String] = [:]
    private var costRunning = false
    private var extraRunning = false
    private var extraLast: Date?

    private var timer: Timer?
    private var bag = Set<AnyCancellable>()
    private let prefs = Prefs.shared

    private init() {
        for id in ProviderID.allCases { states[id] = .loading }
        prefs.$refreshSeconds.removeDuplicates().sink { [weak self] s in
            self?.schedule(every: s)
        }.store(in: &bag)
        prefs.$antigravityModel.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.rebuildAntigravity() }
        }.store(in: &bag)
    }

    private func schedule(every seconds: Double) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(15, seconds), repeats: true) { _ in
            Task { @MainActor in UsageStore.shared.refresh() }
        }
    }

    func state(_ id: ProviderID) -> ProviderState { states[id] ?? .loading }

    /// Mode snapshot uniquement : force un état pour rendre les cas limites.
    func overrideForSnapshot(_ id: ProviderID, _ s: ProviderState) { states[id] = s }
    func overrideExtrasForSnapshot(costs: [ProviderID: CostEstimate], tokens: [ProviderID: TokenCount],
                                   plans: [ProviderID: String]) {
        self.costs = costs; self.tokens = tokens; detectedPlans = plans
    }

    private var agyRunning = false
    private var agyLast: Date?

    /// `force` : clic « Actualiser » ; sinon agy (un sous-processus) ne tourne qu'une fois toutes les 2 min.
    func refresh(force: Bool = false) {
        lastRefresh = Date()
        let wantCodex = prefs.enabled[.codex] ?? true, wantClaude = prefs.enabled[.claude] ?? true
        Task.detached(priority: .utility) {
            // En direct auprès de l'outil officiel d'abord, puis les fichiers qu'il laisse sur ce Mac.
            let codex: ProviderState
            let (codexLive, codexFail) = wantCodex ? LiveLimits.shared.codex(force: force) : (nil, nil)
            if let u = codexLive {
                codex = .ok(u)
            } else if codexFail == .noPlan {
                // Clé API : d'anciens relevés de forfait ne décrivent pas la facturation actuelle.
                codex = .noLimits(UsageStore.codexNoPlan)
            } else {
                do { codex = .ok(try CodexProvider.fetch()) } catch {
                    codex = .unavailable((codexFail.map { $0.message("Codex") + " " } ?? "") + error.localizedDescription)
                }
            }
            let claude: ProviderState
            let (claudeLive, claudeFail) = wantClaude ? LiveLimits.shared.claude(force: force) : (nil, nil)
            if let u = claudeLive {
                claude = .ok(u)
            } else if claudeFail == .noPlan {
                claude = .noLimits(UsageStore.payAsYouGo)
            } else if let u = ClaudeAppHistory.recent() {
                claude = .ok(u)
            } else {
                do { claude = .ok(try ClaudeProvider.fetch()) } catch {
                    claude = .unavailable(claudeFail.map { $0.message("Claude Code") } ?? error.localizedDescription)
                }
            }
            await MainActor.run {
                UsageStore.shared.states[.codex] = codex
                UsageStore.shared.states[.claude] = claude
                UsageStore.shared.refreshCosts()
            }
        }
        refreshExtras(force: force)
        guard prefs.enabled[.antigravity] ?? true, !agyRunning else { return }
        if !force, let last = agyLast, Date().timeIntervalSince(last) < max(120, prefs.refreshSeconds) - 1 { return }
        agyRunning = true
        Task {
            defer { self.agyRunning = false; self.agyLast = Date() }
            do {
                let groups = try await AntigravityProvider.fetchGroups()
                self.antigravityGroups = groups
                if groups.isEmpty { self.states[.antigravity] = .unavailable("agy ne renvoie aucun quota pour ce compte.") }
                self.rebuildAntigravity()
            } catch {
                self.antigravityGroups = []
                self.states[.antigravity] = .unavailable(error.localizedDescription)
            }
        }
    }

    nonisolated static let payAsYouGo = "Paiement à l'usage (clé API) : pas de limite de forfait. Le coût de la semaine est ce que tu paies."
    nonisolated static let codexNoPlan = "Pas de limite de forfait : Codex est connecté par clé API (paiement à l'usage), ou à aucun compte ChatGPT."

    /// Copilot (réseau, via gh), Cursor et Vibe : au plus une lecture toutes les 5 min, sauf « Actualiser ».
    private func refreshExtras(force: Bool) {
        guard !extraRunning else { return }
        if !force, let last = extraLast, Date().timeIntervalSince(last) < max(300, prefs.refreshSeconds) - 1 { return }
        extraRunning = true
        let wantCopilot = prefs.enabled[.copilot] ?? true, wantCursor = prefs.enabled[.cursor] ?? true
        let wantVibe = prefs.enabled[.vibe] ?? true
        Task {
            defer { self.extraRunning = false; self.extraLast = Date() }
            if wantCopilot {
                let r = await CopilotProvider.fetch()
                self.states[.copilot] = r.state
                self.detectedPlans[.copilot] = r.plan
            }
            if wantCursor {
                let r = await CursorProvider.fetch()
                self.states[.cursor] = r.state
                self.detectedPlans[.cursor] = r.plan
            }
            if wantVibe {
                let since = Date().addingTimeInterval(-7 * 86400)
                let r = await Task.detached(priority: .utility) { Vibe.fetch(since: since) }.value
                self.states[.vibe] = r.state
                self.detectedPlans[.vibe] = r.plan
                self.tokens[.vibe] = r.tokens
            }
        }
    }

    /// Forfait à afficher : seulement s'il est lu sur la machine (jamais un forfait supposé).
    func plan(_ id: ProviderID) -> String {
        if id != .antigravity, let p = state(id).usage?.plan { return p }
        return detectedPlans[id] ?? ""
    }

    /// Début de la fenêtre hebdomadaire : remise à zéro moins 7 jours, sinon les 7 derniers jours.
    func weekStart(_ id: ProviderID) -> Date {
        if let w = state(id).usage?.long, let r = w.resetsAt, !w.isExpired {
            return r.addingTimeInterval(-7 * 86400)
        }
        return Date().addingTimeInterval(-7 * 86400)
    }

    private func refreshCosts() {
        guard !costRunning else { return }
        costRunning = true
        let claudeSince = weekStart(.claude), codexSince = weekStart(.codex), cursorSince = weekStart(.cursor)
        let wantCursor = prefs.enabled[.cursor] ?? true, wantAgy = prefs.enabled[.antigravity] ?? true
        let agySince = weekStart(.antigravity)
        Task.detached(priority: .utility) {
            let claude = ClaudeCostScanner.shared.estimate(since: claudeSince)
            let codex = CodexCostScanner.shared.estimate(since: codexSince)
            let cursor = wantCursor ? CursorCostScanner.shared.estimate(since: cursorSince) : nil
            let agy = wantAgy ? AntigravityCostScanner.shared.estimate(since: agySince) : nil
            await MainActor.run {
                UsageStore.shared.costs[.claude] = claude
                UsageStore.shared.costs[.codex] = codex
                UsageStore.shared.costs[.cursor] = cursor
                UsageStore.shared.costs[.antigravity] = agy
                UsageStore.shared.costRunning = false
            }
        }
    }

    private func rebuildAntigravity() {
        guard !antigravityGroups.isEmpty else { return }
        states[.antigravity] = .ok(AntigravityProvider.usage(from: antigravityGroups, selected: prefs.antigravityModel))
    }

    /// Pourcentage affiché dans l'anneau selon le réglage. Une fenêtre épuisée l'emporte toujours :
    /// semaine à 100 % et 5 h à 20 %, le service est bloqué, l'anneau montre 100 %.
    func ringPercent(_ id: ProviderID) -> Double? {
        guard let u = state(id).usage else { return nil }
        let s = u.short?.effectivePercent, l = u.long?.effectivePercent
        if let m = [s, l].compactMap({ $0 }).max(), m >= 100 { return m }
        switch prefs.ringMetric {
        case .short: return s ?? l
        case .long: return l ?? s
        case .highest: return [s, l].compactMap { $0 }.max()
        }
    }
}
