import Testing
@testable import SoundcoreKit

/// Raw `01 01` response captured from a real soundcore R60i NC (D1202C, firmware 03.89). The
/// serial number (which embeds the Bluetooth address) is zeroed and the checksum recomputed.
let capturedR60iState: [UInt8] = hex("""
    09 ff 00 00 01 01 01 a2 00 01 01 09 09 00 00 30 33 2e 38 39 30 33 2e 38 39 31 32 30 32 30 30 30 30 30 30 30 30 30 30 30
    30 30 33 2e 38 39 03 01 00 a0 82 8c 8c a0 a0 a0 8c 78 00 ff ff ff ff ff ff ff ff ff ff ff 00 ff ff ff ff ff ff ff ff ff
    00 ff ff ff ff ff ff ff ff ff 00 00 00 00 00 00 ff ff ff ff ff ff ff ff ff 00 ff ff ff ff ff ff ff ff ff 00 00 00 0a ff
    ff 63 66 ff ff 44 44 33 01 50 00 00 00 00 00 00 31 01 01 00 01 01 02 00 5a 00 00 00 01 00 00 00 00 00 00 00 ff ff ff ff
    ff 27
    """)

func hex(_ s: String) -> [UInt8] {
    s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map { UInt8($0, radix: 16)! }
}

// MARK: - Framing

@Test func requestStateFrame() {
    #expect(Commands.requestState().encoded() == [0x08, 0xEE, 0x00, 0x00, 0x00, 0x01, 0x01, 0x0A, 0x00, 0x02])
}

@Test func parserReassemblesSplitAndNoisyStream() {
    var parser = PacketStreamParser()
    let frame = capturedR60iState
    #expect(parser.feed([0x00, 0x13] + Array(frame[0..<40])).isEmpty)
    let packets = parser.feed(Array(frame[40...]) + Packet(Commands.batteryLevelUpdate, [5, 6]).encoded(.inbound))
    #expect(packets.count == 2)
    #expect(packets[0].command == Commands.state)
    #expect(packets[1].body == [5, 6])
}

@Test func parserSkipsCorruptFrame() {
    var parser = PacketStreamParser()
    var bad = Packet(Commands.batteryLevelUpdate, [1, 2]).encoded(.inbound)
    bad[bad.count - 1] &+= 1
    let good = Packet(Commands.batteryLevelUpdate, [3, 4]).encoded(.inbound)
    #expect(parser.feed(bad + good) == [Packet(Commands.batteryLevelUpdate, [3, 4])])
}

// MARK: - OpenSCQ30 style descriptions

/// Renders a state value the way OpenSCQ30's settings API names it, so fixture expectations can be
/// compared directly. Returns nil for settings this app does not model.
func describe(_ id: String, _ s: DeviceState, _ p: DeviceProfile) -> String? {
    func flag(_ f: DeviceFlag) -> String? { s.flags[f].map { "\($0)" } }
    func battery(_ b: Battery?) -> String? { b.map { "\($0.level)/\($0.scale.max)" } }
    func press(_ side: ButtonSide, _ kind: PressKind) -> String? {
        guard let spec = p.buttons, let state = s.buttons, let tws = s.tws else { return nil }
        guard let a = state.action(ButtonKey(side, kind), spec: spec, tws: tws) else { return "None" }
        return actionName(a)
    }
    let m = s.soundModes
    switch id {
    case "BatteryLevelLeft": return battery(s.left)
    case "BatteryLevelRight": return battery(s.right)
    case "BatteryLevel": return "\(s.left.level)"
    case "CaseBatteryLevel": return battery(s.caseBattery)
    case "IsChargingLeft": return s.left.isCharging ? "Yes" : "No"
    case "IsChargingRight": return s.right.map { $0.isCharging ? "Yes" : "No" }
    case "FirmwareVersionLeft": return s.firmwareLeft
    case "FirmwareVersionRight": return s.firmwareRight
    case "SerialNumber": return s.serialNumber
    case "AmbientSoundMode": return m.map { ["NoiseCanceling", "Transparency", "Normal"][Int($0.ambient.rawValue)] }
    case "NoiseCancelingMode":
        guard let m else { return nil }
        if p.model == .a3035 { return m.noiseCanceling == .manual ? "Custom" : "Adaptive" }
        return ["transport": "Transport", "outdoor": "Outdoor", "indoor": "Indoor", "custom": "Custom",
                "adaptive": "Adaptive", "manual": "Manual", "multiScene": "MultiScene",
                "transportation": "Transportation"][m.noiseCanceling.rawValue]
    case "ManualNoiseCanceling": return m.map { "\($0.manualLevel)" }
    case "AdaptiveNoiseCanceling":
        guard let m, let style = p.soundModes?.adaptiveLevel else { return nil }
        switch style {
        case .numeric(let range): return "\(m.adaptiveLevel)/\(range.upperBound)"
        case .named(let names):
            let i = names.firstIndex { $0.0 == m.adaptiveLevel } ?? 0
            return ["Weak", "Moderate", "Strong"][i]
        }
    case "MultiSceneNoiseCanceling": return m.map { ["Transport", "Outdoor", "Indoor"][Int($0.multiScene.rawValue)] }
    case "WindNoiseSuppression": return m.map { "\($0.windNoiseSuppression)" }
    case "RealTimeAdaptiveNoiseCanceling": return m.map { "\($0.realTimeAdaptive)" }
    case "EnvironmentDetection": return m.map { "\($0.environmentDetection)" }
    case "TransportationMode": return m.map { ["Plane", "Train", "Bus", "Car"][Int($0.transportation.rawValue)] }
    case "TransparencyMode":
        return m.map { ["fullyTransparent": "FullyTransparent", "vocal": "VocalMode", "talk": "TalkMode", "manual": "Manual"][$0.transparency.rawValue]! }
    case "ManualTransparency": return m.map { "\($0.manualTransparencyLevel)" }
    case "NoiseCancelingModeInCycle": return s.soundModeCycle.map { "\($0.noiseCanceling)" }
    case "TransparencyModeInCycle": return s.soundModeCycle.map { "\($0.transparency)" }
    case "NormalModeInCycle": return s.soundModeCycle.map { "\($0.normal)" }
    case "LimitHighVolume": return s.limitHighVolume.map { "\($0.isEnabled)" }
    case "LimitHighVolumeDbLimit": return s.limitHighVolume.map { "\($0.dbLimit)" }
    case "LimitHighVolumeRefreshRate": return s.limitHighVolume.map { ["RealTime", "10s", "1m"][Int($0.refreshRate.rawValue)] }
    case "AutoPowerOff":
        guard let a = s.autoPowerOff, let minutes = p.autoPowerOffMinutes else { return nil }
        return a.isEnabled ? "\(minutes[Int(a.durationIndex)])m" : "Disabled"
    case "DualConnections": return s.dualConnections.map { "\($0)" }
    case "SpatialAudio": return s.spatialAudio.map { "\($0.isEnabled)" }
    case "SpatialAudioMode": return s.spatialAudio.map { ["Music", "", "Movie", "Gaming"][Int($0.mode.rawValue)] }
    case "DoublePress": return s.bassUpButton.map { $0 ? "BassUp" : "None" }
    case "PresetEqualizerProfile":
        guard let eq = s.equalizer, let preset = p.equalizer?.presets.first(where: { $0.id == eq.presetID }) else { return "None" }
        return preset.name.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "R&B", with: "RnB")
    case "VolumeAdjustments": return s.equalizer.map { "\($0.visible.map(Int.init))" }
    case "TouchTone": return flag(.touchTone)
    case "GamingMode": return flag(.gamingMode)
    case "SurroundSound": return flag(.surroundSound)
    case "SoundLeakCompensation": return flag(.soundLeakCompensation)
    case "WearingDetection": return flag(.wearingDetection)
    case "WearingTone": return flag(.wearingTone)
    case "AutoPlayPause": return flag(.autoPlayPause)
    case "TouchLock": return flag(.touchLock)
    case "Ldac": return flag(.ldac)
    case "LowBatteryPrompt": return flag(p.model == .a3035 ? .batteryAlert : .lowBatteryPrompt)
    case "VoicePrompt": return flag(p.model == .a3035 ? .ambientSoundModeVoicePrompt : .voicePrompt)
    case "LeftSinglePress": return press(.left, .single)
    case "LeftDoublePress": return press(.left, .double)
    case "LeftTriplePress": return press(.left, .triple)
    case "LeftLongPress": return press(.left, .long)
    case "RightSinglePress": return press(.right, .single)
    case "RightDoublePress": return press(.right, .double)
    case "RightTriplePress": return press(.right, .triple)
    case "RightLongPress": return press(.right, .long)
    default: return nil
    }
}

