import Foundation
import SoundcoreKit
import Testing

@Test(arguments: ["SoundcoreMac", "SoundcoreWidget"])
func localizationCoverage(target: String) throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/\(target)")
    func table(_ language: String, _ name: String) throws -> [String: String] {
        let data = try Data(contentsOf: root.appending(path: "Resources/\(language).lproj/\(name).strings"))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }
    func formats(_ value: String) -> [String] {
        value.matches(of: #/%(?:\d+\$)?(@|lld|%)/#).map { String($0.1) }.sorted()
    }
    for name in ["Localizable", "InfoPlist"] {
        let en = try table("en", name)
        let ko = try table("ko", name)
        #expect(en.keys == ko.keys)
        for (key, value) in en {
            let translation = try #require(ko[key])
            #expect(!translation.isEmpty && formats(value) == formats(translation), "\(key)")
        }
    }

    let strings = try table("ko", "Localizable")
    var keys: Set<String> = ["Custom", "Preset"]
    let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    for case let file as URL in files where file.pathExtension == "swift" {
        let code = try String(contentsOf: file, encoding: .utf8)
        for match in code.matches(of: #/localized\("([^"\\]+)"\)/#) { keys.insert(String(match.1)) }
    }
    for model in DeviceModel.allCases {
        let profile = DeviceProfile.profile(for: model)
        keys.formUnion(profile.equalizer?.presets.map(\.name) ?? [])
        if target == "SoundcoreMac", let modes = profile.soundModes {
            for case let .named(names)? in [modes.manualLevel, modes.adaptiveLevel] {
                keys.formUnion(names.map { "strength.\($0.1)" })
            }
        }
    }
    #expect(keys.subtracting(strings.keys).isEmpty)
    #expect(strings["ANC"] == "노이즈 캔슬링")
    #expect(strings["Aware"] == "주변음 허용")
    #expect(strings["Off"] == "일반")
}

@Test func widgetPreservesProfileNames() throws {
    var sample = WidgetSnapshot.placeholder
    #expect(sample.equalizerNameIsKey == true)
    for flag: Bool? in [false, nil] {
        sample.equalizerNameIsKey = flag
        let data = try JSONEncoder().encode(sample)
        #expect(try JSONDecoder().decode(WidgetSnapshot.self, from: data) == sample)
    }
}
