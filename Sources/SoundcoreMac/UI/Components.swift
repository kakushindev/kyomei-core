import AppKit
import SoundcoreKit
import SwiftUI

struct DeviceStage: View {
    let mode: AmbientSoundMode?
    let isHeadphones: Bool
    var isConnected = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            EllipticalGradient(colors: [(mode?.tint ?? .accentColor).opacity(0.21), .clear],
                               startRadiusFraction: 0, endRadiusFraction: 0.5)
            if isHeadphones {
                Image(systemName: "headphones")
                    .font(.system(size: 84, weight: .light))
                    .symbolRenderingMode(.hierarchical)
            } else {
                HStack(spacing: 36) {
                    Earbud().rotationEffect(.degrees(14))
                    Earbud().scaleEffect(x: -1).rotationEffect(.degrees(-14))
                }
                .shadow(color: .black.opacity(0.16), radius: 5, y: 6)
            }
        }
        .opacity(isConnected ? 1 : 0.55)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: mode)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct Earbud: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            Ellipse()
                .fill(.linearGradient(colors: [.gray, .black, .gray], startPoint: .top, endPoint: .bottom))
                .frame(width: 32, height: 34)
                .offset(x: 37, y: 12)
            Ellipse()
                .fill(.radialGradient(colors: [.gray, Color(white: 0.15), .black],
                                      center: .topLeading, startRadius: 3, endRadius: 55))
                .frame(width: 55, height: 52)
            Capsule()
                .fill(.linearGradient(colors: [.black, Color(white: 0.42), Color(white: 0.16), .black],
                                      startPoint: .leading, endPoint: .trailing))
                .frame(width: 27, height: 99)
                .offset(x: 3, y: 3)
            Capsule()
                .fill(.linearGradient(colors: [Color(white: 0.41), Color(white: 0.12), Color(white: 0.22)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { Capsule().strokeBorder(.white.opacity(0.23), lineWidth: 0.7) }
                .frame(width: 22, height: 94)
                .offset(x: 5, y: 5)
            Capsule().fill(.black).frame(width: 8, height: 2.5).offset(x: 12, y: 12)
            Circle().fill(.black).frame(width: 3, height: 3).offset(x: 14, y: 90)
            Image(systemName: "waveform").font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.72)).offset(x: 9, y: 28)
        }
        .frame(width: 69, height: 102, alignment: .topLeading)
    }
}

// MARK: - Battery

struct BatteryTile: View {
    let battery: Battery?
    let symbol: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.callout).foregroundStyle(.secondary)
                Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if battery?.isCharging == true {
                    Image(systemName: "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }
            Text(battery.map { "\($0.percent)%" } ?? "—")
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(battery?.percent ?? 0)))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(LinearGradient(colors: [batteryTint(battery).opacity(0.75), batteryTint(battery)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * CGFloat(battery?.percent ?? 0) / 100)
                }
            }
            .frame(height: 4)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .animation(.smooth(duration: 0.25), value: battery?.percent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(batteryDescription(label, battery))
    }
}

private func batteryDescription(_ label: String, _ battery: Battery?) -> String {
    guard let battery else { return localized("\(label) unavailable") }
    return battery.isCharging
        ? localized("\(label) \(battery.percent) percent, charging")
        : localized("\(label) \(battery.percent) percent")
}