func actionName(_ a: ButtonAction) -> String {
    switch a {
    case .volumeUp: "VolumeUp"
    case .volumeDown: "VolumeDown"
    case .previousSong: "PreviousSong"
    case .nextSong: "NextSong"
    case .ambientSoundMode: "AmbientSoundMode"
    case .voiceAssistant: "VoiceAssistant"
    case .playPause: "PlayPause"
    case .bassUp: "BassUp"
    case .gamingMode: "GamingMode"
    }
}

/// `"2/5".into()` -> `2/5`, `Some("X").into()` -> `X`, `Value::OptionalString(None)` -> `None`.
func expectedValue(_ raw: String) -> String {
    var v = raw
    if v.hasSuffix(".into()") { v.removeLast(7) }
    if v.hasPrefix("Value::OptionalString(None)") { return "None" }
    if v.hasPrefix("Value::I16Vec(vec!") { return "[" + v.drop(while: { $0 != "[" }).dropFirst().prefix { $0 != "]" } + "]" }
    if v.hasPrefix("Some(") { v = String(v.dropFirst(5).dropLast()) }
    if v.hasPrefix("\"") { v = String(v.dropFirst().dropLast()) }
    return v
}

func checkFixture(_ f: Fixture, _ model: DeviceModel) throws -> DeviceState {
    let profile = DeviceProfile.profile(for: model)
    let state = try profile.parse(f.state)
    for (id, raw) in f.expect {
        guard let actual = describe(id, state, profile) else { continue }
        #expect(actual == expectedValue(raw), "\(model.rawValue) \(id)")
    }
    return state
}

func outbound(_ f: Fixture) -> [Packet] { f.outbound.map { Packet(Command($0.command[0], $0.command[1]), $0.body) } }

// MARK: - State parsing against OpenSCQ30 fixtures

@Test(arguments: [
    (DeviceModel.a3947, "test_with_known_good_packet"),
    (.a3957, "test_with_liberty5_packet_from_issue_226"),
    (.a3955, "test_with_packet_from_firmware_1_6_1"),
    (.a3955, "state_update_packet_from_github_issue_241"),
    (.a3040, "test_with_known_good_packet"),
    (.a3035, "test_with_known_good_packet"),
    (.a3949, "example_packet_matches_soundcore_app"),
    (.a3949, "p20i_packet_matches_soundcore_app"),
    (.a3949, "r50i_matches_soundcore_app"),
    (.a3949, "p25i_matches_soundcore_app"),
    (.a3959, "test_with_packet_from_github_issue_149"),
    (.a3959, "test_with_packet_from_github_issue_149_modified_to_disable_tws"),
    (.a3959, "test_with_other_packet_from_github_issue_149"),
    (.d1202, "settings_match_soundcore_app"),
])
func parsesReferenceState(model: DeviceModel, name: String) throws {
    let all: [DeviceModel: [String: Fixture]] = [
        .a3947: Fixtures.a3947, .a3957: Fixtures.a3957, .a3955: Fixtures.a3955, .a3040: Fixtures.a3040,
        .a3035: Fixtures.a3035, .a3949: Fixtures.a3949, .a3959: Fixtures.a3959, .d1202: Fixtures.d1202,
    ]
    let fixture = try #require(all[model]?[name])
    _ = try checkFixture(fixture, model)
}

@Test func a3959GamingModeNeedsFirmware160() throws {
    let s = try DeviceProfile.profile(for: .a3959).parse(Fixtures.a3959["has_no_gaming_mode_on_old_firmware"]!.state)
    #expect(s.flags[.gamingMode] == nil)
}

@Test func decodesRealR60iState() throws {
    var parser = PacketStreamParser()
    let packet = try #require(parser.feed(capturedR60iState).first)
    let p = DeviceProfile.profile(for: .d1202)
    let s = try p.parse(packet.body)
    #expect(s.tws == TwsStatus(host: .right, isConnected: true))
    #expect(s.left.percent == 100 && s.right?.percent == 100)
    #expect(s.firmwareLeft == "03.89" && s.serialNumber == "1202000000000000")
    #expect(s.caseBattery?.percent == 40)
    #expect(s.equalizer?.presetID == 1)
    #expect(s.equalizer?.primary == EqualizerPresets.type2[1].bands)
    #expect(s.soundModes?.ambient == .transparency)
    #expect(describe("LeftDoublePress", s, p) == "NextSong")
    #expect(s.flags[.touchTone] == true && s.flags[.ldac] == false && s.dualConnections == true)
}

@Test func detectsModelsByName() {
    #expect(DeviceModel.guess(name: "soundcore R60i NC") == .d1202)
    #expect(DeviceModel.guess(name: "soundcore R50i NC") == .a3959)
    #expect(DeviceModel.guess(name: "soundcore R50i") == .a3949)
    #expect(DeviceModel.guess(name: "Soundcore Liberty 4 NC") == .a3947)
    #expect(DeviceModel.guess(name: "soundcore Space One") == .a3035)
    #expect(DeviceModel.guess(name: "soundcore Space One Pro") == nil)
    #expect(DeviceModel.guess(name: "Soundcore Life Q30") == .a3028)
}

