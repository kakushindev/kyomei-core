import SoundcoreKit
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case overview, soundModes, equalizer, spatialAudio, controls, connections, device
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: localized("Overview")
        case .soundModes: localized("Sound Modes")
        case .equalizer: localized("Equalizer")
        case .spatialAudio: localized("Spatial Audio")
        case .controls: localized("Controls")
        case .connections: localized("Multipoint")
        case .device: localized("Device")
        }
    }

    var color: Color {
        switch self {
        case .overview: .blue
        case .soundModes: .indigo
        case .equalizer: .pink
        case .spatialAudio: .purple
        case .controls: .orange
        case .connections: .teal
        case .device: .gray
        }
    }

    var symbol: String {
        switch self {
        case .overview: "earbuds"
        case .soundModes: "waveform"
        case .equalizer: "slider.vertical.3"
        case .spatialAudio: "dot.radiowaves.left.and.right"
        case .controls: "hand.tap"
        case .connections: "laptopcomputer.and.iphone"
        case .device: "gearshape"
        }
    }

    /// Panes the connected model supports.
    static func available(for profile: DeviceProfile?) -> [Pane] {
        guard let p = profile else { return [.overview] }
        return allCases.filter { pane in
            switch pane {
            case .overview, .device: true
            case .soundModes: p.soundModes != nil
            case .equalizer: p.equalizer != nil
            case .spatialAudio: p.hasSpatialAudio
            case .controls: p.buttons != nil || p.hasBassUpButton
            case .connections: p.hasDualConnections
            }
        }
    }
}

struct MainView: View {
    @Environment(DeviceController.self) private var controller
    @Binding var selection: Pane
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(selection: Binding<Pane> = .constant(.overview)) {
        self._selection = selection
    }

    var body: some View {
        let panes = Pane.available(for: controller.profile)
        let current = panes.contains(selection) ? selection : .overview
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                Text(Brand.name).font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 12)
                ForEach(panes) { pane in
                    if pane == .soundModes || pane == .controls || (pane == .connections && !panes.contains(.controls)) {
                        Text(pane == .soundModes ? localized("Audio") : localized("Headphones"))
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 10).padding(.top, 14).padding(.bottom, 2)
                    }
                    SidebarButton(pane: pane, isSelected: pane == current) { selection = pane }
                }
                Spacer(minLength: 8)
                DeviceSwitcher()
            }
            .padding(.horizontal, 10)
            .padding(.top, 36)
            .padding(.bottom, 10)
            .frame(width: 210)
            .background(.bar)

            Divider()

            VStack(spacing: 0) {
                header(for: current)
                Divider()
                ZStack {
                    if controller.status == .connected, controller.hasState {
                        detail(for: current)
                            .id(current)
                            .transition(.opacity)
                    } else {
                        ConnectionStateView()
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: current)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: controller.status)
            }
            .overlay(alignment: .bottom) { ErrorToast() }
        }
        .frame(minWidth: 760, minHeight: 520)
        .ignoresSafeArea(.container, edges: .top)
    }

    private func header(for pane: Pane) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(pane.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if controller.status == .connected && pane != .overview {
                    Text(controller.deviceName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                controller.refresh()
            } label: {
                Label(localized("Refresh"), systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help(localized("Read the current settings from the headphones (⌘R)"))
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 50)
    }

    @ViewBuilder
    private func detail(for pane: Pane) -> some View {
        switch pane {
        case .overview: OverviewView()
        case .soundModes: SoundModesView()
        case .equalizer: EqualizerView()
        case .spatialAudio: SpatialAudioView()
        case .controls: ControlsView()
        case .connections: ConnectionsView()
        case .device: DeviceSettingsView()
        }
    }
}

private struct SidebarButton: View {
    let pane: Pane
    let isSelected: Bool
    let action: () -> Void
    @ViewState private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: pane.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 23, height: 23)
                    .background(pane.color.gradient, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                Text(pane.title)
                    .fontWeight(isSelected ? .semibold : .regular)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(Color.primary.opacity(isSelected ? 0.09 : isHovered ? 0.05 : 0))
            }
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct PairedDeviceMenu: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        Menu {
            Section(localized("Paired Soundcore Devices")) {
                ForEach(controller.pairedDevices) { device in
                    let active = controller.status == .connected && device.address == controller.endpoint?.address
                    Button {
                        controller.connect(to: device.address)
                    } label: {
                        Label(device.name, systemImage: active ? "checkmark" : device.isConnected ? "circle.fill" : "circle")
                    }
                    .disabled(active)
                }
            }
            Divider()
            Button(localized("Bluetooth Settings…"), action: openBluetoothSettings)
        } label: {
            Label(localized("Switch Headphones"), systemImage: "chevron.up.chevron.down")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(localized("Switch Headphones"))
        .help(localized("Switch headphones"))
    }
}

