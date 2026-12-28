import SoundcoreKit
import SwiftUI

struct SoundModesView: View {
    @Environment(DeviceController.self) private var controller
    @ViewState private var draggedLevel: UInt8?
    @ViewState private var copiedMode: AmbientSoundMode?

    var body: some View {
        if let modes = controller.state?.soundModes, let spec = controller.profile?.soundModes {
            SettingsPane {
                SettingsGroup(localized("Listening Mode")) {
                    Picker(localized("Listening Mode"), selection: Binding(
                        get: { modes.ambient }, set: { controller.setAmbient($0) }
                    )) {
                        ForEach(spec.ambientModes) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    HStack {
                        Text(copiedMode.map { localized("\($0.title) link copied") } ?? localized("Use a mode link with Open URLs in Shortcuts."))
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Menu(localized("Copy Mode Link")) {
                            ForEach(spec.ambientModes) { mode in
                                Button(mode.title) {
                                    let clipboard = NSPasteboard.general
                                    clipboard.clearContents()
                                    let link = WidgetSnapshot.ambientURL(mode.rawValue)
                                    copiedMode = clipboard.setString(link.absoluteString, forType: .string) ? mode : nil
                                }
                            }
                        }
                        .fixedSize()
                    }
                }
                if !spec.noiseCancelingModes.isEmpty || spec.manualLevel != nil {
                    noiseCanceling(modes, spec)
                }
                if !spec.transparencyModes.isEmpty || spec.manualTransparency != nil {
                    transparency(modes, spec)
                }
                if let cycle = controller.state?.soundModeCycle, controller.profile?.hasSoundModeCycle == true {
                    touchCycle(cycle)
                }
            }
        }
    }

    private func update(_ change: (inout SoundModes) -> Void) {
        controller.updateSoundModes(change)
    }

    private func noiseCanceling(_ modes: SoundModes, _ spec: SoundModeSpec) -> some View {
        SettingsGroup(localized("Noise Cancelling")) {
            if !spec.noiseCancelingModes.isEmpty {
                modePicker(localized("Noise Cancelling Mode"), options: spec.noiseCancelingModes,
                           selection: modes.noiseCanceling, title: \.title) { mode in
                    update { $0.noiseCanceling = mode }
                }
            }

            switch modes.noiseCanceling {
            case .adaptive:
                if let style = spec.adaptiveLevel {
                    LabeledContent(localized("Current Strength"), value: levelDescription(modes.adaptiveLevel, style))
                }
                if spec.realTimeAdaptive {
                    toggle(localized("Real-Time Adaptation"), localized("Adjusts to your surroundings and fit."), modes.realTimeAdaptive) { value in
                        update { $0.realTimeAdaptive = value }
                    }
                }
                if spec.environmentDetection {
                    toggle(localized("Environment Detection"), localized("Adjusts to the noise around you."), modes.environmentDetection) { value in
                        update { $0.environmentDetection = value }
                    }
                }
                if let range = spec.adaptiveSensitivity {
                    levelPicker(localized("Sensitivity"), value: modes.adaptiveSensitivity, in: range) { value in
                        update { $0.adaptiveSensitivity = value }
                    }
                }
            case .manual:
                if let style = spec.manualLevel {
                    switch style {
                    case .numeric(let range):
                        levelPicker(localized("Strength"), value: modes.manualLevel, in: range) { value in
                            update { $0.manualLevel = value }
                        }
                    case .named(let names):
                        SettingsPicker(localized("Strength"), selection: Binding(
                            get: { modes.manualLevel },
                            set: { value in update { $0.manualLevel = value } }
                        )) {
                            ForEach(names, id: \.0) { Text(strengthLabel($0.1)).tag($0.0) }
                        }
                    }
                }
            case .multiScene:
                modePicker(localized("Scene"), options: spec.multiSceneModes, selection: modes.multiScene, title: \.title) { scene in
                    update { $0.multiScene = scene }
                }
            case .transportation:
                modePicker(localized("Transportation"), options: spec.transportationModes,
                           selection: modes.transportation, title: \.title) { mode in
                    update { $0.transportation = mode }
                }
            case .custom:
                if let range = spec.customLevel {
                    levelSlider(localized("Custom Strength"), value: modes.customLevel, in: range) { value in
                        update { $0.customLevel = value }
                    }
                }
            default:
                EmptyView()
            }

            if spec.windNoise {
                Divider()
                toggle(localized("Wind Noise Reduction"), modes.windNoiseDetected ? localized("Wind detected") : nil, modes.windNoiseSuppression) { value in
                    update { $0.windNoiseSuppression = value }
                }
            }
        }
    }

    private func transparency(_ modes: SoundModes, _ spec: SoundModeSpec) -> some View {
        SettingsGroup(localized("Transparency")) {
            if !spec.transparencyModes.isEmpty {
                modePicker(localized("Transparency Mode"), options: spec.transparencyModes, selection: modes.transparency, title: \.title) { mode in
                    update { $0.transparency = mode }
                }
            }
            if let range = spec.manualTransparency, spec.transparencyModes.isEmpty || modes.transparency == .manual {
                levelPicker(localized("Level"), value: modes.manualTransparencyLevel, in: range) { value in
                    update { $0.manualTransparencyLevel = value }
                }
            }
        }
    }

    private func touchCycle(_ cycle: AmbientSoundModeCycle) -> some View {
        SettingsGroup(localized("Touch Cycle")) {
            Text(localized("Choose which modes the Switch Sound Mode action cycles through."))
                .font(.callout)
                .foregroundStyle(.secondary)
            Divider()
            cycleToggle(.noiseCanceling, cycle: cycle, keyPath: \.noiseCanceling)
            cycleToggle(.transparency, cycle: cycle, keyPath: \.transparency)
            cycleToggle(.normal, cycle: cycle, keyPath: \.normal)
        }
    }

    private func cycleToggle(_ mode: AmbientSoundMode, cycle: AmbientSoundModeCycle,
                             keyPath: WritableKeyPath<AmbientSoundModeCycle, Bool>) -> some View {
        SettingsToggle(title: mode.title, isOn: Binding(get: { cycle[keyPath: keyPath] }, set: { isOn in
            var next = cycle
            next[keyPath: keyPath] = isOn
            controller.setSoundModeCycle(next)
        }))
    }

    private func modePicker<Mode: Identifiable & Hashable & Sendable>(
        _ label: String, options: [Mode], selection: Mode, title: KeyPath<Mode, String>,
        set: @escaping @MainActor @Sendable (Mode) -> Void
    ) -> some View {
        SettingsPicker(label, selection: Binding(get: { selection }, set: { set($0) })) {
            ForEach(options) { mode in Text(mode[keyPath: title]).tag(mode) }
        }
    }

    private func toggle(_ title: String, _ detail: String?, _ value: Bool,
                        _ set: @escaping @MainActor @Sendable (Bool) -> Void) -> some View {
        SettingsToggle(title: title, detail: detail, isOn: Binding(get: { value }, set: { set($0) }))
    }

    private func levelPicker(_ title: String, value: UInt8, in range: ClosedRange<UInt8>,
                             set: @escaping @MainActor @Sendable (UInt8) -> Void) -> some View {
        SettingsPicker(title, selection: Binding(
            get: { min(range.upperBound, max(range.lowerBound, value)) }, set: { set($0) }
        )) {
            ForEach(Array(range), id: \.self) { level in
                Text(level, format: .number).tag(level)
            }
        }
    }

    private func levelSlider(_ title: String, value: UInt8, in range: ClosedRange<UInt8>,
                             set: @escaping @MainActor @Sendable (UInt8) -> Void) -> some View {
        let level = draggedLevel ?? min(range.upperBound, max(range.lowerBound, value))
        return LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: Binding(get: { Double(level) }, set: { value in
                    if draggedLevel != nil { draggedLevel = UInt8(value) }
                    else { set(UInt8(value)) }
                }),
                       in: Double(range.lowerBound)...Double(range.upperBound), step: 1) {
                    Text(title)
                } onEditingChanged: { editing in
                    if editing { draggedLevel = level; return }
                    guard let draggedLevel else { return }
                    self.draggedLevel = nil
                    set(draggedLevel)
                }
                .labelsHidden()
                .frame(maxWidth: 200)
                Text(level, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }

    private func strengthLabel(_ name: String) -> String {
        localized.name("strength.\(name)", fallback: name)
    }

    private func levelDescription(_ value: UInt8, _ style: LevelStyle) -> String {
        switch style {
        case .numeric(let range):
            return min(range.upperBound, max(range.lowerBound, value)).formatted()
        case .named(let names):
            return names.first { $0.0 == value }.map { strengthLabel($0.1) } ?? "—"
        }
    }
}