@Test func detectsModelByTrialParse() throws {
    let body = Fixtures.a3949["r50i_matches_soundcore_app"]!.state
    #expect(DeviceProfile.detect(stateBody: body, preferred: .a3949)?.model == .a3949)
}

// MARK: - Outbound packets against OpenSCQ30 fixtures

func state(_ f: Fixture, _ model: DeviceModel) throws -> (DeviceState, DeviceProfile) {
    let p = DeviceProfile.profile(for: model)
    return (try p.parse(f.state), p)
}

@Test func a3947SoundModeNormal() throws {
    let f = Fixtures.a3947["test_set_sound_mode_normal"]!
    let (s, p) = try state(f, .a3947)
    var target = s.soundModes!
    target.ambient = .normal
    #expect(p.soundModes!.packets(from: s.soundModes!, to: target) == outbound(f))
}

@Test(arguments: [
    ("set_gaming_mode", DeviceFlag.gamingMode, true),
    ("set_sound_leak_compensation", .soundLeakCompensation, false),
    ("set_surround_sound", .surroundSound, true),
    ("set_wearing_tone", .wearingTone, true),
    ("set_auto_play_pause", .autoPlayPause, true),
    ("set_touch_lock", .touchLock, false),
    ("set_low_battery_prompt", .lowBatteryPrompt, false),
])
func a3947Flags(name: String, flag: DeviceFlag, value: Bool) throws {
    let p = DeviceProfile.profile(for: .a3947)
    #expect([Commands.flag(p.flagCommands[flag]!, value)] == outbound(Fixtures.a3947[name]!))
}

@Test func a3957GamingModeCommand() {
    let p = DeviceProfile.profile(for: .a3957)
    #expect([Commands.flag(p.flagCommands[.gamingMode]!, true)] == outbound(Fixtures.a3957["gaming_mode_uses_correct_command"]!))
}

@Test(arguments: [
    ("set_equalizer_with_hear_id_uninitialized_byte_set", [Int16](arrayLiteral: 60, -60, 60, -60, 60, -60, 60, -60)),
    ("set_equalizer_with_hear_id_initialized", [Int16](repeating: -60, count: 8)),
])
func a3955CustomEqualizer(name: String, bands: [Int16]) throws {
    let f = Fixtures.a3955[name]!
    let (s, p) = try state(f, .a3955)
    let eq = p.equalizer!
    #expect([eq.packet(presetID: EqualizerState.customPresetID, bands: eq.customBands(bands), state: s.equalizer!)] == outbound(f))
}

@Test func a3040Packets() throws {
    var f = Fixtures.a3040["set_ambient_sound_mode"]!
    var (s, p) = try state(f, .a3040)
    var target = s.soundModes!
    target.ambient = .normal
    #expect(p.soundModes!.packets(from: s.soundModes!, to: target) == outbound(f))

    f = Fixtures.a3040["set_equalizer_soundcore_signature"]!
    (s, p) = try state(f, .a3040)
    let eq = p.equalizer!
    #expect([eq.packet(presetID: 0, bands: eq.bands(for: eq.presets[0]), state: s.equalizer!)] == outbound(f))

    f = Fixtures.a3040["set_equalizer_custom"]!
    (s, p) = try state(f, .a3040)
    #expect([eq.packet(presetID: EqualizerState.customPresetID, bands: eq.customBands([60, 0, 0, 0, 0, 0, 0, -60]), state: s.equalizer!)] == outbound(f))
}

@Test func a3035Packets() throws {
    var f = Fixtures.a3035["set_preset_eq"]!
    var (s, p) = try state(f, .a3035)
    let eq = p.equalizer!
    let acoustic = eq.presets.first { $0.name == "Acoustic" }!
    #expect([eq.packet(presetID: acoustic.id, bands: eq.bands(for: acoustic), state: s.equalizer!)] == outbound(f))

    f = Fixtures.a3035["set_custom_eq"]!
    (s, p) = try state(f, .a3035)
    #expect([eq.packet(presetID: EqualizerState.customPresetID, bands: eq.customBands([-60, 0, 0, 0, 0, 0, 0, 60]), state: s.equalizer!)] == outbound(f))

    f = Fixtures.a3035["set_custom_transparency"]!
    (s, p) = try state(f, .a3035)
    var target = s.soundModes!
    target.manualTransparencyLevel = 3
    #expect(p.soundModes!.packets(from: s.soundModes!, to: target) == outbound(f))
}

@Test func a3949PresetPiano() throws {
    let f = Fixtures.a3949["r50i_set_eq_matches_soundcore_app"]!
    let (s, p) = try state(f, .a3949)
    let eq = p.equalizer!
    let piano = eq.presets.first { $0.name == "Piano" }!
    #expect(!eq.allowsCustom)
    #expect([eq.packet(presetID: piano.id, bands: eq.bands(for: piano), state: s.equalizer!)] == outbound(f))
}

@Test func a3959Packets() throws {
    var f = Fixtures.a3959["set_surround_sound"]!
    var (s, p) = try state(f, .a3959)
    #expect([Commands.flag(p.flagCommands[.surroundSound]!, true)] == outbound(f))

    f = Fixtures.a3959["test_set_multiple_button_actions"]!
    (s, p) = try state(f, .a3959)
    let spec = p.buttons!
    var buttons = s.buttons!
    buttons = buttons.setting(ButtonKey(.left, .single), to: .volumeUp, spec: spec, tws: s.tws!)
    buttons = buttons.setting(ButtonKey(.right, .single), to: .volumeDown, spec: spec, tws: s.tws!)
    #expect(s.buttons!.packets(to: buttons, spec: spec) == outbound(f))

    f = Fixtures.a3959["test_disable_button"]!
    (s, p) = try state(f, .a3959)
    let disabled = s.buttons!.setting(ButtonKey(.left, .single), to: nil, spec: spec, tws: s.tws!)
    #expect(s.buttons!.packets(to: disabled, spec: spec) == outbound(f))

    f = Fixtures.a3959["set_manual_noise_canceling"]!
    (s, p) = try state(f, .a3959)
    var target = s.soundModes!
    target.manualLevel = 2
    #expect(p.soundModes!.packets(from: s.soundModes!, to: target) == outbound(f))
}

@Test func d1202Packets() throws {
    var f = Fixtures.d1202["enable_spatial_audio"]!
    var (s, p) = try state(f, .d1202)
    #expect([Commands.spatialAudio(SpatialAudio(isEnabled: true, mode: s.spatialAudio!.mode))] == outbound(f))

    f = Fixtures.d1202["set_preset_eq"]!
    (s, p) = try state(f, .d1202)
    let eq = p.equalizer!
    #expect([eq.packet(presetID: 1, bands: eq.bands(for: eq.presets[1]), state: s.equalizer!)] == outbound(f))

    f = Fixtures.d1202["disable_spatial_audio"]!
    (s, p) = try state(f, .d1202)
    var bands = s.equalizer!.primary
    bands[8] = 0
    bands[9] = Volume.min
    #expect([eq.packet(presetID: s.equalizer!.presetID, bands: bands, state: s.equalizer!)] == outbound(f))
}

