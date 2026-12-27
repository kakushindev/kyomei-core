import Foundation
import Testing
@testable import SoundcoreMac

@MainActor
struct UpdateCheckerTests {
    private let suite = "UpdateCheckerTests.\(UUID().uuidString)"

    private func release(_ tag: String, draft: Bool = false, prerelease: Bool = false) -> Data {
        Data(#"{"tag_name":"\#(tag)","draft":\#(draft),"prerelease":\#(prerelease)}"#.utf8)
    }

    @Test func stableReleasesOnly() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let checker = UpdateChecker(defaults: defaults, currentVersion: "1.9.0")
        checker.automatic = false
        for tag in ["v1.8.99", "v1.9.0"] {
            await checker.check { release(tag) }
            #expect(checker.availableTag == nil)
            #expect(checker.message == localized("Up to date"))
        }
        await checker.check { release("v1.10.0") }
        #expect(checker.availableTag == "v1.10.0")
        #expect(checker.message == nil)
        for data in [release("v2.0.0", draft: true), release("v2.0.0", prerelease: true),
                     release("v2.0.0-rc1"), release("v02.0.0"), release("v2.0.0/../other"), Data()] {
            await checker.check { data }
            #expect(checker.message == localized("Update check failed"))
            #expect(checker.availableTag == "v1.10.0")
        }
        let reopened = UpdateChecker(defaults: defaults, currentVersion: "1.9.0")
        #expect(!reopened.automatic)
        #expect(reopened.availableTag == "v1.10.0")
        #expect(UpdateChecker(defaults: defaults, currentVersion: "1.10.0").availableTag == nil)
    }

    @Test func dailyScheduleSurvivesRestart() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date.now
        let checker = UpdateChecker(defaults: defaults, currentVersion: "1.0.0")
        #expect(checker.automatic)
        #expect(checker.delayUntilNextCheck(now: now) == 0)
        defaults.set(now, forKey: "lastAutomaticUpdateCheck")
        let reopened = UpdateChecker(defaults: defaults, currentVersion: "1.0.0")
        #expect(reopened.delayUntilNextCheck(now: now.addingTimeInterval(86_399)) == 1)
        #expect(reopened.delayUntilNextCheck(now: now.addingTimeInterval(86_400)) == 0)
        #expect(reopened.delayUntilNextCheck(now: now.addingTimeInterval(-1)) == 0)
    }

    @Test func overlappingChecksAndNetworkFailure() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let checker = UpdateChecker(defaults: defaults, currentVersion: "1.0.0")
        await checker.check {
            #expect(checker.isChecking)
            await checker.check {
                Issue.record("Started a second check")
                return Data()
            }
            throw URLError(.notConnectedToInternet)
        }
        #expect(!checker.isChecking)
        #expect(checker.message == localized("Update check failed"))
        await checker.check(manual: false) { throw URLError(.timedOut) }
        #expect(checker.message == nil)
    }
}
