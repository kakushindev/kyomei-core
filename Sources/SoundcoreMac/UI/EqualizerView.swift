import AppKit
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
                        title: controller.equalizerName(state) ?? localized("Equalizer"),
                        hint: hint(state, spec, locked: locked),
                        allowsCustom: spec.allowsCustom,
                        editable: editable,
                        deviceAddress: controller.endpoint?.address
                    )
                    .id(controller.endpoint?.address)

                    if spec.allowsCustom, !controller.customProfiles.profiles.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(localized("My Profiles")).font(.headline).accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                                ForEach(controller.customProfiles.profiles) { profile in
                                    PresetChip(title: profile.name, tenths: profile.bands,
                                               isSelected: eq.isCustom && eq.visibleEquals(profile.bands)) {
                                        withAnimation(.smooth) { controller.setCustomBands(profile.bands) }
                                    }
                                    .disabled(!editable)
                                    .contextMenu {
                                        Button(localized("Delete"), role: .destructive) { controller.customProfiles.delete(profile) }
                                    }
                                }
                            }
                        }
                    }

                    EqualizerPresetsGrid(
                        model: state.model,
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
        if locked { return localized("Put both earbuds in to change the equalizer.") }
        if !spec.allowsCustom { return localized("This model only supports the built-in presets.") }
        if state.spatialAudio?.isEnabled == true { return localized("Spatial audio is on. Changing the EQ turns it off.") }
        return localized("Drag a band to shape your sound. Double-click a band to reset it.")
    }
}

private struct EqualizerEditorCard: View {
    @Environment(DeviceController.self) private var controller
    let equalizer: EqualizerState
    let title: String
    let hint: String
    let allowsCustom: Bool
    let editable: Bool
    let deviceAddress: String?