// MARK: - Units

@Test func buttonDisableOneSideDisablesOther() throws {
    let p = DeviceProfile.profile(for: .a3936)
    let spec = p.buttons!
    let tws = TwsStatus()
    let state = ButtonState(statuses: Array(repeating: ButtonStatus(enabled: .tws(connected: true, disconnected: true),
                                                                    action: .tws(connected: 6, disconnected: 6)), count: 6))
    let next = state.setting(ButtonKey(.left, .double), to: nil, spec: spec, tws: tws)
    #expect(next.action(ButtonKey(.left, .double), spec: spec, tws: tws) == nil)
    #expect(next.action(ButtonKey(.right, .double), spec: spec, tws: tws) == nil)
    #expect(state.packets(to: next, spec: spec).count == 2)
}

@Test func dualConnectionPage() throws {
    let body: [UInt8] = [1, 1, 13, 1, 1, 2, 3, 4, 5, 6, 0x4D, 0x61, 0x63, 0, 0]
    let page = try #require(DualConnectionDevice.parsePage(body))
    #expect(page.total == 1 && page.index == 1)
    #expect(page.devices.first?.name == "Mac")
    #expect(page.devices.first?.macAddressString == "01:02:03:04:05:06")
}

/// Guards against the describer silently skipping expectations.
@Test func fixtureExpectationsAreActuallyCompared() throws {
    let all: [(DeviceModel, [String: Fixture])] = [
        (.a3947, Fixtures.a3947), (.a3957, Fixtures.a3957), (.a3955, Fixtures.a3955), (.a3040, Fixtures.a3040),
        (.a3035, Fixtures.a3035), (.a3949, Fixtures.a3949), (.a3959, Fixtures.a3959), (.d1202, Fixtures.d1202),
    ]
    var compared = 0, total = 0
    var skipped: Set<String> = []
    for (model, fixtures) in all {
        let p = DeviceProfile.profile(for: model)
        for f in fixtures.values where !f.expect.isEmpty {
            let s = try p.parse(f.state)
            for (id, _) in f.expect {
                total += 1
                if describe(id, s, p) != nil { compared += 1 } else { skipped.insert("\(model.rawValue).\(id)") }
            }
        }
    }
    print("compared \(compared)/\(total); skipped: \(skipped.sorted())")
    #expect(compared >= 180)
}

/// From OpenSCQ30's A3028 (Life Q30) packet tests.
@Test func lifeQ30PresetPacket() throws {
    let frame: [UInt8] = [
        0x09, 0xff, 0x00, 0x00, 0x01, 0x01, 0x01, 0x46, 0x00, 0x05, 0x00, 0x01, 0x00, 0x3c,
        0xb4, 0x8f, 0xa0, 0x8e, 0xb4, 0x74, 0x88, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x02, 0x00, 0x01, 0x00, 0x30, 0x32, 0x2e, 0x33, 0x30, 0x33, 0x30, 0x32,
        0x39, 0x30, 0x38, 0x36, 0x45, 0x43, 0x38, 0x32, 0x46, 0x31, 0x32, 0x41, 0x43, 0x35,
    ]
    var parser = PacketStreamParser()
    let packet = try #require(parser.feed(frame).first)
    let s = try DeviceProfile.profile(for: .a3028).parse(packet.body)
    #expect(s.soundModes?.ambient == .normal)
    #expect(s.soundModes?.noiseCanceling == .transport)
    #expect(s.soundModes?.transparency == .vocal)
    #expect(s.equalizer?.presetID == 1)
    #expect(s.equalizer?.primary == [-60, 60, 23, 40, 22, 60, -4, 16])
    #expect(s.firmwareLeft == "02.30")
    #expect(s.right == nil && s.left.level == 5)
    #expect(s.autoPowerOff == nil)
}

@Test func firstGenerationTransitionStepsThroughNoiseCanceling() {
    let spec = DeviceProfile.profile(for: .a3028).soundModes!
    var current = SoundModes()
    current.ambient = .normal
    current.noiseCanceling = .transport
    var target = current
    target.noiseCanceling = .indoor
    let packets = spec.packets(from: current, to: target)
    #expect(packets.map(\.body) == [[0, 0, 0, 0], [0, 2, 0, 0], [2, 2, 0, 0]])
}

// MARK: - Protocol regressions

@Test func parserReadsDenseBurstAndRawBuffer() {
    let expected = (0..<100).map { Packet(Commands.batteryLevelUpdate, [UInt8($0), UInt8(99 - $0)]) }
    let burst = expected.flatMap { $0.encoded(.inbound) }

    var arrayParser = PacketStreamParser()
    let arrayPackets = arrayParser.feed(burst)
    #expect(arrayPackets == expected)

    var rawParser = PacketStreamParser()
    let rawPackets = burst.withUnsafeBytes { bytes in
        rawParser.feed(UnsafeRawBufferPointer(rebasing: bytes[..<4]))
            + rawParser.feed(UnsafeRawBufferPointer(rebasing: bytes[4...]))
    }
    #expect(rawPackets == arrayPackets)
    let empty: [UInt8] = []
    #expect(empty.withUnsafeBytes { rawParser.feed($0) }.isEmpty)
}

@Test func parserReassemblesHeadersFromSingleByteChunks() {
    let expected = [Packet(Commands.state), Packet(Commands.batteryLevelUpdate, [5, 6])]
    let stream: [UInt8] = [0x09, 0xFF, 0x00, 0x07] + expected.flatMap { $0.encoded(.inbound) }
    var parser = PacketStreamParser()
    #expect(stream.flatMap { parser.feed([$0]) } == expected)
}

@Test func parserRecoversFrameEmbeddedInCorruptCandidate() {
    let expected = Packet(Commands.batteryLevelUpdate, [3, 4])
    let embedded = expected.encoded(.inbound)
    var outer = Packet(Commands.state, [0x88] + embedded + [0x99]).encoded(.inbound)
    outer[outer.count - 1] &+= 1

    var parser = PacketStreamParser()
    let split = 9 + 1 + embedded.count
    #expect(parser.feed(Array(outer[..<split])).isEmpty)
    #expect(parser.feed(Array(outer[split...])) == [expected])
}

@Test(arguments: [UInt16(9), 4097])
func parserSkipsInvalidFrameLengths(length: UInt16) {
    let invalid = Packet.Direction.inbound.header + [1, 1, UInt8(truncatingIfNeeded: length), UInt8(length >> 8)]
    let expected = Packet(Commands.batteryLevelUpdate, [3, 4])
    var parser = PacketStreamParser()
    #expect(parser.feed(invalid + expected.encoded(.inbound)) == [expected])
}

