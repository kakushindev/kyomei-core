import AppKit
import SoundcoreKit
import SwiftUI

/// The macOS 27 SDK also declares `State` as a macro whose plugin ships only with Xcode, so a
/// Command Line Tools build resolves the property wrapper through this alias instead.
typealias ViewState = SwiftUI.State

// MARK: - Palette

extension AmbientSoundMode {
    var tint: Color {
        switch self {
        case .noiseCanceling: Color(red: 0.36, green: 0.40, blue: 0.98)
        case .transparency: Color(red: 0.10, green: 0.74, blue: 0.70)
        case .normal: Color(red: 0.55, green: 0.58, blue: 0.66)
        }
    }
}

func batteryTint(_ battery: Battery?) -> Color {
    guard let battery else { return .secondary }
    if battery.isCharging { return .green }
    return battery.percent <= 20 ? .red : battery.percent <= 40 ? .orange : .green
}

// MARK: - Glass

#if DEBUG
/// Debug-only switch used by the snapshot renderer (SOUNDCORE_SNAPSHOT_SOLID=1).
enum RenderStyle {
    nonisolated(unsafe) static var solidPanels = false
}
#endif

enum GlassPanelStyle {
    case card, floating
}

extension View {
    @ViewBuilder
    func glassPanel(cornerRadius: CGFloat = 16, style: GlassPanelStyle = .card) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if DEBUG
        let floating = style == .floating && !RenderStyle.solidPanels
        #else
        let floating = style == .floating
        #endif
        if floating {
            if #available(macOS 26.0, *) {
                self.glassEffect(.regular, in: shape)
            } else {
                self.background(.regularMaterial, in: shape)
            }
        } else {
            self.background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.5) }
        }
    }

    /// Plain rounded surface for dense content inside a panel.
    func inset(cornerRadius: CGFloat = 14) -> some View {
        background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Section heading used inside panels.
struct PanelTitle: View {
    let title: String
    var symbol: String?
    var trailing: String?

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
            Text(title).font(.headline)
            Spacer()
            if let trailing { Text(trailing).font(.callout).foregroundStyle(.secondary) }
        }
    }
}

// MARK: - Appearance

/// App-wide light/dark override, applied to every window including the menu bar panel.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: localized("System")
        case .light: localized("Light")
        case .dark: localized("Dark")
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    static let storageKey = "appearance"

    static var current: AppAppearance {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AppAppearance.init(rawValue:)) ?? .system
    }

    @MainActor
    func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
