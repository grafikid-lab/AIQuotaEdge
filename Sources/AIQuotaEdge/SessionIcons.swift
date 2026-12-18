import AppKit
import SwiftUI

/// Apparence d'un logiciel hôte : app macOS réelle, glyphe au trait, couleur de pastille.
@MainActor
enum HostLook {
    private static var icons: [String: NSImage] = [:]

    /// App macOS du logiciel, quand il en a une.
    static func appURL(_ host: SessionHost, sessions: [AgentSession]) -> URL? {
        let ws = NSWorkspace.shared
        func bundle(_ ids: String...) -> URL? { ids.lazy.compactMap { ws.urlForApplication(withBundleIdentifier: $0) }.first }
        switch host.id {
        case SessionHost.chatGPTApp.id: return bundle(host.id, "com.openai.codex")
        case SessionHost.antigravityEditor.id: return bundle("com.google.antigravity-ide", "com.google.antigravity")
        case "herdr", SessionHost.terminal.id: return nil
        case SessionHost.herdrApp.id:
            return NSRunningApplication.runningApplications(withBundleIdentifier: host.id).first?.bundleURL ?? bundle(host.id)
        default: break
        }
        for x in sessions where x.host == host {
            switch x.action {
            case .air(let ide, _): return ide
            case .openFolder(let app, _): return app
            case .terminalTab(let app, _, _): return app
            case .activate(let app): return app
            default: continue
            }
        }
        return host.id.contains(".") ? bundle(host.id) : nil
    }

    static func icon(_ url: URL) -> NSImage {
        if let i = icons[url.path] { return i }
        let i = srgb(NSWorkspace.shared.icon(forFile: url.path))
        icons[url.path] = i
        return i
    }

    /// Copie en bitmap sRGB de 128 px : une icône multi-représentation peut changer l'espace
    /// couleur de tout un rendu (les captures sortaient ternes).
    static func srgb(_ src: NSImage, px: Int = 128) -> NSImage {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .retagging(with: .sRGB) else { return src }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        src.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: NSSize(width: px, height: px))
        out.addRepresentation(rep)
        return out
    }

    /// Icône de herdr (outil en ligne de commande, sans app) : fournie dans les ressources.
    static let herdrIcon: NSImage? = Bundle.main.url(forResource: "herdr", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:)).map { srgb($0) }

    static func tint(_ host: SessionHost) -> Color {
        let p = Prefs.shared
        switch host.id {
        case SessionHost.chatGPTApp.id: return p.color(.codex)
        case SessionHost.claudeApp.id: return p.color(.claude)
        case SessionHost.antigravityEditor.id: return p.color(.antigravity)
        case SessionHost.vibeApp.id: return p.color(.vibe)
        case "air": return Color(hex: "#B345F1")
        case "herdr": return Color(hex: "#2F9E7A")
        default: return Color(.sRGB, red: 0.30, green: 0.30, blue: 0.33)
        }
    }
}

/// Glyphe blanc au trait d'un logiciel : marques des services, symboles système pour le reste.
struct HostGlyph: View {
    let host: SessionHost
    let size: CGFloat

    var body: some View {
        switch host.id {
        case SessionHost.chatGPTApp.id: ProviderMark(id: .codex, lineWidth: max(1, size / 11)).frame(width: size, height: size)
        case SessionHost.claudeApp.id: ProviderMark(id: .claude, lineWidth: max(1, size / 11)).frame(width: size, height: size)
        case SessionHost.antigravityEditor.id: ProviderMark(id: .antigravity, lineWidth: max(1, size / 11)).frame(width: size, height: size)
        case SessionHost.vibeApp.id: ProviderMark(id: .vibe).frame(width: size, height: size)
        default: symbol
        }
    }

    @ViewBuilder private var symbol: some View {
        let name: String? = {
            switch host.id {
            case "herdr": return "rectangle.split.2x2"
            case SessionHost.herdrApp.id: return "rectangle.split.2x2.fill"
            case "air", SessionHost.editor.id: return "chevron.left.forwardslash.chevron.right"
            case SessionHost.terminal.id: return "terminal"
            default:
                let id = host.id.lowercased()
                if id.contains("terminal") || id.contains("iterm") || id.contains("ghostty") || id.contains("warp") { return "apple.terminal" }
                return nil
            }
        }()
        if let name {
            Image(systemName: name)
                .font(.system(size: size * 0.82, weight: .semibold))
                .frame(width: size, height: size)
        } else {
            Text(host.label.prefix(1).uppercased())
                .font(.system(size: size * 0.8, weight: .bold, design: .rounded))
                .frame(width: size, height: size)
        }
    }
}

/// Icône d'un logiciel : celle de son app macOS ; herdr, la sienne ; sinon une pastille grise au glyphe.
struct HostIcon: View {
    let host: SessionHost
    let appURL: URL?
    let size: CGFloat

    var body: some View {
        if let appURL {
            Image(nsImage: HostLook.icon(appURL))
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else if host.id == "herdr", let i = HostLook.herdrIcon {
            // Même gabarit qu'une icône macOS : carré arrondi un peu en retrait.
            Image(nsImage: i)
                .resizable()
                .interpolation(.high)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
                .frame(width: size * 0.82, height: size * 0.82)
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
                .fill(Color(.sRGB, red: 0.22, green: 0.22, blue: 0.24))
                .frame(width: size * 0.82, height: size * 0.82)
                .overlay(HostGlyph(host: host, size: size * 0.46).foregroundStyle(.white))
                .frame(width: size, height: size)
        }
    }
}

/// Filtre par logiciel en tête de liste : une icône par logiciel présent, à cocher.
struct HostFilter: View {
    let all: [AgentSession]
    let hidden: Set<String>
    let s: CGFloat
    let onToggle: (SessionHost) -> Void

    var body: some View {
        let hosts = Dictionary(grouping: all, by: \.host)
            .map { (host: $0.key, count: $0.value.count) }
            .sorted { $0.host.label.localizedCaseInsensitiveCompare($1.host.label) == .orderedAscending }
        HStack(spacing: 5 * s) {
            ForEach(hosts, id: \.host) { h in
                let on = !hidden.contains(h.host.id)
                Button { onToggle(h.host) } label: { chip(h.host, h.count, on) }
                    .buttonStyle(.plain)
                    .onHover { if $0 { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
                    .help("\(h.host.label.prefix(1).uppercased() + h.host.label.dropFirst()) · \(h.count) session\(h.count > 1 ? "s" : "") · \(on ? "clic pour masquer" : "masqué, clic pour afficher")")
                    .accessibilityLabel(h.host.label)
                    .accessibilityValue(on ? "affiché" : "masqué")
                    .animation(Motion.hover, value: on)
            }
            Spacer(minLength: 0)
        }
    }

    /// Pastille : glyphe du logiciel et nombre de sessions ; éteinte, simple contour.
    private func chip(_ host: SessionHost, _ n: Int, _ on: Bool) -> some View {
        HStack(spacing: 3.5 * s) {
            HostGlyph(host: host, size: 11 * s)
            Text("\(n)").font(.system(size: 10.5 * s, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(on ? Color.white : inkSecondary.opacity(0.55))
        .padding(.horizontal, 7 * s)
        .frame(height: 22 * s)
        .background(Capsule().fill(Color.white.opacity(on ? 0.11 : 0)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(on ? 0 : 0.14), lineWidth: 1))
        .contentShape(Capsule())
    }
}