@Test func parserReleasesBurstStorageAfterCompletingBufferedFrame() throws {
    let large = Packet(Commands.state, [UInt8](repeating: 0x77, count: 4096 - Packet.overhead))
    let expected = [Packet](repeating: large, count: 100)
    let next = Packet(Commands.batteryLevelUpdate, [7])
    let nextFrame = next.encoded(.inbound)
    let split = Packet.Direction.inbound.header.count - 1
    let burst = expected.flatMap { $0.encoded(.inbound) }

    var parser = PacketStreamParser()
    #expect(parser.feed(Array(burst.prefix(split))).isEmpty)
    #expect(parser.feed(Array(burst.dropFirst(split))) == expected)
    let storage = try #require(Mirror(reflecting: parser).descendant("buffer") as? [UInt8])
    #expect(storage.capacity <= 4096)
    #expect(parser.feed(Array(nextFrame.prefix(split))).isEmpty)
    #expect(parser.feed(Array(nextFrame[split...])) == [next])
}

@Test func volumeDRCMatchesReferenceAcrossWireRange() {
    for gain in Int16(-120)...134 {
        let opposite = 14 - gain
        let asymmetric = [gain, opposite, -60, 27, 134, gain, opposite, -120]
        var curves = [
            [Int16](repeating: gain, count: 8),
            [gain, opposite, gain, opposite, gain, opposite, gain, opposite],
            asymmetric,
            Array(asymmetric.reversed()) + [gain, 134, -11, 5],
        ]
        for band in 0..<8 {
            var isolated = [Int16](repeating: 0, count: 8 + band % 3)
            isolated[band] = gain
            curves.append(isolated)
        }
        for curve in curves {
            let expected = referenceDRC(curve)
            #expect(Volume.applyDRC(curve) == expected, "Input \(curve)")
            var encoded: [UInt8] = []
            Volume.writeDRCBytes(curve, bands: curve.count, into: &encoded)
            #expect(encoded == expected.map { UInt8($0 + 120) }, "Input \(curve)")
        }
    }
}

private func referenceDRC(_ tenths: [Int16]) -> [Int16] {
    let a = tenths.map { Double($0) / 10 }
    let s = 0.85, l = 0.95
    let lows = a[2] * 0.81 * s
    let highs = a[5] * 0.81 * s
    let coefficients: [[Double]] = [
        [1.26, -0.71 * s, 0.177, -0.0494, 0.0345, -0.0197, 0.0075, -0.00217],
        [-0.71 * s, 1.73 * l, 0, 0.204, -0.068, 0.045, -0.0235, 0.0075],
        [0.177, -0.81 * s, 1.73 * l, -0.81 * s, 0.208, -0.07, 0.045, -0.0197],
        [-0.0494, 0.204, 0, 1.73 * l, -0.82 * s, 0.208, -0.068, 0.0345],
        [0.0345, -0.068, 0.208, -0.82 * s, 1.73 * l, 0, 0.204, -0.0494],
        [-0.0197, 0.045, -0.07, 0.208, -0.81 * s, 1.73 * l, -0.81 * s, 0.177],
        [0.0075, -0.0235, 0.045, -0.068, 0.204, 0, 1.83 * l, -0.71 * s],
        [-0.00217, 0.0075, -0.0197, 0.0345, -0.0494, 0.177, -0.71 * s, 1.5],
    ]
    var out = coefficients.enumerated().map { row, weights -> Int16 in
        var acc = 0.0
        for (i, adj) in a.prefix(8).enumerated() {
            if (row == 1 || row == 3) && i == 2 {
                acc -= lows
            } else if (row == 4 || row == 6) && i == 5 {
                acc -= highs
            } else {
                acc += adj * weights[i]
            }
        }
        return min(134, max(-120, Int16((acc / 10 * 10).rounded())))
    }
    while out.count < tenths.count { out.append(out.count == 8 ? 0 : -120) }
    return out
}

private let detectionFixtures: [(DeviceModel, [String: Fixture])] = [
    (.a3947, Fixtures.a3947), (.a3957, Fixtures.a3957), (.a3955, Fixtures.a3955), (.a3040, Fixtures.a3040),
    (.a3035, Fixtures.a3035), (.a3949, Fixtures.a3949), (.a3959, Fixtures.a3959), (.d1202, Fixtures.d1202),
]

@Test func detectionMatchesLegacyProfileOrderForEveryFixture() {
    #expect(detectionFixtures.reduce(0) { $0 + $1.1.count } == 45)
    for (model, fixtures) in detectionFixtures {
        for (name, fixture) in fixtures {
            checkDetection(fixture.state, preferred: model, label: name)
            checkDetection(fixture.state, preferred: nil, label: name)
            let wrongHint: DeviceModel = model == .d1202 ? .a3947 : .d1202
            checkDetection(fixture.state, preferred: wrongHint, label: name)
        }
    }
}

private func checkDetection(_ body: [UInt8], preferred: DeviceModel?, label: String) {
    let order = (preferred.map { [$0] } ?? []) + DeviceModel.allCases.filter { $0 != preferred }
    let expected = order.lazy.compactMap { model in
        try? DeviceProfile.profile(for: model).parse(body)
    }.first
    #expect(DeviceProfile.detect(stateBody: body, preferred: preferred)?.model == expected?.model, "\(label)")
    let detected = DeviceProfile.detectAndParse(stateBody: body, preferred: preferred)
    #expect(detected?.0.model == expected?.model, "\(label)")
    #expect(detected?.1 == expected, "\(label)")
}

@Test func detectionAcrossCapturedStateAndOptionalLifeQ30Tail() throws {
    var parser = PacketStreamParser()
    let r60i = try #require(parser.feed(capturedR60iState).first).body
    let lifeQ30 = hex("""
        05 00 01 00 3c b4 8f a0 8e b4 74 88 00 00 00 00 00 00 00 00 00 00 00 00 00 00
        00 00 00 00 00 00 00 00 00 02 00 01 00 30 32 2e 33 30 33 30 32 39 30 38 36 45
        43 38 32 46 31 32 41 43
        """)
    let tail: [UInt8] = [0, 0, 1, 1, 2, 0, 0]
    let lifeQ30Profile = DeviceProfile.profile(for: .a3028)
    #expect(try lifeQ30Profile.parse(lifeQ30).autoPowerOff == nil)
    #expect(try lifeQ30Profile.parse(lifeQ30 + tail).autoPowerOff == AutoPowerOff(isEnabled: true, durationIndex: 2))
    for (lengths, offset) in [
        (0...0, 0), (1...1, 1), (2...3, 2), (4...11, 4), (12...12, 12), (13...13, 13),
        (14...34, 14), (35...35, 35), (36...36, 36), (37...37, 37), (38...38, 38),
        (39...43, 39), (44...59, 44),
    ] {
        for length in lengths {
            #expect(throws: ParseError.truncated(at: offset)) {
                try lifeQ30Profile.parse(Array(lifeQ30.prefix(length)))
            }
        }
    }

    for (model, bytes) in [(DeviceModel.d1202, r60i), (.a3028, lifeQ30 + tail)] {
        for count in 0...bytes.count {
            let body = Array(bytes.prefix(count))
            checkDetection(body, preferred: model, label: "\(model) at \(count) bytes")
            checkDetection(body, preferred: nil, label: "\(model) at \(count) bytes")
        }
    }
}

