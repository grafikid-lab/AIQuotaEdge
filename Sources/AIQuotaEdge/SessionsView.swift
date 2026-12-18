import AppKit
import SwiftUI

/// Couleurs d'état, distinctes des couleurs de marque des services.
enum SessionInk {
    static let waiting = Color(hex: "#F5A524")
    static let working = Color(hex: "#2DD4BF")
    static let idle = Color(.sRGB, red: 0.45, green: 0.45, blue: 0.49)
}

/// Liste des sessions, ouverte au survol de la pastille.
struct SessionList: View {
    let sessions: [AgentSession]
    /// Toutes les sessions, logiciels masqués compris : alimente le filtre.
    var all: [AgentSession] = []
    var hidden: Set<String> = []
    var pinned = false
    var onToggleHost: (SessionHost) -> Void = { _ in }
    var onUnpin: () -> Void = {}
    var pinnedIDs: Set<String> = []
    var expanded = false
    var onPin: (AgentSession) -> Void = { _ in }
    var onToggleExpanded: () -> Void = {}
    let maxRows: Int
    let hideNames: Bool
    let s: CGFloat
    let onOpen: (AgentSession) -> Void
    /// Ligne survolée (gardée dans PanelState : pas de @State sans les macros SwiftUI).
    let hoveredRow: String?
    /// Ligne où se tient le surlignage (la dernière survolée).
    var highlightRow: String? = nil
    let onRowHover: (String?) -> Void

    /// Plafond de la liste dépliée.
    static let expandedCap = 20

    /// Ordre (épinglées d'abord) et découpe. Repliée : ce qui tient, puis « + N autres ».
    /// Dépliée : jusqu'à 20 sessions qui défilent, puis « Réduire ». `visibleRows` compte le pied.
    static func layout(_ list: [AgentSession], maxRows: Int, pinned: Set<String>, expanded: Bool)
        -> (rows: [AgentSession], hidden: Int, footer: Bool, scroll: Bool, visibleRows: Int) {
        let ordered = list.filter { pinned.contains($0.id) } + list.filter { !pinned.contains($0.id) }
        if ordered.count <= maxRows { return (ordered, 0, false, false, max(ordered.count, 1)) }
        let fit = max(maxRows - 1, 1)
        if !expanded { return (Array(ordered.prefix(fit)), ordered.count - fit, true, false, fit + 1) }
        let rows = Array(ordered.prefix(expandedCap))
        return (rows, ordered.count - fit, true, rows.count > fit, fit + 1)
    }

