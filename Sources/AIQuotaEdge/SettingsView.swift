import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var store: UsageStore
    @ObservedObject var login = LoginItem.shared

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

            Section("Anneau") {
                Picker("L'anneau montre", selection: $prefs.ringMetric) {
                    ForEach(RingMetric.allCases) { Text($0.label).tag($0) }
                }
                Text("La bulle affiche toujours les deux fenêtres, leur remise à zéro et le coût de la semaine en équivalent API (tokens lus en local, tarifs publics ; ton forfait ne facture pas ce montant).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Position") {
                Picker("Bord", selection: $prefs.edge) {
                    ForEach(DockEdge.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if NSScreen.screens.count > 1 {
                    Picker("Écran", selection: $prefs.screenIndex) {
                        ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { i, s in
                            Text(s.localizedName).tag(i)
                        }
                    }
                }
                LabeledContent("Hauteur") {
                    HStack {
                        Image(systemName: "arrow.up.to.line").foregroundStyle(.secondary)
                        Slider(value: $prefs.verticalPosition, in: 0...1)
                        Image(systemName: "arrow.down.to.line").foregroundStyle(.secondary)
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
                Toggle("Rentrer dans le bord quand la souris s'éloigne", isOn: $prefs.autoRetract)
                Toggle("Afficher le panneau", isOn: $prefs.panelVisible)
            }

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
        .formStyle(.grouped)
        .frame(width: 500)
        .frame(minHeight: 560)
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
                Circle().trim(from: 0, to: max(0.02, (store.ringPercent(id) ?? 0) / 100))
                    .stroke(prefs.ringStyle(id, fraction: (store.ringPercent(id) ?? 0) / 100),
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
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
        case .ok(let u):
            let parts = [u.short, u.long].compactMap { $0 }.map { "\($0.label) \(Fmt.percent($0.effectivePercent))" }
            let age = u.measuredAt.map { " · mesuré \(Fmt.age(of: $0))" } ?? ""
            Text(parts.joined(separator: " · ") + age)
        }
    }
}
