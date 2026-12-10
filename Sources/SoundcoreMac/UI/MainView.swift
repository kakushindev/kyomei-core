import SoundcoreKit
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case overview, soundModes, equalizer, spatialAudio, controls, connections, device
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .soundModes: "Sound Modes"
        case .equalizer: "Equalizer"
        case .spatialAudio: "Spatial Audio"
        case .controls: "Controls"
        case .connections: "Multipoint"
        case .device: "Device"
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

    init(selection: Binding<Pane> = .constant(.overview)) {
        self._selection = selection
    }

    var body: some View {
        let panes = Pane.available(for: controller.profile)
        let current = panes.contains(selection) ? selection : .overview
        HStack(spacing: 0) {
            VStack(spacing: 2) {
                ForEach(panes) { pane in
                    SidebarButton(pane: pane, isSelected: pane == current) { selection = pane }
                }
                Spacer(minLength: 8)
                DeviceSwitcher()
            }
            .padding(.horizontal, 10)
            .padding(.top, 36)
            .padding(.bottom, 10)
            .frame(width: 210)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))

            Divider()

            VStack(spacing: 0) {
                header(for: current)
                Divider()
                ZStack {
                    if controller.status == .connected, controller.hasState {
                        detail(for: current)
                            .id(current)
                            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
                    } else {
                        ConnectionStateView()
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.smooth(duration: 0.28), value: current)
                .animation(.smooth(duration: 0.35), value: controller.status)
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
                if controller.status == .connected {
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
                Label("Refresh", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Read the current settings from the headphones (⌘R)")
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
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 17)
                    .accessibilityHidden(true)
                Text(pane.title)
                    .fontWeight(isSelected ? .semibold : .regular)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.primary.opacity(isSelected ? 0.12 : isHovered ? 0.06 : 0))
            }
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Current device plus a menu of every paired Soundcore device.
struct DeviceSwitcher: View {
    @Environment(DeviceController.self) private var controller
    var compact = false

    var body: some View {
        Menu {
            Section("Paired Soundcore Devices") {
                ForEach(controller.pairedDevices) { device in
                    Button {
                        controller.connect(to: device.address)
                    } label: {
                        let active = device.address == controller.endpoint?.address && controller.status == .connected
                        Label("\(device.name)\(device.isConnected ? "" : " — not connected")",
                              systemImage: active ? "checkmark.circle.fill" : (device.isConnected ? "circle.fill" : "circle"))
                    }
                }
            }
            Divider()
            Button("Bluetooth Settings…") { openBluetoothSettings() }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill((controller.menuAmbientMode ?? .normal).gradient).frame(width: 30, height: 30)
                    Image(systemName: controller.menuIsHeadphones ? "headphones" : "earbuds")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                    HStack(spacing: 5) {
                        StatusDot(color: dotColor)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .glassPanel(cornerRadius: 14, interactive: !compact, style: compact ? .card : .floating)
        .onAppear { controller.reloadPairedDevices() }
        .help("Switch headphones")
    }

    private var title: String {
        switch controller.status {
        case .connecting(let name): name
        default: controller.endpoint?.name ?? "No headphones"
        }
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
        case .connecting: return "Connecting…"
        case .idle: return "Disconnected"
        case .bluetoothOff: return "Bluetooth is off"
        case .noDevice: return "Not connected"
        case .unsupported: return "Unsupported model"
        case .failed: return "Connection failed"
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
                Text("Connecting to \(name)…").font(.title3).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .bluetoothOff:
            ContentUnavailableView {
                Label("Bluetooth Is Off", systemImage: "bolt.horizontal.circle")
            } description: {
                Text("Turn on Bluetooth to control your headphones.")
            } actions: {
                Button("Open Bluetooth Settings") { openBluetoothSettings() }
                Button("Try Again") { controller.connect() }
            }
        case .unsupported(let name):
            ContentUnavailableView {
                Label("Model Not Recognised", systemImage: "questionmark.circle")
            } description: {
                Text("\(name) answered, but its settings layout doesn't match a supported model. If you know the model, pick it below.")
            } actions: {
                ModelOverrideMenu()
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn’t Connect", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { controller.connect() }
            }
        default:
            ContentUnavailableView {
                Label("No Soundcore Headphones", systemImage: "earbuds")
            } description: {
                Text("Connect your headphones to this Mac in Bluetooth settings, or pick a paired device below. The app connects automatically.")
            } actions: {
                Button("Open Bluetooth Settings") { openBluetoothSettings() }
                Button("Try Again") { controller.connect() }
            }
        }
    }
}

struct ModelOverrideMenu: View {
    @Environment(DeviceController.self) private var controller

    var body: some View {
        Menu("Device Model") {
            Button("Detect Automatically") { controller.setModelOverride(nil) }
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
