import SoundcoreKit
import SwiftUI

struct SettingsPane<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content
            }
            .frame(maxWidth: 680)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 2)
            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .labeledContentStyle(SettingsRowStyle())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .glassPanel(cornerRadius: 16)
        }
    }
}

private struct SettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 0) {
            configuration.label
            Spacer(minLength: 12)
            configuration.content
        }
    }
}

struct SettingsPicker<Selection: Hashable, Options: View>: View {
    let title: String
    let selection: Binding<Selection>
    @ViewBuilder let options: Options

    init(_ title: String, selection: Binding<Selection>, @ViewBuilder options: () -> Options) {
        self.title = title
        self.selection = selection
        self.options = options()
    }

    var body: some View {
        LabeledContent(title) {
            Picker(title, selection: selection) { options }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

struct SettingsToggle: View {
    let title: String
    var detail: String?
    let isOn: Binding<Bool>

    var body: some View {
        Toggle(isOn: isOn) {
            SettingLabel(title: title, detail: detail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }
}

struct SettingLabel: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SpatialAudioView: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        if let spatial = controller.state?.spatialAudio {
            SettingsPane {
                SettingsGroup(localized("Playback")) {
                    SettingsToggle(title: localized("Spatial Audio"), detail: localized("Play audio with virtual surround sound."),
                                   isOn: Binding(get: { spatial.isEnabled }, set: { controller.setSpatialAudio(enabled: $0) }))
                    Divider()
                    SettingsPicker(localized("Mode"), selection: Binding(
                        get: { spatial.mode }, set: { controller.setSpatialMode($0) }
                    )) {
                        ForEach(SpatialAudioMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .disabled(!spatial.isEnabled)
                }
                Text(localized("Choosing an equalizer preset turns off spatial audio."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)
            }
        }
    }
}

struct ControlsView: View {
    @Environment(DeviceController.self) private var controller
    @ViewState private var confirmReset = false

    var body: some View {
        if let state = controller.state, let profile = controller.profile {
            SettingsPane {
                if let spec = profile.buttons {
                    touchControls(spec, singleEarbud: state.tws?.isConnected == false)
                }
                if let bassUp = state.bassUpButton {
                    SettingsGroup(localized("Power Button")) {
                        SettingsToggle(title: "BassUp", detail: localized("Double-press the power button to boost bass."),
                                       isOn: Binding(get: { bassUp }, set: { controller.setBassUpButton($0) }))
                    }
                }
                if profile.canResetButtons {
                    Button(localized("Restore Default Controls…")) { confirmReset = true }
                        .buttonStyle(.bordered)
                }
            }
            .confirmationDialog(localized("Restore the default touch controls?"), isPresented: $confirmReset) {
                Button(localized("Restore Defaults"), role: .destructive) { controller.resetButtons() }
            }
        }
    }

    private func touchControls(_ spec: ButtonSpec, singleEarbud: Bool) -> some View {
        SettingsGroup(localized("Touch Controls")) {
            Text(singleEarbud ? localized("Actions when using one earbud") : localized("Actions when using both earbuds"))
                .font(.callout)
                .foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Text(localized("Left")).font(.callout.weight(.semibold))
                    Text(localized("Right")).font(.callout.weight(.semibold))
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(spec.pressKinds) { press in
                    GridRow {
                        Text(press.title)
                        picker(.left, press, spec, label: localized("Left"))
                        picker(.right, press, spec, label: localized("Right"))
                    }
                }
            }
        }
    }

    private func picker(_ side: ButtonSide, _ press: PressKind, _ spec: ButtonSpec, label: String) -> some View {
        let key = ButtonKey(side, press)
        let current = controller.buttonAction(key)
        let actions = spec.settings(for: press)?.actions ?? []
        return Picker("\(label) \(press.title)", selection: Binding<ButtonAction?>(
            get: { current }, set: { controller.setButton(key, action: $0) }
        )) {
            Text(localized("None")).tag(ButtonAction?.none)
            Divider()
            ForEach(actions) { Text($0.title).tag(ButtonAction?.some($0)) }
            if let current, !actions.contains(current) {
                Text(current.title).tag(ButtonAction?.some(current))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(maxWidth: .infinity)
    }
}

struct ConnectionsView: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        if let state = controller.state, let enabled = state.dualConnections {
            SettingsPane {
                SettingsGroup(localized("Multipoint")) {
                    SettingsToggle(title: localized("Connect to Two Devices"), detail: localized("Keep two Bluetooth connections open at once."),
                                   isOn: Binding(get: { enabled }, set: { controller.setDualConnections($0) }))
                    if state.flagValues[.ldac] == true {
                        Label(localized("Multipoint may be unavailable while LDAC is on."), systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if enabled {
                    pairedDevices
                        .task(id: controller.endpoint?.address) { controller.refreshDualConnections() }
                }
            }
        }
    }

    private var pairedDevices: some View {
        SettingsGroup(localized("Paired Devices")) {
            ForEach(controller.dualConnectionDevices) { device in
                HStack(spacing: 10) {
                    Image(systemName: icon(for: device.name))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    SettingLabel(title: device.name.isEmpty ? device.macAddressString : device.name,
                                 detail: device.isConnected ? localized("Connected") : localized("Paired"))
                    Spacer(minLength: 12)
                    Button(device.isConnected ? localized("Disconnect") : localized("Connect")) {
                        controller.setDualConnection(device, connected: !device.isConnected)
                    }
                    .buttonStyle(.bordered)
                }
                Divider()
            }

            HStack {
                if controller.dualConnectionDevices.isEmpty {
                    Text(controller.isLoadingDualConnections ? localized("Loading…") : localized("No devices reported"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if controller.isLoadingDualConnections {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(localized("Refreshing paired devices"))
                }
                Button(localized("Refresh")) { controller.refreshDualConnections() }
                    .buttonStyle(.bordered)
                    .disabled(controller.isLoadingDualConnections)
                    .help(localized("Refresh paired devices"))
            }
        }
    }

    private func icon(for name: String) -> String {
        let name = name.lowercased()
        if name.contains("mac") { return "laptopcomputer" }
        if name.contains("ipad") || name.contains("tab") { return "ipad" }
        if name.contains("pc") || name.contains("desktop") { return "desktopcomputer" }
        return "iphone"
    }
}

struct DeviceSettingsView: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        if let state = controller.state, let profile = controller.profile {
            SettingsPane {
                let audio = profile.flags.filter(\.isAudio)
                let general = profile.flags.filter { !$0.isAudio }
                if !audio.isEmpty { flags(localized("Audio"), audio, state) }
                if !general.isEmpty { flags(localized("General"), general, state) }
                if let minutes = profile.autoPowerOffMinutes, let off = state.autoPowerOff {
                    power(minutes, off)
                }
                if let limit = state.limitHighVolume, profile.hasLimitHighVolume {
                    hearingProtection(limit)
                }
                about(state)
            }
        }
    }

    private func flags(_ title: String, _ flags: [DeviceFlag], _ state: DeviceState) -> some View {
        SettingsGroup(title) {
            ForEach(flags) { flag in
                if flag != flags.first { Divider() }
                SettingsToggle(title: flag.title, detail: flag.detail, isOn: Binding(
                    get: { state.flagValues[flag] ?? false }, set: { controller.setFlag(flag, $0) }
                ))
            }
        }
    }

    private func power(_ minutes: [Int], _ off: AutoPowerOff) -> some View {
        SettingsGroup(localized("Power")) {
            SettingsToggle(title: localized("Auto Power Off"), isOn: Binding(
                get: { off.isEnabled },
                set: { controller.setAutoPowerOff(AutoPowerOff(isEnabled: $0, durationIndex: off.durationIndex)) }
            ))
            Divider()
            SettingsPicker(localized("Turn Off After"), selection: Binding(
                get: { off.durationIndex },
                set: { controller.setAutoPowerOff(AutoPowerOff(isEnabled: off.isEnabled, durationIndex: $0)) }
            )) {
                ForEach(Array(minutes.enumerated()), id: \.offset) { Text(localized("\($0.element) minutes")).tag(UInt8($0.offset)) }
            }
            .disabled(!off.isEnabled)
        }
    }

    private func hearingProtection(_ limit: LimitHighVolume) -> some View {
        SettingsGroup(localized("Hearing Protection")) {
            SettingsToggle(title: localized("Limit High Volume"), isOn: Binding(
                get: { limit.isEnabled },
                set: { controller.setLimitHighVolume(enabled: $0, dbLimit: limit.dbLimit) }
            ))
            Divider()
            SettingsPicker(localized("Maximum Level"), selection: Binding(
                get: { limit.dbLimit },
                set: { controller.setLimitHighVolume(enabled: limit.isEnabled, dbLimit: $0) }
            )) {
                ForEach(Array(stride(from: UInt8(75), through: 100, by: 5)), id: \.self) { Text("\($0) dB").tag($0) }
                if limit.dbLimit % 5 != 0 || !(75...100).contains(limit.dbLimit) {
                    Text("\(limit.dbLimit) dB").tag(limit.dbLimit)
                }
            }
            .disabled(!limit.isEnabled)
            SettingsPicker(localized("Level Reading"), selection: Binding(
                get: { limit.refreshRate }, set: { controller.setLimitHighVolumeRefreshRate($0) }
            )) {
                ForEach(DecibelRefreshRate.allCases) { Text($0.title).tag($0) }
            }
            .disabled(!limit.isEnabled)
        }
    }

    private func about(_ state: DeviceState) -> some View {
        SettingsGroup(localized("About")) {
            LabeledContent(localized("Name"), value: controller.deviceName)
            Divider()
            LabeledContent(localized("Model")) {
                HStack(spacing: 8) {
                    Text("\(state.model.displayName) (\(state.model.rawValue))")
                    ModelOverrideMenu()
                }
            }
            Divider()
            LabeledContent(localized("Firmware"), value: state.firmware ?? "—")
            Divider()
            LabeledContent(localized("Serial Number")) { Text(state.serialNumber ?? "—").textSelection(.enabled) }
            if let tws = state.tws {
                Divider()
                LabeledContent(localized("Primary Earbud"), value: tws.host == .left ? localized("Left") : localized("Right"))
            }
            Divider()
            LabeledContent(localized("Bluetooth Address"), value: controller.endpoint?.address.uppercased() ?? "—")
        }
    }
}
