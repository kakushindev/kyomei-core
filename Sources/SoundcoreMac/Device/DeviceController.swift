import AppKit
import Foundation
import IOBluetooth
import Observation
import SoundcoreKit

enum ConnectionStatus: Equatable {
    case idle
    case bluetoothOff
    case noDevice
    case connecting(String)
    case connected
    case unsupported(name: String)
    case failed(String)
}

/// A sound mode picked in the widget while the headphones were still connecting. It covers a
/// launch and handshake, but must not surprise the user on a much later connection.
struct QueuedAmbientMode {
    static let lifetime: Duration = .seconds(30)
    let mode: AmbientSoundMode
    var requestedAt = ContinuousClock.now

    func isCurrent(at now: ContinuousClock.Instant = .now) -> Bool {
        requestedAt.duration(to: now) < Self.lifetime
    }
}

/// Owns the connection to the headphones and exposes their state to SwiftUI. Setters update the
/// state optimistically, send the model's packets and resynchronise from the device on failure.
@MainActor
@Observable
final class DeviceController: NSObject {
    private(set) var status: ConnectionStatus = .idle
    private(set) var state: DeviceState?
    private(set) var profile: DeviceProfile?
    private(set) var endpoint: SoundcoreEndpoint?
    private(set) var pairedDevices: [PairedDevice] = []
    private(set) var dualConnectionDevices: [DualConnectionDevice] = []
    private(set) var isLoadingDualConnections = false
    private(set) var menuBatteryPercent: Int? = nil
    private(set) var batterySummary: String = ""
    private(set) var menuIsHeadphones = false
    private(set) var menuAmbientMode: AmbientSoundMode? = nil
    private(set) var hasSpatialAudio = false
    private(set) var hasState = false
    private(set) var hasSoundModes = false
    var lastError: String?

    var preferredAddress: String? {
        didSet { UserDefaults.standard.set(preferredAddress, forKey: "preferredAddress") }
    }

    let customProfiles = CustomEqualizerStore()
    let batteryMonitor = BatteryMonitor()
    @ObservationIgnored private let widget = WidgetBridge()

    @ObservationIgnored private var connection: RFCOMMConnection?
    @ObservationIgnored private var connectNotification: IOBluetoothUserNotification?
    @ObservationIgnored private var disconnectNotification: IOBluetoothUserNotification?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var unsupportedAddress: String?
    @ObservationIgnored private var refreshTimer: Timer?
    @ObservationIgnored private var lastPairedRefresh: ContinuousClock.Instant?
    @ObservationIgnored private var attemptID: UInt64 = 0
    @ObservationIgnored private var activeConnectionID: UInt64 = 0
    @ObservationIgnored private var editGeneration: UInt64 = 0
    @ObservationIgnored private var retryDelay: Double = 5
    @ObservationIgnored private var isSleeping = false
    @ObservationIgnored private var pendingDeviceRescan = false
    @ObservationIgnored private var pendingAmbientMode: QueuedAmbientMode?
    @ObservationIgnored private var pendingEqualizer: (UInt16, [Int16])?
    @ObservationIgnored private var equalizerInFlight = false
    @ObservationIgnored private var isPreview = false

    override init() {
        preferredAddress = UserDefaults.standard.string(forKey: "preferredAddress")
        #if DEBUG
        isPreview = ProcessInfo.processInfo.environment["SOUNDCORE_SNAPSHOT"] != nil
        #endif
        super.init()
    }

    var deviceName: String { endpoint?.name ?? state?.model.displayName ?? "Soundcore" }

    #if DEBUG
    /// Populates the controller without Bluetooth, for offscreen snapshot rendering.
    func loadPreview(state: DeviceState, endpoint: SoundcoreEndpoint,
                     disconnectNotification: IOBluetoothUserNotification? = nil) {
        isPreview = true
        self.disconnectNotification = disconnectNotification
        self.profile = DeviceProfile.profile(for: state.model)
        self.endpoint = endpoint
        commitState(state)
        pairedDevices = [PairedDevice(address: endpoint.address, name: endpoint.name, isConnected: true, endpoint: endpoint),
                         PairedDevice(address: "00-00-00-00-00-01", name: "soundcore R60i NC", isConnected: false, endpoint: nil),
                         PairedDevice(address: "ac-12-2f-00-11-22", name: "soundcore Liberty 4 NC", isConnected: false, endpoint: nil)]
        status = .connected
    }
    #endif

