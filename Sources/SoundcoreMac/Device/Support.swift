import Foundation
import Observation
import ServiceManagement
import SoundcoreKit
import UserNotifications
import WidgetKit

/// User-named EQ curves, kept locally (the device only stores the active one).
@MainActor
@Observable
final class CustomEqualizerStore {
    struct Profile: Codable, Identifiable, Hashable {
        var id = UUID()
        var name: String
        var bands: [Int16]
    }

    private let key = "customEqualizerProfiles"

    @ObservationIgnored private lazy var storedProfiles: [Profile] = {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Profile].self, from: data)) ?? []
    }()

    private(set) var profiles: [Profile] {
        get {
            access(keyPath: \.profiles)
            return storedProfiles
        }
        set {
            withMutation(keyPath: \.profiles) { storedProfiles = newValue }
        }
    }

    func save(name: String, bands: [Int16]) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        if let i = profiles.firstIndex(where: { $0.name == trimmed }) {
            profiles[i].bands = bands
        } else {
            profiles.append(Profile(name: trimmed, bands: bands))
        }
        persist()
    }

    func delete(_ profile: Profile) {
        profiles.removeAll { $0.id == profile.id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// A charging cycle or a reading above the threshold rearms each earbud.
@MainActor
final class BatteryMonitor {
    private var warned: Set<String> = []
    private var authorized = false
    static let thresholds = [10, 20, 30, 40, 50]
    static let thresholdKey = "lowBatteryThreshold"
    var threshold: Int {
        let value = UserDefaults.standard.integer(forKey: Self.thresholdKey)
        return Self.thresholds.contains(value) ? value : 20
    }

    static let enabledKey = "lowBatteryNotifications"
    private var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    func update(state: DeviceState, deviceName: String, deviceKey: String = "") {
        let threshold = self.threshold
        if warned.isEmpty, state.left.percent > threshold, (state.right?.percent ?? 100) > threshold { return }
        if let right = state.right {
            check("\(deviceKey):left", state.left, threshold: threshold, deviceName: deviceName, part: "Left earbud")
            check("\(deviceKey):right", right, threshold: threshold, deviceName: deviceName, part: "Right earbud")
        } else {
            check("\(deviceKey):main", state.left, threshold: threshold, deviceName: deviceName, part: "Battery")
        }
    }

    private func check(_ key: String, _ battery: Battery, threshold: Int, deviceName: String, part: String) {
        if battery.isCharging || battery.percent > threshold {
            warned.remove(key)
            return
        }
        guard isEnabled, !warned.contains(key) else { return }
        warned.insert(key)
        Task { await post(title: "\(deviceName) battery low", body: "\(part) is at \(battery.percent)%.") }
    }

    private func post(title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        if !authorized {
            authorized = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }
        guard authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

/// Writes the widget snapshot when it changes and asks WidgetKit to reload, at most every few
/// seconds so slider drags do not burn the reload budget.
@MainActor
final class WidgetBridge {
    private static let io = DispatchQueue(label: "dev.kakushin.kyomei.widget-io", qos: .utility)
    private var last: WidgetSnapshot?
    private var saving: WidgetSnapshot?
    private var pending: WidgetSnapshot?
    private var debounceTask: Task<Void, Never>?

    func publish(state: DeviceState?, profile: DeviceProfile?, name: String, equalizerName: String?) {
        func level(_ b: Battery?) -> WidgetSnapshot.Level? { b.map { .init(percent: $0.percent, isCharging: $0.isCharging) } }
        var snapshot = WidgetSnapshot(
            deviceName: name, isConnected: state != nil, isHeadphones: state?.model.isHeadphones ?? false,
            left: level(state?.left), right: level(state?.right), caseLevel: level(state?.caseBattery),
            ambientMode: state?.soundModes?.ambient.rawValue,
            availableModes: profile?.soundModes?.ambientModeRawValues ?? [],
            equalizerName: equalizerName, updated: .distantPast)
        if state == nil, let previous = pending ?? saving ?? last {
            // Keep the last known levels so the widget can show them greyed out.
            snapshot = WidgetSnapshot(deviceName: previous.deviceName, isConnected: false, isHeadphones: previous.isHeadphones,
                                      left: previous.left, right: previous.right, caseLevel: previous.caseLevel, ambientMode: nil,
                                      availableModes: [], equalizerName: previous.equalizerName, updated: .distantPast)
        }
        if let pending, snapshot.contentEquals(pending) { return }

        debounceTask?.cancel()
        debounceTask = nil
        pending = nil
        if let current = saving ?? last, snapshot.contentEquals(current) { return }

        pending = snapshot
        debounceTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(1.5))) != nil, let self else { return }
            debounceTask = nil
            await savePending()
        }
    }

    private func savePending() async {
        guard saving == nil else { return }
        while debounceTask == nil, let snapshot = pending {
            pending = nil
            if let last, snapshot.contentEquals(last) { continue }
            saving = snapshot
            let committed: WidgetSnapshot? = await withCheckedContinuation { continuation in
                Self.io.async {
                    var snapshot = snapshot
                    snapshot.updated = .now
                    do {
                        try snapshot.save()
                        continuation.resume(returning: snapshot)
                    } catch {
                        continuation.resume(returning: nil)
                    }
                }
            }
            saving = nil
            if let committed {
                last = committed
                WidgetCenter.shared.reloadTimelines(ofKind: "SoundcoreBattery")
            }
        }
    }

    /// Drains any pending debounced snapshot synchronously before app termination.
    func flushSync() {
        debounceTask?.cancel()
        debounceTask = nil
        let snapshot = pending
        pending = nil
        Self.io.sync {
            guard var snapshot else { return }
            snapshot.updated = .now
            try? snapshot.save()
        }
        if let snapshot {
            last = snapshot
            WidgetCenter.shared.reloadTimelines(ofKind: "SoundcoreBattery")
        }
    }
}

enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

/// Copies preferences (saved EQ profiles, preferred device, model overrides, app options) from
/// the pre-rebrand bundle identifier the first time Kyōmei launches. Existing keys win.
enum SettingsMigration {
    private static let doneKey = "migratedFromLegacyBundle"

    static func runOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        if let legacy = defaults.persistentDomain(forName: Brand.legacyBundleIdentifier) {
            for (key, value) in legacy where defaults.object(forKey: key) == nil && !key.hasPrefix("NS") {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: doneKey)
    }
}
