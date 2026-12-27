import Foundation
import Observation
import UserNotifications

@MainActor
@Observable
final class UpdateChecker {
    private let defaults: UserDefaults
    private let currentTag: String?
    @ObservationIgnored private var schedule: Task<Void, Never>?

    private(set) var availableTag: String?
    private(set) var isChecking = false
    private(set) var message: String?
    var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: "automaticUpdateChecks")
            start()
        }
    }

    init(defaults: UserDefaults = .standard,
         currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") {
        self.defaults = defaults
        let installed = "v" + currentVersion
        currentTag = Self.validTag(installed) ? installed : nil
        automatic = defaults.object(forKey: "automaticUpdateChecks") as? Bool ?? true
        if let tag = defaults.string(forKey: "latestReleaseTag"), Self.validTag(tag) {
            availableTag = newerTag(tag)
        }
    }

    func start() {
        schedule?.cancel()
        guard automatic, currentTag != nil else { return }
        schedule = Task {
            while !Task.isCancelled {
                let delay = delayUntilNextCheck()
                if delay > 0 {
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                }
                guard !Task.isCancelled else { return }
                defaults.set(Date.now, forKey: "lastAutomaticUpdateCheck")
                await check(manual: false)
            }
        }
    }

    func delayUntilNextCheck(now: Date = .now) -> TimeInterval {
        guard let last = defaults.object(forKey: "lastAutomaticUpdateCheck") as? Date, last <= now else { return 0 }
        return max(0, 86_400 - now.timeIntervalSince(last))
    }

    func check(manual: Bool = true, fetch: () async throws -> Data = fetchRelease) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        message = nil
        do {
            guard currentTag != nil else { throw URLError(.cannotParseResponse) }
            let data = try await fetch()
            try Task.checkCancellation()
            let tag = try Self.releaseTag(from: data)
            let previous = availableTag
            availableTag = newerTag(tag)
            defaults.set(tag, forKey: "latestReleaseTag")
            if manual && availableTag == nil { message = localized("Up to date") }
            if !manual, availableTag != nil, previous != tag {
                await notify(tag)
            }
        } catch {
            if manual { message = localized("Update check failed") }
        }
    }

    private func newerTag(_ tag: String) -> String? {
        guard let currentTag, tag.compare(currentTag, options: .numeric) == .orderedDescending else { return nil }
        return tag
    }

    private static func validTag(_ tag: String) -> Bool {
        tag.wholeMatch(of: #/v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)/#) != nil
    }

    private static func fetchRelease() async throws -> Data {
        let url = URL(string: "https://api.github.com/repos/kakushindev/kyomei-core/releases/latest")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private static func releaseTag(from data: Data) throws -> String {
        struct Release: Decodable {
            let tag_name: String
            let draft, prerelease: Bool
        }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease, validTag(release.tag_name) else {
            throw URLError(.cannotParseResponse)
        }
        return release.tag_name
    }

    private func notify(_ tag: String) async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized, !Task.isCancelled else { return }
        let content = UNMutableNotificationContent()
        content.title = localized("Kyōmei \(tag) is available")
        content.body = localized("Open the menu bar to view the release on GitHub.")
        try? await center.add(UNNotificationRequest(identifier: "update", content: content, trigger: nil))
    }
}
