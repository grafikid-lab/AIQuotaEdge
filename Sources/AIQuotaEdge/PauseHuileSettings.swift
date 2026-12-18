// Réglages de la pause huile.
// Clés UserDefaults utilisées :
// - pauseHuile.enabled (Bool, défaut false)
// - pauseHuile.minutes (Int, défaut 30 ; valeurs : 25, 30, 50, 60, 90)
// - pauseHuile.style (String, défaut mercure ; valeurs : mercure, kois)
//
// Nettoyage facultatif après retrait de la fonction :
//   defaults delete local.quotaedge pauseHuile.enabled
//   defaults delete local.quotaedge pauseHuile.minutes
//   defaults delete local.quotaedge pauseHuile.style

import SwiftUI

struct PauseHuileSection: View {
    @ObservedObject private var prefs = PauseHuilePrefs.shared
    @ObservedObject private var panel = Prefs.shared

    var body: some View {
        Section("Pause huile") {
            Toggle("Rappel de pause : le panneau se liquéfie", isOn: $prefs.enabled)
            Picker("Toutes les", selection: $prefs.minutes) {
                ForEach(PauseHuilePrefs.minuteChoices, id: \.self) { m in
                    Text("\(m) min").tag(m)
                }
            }
            .disabled(!prefs.enabled)
            Picker("Style", selection: $prefs.style) {
                ForEach(PauseHuileStyle.allCases, id: \.self) { st in
                    Text(st.label).tag(st)
                }
            }
            Text("Compte le temps passé devant l'écran. 5 minutes sans clavier ni souris remettent le compte à zéro. Pendant la pause, joue avec l'huile ; un clic sur l'anneau des sessions reforme le panneau.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if panel.edge == .top {
                Text("Pas de pause avec le panneau en haut : place-le à droite ou à gauche.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Button("Essayer maintenant") { PauseHuile.startNow() }
                .disabled(panel.edge == .top)
        }
    }
}
