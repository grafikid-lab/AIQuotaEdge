import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

/// Onglets de la fenêtre des réglages, dans l'ordre de la barre d'outils.
enum SettingsTab: String, CaseIterable, Identifiable {
    case services, open, sessions, panel, general
    var id: String { rawValue }

    var label: String {
        switch self {
        case .services: "Services"
        case .open: "Ouvrir"
        case .sessions: "Sessions"
        case .panel: "Panneau"
        case .general: "Général"
        }
    }

    var symbol: String {
        switch self {
        case .services: "gauge.medium"
        case .open: "arrow.up.forward.app"
        case .sessions: "list.bullet.rectangle"
        case .panel: "rectangle.righthalf.inset.filled"
        case .general: "gearshape"
        }
    }

    /// Hauteur de l'onglet ; au-delà, son contenu défile.
    var height: CGFloat {
        switch self {
        case .services: 620
        case .open: 340
        case .sessions: 640
        case .panel: 620
        case .general: 590
        }
    }

    @MainActor @ViewBuilder
    func view(prefs: Prefs, store: UsageStore, height: CGFloat? = nil) -> some View {
        Group {
            switch self {
            case .services: ServicesSettings(prefs: prefs, store: store)
            case .open: OpenSettings(prefs: prefs)
            case .sessions: SessionsSettings(prefs: prefs)
            case .panel: PanelSettings(prefs: prefs)
            case .general: GeneralSettings(prefs: prefs, store: store)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: height ?? self.height)
    }
}

/// Fenêtre des réglages : barre d'outils à onglets, icône au-dessus du nom.
@MainActor
func makeSettingsWindow(prefs: Prefs, store: UsageStore) -> NSWindow {
    let tabs = NSTabViewController()
    tabs.tabStyle = .toolbar
    for tab in SettingsTab.allCases {
        let hc = NSHostingController(rootView: tab.view(prefs: prefs, store: store))
        hc.sizingOptions = [.preferredContentSize]
        hc.title = tab.label   // le titre de la fenêtre suit l'onglet
        let item = NSTabViewItem(viewController: hc)
        item.label = tab.label
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.label)
        tabs.addTabViewItem(item)
    }
    let w = NSWindow(contentViewController: tabs)
    w.styleMask = [.titled, .closable, .miniaturizable]
    w.toolbarStyle = .preference
    w.isReleasedWhenClosed = false
    return w
}

