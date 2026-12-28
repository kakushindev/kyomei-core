import SoundcoreKit
import SwiftUI

struct OverviewView: View {
    @Environment(DeviceController.self) private var controller
    @ViewState private var showDetails = false

    var body: some View {
        if let s = controller.state, let p = controller.profile {
            ScrollView {
                VStack(spacing: 16) {
                    HStack(spacing: 20) {
                        DeviceStage(mode: s.soundModes?.ambient, isHeadphones: s.model.isHeadphones)
                            .frame(width: 200, height: 148)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(controller.deviceName)
                                .font(.system(.title, design: .rounded, weight: .semibold))
                                .lineLimit(2)
                            HStack(spacing: 6) {
                                StatusDot(color: .green)
                                Text(s.tws.map { $0.isConnected ? localized("Both earbuds connected") : localized("One earbud connected") } ?? localized("Connected"))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    BatteryRow(state: s).padding(.horizontal, 6).glassPanel()
                    if p.soundModes != nil { ModeSwitcher() }
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) {
                            if let eq = s.equalizer { equalizerCard(eq, s).frame(minWidth: 245) }
                            quickSettings(s, p).frame(minWidth: 226)
                        }
                        VStack(spacing: 16) {
                            if let eq = s.equalizer { equalizerCard(eq, s) }
                            quickSettings(s, p)
                        }
                    }
                    DisclosureGroup(localized("Device Information"), isExpanded: $showDetails) {
                        infoCard(s).padding(.top, 6)
                    }
                    .font(.callout)
                    .padding(.horizontal, 6)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 22)
                .frame(maxWidth: 810)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func equalizerCard(_ eq: EqualizerState, _ s: DeviceState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelTitle(title: localized("Equalizer"), symbol: "slider.vertical.3", trailing: controller.equalizerName(s))
            EqualizerCurve(tenths: eq.visible, tint: s.soundModes?.ambient.tint ?? .accentColor)
                .frame(height: 66)
            if let spec = controller.profile?.equalizer {
                Menu {
                    ForEach(spec.presets) { preset in
                        Button(localized.name(preset.name)) { controller.selectPreset(preset) }
                    }
                } label: {
                    Label(localized("Choose Preset"), systemImage: "music.note.list")
                }
                .disabled(spec.requiresBothEarbuds && s.tws?.isConnected == false)
                .menuStyle(.borderlessButton)
                .fixedSize()
                if spec.requiresBothEarbuds && s.tws?.isConnected == false {
                    Text(localized("Connect both earbuds to change the EQ.")).font(.caption).foregroundStyle(.secondary)
                } else if s.spatialAudio?.isEnabled == true {
                    Text(localized("Changing the EQ turns off Spatial Audio.")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassPanel()
    }

    @ViewBuilder
    private func quickSettings(_ s: DeviceState, _ p: DeviceProfile) -> some View {
        let quick = p.flags.filter { [.ldac, .gamingMode, .surroundSound, .wearingDetection, .touchLock].contains($0) }.prefix(3)
        if !quick.isEmpty || s.spatialAudio != nil || (s.dualConnections != nil && p.hasDualConnections) {
            VStack(alignment: .leading, spacing: 12) {
                PanelTitle(title: localized("Quick Settings"), symbol: "switch.2")
                if let spatial = s.spatialAudio {
                    Toggle(isOn: Binding(get: { spatial.isEnabled }, set: { controller.setSpatialAudio(enabled: $0) })) {
                        Label(localized("Spatial Audio"), systemImage: "dot.radiowaves.left.and.right").frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                ForEach(Array(quick)) { flag in
                    Toggle(isOn: Binding(get: { s.flagValues[flag] ?? false }, set: { controller.setFlag(flag, $0) })) {
                        Label(flag.title, systemImage: flag.symbol).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let dual = s.dualConnections, p.hasDualConnections {
                    Toggle(isOn: Binding(get: { dual }, set: { controller.setDualConnections($0) })) {
                        Label(localized("Multipoint"), systemImage: "laptopcomputer.and.iphone").frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .toggleStyle(.switch)
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .glassPanel()
        }
    }

    private func infoCard(_ s: DeviceState) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 9) {
            info(localized("Model"), "\(s.model.displayName) (\(s.model.rawValue))")
            info(localized("Firmware"), s.firmwareLabel)
            info(localized("Serial Number"), s.serialNumber ?? "—")
            info(localized("Bluetooth Address"), controller.endpoint?.address.uppercased() ?? "—")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel()
    }

    private func info(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).monospacedDigit()
        }
    }
}
