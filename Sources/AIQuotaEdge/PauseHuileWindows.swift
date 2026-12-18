import SwiftUI

/// Élément de libellé d'un service pour PHLabelsView (pourcentage sous l'anneau).
struct PHLabelItem: Identifiable {
    let id: ProviderID
    let label: String
    let available: Bool
}

/// Libellés du panneau qui s'effacent pendant la liquéfaction et reviennent à la reformation :
/// pourcentages sous les anneaux, roue des réglages et filet sous les sessions.
/// Les anneaux eux-mêmes ne sont pas dessinés ici : ils deviennent les gommettes des poissons (F18).
struct PHLabelsView: View {
    let layout: EdgeLayout
    let items: [PHLabelItem]
    let alpha: Double

    var body: some View {
        let L = layout
        ZStack(alignment: .topLeading) {
            if L.sessions {
                Rectangle()
                    .fill(Color.white.opacity(0.09))
                    .frame(width: 36 * L.s, height: 1)
                    .position(x: L.sessCenter.x, y: L.dividerY)
            }

            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                let c = L.ringCenter(i)
                Text(item.label)
                    .font(.system(size: 14 * L.s, weight: .semibold).monospacedDigit())
                    .foregroundStyle(item.available ? Color.white : inkSecondary)
                    .frame(width: L.colW)
                    .position(x: c.x, y: c.y + 13 * L.s + L.ringD * 0.5 + 13.5 * L.s)
            }

            Image(systemName: "gearshape")
                .font(.system(size: 13 * L.s, weight: .medium))
                .foregroundStyle(.white.opacity(0.42))
                .frame(width: L.gearD, height: L.gearD)
                .position(L.gearCenter)
        }
        .frame(width: L.width, height: L.height, alignment: .topLeading)
        .opacity(alpha)
        .allowsHitTesting(false)
        .environment(\.colorScheme, .dark)
    }
}