    @ViewState private var bands: [Int16] = Array(repeating: 0, count: equalizerFrequencies.count)
    @ViewState private var isEditing = false
    @ViewState private var showingSave = false
    @ViewState private var profileName = ""
    @ViewState private var showingImport = false
    @ViewState private var graphicEQText = ""
    @ViewState private var copied = false
    @ViewState private var showingCopyError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.title2.weight(.semibold))
                        .contentTransition(.opacity)
                        .accessibilityAddTraits(.isHeader)
                    Text(hint).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if allowsCustom {
                    Button(localized("Reset")) {
                        apply(Array(repeating: 0, count: equalizerFrequencies.count))
                    }
                    .disabled(!editable || (bands.allSatisfy { $0 == 0 } && equalizer.isCustom))
                    Button(localized("Save…")) {
                        profileName = ""
                        showingSave = true
                    }
                    .disabled(!editable)
                }
            }
            HStack(spacing: 4) {
                VStack(alignment: .trailing) {
                    Text("+6")
                    Spacer()
                    Text("0")
                    Spacer()
                    Text("−6")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.vertical, 23)
                .accessibilityHidden(true)

                ZStack {
                    GeometryReader { geometry in
                        EqualizerCurve(
                            tenths: bands,
                            range: Double(customGainRange.lowerBound)...Double(customGainRange.upperBound),
                            tint: .accentColor.opacity(0.75)
                        )
                        .padding(.horizontal, geometry.size.width / CGFloat(2 * equalizerFrequencies.count))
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
                                range: customGainRange,
                                isEnabled: editable,
                                onCommit: { isEditing = false }
                            )
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .frame(height: 216)
            .padding(12)
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 8) {
                Button(action: copyGraphicEQ) {
                    Label(localized("Copy GraphicEQ"), systemImage: "doc.on.doc")
                }
                if allowsCustom {
                    Button {
                        graphicEQText = NSPasteboard.general.string(forType: .string) ?? ""
                        showingImport = true
                    } label: {
                        Label(localized("Paste GraphicEQ…"), systemImage: "clipboard")
                    }
                    .disabled(!editable)
                }
                if copied {
                    Label(localized("Copied"), systemImage: "checkmark")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
        .onChange(of: equalizer.visible, initial: true) { old, new in
            guard !isEditing else { return }
            let visible = new.prefix(equalizerFrequencies.count)
            withAnimation(old == new ? nil : .smooth) {
                bands = visible + Array(repeating: 0, count: equalizerFrequencies.count - visible.count)
            }
        }
        .onChange(of: bands) { copied = false }
        .alert(localized("Couldn’t copy GraphicEQ"), isPresented: $showingCopyError) {
            Button("OK", role: .cancel) {}
        }
        .sheet(isPresented: $showingImport) {
            GraphicEQImportSheet(text: $graphicEQText, canApply: canApplyImport) { gains in
                guard canApplyImport else { return }
                apply(gains)
                showingImport = false
            }
        }
        .sheet(isPresented: $showingSave) {
            VStack(alignment: .leading, spacing: 14) {
                Text(localized("Save Custom EQ")).font(.headline)
                TextField(localized("Profile name"), text: $profileName).frame(width: 260)
                    .onSubmit(saveProfile)
                HStack {
                    Spacer()
                    Button(localized("Cancel"), role: .cancel) { showingSave = false }
                    Button(localized("Save"), action: saveProfile)
                        .keyboardShortcut(.defaultAction)
                        .disabled(profileName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20)
        }
    }

    private var canApplyImport: Bool {
        guard controller.status == .connected,
              controller.endpoint?.address == deviceAddress,
              let state = controller.state, state.equalizer != nil,
              let spec = controller.profile?.equalizer, spec.allowsCustom else { return false }
        return !spec.requiresBothEarbuds || state.tws?.isConnected != false
    }

    private func apply(_ gains: [Int16]) {
        isEditing = false
        withAnimation(.smooth) { bands = gains }
        controller.setCustomBands(gains)
    }

    private func copyGraphicEQ() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copied = pasteboard.setString(GraphicEQ.encode(bands), forType: .string)
        showingCopyError = !copied
    }

    private func saveProfile() {
        controller.customProfiles.save(name: profileName, bands: bands)
        showingSave = false
    }
}

private struct GraphicEQImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var text: String
    let canApply: Bool
    let onApply: ([Int16]) -> Void

    var body: some View {
        let preview = Result { try GraphicEQ(text) }

        VStack(alignment: .leading, spacing: 12) {
            Text(localized("Paste GraphicEQ")).font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(localized("Paste an AutoEq or Equalizer APO GraphicEQ line to preview its eight Soundcore bands."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextEditor(text: $text)
                .font(.system(.callout, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 105)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
                .accessibilityLabel(localized("GraphicEQ text"))

            switch preview {
            case .success(let curve):
                VStack(spacing: 10) {
                    EqualizerCurve(tenths: curve.gains, tint: .accentColor.opacity(0.75))
                        .padding(.horizontal, 26)
                        .frame(height: 48)
                    HStack(spacing: 0) {
                        ForEach(equalizerFrequencies.indices, id: \.self) { index in
                            let frequency = equalizerFrequencies[index]
                            let gain = formatDecibels(curve.gains[index])
                            VStack(spacing: 3) {
                                Text(gain).font(.callout.monospacedDigit())
                                Text(formatFrequency(frequency)).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(localized("\(frequency.formatted()) hertz"))
                            .accessibilityValue(localized("\(gain) decibels"))
                        }
                    }
                }
                .padding(8)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))

                if curve.clipped {
                    Label(localized("Some gains were limited to ±6 dB."), systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            case .failure(let error):
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Label(importMessage(error), systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !canApply {
                Label(localized("The connected device’s equalizer is unavailable."), systemImage: "lock")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button(localized("Cancel"), role: .cancel) { dismiss() }
                Button(localized("Apply")) {
                    if case .success(let curve) = preview { onApply(curve.gains) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canApply || (try? preview.get()) == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

private func importMessage(_ error: Error) -> String {
    switch error as? GraphicEQ.ParseError {
    case .tooLarge: localized("Use a GraphicEQ curve smaller than 64 KB.")
    case .missingPairs: localized("Enter at least two frequency and gain pairs, such as 100 2; 200 -1.")
    case .invalidPair(let number): localized("Pair \(number) needs a positive frequency in Hz and a finite gain in dB. Use only GraphicEQ text.")
    case .duplicateFrequency: localized("Each frequency must appear only once.")
    case nil: error.localizedDescription
    }
}

private struct EqualizerPresetsGrid: View, Equatable {
    let model: DeviceModel
    let presets: [EqualizerPreset]
    let selectedPresetID: UInt16?
    let locked: Bool
    let onSelect: (EqualizerPreset) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.selectedPresetID == rhs.selectedPresetID && lhs.locked == rhs.locked && lhs.model == rhs.model
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(localized("Presets")).font(.headline).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                ForEach(presets) { preset in
                    PresetChip(title: localized.name(preset.name), tenths: preset.visibleBands, isSelected: selectedPresetID == preset.id) {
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
                HStack(alignment: .top, spacing: 8) {
                    EqualizerSparkline(tenths: tenths)
                        .stroke(isSelected ? Color.accentColor : .secondary,
                                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(height: 20)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .accessibilityHidden(true)
                Text(title)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.12))
                          : AnyShapeStyle(.quaternary.opacity(hovering ? 0.8 : 0.45)))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.65) : .clear)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.snappy(duration: 0.18)) { hovering = h } }
        .animation(.snappy, value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
