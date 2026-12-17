import AppKit
import SwiftUI

/// Couleurs d'état, distinctes des couleurs de marque des services.
enum SessionInk {
    static let waiting = Color(hex: "#F5A524")
    static let working = Color(hex: "#2DD4BF")
    static let idle = Color(.sRGB, red: 0.45, green: 0.45, blue: 0.49)
}

/// Pastille sous les anneaux : nombre de sessions qui t'attendent ; point turquoise si une travaille.
struct SessionBadge: View {
    let waiting: Int
    let working: Int
    let s: CGFloat

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Text("\(waiting)")
                .font(.system(size: 19 * s, weight: .semibold).monospacedDigit())
                .foregroundStyle(waiting > 0 ? SessionInk.waiting : inkSecondary)
                .frame(width: 34 * s, height: 34 * s)
            if working > 0 {
                Circle()
                    .fill(SessionInk.working)
                    .frame(width: 7 * s, height: 7 * s)
                    .offset(x: 2 * s, y: 2 * s)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(waiting == 1 ? "1 session t'attend" : "\(waiting) sessions t'attendent")
        .accessibilityValue(working > 0 ? "\(working) en travail" : "")
    }
}

/// Liste des sessions, ouverte au survol de la pastille.
struct SessionList: View {
    let sessions: [AgentSession]
    let maxRows: Int
    let hideNames: Bool
    let s: CGFloat
    let onOpen: (AgentSession) -> Void
    /// Ligne survolée (gardée dans PanelState : pas de @State sans les macros SwiftUI).
    let hoveredRow: String?
    let onRowHover: (String?) -> Void

    /// Lignes montrées, et nombre de sessions cachées faute de place.
    static func layout(_ all: [AgentSession], maxRows: Int) -> (rows: [AgentSession], hidden: Int) {
        if all.count <= maxRows { return (all, 0) }
        let shown = Array(all.prefix(max(maxRows - 1, 1)))
        return (shown, all.count - shown.count)
    }

    var body: some View {
        let (rows, hidden) = Self.layout(sessions, maxRows: maxRows)
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(height: 26 * s, alignment: .topLeading)
            if sessions.isEmpty {
                Text("Aucune session ouverte")
                    .font(.system(size: 11 * s))
                    .foregroundStyle(inkSecondary)
                    .frame(height: 38 * s, alignment: .leading)
            }
            ForEach(rows) { x in row(x).frame(height: 38 * s) }
            if hidden > 0 {
                Text("+ \(hidden) autre\(hidden > 1 ? "s" : "") session\(hidden > 1 ? "s" : "") plus ancienne\(hidden > 1 ? "s" : "")")
                    .font(.system(size: 10.5 * s, weight: .medium))
                    .foregroundStyle(inkSecondary)
                    .frame(height: 38 * s, alignment: .leading)
                    .padding(.leading, 17 * s)
            }
        }
        .padding(.horizontal, 14 * s)
        .padding(.vertical, 12 * s)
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
        }
    }

    @ViewBuilder private func row(_ x: AgentSession) -> some View {
        let content = HStack(alignment: .top, spacing: 9 * s) {
            dot(x.phase)
                .padding(.top, 4 * s)
            VStack(alignment: .leading, spacing: 2 * s) {
                HStack(alignment: .firstTextBaseline, spacing: 6 * s) {
                    Text(hideNames ? x.tool.name : x.name)
                        .font(.system(size: 12 * s, weight: .semibold))
                        .foregroundStyle(x.phase == .idle ? Color.white.opacity(0.72) : .white)
                        .underline(hoveredRow == x.id && x.canOpen, color: .white.opacity(0.5))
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
                    .truncationMode(.middle)
            }
        }
        .contentShape(Rectangle())

        if x.canOpen {
            Button { onOpen(x) } label: { content }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { onRowHover(x.id) } else if hoveredRow == x.id { onRowHover(nil) }
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .onDisappear { if hoveredRow == x.id { NSCursor.pop(); onRowHover(nil) } }
                .help("Ouvrir dans \(x.link == nil ? "l'éditeur Antigravity" : x.where_)")
                .accessibilityLabel("\(x.name), \(phaseText(x)), \(x.tool.name)")
                .accessibilityHint("Ouvre la session")
        } else {
            content
                .help("Ouverte dans un \(x.where_) : pas de lien direct vers cette session.")
                .accessibilityElement(children: .combine)
        }
    }

    private func dot(_ p: AgentSession.Phase) -> some View {
        ZStack {
            switch p {
            case .waiting: Circle().fill(SessionInk.waiting)
            case .working: Circle().fill(SessionInk.working)
            case .idle: Circle().stroke(SessionInk.idle, lineWidth: 1.4 * s)
            }
        }
        .frame(width: 8 * s, height: 8 * s)
    }

    private func phaseText(_ x: AgentSession) -> String {
        switch x.phase {
        case .waiting: return Self.short(x.since)
        case .working: return "travaille"
        case .idle: return Self.short(x.since)
        }
    }

    private func detail(_ x: AgentSession) -> String {
        var parts = [x.tool.name]
        if !hideNames, let f = SessionScanner.folderName(x.folder) { parts.append(f) }
        if !x.canOpen { parts.append(x.where_) }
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