    var body: some View {
        let lay = Self.layout(sessions, maxRows: maxRows, pinned: pinnedIDs, expanded: expanded)
        let rows = lay.rows
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(height: 26 * s, alignment: .topLeading)
            HostFilter(all: all, hidden: self.hidden, s: s, onToggle: onToggleHost)
                .frame(height: 34 * s, alignment: .topLeading)
            if sessions.isEmpty {
                Text(all.isEmpty ? "Aucune session ouverte" : "Toutes les sessions sont masquées par le filtre")
                    .font(.system(size: 11 * s))
                    .foregroundStyle(inkSecondary)
                    .frame(height: 38 * s, alignment: .leading)
            }
            if lay.scroll {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) { stack(rows) }
                        .onAppear {
                            // Premier défilement automatique : on voit arriver les sessions dépliées.
                            let target = rows[min(lay.visibleRows, rows.count - 1)].id
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                withAnimation(Motion.spring(0.55, 0.9)) { proxy.scrollTo(target, anchor: .bottom) }
                            }
                        }
                }
                .frame(height: CGFloat(lay.visibleRows - 1) * 38 * s)
                .transition(.opacity)
            } else {
                stack(rows)
            }
            if lay.footer { footer(lay.hidden) }
        }
        .padding(.leading, 20 * s)
        .padding(.trailing, 14 * s)
        .padding(.vertical, 16 * s)
    }

    /// Un seul surlignage pour toutes les lignes : posé sur leur pile, pas sur chaque ligne.
    private func stack(_ rows: [AgentSession]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { x in row(x).frame(height: 38 * s).id(x.id) }
        }
        .background(alignment: .topLeading) { highlight(rows) }
    }

    /// Pied d'accordéon : « + N autres » déplie la liste, « Réduire » la replie.
    private func footer(_ hidden: Int) -> some View {
        Button(action: onToggleExpanded) {
            HStack(spacing: 5 * s) {
                Text(expanded ? "Réduire"
                     : "+ \(hidden) autre\(hidden > 1 ? "s" : "") session\(hidden > 1 ? "s" : "") plus ancienne\(hidden > 1 ? "s" : "")")
                Image(systemName: "chevron.down")
                    .font(.system(size: 9 * s, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                Spacer(minLength: 0)
            }
            .font(.system(size: 10.5 * s, weight: .medium))
            .foregroundStyle(inkSecondary)
            .frame(height: 38 * s)
            .padding(.leading, 36 * s)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPress())
        .onHover { if $0 { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
        .animation(Motion.spring(0.32, 0.86), value: expanded)
        .help(expanded ? "Replier la liste" : "Afficher jusqu'à \(Self.expandedCap) sessions")
    }

    private var header: some View {
        let waiting = sessions.filter { $0.phase == .waiting }.count
        let working = sessions.filter { $0.phase == .working }.count
        var parts: [String] = []
        if waiting > 0 { parts.append(waiting == 1 ? "1 t'attend" : "\(waiting) t'attendent") }
        if working > 0 { parts.append("\(working) en travail") }
        return HStack(alignment: .firstTextBaseline, spacing: 6 * s) {
            Text("Sessions")
                .font(.system(size: 13.5 * s, weight: .semibold))
                .foregroundStyle(.white)
            Text(parts.joined(separator: " · "))
                .font(.system(size: 11 * s, weight: .medium))
                .foregroundStyle(inkSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if pinned {
                Button(action: onUnpin) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10 * s, weight: .semibold))
                        .foregroundStyle(inkSecondary)
                        .frame(width: 20 * s, height: 20 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Fermer la liste épinglée")
                .accessibilityLabel("Fermer la liste")
                .transition(.opacity.combined(with: .scale(scale: 0.7)))
            }
        }
        .animation(Motion.spring(0.3, 0.8), value: pinned)
    }

    @ViewBuilder private func row(_ x: AgentSession) -> some View {
        let content = HStack(alignment: .top, spacing: 10 * s) {
            leading(x)
            VStack(alignment: .leading, spacing: 2 * s) {
                HStack(alignment: .firstTextBaseline, spacing: 6 * s) {
                    Text(hideNames ? x.tool.name : x.name)
                        .font(.system(size: 12 * s, weight: .semibold))
                        .foregroundStyle(x.phase == .idle ? Color.white.opacity(0.72) : .white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Text(phaseText(x))
                        .font(.system(size: 10 * s, weight: .medium).monospacedDigit())
                        .foregroundStyle(x.phase == .waiting ? SessionInk.waiting : inkSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                Text(detail(x))
                    .font(.system(size: 10.5 * s))
                    .foregroundStyle(inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .contentShape(Rectangle())

        let isPinned = pinnedIDs.contains(x.id)
        HStack(spacing: 0) {
            if x.canOpen {
                Button { onOpen(x) } label: { content }
                    .buttonStyle(RowPress())
                    .onHover { if $0 { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
                    .help("Ouvrir dans \(x.host.label)")
                    .accessibilityLabel("\(x.name), \(phaseText(x)), \(x.tool.name)")
                    .accessibilityHint("Ouvre la session")
            } else {
                content
                    .help("Ouverte dans \(x.host.label) : pas de lien direct vers cette session.")
                    .accessibilityElement(children: .combine)
            }
            // Zone d'épingle, à part du clic d'ouverture : visible au survol, ou toujours si épinglée.
            Button { onPin(x) } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10 * s, weight: .semibold))
                    .foregroundStyle(isPinned ? inkSecondary : Color.white.opacity(0.6))
                    .frame(width: 24 * s, height: 38 * s)
                    .contentShape(Rectangle())
            }
            .buttonStyle(RowPress())
            .opacity(isPinned || hoveredRow == x.id ? 1 : 0)
            .animation(Motion.hover, value: hoveredRow == x.id)
            .onHover { if $0 { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
            .help(isPinned ? "Désépingler" : "Épingler en tête de liste")
            .accessibilityLabel(isPinned ? "Désépingler \(x.name)" : "Épingler \(x.name)")
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { onRowHover(x.id) } else if hoveredRow == x.id { onRowHover(nil) }
        }
        // La ligne peut disparaître sous le pointeur (liste fermée) : rendre le curseur posé par ses boutons.
        .onDisappear { if hoveredRow == x.id { NSCursor.pop(); onRowHover(nil) } }
    }

    /// Un seul surlignage qui glisse d'une ligne à l'autre, comme dans un menu macOS.
    private func highlight(_ rows: [AgentSession]) -> some View {
        let i = highlightRow.flatMap { id in rows.firstIndex { $0.id == id } }
        let on = hoveredRow != nil && i != nil
        return RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
            .fill(Color.white.opacity(0.07))
            .frame(height: 38 * s)
            .padding(.horizontal, -7 * s)
            .offset(y: CGFloat(i ?? 0) * 38 * s)
            .opacity(on ? 1 : 0)
            .animation(Motion.spring(0.3, 0.86), value: i)
            .animation(on ? Motion.hover : .easeOut(duration: 0.2), value: on)
            .allowsHitTesting(false)
    }

    /// Tête de ligne : icône du logiciel, point d'état en pastille dans son coin.
    private func leading(_ x: AgentSession) -> some View {
        HostIcon(host: x.host, appURL: HostLook.appURL(x.host, sessions: all), size: 26 * s)
            .overlay(alignment: .bottomTrailing) {
                dot(x.phase)
                    .background(Circle().fill(panelInk).padding(-2 * s))
                    .offset(x: 2 * s, y: 2 * s)
            }
            .padding(.top, 2 * s)
    }

    private func dot(_ p: AgentSession.Phase) -> some View {
        ZStack {
            switch p {
            case .waiting: Circle().fill(SessionInk.waiting)
            case .working: Circle().fill(SessionInk.working).modifier(SlowPulse(active: true, low: 0.3))
            case .idle: Circle().stroke(SessionInk.idle, lineWidth: 1.4 * s)
            }
        }
        .frame(width: 8 * s, height: 8 * s)
    }

    private func phaseText(_ x: AgentSession) -> String {
        switch x.phase {
        case .waiting: return x.asks ?? Self.short(x.since)
        case .working: return "travaille"
        case .idle: return Self.short(x.since)
        }
    }

    /// Nom court de l'agent, après le logiciel qui l'héberge.
    static func agent(_ t: ProviderID) -> String {
        switch t {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Gemini"
        default: return t.name
        }
    }

    private func detail(_ x: AgentSession) -> String {
        // Le logiciel (harness) d'abord ; l'agent seulement s'il diffère (Claude Code dans PhpStorm Air).
        var parts = [x.host.label]
        if x.host.label != x.tool.name { parts.append(Self.agent(x.tool)) }
        if !hideNames, let f = SessionScanner.folderName(x.folder) { parts.append(f) }
        return parts.joined(separator: " · ")
    }

    /// « 5 min », « 2 h », « 3 j ».
    static func short(_ d: Date, now: Date = Date()) -> String {
        let t = max(0, Int(now.timeIntervalSince(d)))
        if t < 60 { return "à l'instant" }
        if t < 3600 { return "\(t / 60) min" }
        if t < 86400 { return "\(t / 3600) h" }
        return "\(t / 86400) j"
    }
}

/// Ordre d'affichage des parts et des points : t'attend, travaille, inactive.
private func phaseColor(_ p: AgentSession.Phase) -> Color {
    switch p {
    case .waiting: return SessionInk.waiting
    case .working: return SessionInk.working
    case .idle: return Color.white.opacity(0.22)
    }
}

/// Anneau des sessions en tête de colonne : segmenté, une part par session ; au centre, le nombre qui t'attend.
struct SessionRingMark: View {
    let sessions: [AgentSession]
    let layout: EdgeLayout

    var body: some View {
        let L = layout
        let parts = Array(sessions.prefix(24))
        let n = max(parts.count, 1)
        let gap = parts.count > 1 ? min(0.035, 0.4 / Double(n)) : 0
        let waiting = sessions.filter { $0.phase == .waiting }.count
        VStack(spacing: 7 * L.s) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.06), lineWidth: L.ringStroke)
                ForEach(Array(parts.enumerated()), id: \.element.id) { i, x in
                    let a = Double(i) / Double(n)
                    Circle()
                        .trim(from: a + gap / 2, to: a + 1 / Double(n) - gap / 2)
                        .stroke(phaseColor(x.phase), style: StrokeStyle(lineWidth: L.ringStroke, lineCap: .butt))
                        .rotationEffect(.degrees(-90))
                        .modifier(SlowPulse(active: x.phase == .working, low: 0.5))
                        .animation(.easeOut(duration: 0.35), value: x.phase)
                }
                Text("\(waiting)")
                    .font(.system(size: 21 * L.s, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText(value: Double(waiting)))
                    .animation(Motion.value, value: waiting)
                    .foregroundStyle(waiting > 0 ? SessionInk.waiting : inkSecondary)
                    .tracking(-0.4 * L.s)
            }
            .frame(width: L.ringD - L.ringStroke, height: L.ringD - L.ringStroke)
        }
        .frame(width: L.itemW)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(waiting == 1 ? "1 session t'attend" : "\(waiting) sessions t'attendent")
    }
}

/// Appui sur une ligne de session : bref assombrissement, sans déplacement.
private struct RowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: configuration.isPressed ? 0.06 : 0.2), value: configuration.isPressed)
    }
}

/// Respiration très lente (3 s) d'un élément en travail, comme Claude Code : on voit que ça
/// avance sans que l'œil soit attiré. Coupée par « Réduire les animations ».
struct SlowPulse: ViewModifier {
    let active: Bool
    /// Opacité au creux de la respiration.
    let low: Double

    func body(content: Content) -> some View {
        if active && !Motion.reduced {
            TimelineView(.animation(minimumInterval: 1 / 30)) { t in
                let phase = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) / 3
                let depth = 0.5 - 0.5 * cos(phase * 2 * .pi)
                content.opacity(1 - (1 - low) * depth)
            }
        } else {
            content
        }
    }
}