@Test(arguments: [
    (DeviceModel.a3035, [
        [0, 17, 0, 1, 0, 1], [0, 18, 0, 1, 0, 1], [0, 18, 0, 0, 0, 1], [0, 66, 0, 0, 0, 1],
        [0, 66, 0, 1, 0, 1], [1, 66, 1, 1, 0, 1], [1, 66, 1, 1, 0, 3], [1, 66, 1, 1, 1, 3],
        [2, 66, 2, 1, 1, 3],
    ]),
    (.a3947, [
        [0, 17, 0, 1, 0, 0, 0], [0, 17, 0, 2, 0, 0, 0], [0, 17, 0, 2, 0, 0, 3], [0, 17, 0, 0, 0, 0, 3],
        [0, 65, 0, 0, 0, 0, 3], [0, 65, 0, 1, 0, 0, 3], [0, 66, 0, 1, 0, 0, 3], [0, 66, 0, 1, 1, 0, 3],
        [2, 66, 0, 1, 1, 0, 3],
    ]),
    (.a3957, [
        [0, 17, 0, 1, 0, 0, 0], [0, 18, 0, 1, 0, 0, 0], [0, 18, 0, 0, 0, 0, 0], [0, 66, 0, 0, 0, 0, 0],
        [0, 66, 0, 2, 0, 0, 0], [0, 66, 0, 2, 0, 0, 3], [0, 66, 0, 1, 0, 0, 3], [0, 66, 0, 1, 1, 0, 3],
        [0, 66, 0, 1, 1, 6, 3], [2, 66, 0, 1, 1, 6, 3],
    ]),
    (.a3955, [
        [0, 17, 0, 1, 0, 0, 0], [0, 18, 0, 1, 0, 0, 0], [0, 18, 0, 0, 0, 0, 0], [0, 66, 0, 0, 0, 0, 0],
        [0, 66, 0, 2, 0, 0, 0], [0, 66, 0, 2, 0, 0, 1], [0, 66, 0, 1, 0, 0, 1], [0, 66, 0, 1, 1, 0, 1],
        [0, 66, 0, 1, 1, 6, 1], [2, 66, 0, 1, 1, 6, 1],
    ]),
    (.a3040, [
        [0, 17, 0, 1, 0, 1], [0, 17, 0, 0, 0, 1], [0, 65, 0, 0, 0, 1], [0, 65, 0, 1, 0, 1],
        [0, 66, 0, 1, 0, 1], [1, 66, 0, 1, 0, 1], [1, 66, 1, 1, 0, 1], [1, 66, 1, 1, 0, 3],
        [1, 66, 1, 1, 1, 3], [2, 66, 1, 1, 1, 3],
    ]),
    (.a3959, [
        [0, 17, 0, 1, 0, 0, 0], [0, 18, 0, 1, 0, 0, 0], [0, 18, 0, 0, 0, 0, 0], [0, 66, 0, 0, 0, 0, 0],
        [0, 66, 0, 2, 0, 0, 0], [0, 66, 0, 2, 0, 0, 1], [0, 66, 0, 1, 0, 0, 1], [0, 66, 0, 1, 1, 0, 1],
        [2, 66, 2, 1, 1, 0, 1], [2, 66, 2, 1, 1, 6, 1],
    ]),
] as [(DeviceModel, [[UInt8]])])
func migrationKeepsShortestPathTieBreaking(model: DeviceModel, expected: [[UInt8]]) throws {
    var current = SoundModes()
    current.adaptiveLevel = 1
    var target = current
    target.manualLevel = 4
    target.adaptiveLevel = 2
    target.windNoiseSuppression = true
    switch model {
    case .a3035:
        target.manualTransparencyLevel = 3
    case .a3947, .a3957:
        target.transportation = .car
    case .a3955, .a3959:
        target.multiScene = .outdoor
    case .a3040:
        target.transparency = .manual
        target.manualTransparencyLevel = 3
    default:
        break
    }
    if model == .a3957 || model == .a3955 || model == .a3959 { target.adaptiveSensitivity = 6 }
    let spec = try #require(DeviceProfile.profile(for: model).soundModes)
    #expect(spec.packets(from: current, to: target) == expected.map { Packet(Command(0x06, 0x81), $0) })
}

@Test func migrationRetainsTargetFieldsOutsideTheSearch() {
    let spec = SoundModeSpecs.a3035
    guard case .migration(let fields) = spec.transition else {
        Issue.record("Space One should use the migration planner")
        return
    }
    let planner = MigrationPlanner(fields: fields, codec: spec.codec)
    let current = SoundModes()
    var target = current
    target.realTimeAdaptive = true

    #expect(planner.path(from: current, to: current).isEmpty)
    #expect(planner.path(from: current, to: target) == [target])
    #expect(spec.packets(from: current, to: target) == [Packet(Command(0x06, 0x81), [2, 16, 2, 1, 0, 1])])

    target.manualLevel = 5
    let steps = planner.path(from: current, to: target)
    #expect(steps.count == 5)
    #expect(steps.allSatisfy { $0.realTimeAdaptive })
    #expect(steps.last == target)
}

@Test func migrationFallsBackToTargetWhenNoPathExists() {
    let planner = MigrationPlanner(fields: [.init(.manualLevel, requires: 0, in: 0b001)], codec: .a3035)
    let current = SoundModes()
    var target = current
    target.manualLevel = 5
    #expect(planner.path(from: current, to: target) == [target])
}

