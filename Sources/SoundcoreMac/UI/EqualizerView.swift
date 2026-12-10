import SoundcoreKit
import SwiftUI

struct EqualizerView: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        if let state = controller.state, let eq = state.equalizer, let spec = controller.profile?.equalizer {
            let locked = spec.requiresBothEarbuds && state.tws?.isConnected == false
            let editable = spec.allowsCustom && !locked
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    EqualizerEditorCard(
                        equalizer: eq,
                        title: controller.equalizerName(state) ?? "Equalizer",
                        hint: hint(state, spec, locked: locked),
                        allowsCustom: spec.allowsCustom,
                        editable: editable
                    )

                    if spec.allowsCustom, !controller.customProfiles.profiles.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("My Profiles").font(.headline)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: 8)], spacing: 8) {
                                ForEach(controller.customProfiles.profiles) { profile in
                                    PresetChip(title: profile.name, tenths: profile.bands,
                                               isSelected: eq.isCustom && eq.visible == profile.bands) {
                                        withAnimation(.smooth) { controller.setCustomBands(profile.bands) }
                                    }
                                    .disabled(!editable)
                                    .contextMenu {
                                        Button("Delete", role: .destructive) { controller.customProfiles.delete(profile) }
                                    }
                                }
                            }
                        }
                    }

                    EqualizerPresetsGrid(
                        presets: spec.presets,
                        selectedPresetID: eq.isCustom ? nil : eq.presetID,
                        locked: locked,
                        onSelect: controller.selectPreset
                    )
                    .equatable()
                }
                .padding(20)
                .frame(maxWidth: 840)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func hint(_ state: DeviceState, _ spec: EqualizerSpec, locked: Bool) -> String {
        if locked { return "Put both earbuds in to change the equalizer." }
        if !spec.allowsCustom { return "This model only supports the built-in presets." }
        if state.spatialAudio?.isEnabled == true { return "Spatial audio is on. Changing the EQ turns it off." }
        return "Drag a band to shape your sound. Double-click a band to reset it."
    }
}

private struct EqualizerEditorCard: View {
    @Environment(DeviceController.self) private var controller
    let equalizer: EqualizerState
    let title: String
    let hint: String
    let allowsCustom: Bool
    let editable: Bool

    @ViewState private var bands: [Int16] = Array(repeating: 0, count: 8)
    @ViewState private var isEditing = false
    @ViewState private var showingSave = false
    @ViewState private var profileName = ""

    var body: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title3.weight(.semibold))
                        .contentTransition(.opacity)
                    Text(hint).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if allowsCustom {
                    Button("Reset") {
                        let reset = Array(repeating: Int16(0), count: 8)
                        withAnimation(.smooth) { bands = reset }
                        controller.setCustomBands(reset)
                    }
                    .disabled(!editable || (bands.allSatisfy { $0 == 0 } && equalizer.isCustom))
                    Button("Save…") {
                        profileName = ""
                        showingSave = true
                    }
                    .disabled(!editable)
                }
            }
            ZStack {
                // Inset so the curve's points sit on the slider knobs.
                GeometryReader { geometry in
                    EqualizerCurve(tenths: bands)
                        .padding(.horizontal, geometry.size.width / 16)
                        .padding(.vertical, 28)
                }
                .allowsHitTesting(false)
                HStack(spacing: 0) {
                    ForEach(equalizerFrequencies.indices, id: \.self) { index in
                        BandSlider(
                            tenths: Binding(get: { bands[index] }, set: { value in
                                isEditing = true
                                bands[index] = value
                                controller.setCustomBands(bands)
                            }),
                            frequency: equalizerFrequencies[index],
                            isEnabled: editable,
                            onCommit: { isEditing = false }
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(height: 240)
        }
        .padding(18)
        .glassPanel(cornerRadius: 24)
        .onChange(of: equalizer.visible, initial: true) { old, new in
            guard !isEditing else { return }
            let missing = equalizerFrequencies.count - new.count
            withAnimation(old == new ? nil : .smooth) {
                bands = missing > 0 ? new + Array(repeating: 0, count: missing) : new
            }
        }
        .sheet(isPresented: $showingSave) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Save Custom EQ").font(.headline)
                TextField("Profile name", text: $profileName).frame(width: 260)
                    .onSubmit(saveProfile)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { showingSave = false }
                    Button("Save", action: saveProfile)
                        .keyboardShortcut(.defaultAction)
                        .disabled(profileName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20)
        }
    }

    private func saveProfile() {
        controller.customProfiles.save(name: profileName, bands: bands)
        showingSave = false
    }
}

private struct EqualizerPresetsGrid: View, Equatable {
    let presets: [EqualizerPreset]
    let selectedPresetID: UInt16?
    let locked: Bool
    let onSelect: (EqualizerPreset) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.selectedPresetID == rhs.selectedPresetID && lhs.locked == rhs.locked && lhs.presets == rhs.presets
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Presets").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: 8)], spacing: 8) {
                ForEach(presets) { preset in
                    PresetChip(title: preset.name, tenths: preset.visibleBands, isSelected: selectedPresetID == preset.id) {
                        onSelect(preset)
                    }
                    .disabled(locked)
                }
            }
        }
    }
}

private struct PresetChip: View {
    let title: String
    let tenths: [Int16]
    let isSelected: Bool
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    EqualizerSparkline(tenths: tenths, closed: true)
                        .fill(LinearGradient(
                            colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        ))
                    EqualizerSparkline(tenths: tenths)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                .frame(height: 22)
                .accessibilityHidden(true)
                Text(title)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.18))
                          : AnyShapeStyle(.quaternary.opacity(hovering ? 0.8 : 0.45)))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
            }
            .scaleEffect(hovering ? 1.02 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.snappy(duration: 0.18)) { hovering = h } }
        .animation(.snappy, value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