private struct DeviceSwitcher: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: controller.menuIsHeadphones ? "headphones" : "earbuds")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.head)
                HStack(spacing: 5) {
                    StatusDot(color: dotColor)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            PairedDeviceMenu()
        }
        .padding(10)
        .glassPanel(cornerRadius: 14)
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            controller.reloadPairedDevices()
        }
    }

    private var title: String {
        let name = switch controller.status {
        case .connecting(let name): name
        default: controller.endpoint?.name ?? localized("No headphones")
        }
        let prefix = "soundcore "
        return name.lowercased().hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
    }

    private var dotColor: Color {
        switch controller.status {
        case .connected: .green
        case .connecting: .orange
        case .failed, .unsupported: .red
        default: .secondary
        }
    }

    private var subtitle: String {
        switch controller.status {
        case .connected:
            return controller.batterySummary
        case .connecting: return localized("Connecting…")
        case .idle: return localized("Disconnected")
        case .bluetoothOff: return localized("Bluetooth is off")
        case .noDevice: return localized("Not connected")
        case .unsupported: return localized("Unsupported model")
        case .failed: return localized("Connection failed")
        }
    }
}

struct ConnectionStateView: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        switch controller.status {
        case .connecting(let name):
            VStack(spacing: 22) {
                DeviceStage(mode: .transparency, isHeadphones: false, isConnected: false)
                    .frame(width: 220, height: 220)
                Text(localized("Connecting to \(name)…")).font(.title3).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .bluetoothOff:
            ContentUnavailableView {
                Label(localized("Bluetooth Is Off"), systemImage: "bolt.horizontal.circle")
            } description: {
                Text(localized("Turn on Bluetooth to control your headphones."))
            } actions: {
                Button(localized("Open Bluetooth Settings")) { openBluetoothSettings() }
                Button(localized("Try Again")) { controller.connect() }
            }
        case .unsupported(let name):
            ContentUnavailableView {
                Label(localized("Model Not Recognised"), systemImage: "questionmark.circle")
            } description: {
                Text(localized("\(name) answered, but its settings layout doesn't match a supported model. If you know the model, choose it here."))
            } actions: {
                ModelOverrideMenu()
            }
        case .failed(let message):
            ContentUnavailableView {
                Label(localized("Couldn’t Connect"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button(localized("Try Again")) { controller.connect() }
            }
        default:
            VStack(spacing: 14) {
                DeviceStage(mode: nil, isHeadphones: false)
                    .frame(width: 250, height: 150)
                Text(localized("Connect Your Headphones")).font(.title2.weight(.semibold))
                Text(localized("Open the case or turn on your headphones. Choose a paired device in the sidebar, or pair it in Bluetooth settings."))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 330)
                HStack {
                    Button(localized("Try Again")) { controller.connect() }
                    Button(localized("Bluetooth Settings…"), action: openBluetoothSettings)
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
                .padding(.top, 4)
            }
        }
    }
}

struct ModelOverrideMenu: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        Menu(localized("Device Model")) {
            Button(localized("Detect Automatically")) { controller.setModelOverride(nil) }
            Divider()
            ForEach(DeviceModel.allCases) { model in
                Button("\(model.displayName) (\(model.rawValue))") { controller.setModelOverride(model) }
            }
        }
        .fixedSize()
    }
}

func openBluetoothSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
        NSWorkspace.shared.open(url)
    }
}

private struct ErrorToast: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        ZStack {
            if let message = controller.lastError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(message).font(.callout)
                    Button {
                        controller.lastError = nil
                    } label: {
                        Image(systemName: "xmark").imageScale(.small)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(localized("Dismiss"))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassPanel(cornerRadius: 22, style: .floating)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: message) {
                    do {
                        try await Task.sleep(for: .seconds(5))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled, controller.lastError == message else { return }
                    controller.lastError = nil
                }
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: controller.lastError)
    }
}