@Test(arguments: [
    DeviceModel.a3028, .a3949, .a3947, .d1202, .a3955, .a3040, .a3035, .a3936,
])
func equalizerWritersProduceExactBytes(model: DeviceModel) throws {
    let spec = try #require(DeviceProfile.profile(for: model).equalizer)
    let bands: [Int16] = [-120, -30, 0, 20, 30, 60, 100, 134, 17, -23]
    let id: [UInt8] = [0x34, 0x12]
    let eq = hex("00 5a 78 8c 96 b4 dc fe 89 61")
    let drc = hex("6b 7b 77 7a 79 7c 7e 87 78 00")
    let genre: [UInt8] = [0xEF, 0xBE]
    let timeAndType: [UInt8] = [1, 2, 3, 4, 9]
    let volume = hex("41 41 41 41 41 41 41 41 41 41")
    let custom = hex("bb bb bb bb bb bb bb bb bb bb")
    let blank = [UInt8](repeating: 0xFF, count: 10)
    let blankTail = Array(blank.dropLast()) + [0]

    var hearID = HearID(channels: spec.channels)
    hearID.isEnabled = true
    hearID.musicGenre = 0xBEEF
    hearID.time = 0x01020304
    hearID.type = 9
    if model != .a3035 { hearID.volumeAdjustments[0] = [Int16](repeating: -55, count: 10) }
    hearID.customVolumeAdjustments[0] = [Int16](repeating: 67, count: 10)
    if model == .a3040 { hearID.customVolumeAdjustments.append([Int16](repeating: -99, count: 10)) }

    var state = EqualizerState(presetID: 0, channels: [])
    state.hearID = hearID
    state.gender = 2
    state.isHearIDInitialized = false
    let expected: Packet
    switch model {
    case .a3028:
        expected = Packet(Command(0x02, 0x81), id + eq.prefix(8))
    case .a3949:
        expected = Packet(Command(0x02, 0x83), id + eq + drc)
    case .a3947:
        let libertyDRC = Array(drc.prefix(9)) + [0]
        expected = Packet(Command(0x03, 0x87), [
            id, genre, eq, eq, [0, 0, 0], volume, blank, timeAndType,
            custom, blank, libertyDRC, libertyDRC, [0],
        ].flatMap { $0 })
    case .d1202:
        let interleaved = hex("00 00 5a 00 78 00 8c 00 96 00 b4 00 dc 00 fe 00 89 00 61 00")
        expected = Packet(Command(0x03, 0x87), [
            id, genre, eq, eq, [0, 0, 0], volume, blank, timeAndType,
            custom, blank, interleaved, interleaved, [0, 0],
        ].flatMap { $0 })
    case .a3955:
        expected = Packet(Command(0x03, 0x87), [
            id, genre, eq, eq, [0xFF, 0xFF, 0], volume, blankTail, timeAndType,
            custom, blankTail, drc, drc, [0],
        ].flatMap { $0 })
    case .a3040:
        expected = Packet(Command(0x03, 0x87), [
            id, genre, eq, eq, [0, 1, 0], volume, timeAndType, custom, custom, drc, drc, [0],
        ].flatMap { $0 })
    case .a3035:
        expected = Packet(Command(0x03, 0x87), [
            id, genre, eq, [0xFF, 0xFF, 0], blankTail, timeAndType, custom, drc, [0],
        ].flatMap { $0 })
    case .a3936:
        expected = Packet(Command(0x03, 0x87), [
            id, genre, eq, eq, [2, 0xFF, 0], volume, blank, timeAndType, custom, blank, drc, drc,
        ].flatMap { $0 })
    default:
        Issue.record("Unexpected equalizer writer for \(model)")
        return
    }
    #expect(spec.packet(presetID: 0x1234, bands: Array(bands.prefix(spec.bands)), state: state) == expected)
}

@Test func equalizerOmitsUnsupportedHearIDMetadata() {
    let spec = EqualizerSpec(channels: 1, bands: 10, presets: [], customPresetID: nil,
                             requiresBothEarbuds: false, writer: .customHearID(forceSupportsHearID: false))
    var hearID = HearID(channels: 1)
    hearID.isEnabled = true
    hearID.musicGenre = 0xBEEF
    hearID.time = 0x01020304
    hearID.type = 9
    var state = EqualizerState(presetID: 0, channels: [])
    state.hearID = hearID
    let expected = hex("""
        34 12 78 78 78 78 78 78 78 78 78 78 ff ff 00
        ff ff ff ff ff ff ff ff ff ff 00 00 00 00 09 ff ff ff ff ff ff ff ff ff ff
        78 78 78 78 78 78 78 78 78 00
        """)
    #expect(spec.packet(presetID: 0x1234, bands: [Int16](repeating: 0, count: 10), state: state)
            == Packet(Command(0x03, 0x86), expected))
}

@Test func equalizerWritersPreserveSuppliedBandCounts() throws {
    let state = EqualizerState(presetID: 0, channels: [])
    let basic = try #require(DeviceProfile.profile(for: .a3028).equalizer)
    #expect(basic.packet(presetID: 0, bands: [0], state: state) == Packet(Command(0x02, 0x81), [0, 0, 120]))

    let drc = try #require(DeviceProfile.profile(for: .a3949).equalizer)
    let eightBands = [Int16](repeating: 0, count: 8)
    #expect(drc.packet(presetID: 0, bands: eightBands, state: state)
            == Packet(Command(0x02, 0x83), [0, 0] + [UInt8](repeating: 120, count: 16)))

    let interleaved = try #require(DeviceProfile.profile(for: .d1202).equalizer)
    let expected: [UInt8] = [0, 0, 0, 0, 120, 120, 0, 0, 0]
        + [UInt8](repeating: 0xFF, count: 20) + [0, 0, 0, 0, 0]
        + [UInt8](repeating: 0xFF, count: 20) + [120, 0, 120, 0, 0, 0]
    #expect(interleaved.packet(presetID: 0, bands: [0], state: state) == Packet(Command(0x03, 0x87), expected))
}

@Test func buttonReadPlanAndSetAllKeepSpecOrder() throws {
    let spec = ButtonSpec(
        order: [.init(.right, .long), .init(.left, .single)],
        presses: [
            ButtonSpec.press(.single, .twsLowBits, id: 2, ButtonAction.common),
            ButtonSpec.press(.long, .none, id: 1, ButtonAction.common),
        ],
        ignoreEnabledFlag: false, supportsSetAll: true)
    #expect(spec.pressKinds == [.single, .long])
    #expect(spec.keyIndex(ButtonKey(.right, .long)) == 0)
    #expect(spec.keyIndex(ButtonKey(.right, .single)) == nil)

    let current = try ByteReader.withBytes([0x26, 0x11, 0x36]) { try ButtonState.read(&$0, spec: spec) }
    var target = current
    target.statuses[1] = ButtonStatus(enabled: .tws(connected: false, disconnected: true),
                                      action: .tws(connected: 1, disconnected: 3))
    #expect(current.packets(to: target, spec: spec) == [
        Packet(Command(0x04, 0x81), [0, 2, 0x31]),
        Packet(Command(0x04, 0x83), [0, 2, 0x10]),
    ])

    target.statuses[0].action = .tws(connected: 1, disconnected: 2)
    #expect(current.packets(to: target, spec: spec) == [Packet(Command(0x04, 0x84), [0x21, 0x10, 0x31])])
}