    // MARK: - Lifecycle

    func start() {
        guard observers.isEmpty else { return }
        registerForConnections()
        let notifications = NSWorkspace.shared.notificationCenter
        let sleep = notifications.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareForSleep() }
        }
        let wake = notifications.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isSleeping = false
                self?.startRefreshTimer()
                self?.scheduleReconnect(after: 1.5)
            }
        }
        observers = [sleep, wake]
        startRefreshTimer()
        scheduleReconnect(after: 0)
    }

    func connect(to address: String? = nil) {
        retryDelay = 5
        if let address, address != preferredAddress {
            preferredAddress = address
        }
        if case .connecting = status {
            teardown()
        } else if let address, address != endpoint?.address {
            teardown()
        }
        scheduleReconnect(after: 0, explicit: address != nil)
    }

    func disconnect() {
        pendingDeviceRescan = false
        cancelConnectAttempt()
        teardown()
        status = .idle
        publishWidget()
    }

    func flushWidgetOnTerminate() {
        widget.flushSync()
    }

    func reloadPairedDevices(force: Bool = false) {
        guard !isPreview else { return }
        if !force, let lastPairedRefresh, lastPairedRefresh.duration(to: .now) < .seconds(3) { return }
        let fresh = DeviceDiscovery.pairedDevices()
        lastPairedRefresh = .now
        if fresh != pairedDevices { pairedDevices = fresh }
    }

    private func connectNow(explicit: Bool, attempt myAttempt: UInt64) async {
        defer {
            if status == .connected {
                pendingDeviceRescan = false
            } else if attemptID == myAttempt, !isSleeping, pendingDeviceRescan {
                pendingDeviceRescan = false
                scheduleReconnect(after: 1)
            }
        }
        guard !Task.isCancelled, !isPreview else { return }
        guard IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON else {
            teardown()
            status = .bluetoothOff
            publishWidget()
            return
        }
        reloadPairedDevices(force: true)

        // The preferred device if it is connected (or the user just picked it), else any connected one.
        let candidate = pairedDevices.first { $0.address == preferredAddress && ($0.isConnected || explicit) }
            ?? pairedDevices.first { $0.isConnected }
        guard let candidate, let device = IOBluetoothDevice(addressString: candidate.address) else {
            teardown()
            status = .noDevice
            publishWidget()
            return
        }
        if status == .connected, connection?.isOpen == true, endpoint?.address == candidate.address { return }
        teardown()
        status = .connecting(candidate.name)

        if !device.isConnected() {
            // Page the device; SDP and RFCOMM need a baseband link.
            let opened = await BasebandConnector.open(device)
            guard attemptID == myAttempt, !Task.isCancelled else { return }
            guard opened || device.isConnected() else {
                connectionFailed(localized("\(candidate.name) is not in range."), retry: false)
                return
            }
        }
        let connectionID = activeConnectionID
        func handshake(_ target: SoundcoreEndpoint) async throws -> (RFCOMMConnection, DeviceProfile, DeviceState)? {
            let conn = RFCOMMConnection(device: device, channelID: target.channelID)
            connection = conn
            try await conn.open()
            try Task.checkCancellation()
            let response = try await conn.request(Commands.requestState())
            guard conn.isOpen else { throw TransportError.notOpen }
            guard let (profile, state) = resolveProfile(for: target, body: response.body) else { return nil }
            return (conn, profile, state)
        }

        do {
            let known = candidate.isConnected ? candidate.endpoint : DeviceDiscovery.endpoint(fromCachedRecordsOf: device)
            var resolvedEndpoint = known ?? DeviceDiscovery.cachedEndpoint(for: device)
            var session: (RFCOMMConnection, DeviceProfile, DeviceState)?
            if let cached = resolvedEndpoint {
                // A stale channel can open successfully but fail to return a usable state.
                session = try? await handshake(cached)
                guard attemptID == myAttempt, activeConnectionID == connectionID, !Task.isCancelled else { return }
                if session == nil {
                    connection?.close()
                    connection = nil
                    DeviceDiscovery.invalidateCachedEndpoint(address: cached.address)
                    resolvedEndpoint = nil
                }
            }
            if resolvedEndpoint == nil {
                resolvedEndpoint = await DeviceDiscovery.endpoint(for: device)
            }
            guard attemptID == myAttempt, activeConnectionID == connectionID, !Task.isCancelled else { return }
            guard let target = resolvedEndpoint else {
                if device.isConnected() {
                    unsupportedAddress = candidate.address
                    status = .unsupported(name: candidate.name)
                    publishWidget()
                } else {
                    connectionFailed(localized("\(candidate.name) is not in range."), retry: false)
                }
                return
            }

            if session == nil { session = try await handshake(target) }
            guard attemptID == myAttempt, activeConnectionID == connectionID, !Task.isCancelled else { return }
            endpoint = target
            guard let (conn, profile, state) = session else {
                teardown()
                unsupportedAddress = target.address
                status = .unsupported(name: target.name)
                publishWidget()
                return
            }
            if let index = pairedDevices.firstIndex(where: { $0.address == target.address }) {
                let resolved = PairedDevice(address: target.address, name: candidate.name, isConnected: device.isConnected(), endpoint: target)
                if pairedDevices[index] != resolved { pairedDevices[index] = resolved }
            }
            conn.onPacket = { [weak self] packet in
                guard let self, activeConnectionID == connectionID else { return }
                handle(packet)
            }
            conn.onClose = { [weak self] in
                guard let self, activeConnectionID == connectionID else { return }
                connectionClosed()
            }
            guard !Task.isCancelled else { return }
            self.profile = profile
            commitState(state)
            status = .connected
            DeviceDiscovery.saveCachedEndpoint(target)
            retryDelay = 5
            lastError = nil
            disconnectNotification = device.register(
                forDisconnectNotification: self, selector: #selector(deviceDidDisconnect(_:device:)))
            applyPendingAmbientMode()
            batteryMonitor.update(state: state, deviceName: target.name, deviceKey: target.address)
            publishWidget()
            if profile.requestsLdac { fetchInitialLdac(on: conn, connectionID: connectionID) }
        } catch {
            guard attemptID == myAttempt, !Task.isCancelled else { return }
            connectionFailed(error.localizedDescription, retry: device.isConnected())
        }
    }

    private func fetchInitialLdac(on connection: RFCOMMConnection, connectionID: UInt64) {
        let initialValue = state?.flagValues[.ldac]
        Task { [weak self] in
            guard self?.activeConnectionID == connectionID,
                  let on = (try? await connection.request(Commands.requestLdacState()))?.body.first,
                  let self, activeConnectionID == connectionID, var state,
                  state.flagValues[.ldac] == initialValue, state.flagValues[.ldac] != (on != 0) else { return }
            state.flagValues[.ldac] = on != 0
            commitState(state)
        }
    }

    /// Override > name/UUID guess > trying every known layout.
    private func resolveProfile(for endpoint: SoundcoreEndpoint, body: [UInt8]) -> (DeviceProfile, DeviceState)? {
        let hint = modelOverride(for: endpoint.address) ?? DeviceModel.guess(name: endpoint.name, serviceCode: endpoint.modelCode)
        return DeviceProfile.detectAndParse(stateBody: body, preferred: hint)
    }

    func modelOverride(for address: String) -> DeviceModel? {
        UserDefaults.standard.string(forKey: "model.\(address)").flatMap(DeviceModel.init(rawValue:))
    }

    func setModelOverride(_ model: DeviceModel?) {
        guard let address = endpoint?.address ?? preferredAddress else { return }
        UserDefaults.standard.set(model?.rawValue, forKey: "model.\(address)")
        teardown()
        connect(to: address)
    }

    private func teardown() {
        activeConnectionID &+= 1
        isRefreshing = false
        disconnectNotification?.unregister()
        disconnectNotification = nil
        connection?.onPacket = nil
        connection?.onClose = nil
        connection?.close()
        connection = nil
        commitState(nil)
        profile = nil
        dualConnectionDevices = []
        isLoadingDualConnections = false
        pendingEqualizer = nil
        equalizerInFlight = false
    }

    private func connectionClosed() {
        let wasConnecting = if case .connecting = status { true } else { false }
        teardown()
        status = .noDevice
        publishWidget()
        if wasConnecting {
            scheduleRetry()
        } else {
            scheduleReconnect(after: 2)
        }
    }

    private func connectionFailed(_ message: String, retry: Bool) {
        teardown()
        status = .failed(message)
        publishWidget()
        if retry { scheduleRetry() }
    }

    private func scheduleRetry() {
        let delay = retryDelay
        retryDelay = min(delay * 2, 30)
        scheduleReconnect(after: delay)
    }

    private func cancelConnectAttempt() {
        attemptID &+= 1
        connectTask?.cancel()
        connectTask = nil
    }

    private func scheduleReconnect(after seconds: Double, explicit: Bool = false) {
        guard !isSleeping else { return }
        cancelConnectAttempt()
        let myAttempt = attemptID
        connectTask = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard let self, attemptID == myAttempt else { return }
            if !Task.isCancelled { await connectNow(explicit: explicit, attempt: myAttempt) }
            if attemptID == myAttempt { connectTask = nil }
        }
    }

    /// Runs whether or not headphones are connected: it resynchronises a live session and is the
    /// fallback when a connect notification or a Bluetooth power change was missed.
    private func startRefreshTimer() {
        guard refreshTimer == nil, !isSleeping else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 30
        refreshTimer = timer
    }

    private func poll() {
        guard !isSleeping else { return }
        if connectNotification == nil { registerForConnections() }
        switch status {
        case .connected:
            refresh()
        case .idle, .connecting:
            break
        case .unsupported:
            // Keep the model picker on screen while that device is still there.
            if let unsupportedAddress, IOBluetoothDevice(addressString: unsupportedAddress)?.isConnected() == true { return }
            if connectTask == nil { scheduleReconnect(after: 0) }
        case .bluetoothOff, .noDevice, .failed:
            if connectTask == nil { scheduleReconnect(after: 0) }
        }
    }

    private func registerForConnections() {
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self, selector: #selector(deviceDidConnect(_:device:)))
    }

    private func stopRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func prepareForSleep() {
        isSleeping = true
        stopRefreshTimer()
        cancelConnectAttempt()
        if case .connecting = status {
            teardown()
            status = .noDevice
            publishWidget()
        }
    }

    // IOBluetooth can enter these selectors off-main. Queue both in delivery order.
    @objc nonisolated private func deviceDidConnect(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard let address = device.addressString else { return }
        DispatchQueue.main.async { [weak self] in self?.deviceConnected(address) }
    }

    private func deviceConnected(_ address: String) {
        guard !isSleeping, let device = IOBluetoothDevice(addressString: address),
              DeviceDiscovery.isSoundcoreCandidate(device) else { return }
        if status == .connected {
            reloadPairedDevices(force: true)
            return
        }
        if connectTask == nil {
            scheduleReconnect(after: 0.4)
        } else {
            pendingDeviceRescan = true
        }
    }

    @objc nonisolated private func deviceDidDisconnect(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard let address = device.addressString else { return }
        let registration = ObjectIdentifier(notification)
        DispatchQueue.main.async { [weak self] in
            // A newer session may already be using the same address.
            guard let self, let current = self.disconnectNotification,
                  ObjectIdentifier(current) == registration, address == self.endpoint?.address else { return }
            self.teardown()
            self.status = .noDevice
            self.publishWidget()
            // Another Soundcore device may still be connected.
            self.scheduleReconnect(after: 1)
        }
    }

    // MARK: - Inbound

    @discardableResult
    private func commitState(_ newState: DeviceState?) -> Bool {
        guard newState != state else { return false }
        if newState?.left != state?.left || newState?.right != state?.right {
            let summary = if let newState, let right = newState.right {
                localized("L \(newState.left.percent)%  ·  R \(right.percent)%")
            } else if let newState {
                "\(newState.left.percent)%"
            } else {
                ""
            }
            if batterySummary != summary { batterySummary = summary }
        }
        state = newState

        let percent = newState?.lowestPercent
        let isHeadphones = newState?.model.isHeadphones ?? false
        let ambientMode = newState?.soundModes?.ambient
        let spatial = newState?.spatialAudio != nil
        let present = newState != nil
        let soundModes = newState?.soundModes != nil
        if menuBatteryPercent != percent { menuBatteryPercent = percent }
        if menuIsHeadphones != isHeadphones { menuIsHeadphones = isHeadphones }
        if menuAmbientMode != ambientMode { menuAmbientMode = ambientMode }
        if hasSpatialAudio != spatial { hasSpatialAudio = spatial }
        if hasState != present { hasState = present }
        if hasSoundModes != soundModes { hasSoundModes = soundModes }
        return true
    }

    private func handle(_ packet: Packet) {
        guard var s = state, let profile else { return }
        if s.apply(packet, profile: profile), commitState(s) {
            checkBattery()
            publishWidget()
        }
    }

    func checkBattery() {
        guard let state, status == .connected else { return }
        if isPreview { return }
        batteryMonitor.update(state: state, deviceName: deviceName, deviceKey: endpoint?.address ?? "")
    }

    func refresh() {
        guard let connection, let profile, status == .connected else {
            if status != .connected { connect() }
            return
        }
        guard !isRefreshing else { return }
        isRefreshing = true
        let connectionID = activeConnectionID
        Task {
            defer {
                if activeConnectionID == connectionID { isRefreshing = false }
            }
            while activeConnectionID == connectionID {
                let generation = editGeneration
                guard let response = try? await connection.request(Commands.requestState()),
                      activeConnectionID == connectionID else { return }
                guard editGeneration == generation else {
                    // An edit overtook this response. Let it settle, then read the state again.
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
                guard var fresh = try? profile.parse(response.body) else { return }
                if profile.requestsLdac { fresh.flagValues[.ldac] = state?.flagValues[.ldac] }
                guard commitState(fresh) else { return }
                checkBattery()
                publishWidget()
                return
            }
        }
    }

    private func publishWidget() {
        guard !isPreview else { return }
        widget.publish(state: status == .connected ? state : nil, profile: profile, name: deviceName,
                       equalizer: state.flatMap(equalizerLabel))
    }

    func equalizerName(_ s: DeviceState) -> String? {
        guard let label = equalizerLabel(s) else { return nil }
        return label.isKey ? localized.name(label.name) : label.name
    }

    private func equalizerLabel(_ s: DeviceState) -> (name: String, isKey: Bool)? {
        guard let eq = s.equalizer else { return nil }
        if eq.isCustom {
            if let profile = customProfiles.profiles.first(where: { eq.visibleEquals($0.bands) }) {
                return (profile.name, false)
            }
            return ("Custom", true)
        }
        return (profile?.equalizer?.presets.first { $0.id == eq.presetID }?.name ?? "Preset", true)
    }

    // MARK: - Sending

    /// Applies `mutate` immediately and sends `packets` in order.
    private func send(_ packets: [Packet], refreshAfter: Bool = false, _ mutate: (inout DeviceState) -> Void) {
        guard var s = state, let connection, !packets.isEmpty else { return }
        mutate(&s)
        editGeneration &+= 1
        commitState(s)
        publishWidget()
        let connectionID = activeConnectionID
        Task {
            do {
                try await connection.requestBatch(packets)
                guard activeConnectionID == connectionID else { return }
                if refreshAfter { refresh() }
            } catch {
                guard activeConnectionID == connectionID else { return }
                lastError = error.localizedDescription
                refresh()
            }
        }
    }

    // MARK: Sound modes

    func updateSoundModes(_ change: (inout SoundModes) -> Void) {
        guard let current = state?.soundModes, let spec = profile?.soundModes else { return }
        var target = current
        change(&target)
        guard target != current else { return }
        send(spec.packets(from: current, to: target)) { $0.soundModes = target }
    }

    func setAmbient(_ mode: AmbientSoundMode) { updateSoundModes { $0.ambient = mode } }

    func setAmbientOrQueue(_ mode: AmbientSoundMode) {
        pendingAmbientMode = QueuedAmbientMode(mode: mode)
        applyPendingAmbientMode()
    }

    private func applyPendingAmbientMode() {
        guard status == .connected, let state, let queued = pendingAmbientMode else { return }
        pendingAmbientMode = nil
        if state.soundModes != nil, queued.isCurrent() { setAmbient(queued.mode) }
    }

    func cycleAmbient() {
        guard let current = state?.soundModes?.ambient, let modes = profile?.soundModes?.ambientModes,
              let i = modes.firstIndex(of: current) else { return }
        setAmbient(modes[(i + 1) % modes.count])
    }

    func setSoundModeCycle(_ cycle: AmbientSoundModeCycle) {
        guard cycle.byte != 0 else { return }
        send([Commands.soundModeCycle(cycle)]) { $0.soundModeCycle = cycle }
    }

    // MARK: Equalizer

    func selectPreset(_ preset: EqualizerPreset) {
        guard let spec = profile?.equalizer else { return }
        applyEqualizer(presetID: preset.id, bands: spec.bands(for: preset))
    }

    func setCustomBands(_ visible: [Int16]) {
        guard let spec = profile?.equalizer, let id = spec.customPresetID else { return }
        applyEqualizer(presetID: id, bands: spec.customBands(visible))
    }

    /// Coalesces rapid slider updates: at most one EQ packet in flight, latest value wins.
    private func applyEqualizer(presetID: UInt16, bands: [Int16]) {
        guard var s = state, var eq = s.equalizer, let spec = profile?.equalizer else { return }
        guard !spec.requiresBothEarbuds || s.tws?.isConnected != false else { return }
        eq.presetID = presetID
        eq.setBands(bands, channels: spec.channels)
        guard s.equalizer != eq || s.spatialAudio?.isEnabled == true else { return }
        let previousName = equalizerName(s)
        let spatialWasEnabled = s.spatialAudio?.isEnabled
        s.equalizer = eq
        s.spatialAudio?.isEnabled = false
        editGeneration &+= 1
        commitState(s)
        pendingEqualizer = (presetID, bands)
        if spatialWasEnabled != s.spatialAudio?.isEnabled || previousName != equalizerName(s) {
            publishWidget()
        }
        pumpEqualizer()
    }

    private func pumpEqualizer() {
        guard !equalizerInFlight, let (presetID, bands) = pendingEqualizer, let connection,
              let spec = profile?.equalizer, let eq = state?.equalizer else { return }
        pendingEqualizer = nil
        equalizerInFlight = true
        let connectionID = activeConnectionID
        Task {
            guard activeConnectionID == connectionID else { return }
            do {
                try await connection.request(spec.packet(presetID: presetID, bands: bands, state: eq))
            } catch {
                guard activeConnectionID == connectionID else { return }
                lastError = error.localizedDescription
                if pendingEqualizer == nil { refresh() }
            }
            guard activeConnectionID == connectionID else { return }
            equalizerInFlight = false
            pumpEqualizer()
        }
    }

    // MARK: Spatial audio (R60i NC)

    func setSpatialAudio(enabled: Bool) {
        guard let s = state, var spatial = s.spatialAudio, let spec = profile?.equalizer, let eq = s.equalizer else { return }
        if enabled {
            spatial.isEnabled = true
            send([Commands.spatialAudio(spatial)]) { $0.spatialAudio = spatial }
        } else {
            // The Soundcore app turns spatial audio off by re-sending the equalizer.
            var bands = eq.primary
            if bands.count >= 10 {
                bands[8] = 0
                bands[9] = Volume.min
            }
            send([spec.packet(presetID: eq.presetID, bands: bands, state: eq)]) { $0.spatialAudio?.isEnabled = false }
        }
    }

    func setSpatialMode(_ mode: SpatialAudioMode) {
        guard var spatial = state?.spatialAudio, spatial.isEnabled else { return }
        spatial.mode = mode
        send([Commands.spatialAudio(spatial)]) { $0.spatialAudio = spatial }
    }

    // MARK: Buttons

    func buttonAction(_ key: ButtonKey) -> ButtonAction? {
        guard let s = state, let spec = profile?.buttons, let buttons = s.buttons else { return nil }
        return buttons.action(key, spec: spec, tws: s.tws ?? TwsStatus())
    }

    func setButton(_ key: ButtonKey, action: ButtonAction?) {
        guard let s = state, let spec = profile?.buttons, let buttons = s.buttons else { return }
        let next = buttons.setting(key, to: action, spec: spec, tws: s.tws ?? TwsStatus())
        send(buttons.packets(to: next, spec: spec)) { $0.buttons = next }
    }

    func setBassUpButton(_ on: Bool) {
        send([Commands.bassUpButton(on)]) { $0.bassUpButton = on }
    }

    func resetButtons() {
        send([Packet(Commands.resetButtons)], refreshAfter: true) { _ in }
    }

    // MARK: Device settings

    func setFlag(_ flag: DeviceFlag, _ on: Bool) {
        guard let command = profile?.flagCommands[flag] else { return }
        send([Commands.flag(command, on)], refreshAfter: flag == .ldac) { $0.flagValues[flag] = on }
    }

    func setDualConnections(_ on: Bool) {
        send([Commands.flag(Commands.setDualConnections, on)], refreshAfter: true) { $0.dualConnections = on }
        if !on { dualConnectionDevices = [] }
    }

    func setAutoPowerOff(_ value: AutoPowerOff) {
        send([Commands.autoPowerOff(value)]) { $0.autoPowerOff = value }
    }

    func setLimitHighVolume(enabled: Bool, dbLimit: UInt8) {
        guard var v = state?.limitHighVolume else { return }
        v.isEnabled = enabled
        v.dbLimit = dbLimit
        send([Commands.limitHighVolume(v)]) { $0.limitHighVolume = v }
    }

    func setLimitHighVolumeRefreshRate(_ rate: DecibelRefreshRate) {
        send([Commands.limitHighVolumeRefreshRate(rate)]) { $0.limitHighVolume?.refreshRate = rate }
    }

    // MARK: Multipoint

    func refreshDualConnections() {
        guard let connection, status == .connected, state?.dualConnections == true, !isLoadingDualConnections else { return }
        let connectionID = activeConnectionID
        isLoadingDualConnections = true
        Task {
            guard activeConnectionID == connectionID else { return }
            defer {
                if activeConnectionID == connectionID { isLoadingDualConnections = false }
            }
            do {
                let pages = try await connection.requestMany(Commands.requestDualConnectionDevices()) { packet in
                    packet.body.count >= 2 && packet.body[1] >= packet.body[0]
                }
                guard activeConnectionID == connectionID, state?.dualConnections != false else { return }
                dualConnectionDevices = pages.compactMap { DualConnectionDevice.parsePage($0.body)?.devices }.flatMap { $0 }
            } catch {
                guard activeConnectionID == connectionID else { return }
                lastError = error.localizedDescription
            }
        }
    }

    func setDualConnection(_ device: DualConnectionDevice, connected: Bool) {
        guard let connection else { return }
        let connectionID = activeConnectionID
        Task {
            guard activeConnectionID == connectionID else { return }
            do {
                try await connection.request(Commands.dualConnection(connect: connected, mac: device.macAddress))
                guard activeConnectionID == connectionID else { return }
                try await Task.sleep(for: .seconds(2))
                guard activeConnectionID == connectionID, state?.dualConnections != false else { return }
                refreshDualConnections()
            } catch {
                guard activeConnectionID == connectionID else { return }
                lastError = error.localizedDescription
            }
        }
    }
}
