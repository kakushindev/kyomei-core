import SoundcoreKit
import SwiftUI

struct MenuBarView: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            deviceHeader

            if controller.status == .connected, let state = controller.state, let profile = controller.profile {
                batteryReadout(state)

                if profile.soundModes != nil, controller.menuAmbientMode != nil {
                    ModeSwitcher(compact: true)
                }

                if let spec = profile.equalizer, let equalizer = state.equalizer {
                    equalizerControl(spec, equalizer: equalizer, state: state)
                }

                quickControls(state, profile: profile)
            } else {
                connectionAction
            }

            Divider()
            footer
        }
        .padding(14)
        .frame(width: 320)
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            controller.reloadPairedDevices()
        }
    }

    private var deviceHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: controller.menuIsHeadphones ? "headphones" : "earbuds")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(.quaternary, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(deviceTitle).font(.headline).lineLimit(1)
                Text(statusLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if !controller.pairedDevices.isEmpty {
                PairedDeviceMenu()
            }
        }
    }

    private func batteryReadout(_ state: DeviceState) -> some View {
        HStack(spacing: 6) {
            if let right = state.right {
                BatteryChip(battery: state.left, label: localized("L"))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(batteryLabel(localized("Left"), state.left))
                BatteryChip(battery: right, label: localized("R"))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(batteryLabel(localized("Right"), right))
            } else {
                BatteryChip(battery: state.left, label: localized("Battery"))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(batteryLabel(localized("Headphones"), state.left))
            }
            if let battery = state.caseBattery {
                BatteryChip(battery: battery, label: localized("Case"))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(batteryLabel(localized("Case"), battery))
            }
        }
        .padding(.vertical, 8)
        .inset(cornerRadius: 10)
    }

    private func batteryLabel(_ title: String, _ battery: Battery) -> String {
        battery.isCharging
            ? localized("\(title) battery, \(battery.percent) percent, charging")
            : localized("\(title) battery, \(battery.percent) percent")
    }

    private func equalizerControl(_ spec: EqualizerSpec, equalizer: EqualizerState, state: DeviceState) -> some View {
        let locked = spec.requiresBothEarbuds && state.tws?.isConnected == false
        let address = controller.endpoint?.address
        let savedProfiles = spec.allowsCustom ? controller.customProfiles.profiles : []
        let selectedProfile = equalizer.isCustom ? savedProfiles.first { equalizer.visibleEquals($0.bands) } : nil
        let title = controller.equalizerName(state) ?? localized("Equalizer")

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(localized("Equalizer"), systemImage: "slider.vertical.3")
                Spacer(minLength: 8)
                Menu {
                    if !savedProfiles.isEmpty {
                        Section(localized("Saved Custom EQs")) {
                            ForEach(savedProfiles) { profile in
                                Button {
                                    guard editableEqualizer(at: address)?.allowsCustom == true,
                                          let saved = controller.customProfiles.profiles.first(where: { $0.id == profile.id })
                                    else { return }
                                    controller.setCustomBands(saved.bands)
                                } label: {
                                    eqOption(profile.name, selected: selectedProfile?.id == profile.id)
                                }
                            }
                        }
                    }
                    Section(localized("Presets")) {
                        ForEach(spec.presets) { preset in
                            Button {
                                guard let currentPreset = editableEqualizer(at: address)?.presets.first(where: { $0.id == preset.id })
                                else { return }
                                controller.selectPreset(currentPreset)
                            } label: {
                                eqOption(localized.name(preset.name), selected: !equalizer.isCustom && equalizer.presetID == preset.id)
                            }
                        }
                    }
                } label: {
                    Text(title)
                        .lineLimit(1)
                        .frame(maxWidth: 140, alignment: .trailing)
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel(localized("Equalizer"))
                .accessibilityValue(title)
                .disabled(locked)
            }
            if locked {
                Text(localized("Put both earbuds in to change the equalizer."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if state.spatialAudio?.isEnabled == true {
                Text(localized("Changing the equalizer turns off Spatial Audio."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .inset(cornerRadius: 10)
    }

    private func editableEqualizer(at address: String?) -> EqualizerSpec? {
        guard controller.status == .connected, controller.endpoint?.address == address,
              let state = controller.state, state.equalizer != nil, let spec = controller.profile?.equalizer,
              !spec.requiresBothEarbuds || state.tws?.isConnected != false else { return nil }
        return spec
    }

    @ViewBuilder
    private func eqOption(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    @ViewBuilder
    private func quickControls(_ state: DeviceState, profile: DeviceProfile) -> some View {
        let hasSpatial = state.spatialAudio != nil && state.equalizer != nil && profile.equalizer != nil
        let flags: [DeviceFlag] = [.gamingMode, .ldac].filter {
            state.flagValues[$0] != nil && profile.flagCommands[$0] != nil
        }
        if hasSpatial || !flags.isEmpty {
            VStack(spacing: 6) {
                if hasSpatial, let spatial = state.spatialAudio {
                    quickToggle(localized("Spatial Audio"), "dot.radiowaves.left.and.right", spatial.isEnabled) {
                        controller.setSpatialAudio(enabled: $0)
                    }
                }
                ForEach(flags) { flag in
                    if let enabled = state.flagValues[flag] {
                        quickToggle(flag.title, flag.symbol, enabled) { controller.setFlag(flag, $0) }
                            .help(flag.detail ?? flag.title)
                    }
                }
            }
            .padding(10)
            .inset(cornerRadius: 10)
        }
    }

    private func quickToggle(_ title: String, _ symbol: String, _ enabled: Bool, _ set: @escaping @MainActor @Sendable (Bool) -> Void) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .accessibilityHidden(true)
            Spacer()
            Toggle(title, isOn: Binding(get: { enabled }, set: { set($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .font(.callout)
        .frame(minHeight: 22)
    }

    @ViewBuilder
    private var connectionAction: some View {
        switch controller.status {
        case .connecting:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 24)
                .accessibilityLabel(localized("Connecting"))
        case .bluetoothOff, .noDevice:
            Button(localized("Bluetooth Settings…"), action: openBluetoothSettings)
                .frame(maxWidth: .infinity)
        default:
            Button {
                controller.connect()
            } label: {
                Label(localized("Connect"), systemImage: "antenna.radiowaves.left.and.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button(localized("Open \(Brand.name)")) {
                AppDelegate.shared.closePopover()
                AppDelegate.shared.showMainWindow()
            }
            Spacer()
            Button {
                AppDelegate.shared.closePopover()
                AppDelegate.shared.showSettingsWindow()
            } label: {
                Image(systemName: "gearshape").frame(width: 22, height: 22)
            }
            .accessibilityLabel(localized("Settings"))
            .help(localized("Settings"))
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power").frame(width: 22, height: 22)
            }
            .accessibilityLabel(localized("Quit"))
            .help(localized("Quit"))
        }
        .font(.callout)
        .buttonStyle(.borderless)
    }

    private var deviceTitle: String {
        switch controller.status {
        case .connected: controller.deviceName
        case .connecting(let name), .unsupported(let name): name
        default: Brand.name
        }
    }

    private var statusLine: String {
        switch controller.status {
        case .connected: localized("Connected")
        case .connecting: localized("Connecting…")
        case .bluetoothOff: localized("Bluetooth is off")
        case .noDevice: localized("Not connected")
        case .unsupported: localized("Unsupported model")
        case .failed: localized("Connection failed")
        case .idle: localized("Not connected")
        }
    }
}

struct AppSettingsView: View {
    @Environment(DeviceController.self) private var controller
    @AppStorage(AppDelegate.showBatteryInMenuBarKey) private var showBattery = true
    @AppStorage(AppDelegate.showInDockKey) private var showInDock = true
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @ViewState private var launchAtLogin = LaunchAtLogin.isEnabled
    @AppStorage(BatteryMonitor.enabledKey) private var notifications = true
    @AppStorage(BatteryMonitor.thresholdKey) private var threshold = 20
    @ViewState private var loginError: String?

    var body: some View {
        Form {
            Section {
                Picker(localized("Appearance"), selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: appearance) { _, value in AppDelegate.shared.applyAppearance(value) }
            }
            Section(localized("Startup and Visibility")) {
                Toggle(localized("Open at Login"), isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
                if let loginError {
                    Label(loginError, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Toggle(localized("Show in Dock"), isOn: $showInDock)
                    .onChange(of: showInDock) { _, on in AppDelegate.shared.applyActivationPolicy(showInDock: on) }
                Toggle(localized("Show Battery Level in Menu Bar"), isOn: $showBattery)
                    .onChange(of: showBattery) { _, on in AppDelegate.shared.setShowBatteryInMenuBar(on) }
            }
            Section {
                Toggle(localized("Low Battery Notifications"), isOn: $notifications)
                    .onChange(of: notifications) { _, on in
                        if on { controller.checkBattery() }
                    }
                Picker(localized("Notify at"), selection: $threshold) {
                    ForEach(BatteryMonitor.thresholds, id: \.self) { level in
                        Text(verbatim: "\(level)%").tag(level)
                    }
                }
                .disabled(!notifications)
                .onChange(of: threshold) { _, _ in controller.checkBattery() }
            } footer: {
                Text(localized("Alerts appear on this Mac when a battery reaches the selected level or lower."))
            }
            Section(localized("Keyboard Shortcuts")) {
                LabeledContent(localized("Noise Cancelling"), value: "⌘1")
                LabeledContent(localized("Transparency"), value: "⌘2")
                LabeledContent(localized("Normal"), value: "⌘3")
                LabeledContent(localized("Cycle Sound Mode"), value: "⌘M")
                LabeledContent(localized("Refresh"), value: "⌘R")
            }
            Section {
                Text(localized("To add the \(Brand.name) widget, right-click the desktop and choose Edit Widgets."))
                    .font(.callout).foregroundStyle(.secondary)
            } header: {
                Text(localized("Widgets"))
            }
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Text(Brand.kanji)
                        .font(.custom("Hiragino Mincho ProN", size: 18).weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 44, height: 44)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel(localized("Kyōmei, resonance"))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(Brand.name) \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                            .font(.headline)
                        Text(localized.name(Brand.tagline)).foregroundStyle(.secondary)
                        Text(localized("Open source by \(Brand.organization).")).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Link("GitHub", destination: Brand.repository)
                    Link(localized("Releases"), destination: Brand.releases)
                    Link(localized("Report an Issue"), destination: Brand.issues)
                    Link("Kakushin", destination: Brand.organizationURL)
                }
                Text(localized.name(Brand.disclaimer)).font(.caption).foregroundStyle(.secondary)
            } header: {
                Text(localized("About"))
            }
        }
        .formStyle(.grouped)
        .defaultScrollAnchor(.top)
        .toggleStyle(.switch)
        .frame(width: 440, height: 560)
        .onAppear {
            launchAtLogin = LaunchAtLogin.isEnabled
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.set(enabled)
            loginError = nil
        } catch {
            loginError = localized("Couldn’t change the login setting. \(error.localizedDescription)")
        }
        launchAtLogin = LaunchAtLogin.isEnabled
    }
}