@Test func parserCallbackMatchesOwnedPacketsForBurstsSplitsAndCorruption() {
    let frames = (0..<20).map { Packet(Commands.batteryLevelUpdate, [UInt8($0), 8]) }
    let burst = frames.flatMap { $0.encoded(.inbound) }
    let empty = Packet(Commands.state)
    let trailing = empty.encoded(.inbound)
    var corrupt = Packet(Commands.state, [0x88] + burst + [0x99]).encoded(.inbound)
    corrupt[corrupt.count - 1] ^= 1

    for chunks in [[burst, trailing], [Array(burst.prefix(4)), Array(burst.dropFirst(4)), trailing],
                   [Array(corrupt.dropLast()), [corrupt.last!] + trailing]] {
        var callbacks = PacketStreamParser()
        var owned = PacketStreamParser()
        var all: [Packet] = []
        for (i, chunk) in chunks.enumerated() {
            var received: [Packet] = []
            let collect: (Command, UnsafeBufferPointer<UInt8>) -> Void = { command, body in
                received.append(Packet(command, Array(body)))
            }
            if i.isMultiple(of: 2) {
                callbacks.feed(chunk, onFrame: collect)
            } else {
                chunk.withUnsafeBytes { callbacks.feed($0, onFrame: collect) }
            }
            #expect(received == owned.feed(chunk))
            all.append(contentsOf: received)
        }
        #expect(all == frames + [empty])
    }
}

@Test func packetEncodesIdenticallyIntoCallerStorage() {
    for packet in [Commands.requestState(), Packet(Commands.state, [UInt8](repeating: 0xFF, count: 300))] {
        for direction in [Packet.Direction.inbound, .outbound] {
            let expected = packet.encoded(direction)
            let sentinel: UInt8 = 0xA5
            var output = [UInt8](repeating: sentinel, count: expected.count + 2)
            let count = output.withUnsafeMutableBufferPointer {
                packet.encode(into: $0.baseAddress! + 1, direction: direction)
            }
            #expect(count == expected.count)
            #expect(output == [sentinel] + expected + [sentinel])
        }
    }
}

@Test func deviceFlagMapTracksPresentFalseValuesAndRemovals() {
    var flags: DeviceFlagMap = [.touchTone: false, .ldac: true]
    #expect(flags.count == 2)
    #expect(flags[.touchTone] == false)
    #expect(flags[.gamingMode] == nil)
    #expect(flags == [.ldac: true, .touchTone: false])
    #expect(flags != [.ldac: true])

    flags[.touchTone] = true
    flags[.ldac] = nil
    flags[.gamingMode] = false
    #expect(flags.count == 2)
    #expect(flags == [.gamingMode: false, .touchTone: true])
    flags[.gamingMode] = nil
    flags[.gamingMode] = nil
    #expect(flags.count == 1)
    #expect(flags == [.touchTone: true])
}

@Test func buttonInlineStateSupportsActionChangesAndArrayMutation() throws {
    let spec = ButtonSpec.fourPress(ignoreEnabled: true)
    let bytes: [UInt8] = [0x66, 0x33, 0x66, 0x33, 0x66, 0x33, 0x66, 0x33]
    let current = try ByteReader.withBytes(bytes) { try ButtonState.read(&$0, spec: spec) }
    #expect(current.statuses.count == 8)
    #expect(current == ButtonState(statuses: current.statuses))
    #expect(current.packets(to: current, spec: spec).isEmpty)

    let key = ButtonKey(.right, .long)
    let tws = TwsStatus(host: .right, isConnected: true)
    #expect(current.action(key, spec: spec, tws: tws) == .nextSong)
    let next = current.setting(key, to: .volumeUp, spec: spec, tws: tws)
    var target = current
    target.statuses[7].action = .tws(connected: 0, disconnected: 3)
    #expect(next == target)
    #expect(next.action(key, spec: spec, tws: tws) == .volumeUp)
    #expect(current.packets(to: next, spec: spec) == [Packet(Commands.setButton, [1, 1, 0x30])])

    let overflowSpec = ButtonSpec(order: spec.order + [key], presses: spec.presses,
                                  ignoreEnabledFlag: true, supportsSetAll: false)
    let overflow = try ByteReader.withBytes(bytes + [0x33]) { try ButtonState.read(&$0, spec: overflowSpec) }
    var resized = overflow
    #expect(overflow.statuses == current.statuses + [current.statuses[7]])
    #expect(overflow.packets(to: next, spec: overflowSpec)
            == [Packet(Commands.setButton, [1, 1, 0x30])])
    resized.statuses.removeLast()
    #expect(resized == current)
}

@Test func migrationUsesOneStepOnlyWhenEveryParentAllowsIt() {
    let spec = SoundModeSpecs.a3947
    var current = SoundModes()
    current.ambient = .noiseCanceling
    current.noiseCanceling = .manual
    var target = current
    target.manualLevel = 4
    let direct = spec.packets(from: current, to: target)
    #expect(direct.map(\.body) == [[0, 0x40, 0, 0, 0, 0, 0]])

    current.ambient = .normal
    target.ambient = .normal
    #expect(spec.packets(from: current, to: target).map(\.body) ==
        [[0, 0x10, 0, 0, 0, 0, 0], [0, 0x40, 0, 0, 0, 0, 0], [2, 0x40, 0, 0, 0, 0, 0]])
}

@Test func migrationPreservesFieldOrderWhenSearchOutgrowsStackStorage() {
    let fields: [MigrationField] = [
        .init(.ambient), .init(.noiseCanceling), .init(.manualLevel), .init(.adaptiveLevel),
        .init(.vocalTransparency), .init(.transportation), .init(.wind), .init(.environmentDetection),
    ]
    let planner = MigrationPlanner(fields: fields, codec: .a3947)
    let current = SoundModes()
    var target = current
    target.ambient = .noiseCanceling
    target.noiseCanceling = .manual
    target.manualLevel = 4
    target.adaptiveLevel = 2
    target.transparency = .vocal
    target.transportation = .train
    target.windNoiseSuppression = true
    target.environmentDetection = true

    #expect(planner.packets(from: current, to: target).map(\.body) == [
        [0, 0x10, 0, 1, 0, 0, 0], [0, 0x10, 0, 0, 0, 0, 0], [0, 0x40, 0, 0, 0, 0, 0],
        [0, 0x42, 0, 0, 0, 0, 0], [0, 0x42, 1, 0, 0, 0, 0], [0, 0x42, 1, 0, 0, 0, 1],
        [0, 0x42, 1, 0, 1, 0, 1], [0, 0x42, 1, 0, 1, 1, 1],
    ])
}

@Test func deviceStatePreservesDictionaryAPI() {
    var state = DeviceState(model: .d1202)
    let flags: [DeviceFlag: Bool] = [.touchTone: false, .ldac: true]
    state.flags = flags
    #expect(state.flags == flags)
    state.flags.removeValue(forKey: .ldac)
    #expect(Array(state.flags.keys) == [.touchTone])
    #expect(state.flagValues[.touchTone] == false)
    #expect(state.flagValues[.ldac] == nil)
}