/// Compact readout for the menu bar panel.
struct BatteryChip: View {
    let battery: Battery?
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Image(systemName: symbolName)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(battery?.isCharging == true ? .green : (battery?.percent ?? 100) <= 20 ? .red : .primary)
            Text(battery.map { "\($0.percent)%" } ?? "—")
                .font(.callout.weight(.medium)).monospacedDigit()
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity)
        .lineLimit(1).minimumScaleFactor(0.85)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(batteryDescription(label, battery))
    }

    private var symbolName: String {
        guard let battery else { return "battery.0percent" }
        if battery.isCharging { return "battery.100percent.bolt" }
        switch battery.percent {
        case ..<20: return "battery.0percent"
        case ..<45: return "battery.25percent"
        case ..<70: return "battery.50percent"
        case ..<95: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

struct BatteryRow: View {
    let state: DeviceState

    var body: some View {
        HStack(spacing: 10) {
            if let right = state.right {
                BatteryTile(battery: state.left, symbol: "airpod.left", label: localized("Left"))
                BatteryTile(battery: right, symbol: "airpod.right", label: localized("Right"))
            } else {
                BatteryTile(battery: state.left, symbol: "headphones", label: localized("Battery"))
            }
            if let c = state.caseBattery {
                BatteryTile(battery: c, symbol: "earbuds.case", label: localized("Case"))
            }
        }
    }
}

// MARK: - Mode switcher

/// Segmented control for the ambient sound modes with a raised selection.
struct ModeSwitcher: View {
    @Environment(DeviceController.self) private var controller
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let modes = controller.profile?.soundModes?.ambientModes ?? AmbientSoundMode.allCases
        let current = controller.menuAmbientMode
        HStack(spacing: 4) {
            ForEach(modes) { mode in
                let selected = current == mode
                Button {
                    guard !selected else { return }
                    controller.setAmbient(mode)
                } label: {
                    VStack(spacing: compact ? 3 : 6) {
                        Image(systemName: mode.symbol)
                            .font(.system(size: compact ? 15 : 20, weight: .medium))
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                            .frame(height: compact ? 18 : 24)
                        Text(compact ? mode.shortTitle : mode.title)
                            .font(compact ? .caption.weight(.medium) : .callout.weight(.semibold))
                            .lineLimit(1)
                        if !compact {
                            Text(mode.caption)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, compact ? 8 : 10)
                    .foregroundStyle(.primary)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: compact ? 11 : 15, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                                .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .inset(cornerRadius: compact ? 14 : 18)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: current)
    }
}

/// The fill and stroke share a single spline for each draw.
struct EqualizerCurve: View {
    let tenths: [Int16]
    var range: ClosedRange<Double> = -60...60
    var tint: Color = .accentColor

    var body: some View {
        Canvas { context, size in
            guard tenths.count > 1, range.lowerBound < range.upperBound else { return }
            let rect = CGRect(origin: .zero, size: size)
            if range.contains(0) {
                let y = size.height * range.upperBound / (range.upperBound - range.lowerBound)
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(.secondary.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            let curve = EqualizerSparkline(tenths: tenths, range: range).path(in: rect)
            var area = curve
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.35), tint.opacity(0.02)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(curve, with: .color(tint), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

struct EqualizerSparkline: Shape {
    let tenths: [Int16]
    var range: ClosedRange<Double> = -60...60

    func path(in rect: CGRect) -> Path {
        guard tenths.count > 1, range.lowerBound < range.upperBound else { return Path() }
        let span = range.upperBound - range.lowerBound
        let step = rect.width / CGFloat(tenths.count - 1)
        func point(_ i: Int) -> CGPoint {
            let gain = min(range.upperBound, max(range.lowerBound, Double(tenths[i])))
            return CGPoint(x: rect.minX + CGFloat(i) * step, y: rect.minY + rect.height * (range.upperBound - gain) / span)
        }
        // A sliding four-point window converts Catmull-Rom segments to cubic Béziers.
        var path = Path()
        var p0 = point(0), p1 = p0, p2 = point(1)
        path.move(to: p1)
        for i in 1..<tenths.count {
            let p3 = i + 1 < tenths.count ? point(i + 1) : p2
            path.addCurve(to: p2,
                          control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                          control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
            (p0, p1, p2) = (p1, p2, p3)
        }
        return path
    }
}

/// Vertical slider for one EQ band. Drag to change, double-click to reset to 0 dB.
struct BandSlider: View {
    @Binding var tenths: Int16
    let frequency: Int
    var range: ClosedRange<Int16> = -60...60
    var isEnabled = true
    var onCommit: () -> Void = {}

    @ViewState private var isDragging = false

    var body: some View {
        VStack(spacing: 6) {
            Text(formatDecibels(tenths))
                .font(.caption2.weight(.medium)).monospacedDigit()
                .foregroundStyle(tenths == 0 ? .secondary : .primary)
            GeometryReader { geo in
                let h = geo.size.height
                let knobY = y(for: tenths, height: h)
                let zeroY = y(for: 0, height: h)
                ZStack(alignment: .top) {
                    Capsule().fill(.quaternary).frame(width: 6)
                    Capsule()
                        .fill(Color.accentColor.gradient)
                        .frame(width: 6, height: abs(knobY - zeroY))
                        .offset(y: min(knobY, zeroY))
                    Circle()
                        .fill(.background)
                        .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2))
                        .shadow(color: Color.accentColor.opacity(isDragging ? 0.55 : 0.15), radius: isDragging ? 8 : 2, y: 1)
                        .frame(width: 18, height: 18)
                        .scaleEffect(isDragging ? 1.25 : 1)
                        .offset(y: knobY - 9)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            guard isEnabled else { return }
                            if !isDragging { withAnimation(.snappy(duration: 0.15)) { isDragging = true } }
                            let value = self.value(for: g.location.y, height: h)
                            if value != tenths { tenths = value }
                        }
                        .onEnded { _ in
                            withAnimation(.snappy(duration: 0.2)) { isDragging = false }
                            onCommit()
                        }
                )
                .onTapGesture(count: 2) {
                    guard isEnabled else { return }
                    tenths = 0
                    onCommit()
                }
            }
            .frame(width: 34)
            Text(formatFrequency(frequency)).font(.caption2).foregroundStyle(.secondary)
        }
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityLabel(localized("\(formatFrequency(frequency)) hertz"))
        .accessibilityValue(localized("\(formatDecibels(tenths)) decibels"))
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            switch direction {
            case .increment: tenths = min(range.upperBound, tenths + 5)
            case .decrement: tenths = max(range.lowerBound, tenths - 5)
            @unknown default: break
            }
            onCommit()
        }
    }

    private func y(for value: Int16, height: CGFloat) -> CGFloat {
        let inset: CGFloat = 9
        let t = Double(value - range.lowerBound) / Double(range.upperBound - range.lowerBound)
        return inset + (height - 2 * inset) * (1 - t)
    }

    private func value(for y: CGFloat, height: CGFloat) -> Int16 {
        let inset: CGFloat = 9
        let t = 1 - Double((y - inset) / max(1, height - 2 * inset))
        let raw = Double(range.lowerBound) + t * Double(range.upperBound - range.lowerBound)
        let stepped = (raw / 5).rounded() * 5  // 0.5 dB steps, like the Soundcore app
        return Int16(min(Double(range.upperBound), max(Double(range.lowerBound), stepped)))
    }
}

struct StatusDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .shadow(color: color.opacity(0.6), radius: 3)
    }
}