private struct ServicesSettings: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var store: UsageStore

    var body: some View {
        Form {
            Section("Services") {
                ForEach(ProviderID.allCases) { id in
                    ProviderRow(id: id, prefs: prefs, store: store)
                }
                Picker("Groupe Antigravity suivi", selection: $prefs.antigravityModel) {
                    Text("Le plus consommé").tag("")
                    ForEach(store.antigravityGroups) { g in
                        Text(AntigravityProvider.shortName(g.name)).tag(g.name)
                    }
                }
                .disabled(store.antigravityGroups.isEmpty)
            }

            Section("Anneau") {
                Picker("L'anneau montre", selection: $prefs.ringMetric) {
                    ForEach(RingMetric.allCases) { Text($0.label).tag($0) }
                }
                Text("La bulle affiche toujours les deux fenêtres, leur remise à zéro et le coût de la semaine en équivalent API (tokens lus en local, tarifs publics ; ton forfait ne facture pas ce montant).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        }
    }
}

private struct OpenSettings: View {
    @ObservedObject var prefs: Prefs

    var body: some View {
        Form {
            Section {
                ForEach(ProviderID.allCases) { id in
                    LabeledContent(id.name) {
                        HStack(spacing: 8) {
                            Text(prefs.openTargetName(id))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .help(prefs.openTargets[id] ?? id.defaultOpenTarget)
                            Button("Choisir…") { chooseApp(for: id) }
                            if prefs.openTargets[id] != id.defaultOpenTarget {
                                Button {
                                    prefs.openTargets[id] = id.defaultOpenTarget
                                } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                }
                                .help("Revenir à \((id.defaultOpenTarget as NSString).lastPathComponent)")
                            }
                        }
                    }
                }
            } header: {
                Text("Ouvrir depuis la bulle")
            } footer: {
                Text("Un clic sur le nom du service dans la bulle ouvre cette application.")
            }

        }
    }
}

private struct SessionsSettings: View {
    @ObservedObject var prefs: Prefs

    var body: some View {
        Form {
            Section("Sessions") {
                Toggle(isOn: $prefs.showSessions) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Afficher les sessions ouvertes")
                        Text("L'anneau en tête de colonne compte les sessions qui t'attendent ; survolé, il ouvre la liste, cliqué, il l'épingle ouverte. Un clic sur une session l'ouvre dans son logiciel. Lu en local, sans rien envoyer.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $prefs.hideSessionNames) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Masquer les noms et les dossiers")
                        Text("Pour un partage d'écran : la liste ne montre que le service et l'état.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!prefs.showSessions)
                Toggle(isOn: $prefs.sessionsActiveOnly) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Seulement en travail et en attente")
                        Text("Cache les sessions inactives, sauf celles épinglées dans la liste.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!prefs.showSessions)
                Picker(selection: $prefs.sessionWindowHours) {
                    Text("2 h").tag(2)
                    Text("12 h").tag(12)
                    Text("24 h").tag(24)
                    Text("3 jours").tag(72)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Garder les inactives depuis moins de")
                        Text("Au-delà, une session inactive quitte la liste. Celles en travail, en attente ou épinglées restent.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!prefs.showSessions || prefs.sessionsActiveOnly)
            }

            if prefs.showSessions {
                Section {
                    let seen = prefs.knownHosts.filter { k, _ in !SessionHost.defaults.contains { $0.id == k } }
                        .sorted { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }
                    let hosts = SessionHost.defaults.map { ($0.id, $0.label) } + seen.map { ($0.key, $0.value) }
                    ForEach(hosts, id: \.0) { id, label in
                        Toggle(label.prefix(1).uppercased() + label.dropFirst(), isOn: Binding(get: { !prefs.hiddenHosts.contains(id) },
                                                    set: { prefs.setHost(id, visible: $0) }))
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Règles personnelles")
                            Text("Nomme un logiciel que l'app ne reconnaît pas et dis comment l'ouvrir : l'app, le dossier ou un lien.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Modifier…") { HostRule.reveal() }
                    }
                } header: {
                    Text("Afficher les sessions de")
                } footer: {
                    Text("Le logiciel (harness) où tourne chaque session se reconnaît à ses processus parents : Codex, Claude Code, Antigravity, PhpStorm Air, herdr, Terminal, iTerm2… Les autres apparaissent ici dès leur première session. Une case décochée masque leurs sessions.")
                }
            }

        }
    }
}

private struct PanelSettings: View {
    @ObservedObject var prefs: Prefs

    var body: some View {
        Form {
            Section("Emplacement") {
                Picker("Bord", selection: $prefs.edge) {
                    // Dans l'ordre de l'écran : Gauche à gauche, Droite à droite.
                    ForEach([DockEdge.left, .top, .right]) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if NSScreen.screens.count > 1 {
                    Picker("Écran", selection: $prefs.screenIndex) {
                        ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { i, s in
                            Text(s.localizedName).tag(i)
                        }
                    }
                }
                if prefs.edge == .top {
                    LabeledContent("Position") {
                        HStack {
                            Image(systemName: "arrow.left.to.line").foregroundStyle(.secondary)
                            Slider(value: $prefs.horizontalPosition, in: 0...1)
                            Image(systemName: "arrow.right.to.line").foregroundStyle(.secondary)
                        }
                    }
                } else {
                    LabeledContent("Hauteur") {
                        HStack {
                            Image(systemName: "arrow.up.to.line").foregroundStyle(.secondary)
                            Slider(value: $prefs.verticalPosition, in: 0...1)
                            Image(systemName: "arrow.down.to.line").foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("Taille") {
                    HStack {
                        Slider(value: $prefs.scale, in: 0.75...1.3, step: 0.05)
                        Text(Fmt.percent(prefs.scale * 100))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            }

            Section("Affichage") {
                Toggle("Afficher le panneau", isOn: $prefs.panelVisible)
                Toggle("Rentrer dans le bord quand la souris s'éloigne", isOn: $prefs.autoRetract)
            }

            PauseHuileSection()

        }
    }
}

private struct GeneralSettings: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var store: UsageStore
    @ObservedObject var login = LoginItem.shared
    @ObservedObject var updater = Updater.shared
    @ObservedObject var prices = PriceList.shared

    var body: some View {
        Form {
            Section("Actualisation") {
                Picker("Lire les quotas", selection: $prefs.refreshSeconds) {
                    Text("Toutes les 30 s").tag(30.0)
                    Text("Toutes les minutes").tag(60.0)
                    Text("Toutes les 2 min").tag(120.0)
                    Text("Toutes les 5 min").tag(300.0)
                }
                LabeledContent("Dernière lecture") {
                    HStack(spacing: 10) {
                        if let d = store.lastRefresh {
                            Text(Fmt.clock.string(from: d)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Button("Actualiser") { store.refresh(force: true) }
                    }
                }
                Text("Antigravity est lu par la commande agy, au plus toutes les 2 minutes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Mises à jour") {
                LabeledContent("Version installée") {
                    Text(updater.build.isEmpty ? updater.current : "\(updater.current) (build \(updater.build))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Toggle("Rechercher automatiquement chaque jour", isOn: $updater.autoCheck)
                UpdateStatusRow(updater: updater)
                Toggle(isOn: $prices.keepUpdated) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Garder les prix à jour")
                        Text("Télécharge une fois par jour la liste publique des tarifs API depuis GitHub, pour chiffrer les nouveaux modèles sans attendre une version de l'app. Rien sur ton usage n'est envoyé. Liste du \(prices.updated.isEmpty ? "—" : prices.updated).")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Système") {
                Toggle("Ouvrir à l'ouverture de session", isOn: Binding(
                    get: { login.enabled }, set: { login.set($0) }))
                if let e = login.error {
                    Text(e).font(.callout).foregroundStyle(.red)
                }
                HStack {
                    Button("Couleurs et position par défaut") { prefs.resetAppearance() }
                    Spacer()
                    Button("Quitter AI Quota Edge") { NSApp.terminate(nil) }
                }
            }
        }
    }
}

@MainActor
private func chooseApp(for id: ProviderID) {
    let panel = NSOpenPanel()
    panel.title = "Application à ouvrir pour \(id.name)"
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.allowedContentTypes = [.applicationBundle]
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    if panel.runModal() == .OK, let url = panel.url {
        Prefs.shared.openTargets[id] = url.path
    }
}

/// Ouverture à la connexion (SMAppService ; exige l'app empaquetée).
@MainActor
final class LoginItem: ObservableObject {
    static let shared = LoginItem()
    @Published private(set) var enabled = SMAppService.mainApp.status == .enabled
    @Published private(set) var error: String?

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = "Impossible : \(error.localizedDescription). Lance AIQuotaEdge.app depuis /Applications."
        }
        enabled = SMAppService.mainApp.status == .enabled
    }
}

private struct ProviderRow: View {
    let id: ProviderID
    @ObservedObject var prefs: Prefs
    @ObservedObject var store: UsageStore

    var body: some View {
        let on = Binding(get: { prefs.enabled[id] ?? true },
                         set: { v in
                             // garder au moins un service affiché
                             if !v && prefs.activeProviders.count <= 1 { return }
                             prefs.enabled[id] = v
                         })
        let color = Binding(get: { prefs.color(id) },
                            set: {
                             prefs.colors[id] = $0.hexString
                             if id == .antigravity { prefs.antigravityGradient = false }
                         })
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle().fill(panelInk)
                let unlimited = store.state(id).isNoLimits
                let f = unlimited ? 1 : (store.ringPercent(id) ?? 0) / 100
                Circle().trim(from: 0, to: max(0.02, f))
                    .stroke(prefs.ringStyle(id, fraction: f), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .opacity(unlimited ? 0.6 : 1)
                    .padding(2)
                ProviderMark(id: id, lineWidth: 1.6).padding(9)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(id.name).fontWeight(.medium)
                    Text(store.plan(id))
                        .foregroundStyle(.secondary)
                }
                status
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(id.sourceDescription)
            }
            Spacer()
            if id == .antigravity && !prefs.antigravityGradient {
                Button("Dégradé") { prefs.antigravityGradient = true }
                    .controlSize(.small)
                    .help("Revenir au dégradé du logo Antigravity")
            }
            ColorPicker("Couleur de \(id.name)", selection: color, supportsOpacity: false)
                .labelsHidden()
                .help(id == .antigravity && prefs.antigravityGradient
                      ? "Choisir une couleur unie remplace le dégradé" : "Couleur de l'anneau")
            Toggle("Afficher \(id.name)", isOn: on)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var status: some View {
        switch store.state(id) {
        case .loading:
            Text("Lecture…")
        case .unavailable(let why):
            Label(why, systemImage: "exclamationmark.triangle").labelStyle(.titleAndIcon)
        case .noLimits(let why):
            Label(why, systemImage: "infinity").labelStyle(.titleAndIcon)
        case .ok(let u):
            let parts = [u.short, u.long].compactMap { $0 }.map { "\($0.label) \(Fmt.percent($0.effectivePercent))" }
            let age = u.measuredAt.map { " · mesuré \(Fmt.age(of: $0))" } ?? ""
            Text(parts.joined(separator: " · ") + age)
        }
    }
}

/// État de la mise à jour et action correspondante.
private struct UpdateStatusRow: View {
    @ObservedObject var updater: Updater

    var body: some View {
        switch updater.phase {
        case .available(let r):
            LabeledContent("Version \(r.version) disponible") {
                HStack(spacing: 12) {
                    Link("Nouveautés", destination: r.page)
                    Button(r.installable ? "Mettre à jour et relancer" : "Télécharger") { updater.install() }
                        .buttonStyle(.borderedProminent)
                }
            }
            Text(r.installable
                 ? "Télécharge la version sur GitHub, vérifie son empreinte SHA-256, remplace l'app et la relance. Tes réglages sont conservés."
                 : "Cette version ne s'installe pas d'un clic : le bouton ouvre sa page GitHub.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .checking:
            LabeledContent("Recherche en cours…") { ProgressView().controlSize(.small) }
        case .installing(let step):
            LabeledContent(step) { ProgressView().controlSize(.small) }
        case .failed(let message):
            LabeledContent {
                Button("Réessayer") { updater.check() }
            } label: {
                Text(message).foregroundStyle(.red)
            }
        case .upToDate, .idle:
            LabeledContent(updater.phase == .upToDate ? "AI Quota Edge est à jour" : "Dernière vérification") {
                HStack(spacing: 10) {
                    if let d = updater.lastCheck {
                        Text(d.formatted(date: Calendar.current.isDateInToday(d) ? .omitted : .abbreviated, time: .shortened))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Button("Rechercher") { updater.check() }
                }
            }
        }
    }
}
