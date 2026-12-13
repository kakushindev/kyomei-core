import Foundation

public enum DeviceModel: String, Sendable, CaseIterable, Identifiable, Codable {
    case a3004 = "A3004"
    case a3027 = "A3027"
    case a3028 = "A3028"
    case a3035 = "A3035"
    case a3040 = "A3040"
    case a3936 = "A3936"
    case a3947 = "A3947"
    case a3949 = "A3949"
    case a3955 = "A3955"
    case a3957 = "A3957"
    case a3959 = "A3959"
    case d1202 = "D1202"
    public var id: String { rawValue }

    fileprivate var ordinal: UInt8 {
        switch self {
        case .a3004: 0
        case .a3027: 1
        case .a3028: 2
        case .a3035: 3
        case .a3040: 4
        case .a3936: 5
        case .a3947: 6
        case .a3949: 7
        case .a3955: 8
        case .a3957: 9
        case .a3959: 10
        case .d1202: 11
        }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ordinal)
    }

    public var displayName: String {
        switch self {
        case .a3004: "soundcore Q20i"
        case .a3027: "Soundcore Life Q35"
        case .a3028: "Soundcore Life Q30"
        case .a3035: "soundcore Space One"
        case .a3040: "soundcore Space Q45"
        case .a3936: "soundcore Space A40"
        case .a3947: "soundcore Liberty 4 NC"
        case .a3949: "soundcore P20i / R50i"
        case .a3955: "soundcore P40i"
        case .a3957: "soundcore Liberty 5"
        case .a3959: "soundcore P30i / R50i NC"
        case .d1202: "soundcore R60i NC / P31i"
        }
    }

    /// Over-ear headphones rather than earbuds.
    public var isHeadphones: Bool {
        switch self {
        case .a3004, .a3027, .a3028, .a3035, .a3040: true
        default: false
        }
    }

    @inline(__always)
    private static func matches(_ pattern: StaticString, at start: UnsafePointer<UInt8>, remaining: Int) -> Bool {
        let count = pattern.utf8CodeUnitCount
        guard count <= remaining else { return false }
        let needle = pattern.utf8Start
        for index in 0..<count where start[index] != needle[index] { return false }
        return true
    }

    /// Best guess from the Bluetooth name ("soundcore R60i NC", "Soundcore Life Q30", ...).
    public static func guess(name: String, serviceCode: String? = nil) -> DeviceModel? {
        if let serviceCode, serviceCode.utf8.starts(with: "1202".utf8) { return .d1202 }

        if let result = name.utf8.withContiguousStorageIfAvailable({ scanName($0) }) {
            return result
        }
        var noncontiguousName = name
        return noncontiguousName.withUTF8 { scanName($0) }
    }

    private static func scanName(_ utf8: UnsafeBufferPointer<UInt8>) -> DeviceModel? {
        let length = utf8.count
        guard length >= 3, let source = utf8.baseAddress else { return nil }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: length) { lower in
            let base = lower.baseAddress!
            var best: DeviceModel?
            var rank = 16
            var hasSpaceOne = false
            for index in 0..<length {
                let byte = source[index]
                base[index] = (byte >= 0x41 && byte <= 0x5A) ? byte | 0x20 : byte
            }

            for index in 0..<(length - 2) {
                let start = base + index
                let remaining = length - index
                @inline(__always)
                func consider(_ pattern: StaticString, _ model: DeviceModel, _ priority: Int) {
                    if priority < rank, matches(pattern, at: start, remaining: remaining) {
                        rank = priority
                        best = model
                    }
                }

                switch start.pointee {
                case 0x73:  // s
                    if matches("space one", at: start, remaining: remaining) {
                        if matches("space one pro", at: start, remaining: remaining) { return nil }
                        hasSpaceOne = true
                    } else if !hasSpaceOne {
                        consider("space a40", .a3936, 10)
                        consider("space q45", .a3040, 11)
                    }
                case 0x72:  // r
                    consider("r60i", .d1202, 0)
                    consider("r50i nc", .a3959, 5)
                    consider("r50i", .a3949, 7)
                case 0x70:  // p
                    consider("p31i", .d1202, 1)
                    consider("p40i", .a3955, 4)
                    consider("p30i", .a3959, 6)
                    consider("p20i", .a3949, 8)
                    consider("p25i", .a3949, 9)
                case 0x6C:  // l
                    consider("liberty 4 nc", .a3947, 2)
                    consider("liberty 5", .a3957, 3)
                    consider("life q35", .a3027, 12)
                    consider("life q30", .a3028, 13)
                case 0x71:  // q
                    consider("q30", .a3028, 14)
                    consider("q20i", .a3004, 15)
                default: break
                }
            }
            return hasSpaceOne ? .a3035 : best
        }
    }
}

// MARK: - State

public struct DeviceState: Sendable, Equatable {
    public let model: DeviceModel
    public var tws: TwsStatus?
    public var left = Battery()
    /// `nil` for headphones with a single battery.
    public var right: Battery?
    public var caseBattery: Battery?
    public var firmwareLeft: String?
    public var firmwareRight: String?
    private var serialStorage: SerialStorage = .none
    public var serialNumber: String? {
        get { serialStorage.string }
        set { serialStorage = SerialStorage(newValue) }
    }
    public var soundModes: SoundModes?
    public var soundModeCycle: AmbientSoundModeCycle?
    public var equalizer: EqualizerState?
    public var buttons: ButtonState?
    public var bassUpButton: Bool?
    package var flagValues = DeviceFlagMap()

    public var flags: [DeviceFlag: Bool] {
        get {
            var result: [DeviceFlag: Bool] = [:]
            result.reserveCapacity(flagValues.count)
            for flag in DeviceFlag.allCases {
                if let value = flagValues[flag] { result[flag] = value }
            }
            return result
        }
        set {
            flagValues = DeviceFlagMap()
            for (flag, value) in newValue { flagValues[flag] = value }
        }
    }
    public var dualConnections: Bool?
    public var autoPowerOff: AutoPowerOff?
    public var limitHighVolume: LimitHighVolume?
    public var spatialAudio: SpatialAudio?

    public init(model: DeviceModel) { self.model = model }

    public static func == (lhs: DeviceState, rhs: DeviceState) -> Bool {
        lhs.model == rhs.model &&
        lhs.left == rhs.left &&
        lhs.right == rhs.right &&
        lhs.caseBattery == rhs.caseBattery &&
        lhs.tws == rhs.tws &&
        lhs.bassUpButton == rhs.bassUpButton &&
        lhs.dualConnections == rhs.dualConnections &&
        lhs.soundModeCycle == rhs.soundModeCycle &&
        lhs.autoPowerOff == rhs.autoPowerOff &&
        lhs.limitHighVolume == rhs.limitHighVolume &&
        lhs.spatialAudio == rhs.spatialAudio &&
        lhs.soundModes == rhs.soundModes &&
        lhs.firmwareLeft == rhs.firmwareLeft &&
        lhs.firmwareRight == rhs.firmwareRight &&
        lhs.serialStorage == rhs.serialStorage &&
        lhs.flagValues == rhs.flagValues &&
        lhs.buttons == rhs.buttons &&
        lhs.equalizer == rhs.equalizer
    }

    public var firmware: String? {
        switch (firmwareLeft, firmwareRight) {
        case let (l?, r?) where l == r: l
        case let (l?, r?): "L \(l) · R \(r)"
        case let (l, r): l ?? r
        }
    }

    /// The lowest bud level, for compact displays.
    public var lowestPercent: Int { min(left.percent, right?.percent ?? left.percent) }

    /// Applies an unsolicited update. Returns false when the packet is not understood.
    @discardableResult
    public mutating func apply(_ packet: Packet, profile: DeviceProfile) -> Bool {
        do {
            switch packet.command {
            case Commands.state:
                let previousLdac = profile.requestsLdac ? flagValues[.ldac] : nil
                self = try profile.parse(packet.body)
                // LDAC is reported separately on some models.
                if profile.requestsLdac, flagValues[.ldac] == nil { flagValues[.ldac] = previousLdac }
                return true
            case Commands.soundModesUpdate:
                guard let spec = profile.soundModes else { return false }
                soundModes = try ByteReader.withBytes(packet.body) { try spec.decode(&$0) }
                return true
            case Commands.batteryLevelUpdate:
                try ByteReader.withBytes(packet.body) { r in
                    left.rawLevel = try r.u8()
                    if right != nil { right?.rawLevel = try r.u8() }
                }
                return true
            case Commands.batteryChargingUpdate:
                try ByteReader.withBytes(packet.body) { r in
                    left.isCharging = try r.u8() == 1
                    if right != nil { right?.isCharging = try r.u8() == 1 }
                }
                return true
            case Commands.twsStatusUpdate:
                guard tws != nil else { return false }
                tws = try ByteReader.withBytes(packet.body) { try TwsStatus.read(&$0) }
                return true
            case Commands.ldacState:
                guard profile.flagCommands[.ldac] != nil else { return false }
                flagValues[.ldac] = try ByteReader.withBytes(packet.body) { try $0.bool() }
                return true
            default:
                return false
            }
        } catch {
            return false
        }
    }
}

// MARK: - Profiles

public struct DeviceProfile: Sendable {
    fileprivate final class Storage: Sendable {
        let model: DeviceModel
        let soundModes: SoundModeSpec?
        let equalizer: EqualizerSpec?
        let buttons: ButtonSpec?
        let hasBassUpButton: Bool
        let flagCommands: [DeviceFlag: Command]
        let flags: [DeviceFlag]
        let autoPowerOffMinutes: [Int]?
        let hasLimitHighVolume: Bool
        let hasDualConnections: Bool
        let hasSoundModeCycle: Bool
        let hasSpatialAudio: Bool
        let canResetButtons: Bool
        let requestsLdac: Bool

        init(
            model: DeviceModel,
            soundModes: SoundModeSpec?,
            equalizer: EqualizerSpec?,
            buttons: ButtonSpec?,
            hasBassUpButton: Bool,
            flagCommands: [DeviceFlag: Command],
            autoPowerOffMinutes: [Int]?,
            hasLimitHighVolume: Bool,
            hasDualConnections: Bool,
            hasSoundModeCycle: Bool,
            hasSpatialAudio: Bool,
            canResetButtons: Bool,
            requestsLdac: Bool
        ) {
            self.model = model
            self.soundModes = soundModes
            self.equalizer = equalizer
            self.buttons = buttons
            self.hasBassUpButton = hasBassUpButton
            self.flagCommands = flagCommands
            self.flags = DeviceFlag.allCases.filter { flagCommands[$0] != nil }
            self.autoPowerOffMinutes = autoPowerOffMinutes
            self.hasLimitHighVolume = hasLimitHighVolume
            self.hasDualConnections = hasDualConnections
            self.hasSoundModeCycle = hasSoundModeCycle
            self.hasSpatialAudio = hasSpatialAudio
            self.canResetButtons = canResetButtons
            self.requestsLdac = requestsLdac
        }
    }

    unowned(unsafe) private let storage: Storage

    public var model: DeviceModel { storage.model }
    public var soundModes: SoundModeSpec? { storage.soundModes }
    public var equalizer: EqualizerSpec? { storage.equalizer }
    public var buttons: ButtonSpec? { storage.buttons }
    public var hasBassUpButton: Bool { storage.hasBassUpButton }
    public var flagCommands: [DeviceFlag: Command] { storage.flagCommands }
    /// Minutes for each auto power off index.
    public var autoPowerOffMinutes: [Int]? { storage.autoPowerOffMinutes }
    public var hasLimitHighVolume: Bool { storage.hasLimitHighVolume }
    public var hasDualConnections: Bool { storage.hasDualConnections }
    public var hasSoundModeCycle: Bool { storage.hasSoundModeCycle }
    public var hasSpatialAudio: Bool { storage.hasSpatialAudio }
    public var canResetButtons: Bool { storage.canResetButtons }
    /// LDAC state comes from a separate `01 7F` request (Liberty 4 NC).
    public var requestsLdac: Bool { storage.requestsLdac }
    public var flags: [DeviceFlag] { storage.flags }

    fileprivate init(storage: Storage) {
        self.storage = storage
    }

    public func parse(_ body: [UInt8]) throws -> DeviceState {
        try ByteReader.withBytes(body) { r in
            try Profiles.parse(storage.model, &r)
        }
    }

    public static func profile(for model: DeviceModel) -> DeviceProfile {
        Profiles.storageTable.allProfiles[Int(model.ordinal)]
    }

    /// Tries every profile, most likely first. Used when the name gives no hint.
    public static func detect(stateBody: [UInt8], preferred: DeviceModel? = nil) -> DeviceProfile? {
        let count = stateBody.count
        guard count >= 39 else { return nil }
        return stateBody.withUnsafeBufferPointer { buf -> DeviceProfile? in
            guard let base = buf.baseAddress else { return nil }
            var headers = Profiles.HeaderValidation()
            if let preferred, headers.canParse(preferred, base, count) {
                return profile(for: preferred)
            }
            for model in DeviceModel.allCases where model != preferred {
                if headers.canParse(model, base, count) {
                    return profile(for: model)
                }
            }
            return nil
        }
    }

    /// Detects the matching profile and parses the state body in a single step.
    public static func detectAndParse(stateBody: [UInt8], preferred: DeviceModel? = nil) -> (DeviceProfile, DeviceState)? {
        guard let matched = detect(stateBody: stateBody, preferred: preferred),
              let state = try? matched.parse(stateBody)
        else { return nil }
        return (matched, state)
    }
}

private let common: [DeviceFlag: Command] = [
    .touchTone: Command(0x01, 0x83), .gamingMode: Command(0x01, 0x87), .soundLeakCompensation: Command(0x10, 0x86),
    .surroundSound: Command(0x02, 0x86), .autoPlayPause: Command(0x01, 0x81), .wearingTone: Command(0x01, 0x8C),
    .touchLock: Command(0x04, 0x86), .lowBatteryPrompt: Command(0x10, 0x82), .wearingDetection: Command(0x01, 0x81),
    .ldac: Command(0x01, 0xFF),
]

private func flags(_ list: [DeviceFlag], overrides: [DeviceFlag: Command] = [:]) -> [DeviceFlag: Command] {
    Dictionary(uniqueKeysWithValues: list.map { ($0, overrides[$0] ?? common[$0]!) })
}

private let tenToSixty = [10, 20, 30, 60]
private let halfHours = [30, 60, 90, 120]

// MARK: Parsing helpers

private extension ByteReader {
    @inline(__always)
    mutating func charging() throws -> Bool { try u8() == 1 }

    @inline(__always)
    mutating func dualBattery(_ scale: BatteryScale) throws -> (Battery, Battery) {
        let l = try u8(), r = try u8()
        let lc = try charging(), rc = try charging()
        return (Battery(rawLevel: l, isCharging: lc, scale: scale), Battery(rawLevel: r, isCharging: rc, scale: scale))
    }
}

private extension DeviceState {
    @inline(__always)
    mutating func readSerial(_ r: inout ByteReader) throws {
        serialStorage = try Serial.readStorage(&r)
    }

    @inline(__always)
    mutating func readDualHeader(_ r: inout ByteReader, battery scale: BatteryScale) throws {
        tws = try TwsStatus.read(&r)
        (left, right) = try r.dualBattery(scale)
        (firmwareLeft, firmwareRight) = try Firmware.readDual(&r)
        try readSerial(&r)
    }
}

enum Profiles {
    // The static table owns every storage object referenced by a DeviceProfile.
    fileprivate static let storageTable: (storage: [DeviceProfile.Storage], allProfiles: [DeviceProfile]) = {
        let storage = [
            a3004(), lifeQ3x(.a3027), lifeQ3x(.a3028), a3035(), a3040(), a3936(),
            a3947(), a3949(), a3955(), a3957(), a3959(), d1202(),
        ]
        return (storage, storage.map(DeviceProfile.init(storage:)))
    }()

    struct HeaderValidation {
        private var first: Int8 = -1
        private var second: Int8 = -1
        private var dual: Int8 = -1

        @inline(__always)
        private static func cached(_ value: inout Int8, validating: () -> Bool) -> Bool {
            if value < 0 { value = validating() ? 1 : 0 }
            return value == 1
        }

        @inline(__always)
        mutating func canParse(_ model: DeviceModel, _ base: UnsafePointer<UInt8>, _ count: Int) -> Bool {
            let minimum: Int
            switch model {
            case .a3004: minimum = 39
            case .a3027: minimum = 61
            case .a3028: minimum = 60
            case .a3035: minimum = 92
            case .a3040: minimum = 135
            case .a3936: minimum = 131
            case .a3947: minimum = 158
            case .a3949: minimum = 73
            case .a3955: minimum = 143
            case .a3957: minimum = 154
            case .a3959: minimum = 91
            case .d1202: minimum = 139
            }
            guard count >= minimum else { return false }
            switch model {
            case .a3004, .a3035, .a3040:
                return Self.cached(&first) { Firmware.isValid(base + 2) && Serial.isValid(base + 7) }
            case .a3027, .a3028:
                return Self.cached(&second) { Firmware.isValid(base + 39) && Serial.isValid(base + 44) }
            default:
                return Self.cached(&dual) { Firmware.isValidDual(base + 6) && Serial.isValid(base + 16) }
            }
        }
    }

    static func parse(_ model: DeviceModel, _ r: inout ByteReader) throws -> DeviceState {
        switch model {
        case .a3004: try parseA3004(&r)
        case .a3027: try parseLifeQ3x(.a3027, &r)
        case .a3028: try parseLifeQ3x(.a3028, &r)
        case .a3035: try parseA3035(&r)
        case .a3040: try parseA3040(&r)
        case .a3936: try parseA3936(&r)
        case .a3947: try parseA3947(&r)
        case .a3949: try parseA3949(&r)
        case .a3955: try parseA3955(&r)
        case .a3957: try parseA3957(&r)
        case .a3959: try parseA3959(&r)
        case .d1202: try parseD1202(&r)
        }
    }

    // MARK: Over-ear

    private static func a3004() -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: .a3004,
            soundModes: SoundModeSpecs.firstGeneration(noiseCancelingModes: []),
            equalizer: EqualizerSpec(channels: 1, bands: 10, presets: EqualizerPresets.common,
                                     customPresetID: EqualizerState.customPresetID, requiresBothEarbuds: false, writer: .drc),
            buttons: nil, hasBassUpButton: false, flagCommands: [:], autoPowerOffMinutes: nil,
            hasLimitHighVolume: false, hasDualConnections: false, hasSoundModeCycle: false, hasSpatialAudio: false,
            canResetButtons: false, requestsLdac: false)
    }

    private static func parseA3004(_ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: .a3004)
        s.left = Battery(rawLevel: try r.u8(), isCharging: try r.charging(), scale: BatteryScale(max: 5))
        s.firmwareLeft = try Firmware.read(&r)
        try s.readSerial(&r)
        s.equalizer = try EqualizerState.read(&r, channels: 1, bands: 10)
        s.soundModes = try SoundModeSpecs.decodeFirstGeneration(&r)
        return s
    }

    private static func lifeQ3x(_ model: DeviceModel) -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: model,
            soundModes: SoundModeSpecs.firstGeneration(noiseCancelingModes: [.transport, .indoor, .outdoor]),
            equalizer: EqualizerSpec(channels: 1, bands: 8, presets: EqualizerPresets.common,
                                     customPresetID: EqualizerState.customPresetID, requiresBothEarbuds: false, writer: .basic),
            buttons: nil, hasBassUpButton: false,
            flagCommands: model == .a3027 ? flags([.wearingDetection]) : [:],
            autoPowerOffMinutes: model == .a3028 ? halfHours : nil,
            hasLimitHighVolume: false, hasDualConnections: false, hasSoundModeCycle: false, hasSpatialAudio: false,
            canResetButtons: false, requestsLdac: false)
    }

    private static func parseLifeQ3x(_ model: DeviceModel, _ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: model)
        s.left = Battery(rawLevel: try r.u8(), isCharging: try r.charging(), scale: BatteryScale(max: 5))
        var eq = try EqualizerState.read(&r, channels: 1, bands: 8)
        eq.gender = try r.u8()
        eq.ageRange = try r.u8()
        s.equalizer = eq
        try r.skip(1 + 2 * 8 + 4)  // basic HearID
        s.soundModes = try SoundModeSpecs.decodeFirstGeneration(&r)
        s.firmwareLeft = try Firmware.read(&r)
        try s.readSerial(&r)
        if model == .a3027 {
            s.flagValues[.wearingDetection] = try r.bool()
        } else if r.remaining >= 7 {
            try r.skip(3)  // unknown, touch control, dual connections
            s.autoPowerOff = try AutoPowerOff.read(&r)
        }
        return s
    }

    private static func a3040() -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: .a3040, soundModes: SoundModeSpecs.a3040,
            equalizer: EqualizerSpec(channels: 1, bands: 10, presets: EqualizerPresets.spaceQ45,
                                     customPresetID: EqualizerState.customPresetID, requiresBothEarbuds: false, writer: .spaceQ45),
            buttons: nil, hasBassUpButton: true,
            flagCommands: flags([.ldac, .voicePrompt, .lowBatteryPrompt],
                                overrides: [.voicePrompt: Command(0x01, 0xAE), .lowBatteryPrompt: Command(0x01, 0xAF)]),
            autoPowerOffMinutes: halfHours, hasLimitHighVolume: true, hasDualConnections: true, hasSoundModeCycle: true,
            hasSpatialAudio: false, canResetButtons: false, requestsLdac: false)
    }

    private static func parseA3040(_ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: .a3040)
        s.left = Battery(rawLevel: try r.u8(), scale: BatteryScale(max: 5))
        try r.skip(1)
        s.firmwareLeft = try Firmware.read(&r)
        try s.readSerial(&r)
        var eq = try EqualizerState.read(&r, channels: 1, bands: 10)
        try r.skip(10 + 2)  // DRC, unknown
        s.bassUpButton = try r.u8() == ButtonAction.bassUp.rawValue
        s.soundModeCycle = AmbientSoundModeCycle(byte: try r.u8())
        s.soundModes = try SoundModeSpecs.a3040.decode(&r)
        try r.skip(6)
        s.flagValues[.ldac] = try r.bool()
        s.dualConnections = try r.bool()
        try r.skip(2)
        s.autoPowerOff = try AutoPowerOff.read(&r)
        s.limitHighVolume = try LimitHighVolume.read(&r)
        s.flagValues[.voicePrompt] = try r.bool()
        s.flagValues[.lowBatteryPrompt] = try r.bool()
        try r.skip(5)
        let hEnabled = try r.bool()
        let hVol = try HearID.readChannels(&r, channels: 2, bands: 10)
        let hTime = try HearID.readTime(&r)
        let hType = try r.u8()
        let hCustom = try HearID.readChannels(&r, channels: 2, bands: 10)
        try r.skip(10)
        let hGenre = try r.u16le()
        eq.hearID = HearID(
            isEnabled: hEnabled,
            volumeAdjustments: hVol,
            time: hTime,
            type: hType,
            customVolumeAdjustments: hCustom,
            musicGenre: hGenre
        )
        s.equalizer = eq
        return s
    }

    private static func a3035() -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: .a3035, soundModes: SoundModeSpecs.a3035,
            equalizer: EqualizerSpec(channels: 1, bands: 10, presets: EqualizerPresets.spaceOne,
                                     customPresetID: EqualizerState.customPresetID, requiresBothEarbuds: false, writer: .spaceOne),
            buttons: nil, hasBassUpButton: true,
            flagCommands: flags([.autoPlayPause, .ldac, .batteryAlert, .ambientSoundModeVoicePrompt],
                                overrides: [.batteryAlert: Command(0x01, 0xAF), .ambientSoundModeVoicePrompt: Command(0x01, 0xAE)]),
            autoPowerOffMinutes: halfHours, hasLimitHighVolume: true, hasDualConnections: true, hasSoundModeCycle: true,
            hasSpatialAudio: false, canResetButtons: false, requestsLdac: false)
    }

    private static func parseA3035(_ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: .a3035)
        s.left = Battery(rawLevel: try r.u8(), scale: BatteryScale(max: 5))
        try r.skip(1)
        s.firmwareLeft = try Firmware.read(&r)
        try s.readSerial(&r)
        var eq = try EqualizerState.read(&r, channels: 1, bands: 10)
        try r.skip(2)
        let hEnabled = try r.bool()
        let hVol = try HearID.readChannels(&r, channels: 1, bands: 10)
        let hTime = try HearID.readTime(&r)
        let hType = try r.u8()
        let hCustom = try HearID.readChannels(&r, channels: 1, bands: 10)
        let hGenre = UInt16(try r.u8())
        eq.hearID = HearID(
            isEnabled: hEnabled,
            volumeAdjustments: hVol,
            time: hTime,
            type: hType,
            customVolumeAdjustments: hCustom,
            musicGenre: hGenre
        )
        s.equalizer = eq
        try r.skip(3)
        s.bassUpButton = try r.u8() == ButtonAction.bassUp.rawValue
        s.soundModeCycle = AmbientSoundModeCycle(byte: try r.u8())
        s.soundModes = try SoundModeSpecs.a3035.decode(&r)
        try r.skip(1)
        s.flagValues[.autoPlayPause] = try r.bool()
        try r.skip(4)
        s.flagValues[.ldac] = try r.bool()
        s.dualConnections = try r.bool()
        try r.skip(2)
        s.autoPowerOff = try AutoPowerOff.read(&r)
        s.limitHighVolume = try LimitHighVolume.read(&r)
        s.flagValues[.ambientSoundModeVoicePrompt] = try r.bool()
        s.flagValues[.batteryAlert] = try r.bool()
        return s
    }

    // MARK: Earbuds

    static let a3949Buttons = ButtonSpec(
        order: [.init(.left, .single), .init(.right, .single), .init(.left, .double), .init(.right, .double),
                .init(.left, .long), .init(.right, .long)],
        presses: [
            ButtonSpec.press(.single, .single, id: 2, ButtonAction.withoutSoundModes),
            ButtonSpec.press(.double, .single, id: 0, ButtonAction.withoutSoundModes),
            ButtonSpec.press(.long, .single, id: 1, ButtonAction.withoutSoundModes),
        ],
        ignoreEnabledFlag: true, supportsSetAll: false)

    private static func a3949() -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: .a3949, soundModes: nil,
            equalizer: EqualizerSpec(channels: 1, bands: 10, presets: EqualizerPresets.type2,
                                     customPresetID: nil, requiresBothEarbuds: true, writer: .drc),
            buttons: a3949Buttons, hasBassUpButton: false, flagCommands: flags([.gamingMode, .touchTone]),
            autoPowerOffMinutes: nil, hasLimitHighVolume: false, hasDualConnections: false, hasSoundModeCycle: false,
            hasSpatialAudio: false, canResetButtons: true, requestsLdac: false)
    }

    private static func parseA3949(_ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: .a3949)
        try s.readDualHeader(&r, battery: BatteryScale(max: 5))
        s.equalizer = try EqualizerState.read(&r, channels: 1, bands: 10)
        try r.skip(11)
        s.buttons = try ButtonState.read(&r, spec: a3949Buttons)
        try r.skip(4)
        s.flagValues[.gamingMode] = try r.bool()
        s.flagValues[.touchTone] = try r.bool()
        return s
    }

    static let a3959Buttons = ButtonSpec.fourPress(ignoreEnabled: true)

    private static func a3959() -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: .a3959, soundModes: SoundModeSpecs.a3959,
            equalizer: EqualizerSpec(channels: 1, bands: 10, presets: EqualizerPresets.type2,
                                     customPresetID: EqualizerState.customPresetID, requiresBothEarbuds: true, writer: .drc),
            buttons: a3959Buttons, hasBassUpButton: false,
            flagCommands: flags([.touchTone, .surroundSound, .lowBatteryPrompt, .gamingMode]),
            autoPowerOffMinutes: tenToSixty, hasLimitHighVolume: false, hasDualConnections: true, hasSoundModeCycle: true,
            hasSpatialAudio: false, canResetButtons: true, requestsLdac: false)
    }

    private static func parseA3959(_ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: .a3959)
        try s.readDualHeader(&r, battery: BatteryScale(max: 10))
        s.equalizer = try EqualizerState.read(&r, channels: 1, bands: 10)
        try r.skip(11)
        s.buttons = try ButtonState.read(&r, spec: a3959Buttons)
        s.soundModeCycle = AmbientSoundModeCycle(byte: try r.u8())
        s.soundModes = try SoundModeSpecs.a3959.decode(&r)
        try r.skip(1)
        s.flagValues[.touchTone] = try r.bool()
        s.dualConnections = try r.bool()
        s.flagValues[.surroundSound] = try r.bool()
        s.autoPowerOff = try AutoPowerOff.read(&r)
        s.flagValues[.lowBatteryPrompt] = try r.bool()
        let gaming = try r.bool()
        try r.skip(12)
        // Gaming mode needs firmware 01.60 or newer on both buds.
        let firmware: Int
        switch (Firmware.number(s.firmwareLeft), Firmware.number(s.firmwareRight)) {
        case let (l?, r?): firmware = min(l, r)
        case let (l?, nil): firmware = l
        case let (nil, r?): firmware = r
        case (nil, nil): firmware = 0
        }
        if firmware >= 160 { s.flagValues[.gamingMode] = gaming }
        return s
    }

    static let a3947Buttons = ButtonSpec.fourPress(enabled: .twsLowBits, ignoreEnabled: true, tripleBeforeLong: false)

    private static func a3947() -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: .a3947, soundModes: SoundModeSpecs.a3947,
            equalizer: EqualizerSpec(channels: 2, bands: 10, presets: EqualizerPresets.type2,
                                     customPresetID: EqualizerState.customPresetID, requiresBothEarbuds: true, writer: .liberty4NC),
            buttons: a3947Buttons, hasBassUpButton: false,
            flagCommands: flags([.ldac, .touchTone, .gamingMode, .soundLeakCompensation, .surroundSound, .autoPlayPause,
                                 .wearingTone, .touchLock, .lowBatteryPrompt],
                                overrides: [.gamingMode: Command(0x10, 0x85)]),
            autoPowerOffMinutes: tenToSixty, hasLimitHighVolume: true, hasDualConnections: false, hasSoundModeCycle: true,
            hasSpatialAudio: false, canResetButtons: true, requestsLdac: true)
    }

    private static func parseA3947(_ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: .a3947)
        try s.readDualHeader(&r, battery: BatteryScale(max: 5))
        try r.skip(5)
        var eq = try EqualizerState.read(&r, channels: 2, bands: 10)
        try r.skip(1)
        let hEnabled = try r.bool()
        let hVol = try HearID.readChannels(&r, channels: 2, bands: 10)
        let hTime = try HearID.readTime(&r)
        let hType = try r.u8()
        let hCustom = try HearID.readChannels(&r, channels: 2, bands: 10)
        let hGenre = UInt16(try r.u8())
        try r.skip(1)
        eq.hearID = HearID(
            isEnabled: hEnabled,
            volumeAdjustments: hVol,
            time: hTime,
            type: hType,
            customVolumeAdjustments: hCustom,
            musicGenre: hGenre
        )
        s.equalizer = eq
        try r.skip(1)
        s.buttons = try ButtonState.read(&r, spec: a3947Buttons)
        s.soundModeCycle = AmbientSoundModeCycle(byte: try r.u8())
        s.soundModes = try SoundModeSpecs.a3947.decode(&r)
        try r.skip(6)
        s.caseBattery = Battery(rawLevel: try r.u8(), scale: BatteryScale(max: 5))
        try r.skip(1)
        s.flagValues[.soundLeakCompensation] = try r.bool()
        try r.skip(1)
        s.flagValues[.gamingMode] = try r.bool()
        s.flagValues[.touchTone] = try r.bool()
        try r.skip(2)
        _ = try r.bool()  // dual connections (not exposed for this model)
        s.flagValues[.surroundSound] = try r.bool()
        s.limitHighVolume = try LimitHighVolume.read(&r)
        s.flagValues[.autoPlayPause] = try r.bool()
        s.flagValues[.wearingTone] = try r.bool()
        s.autoPowerOff = try AutoPowerOff.read(&r)
        s.flagValues[.touchLock] = try r.bool()
        s.flagValues[.lowBatteryPrompt] = try r.bool()
        return s
    }

    static let a3957Buttons = ButtonSpec.fourPress(ignoreEnabled: false)

    private static func a3957() -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: .a3957, soundModes: SoundModeSpecs.a3957,
            equalizer: EqualizerSpec(channels: 2, bands: 10, presets: EqualizerPresets.type2,
                                     customPresetID: EqualizerState.customPresetID, requiresBothEarbuds: true, writer: .interleaved),
            buttons: a3957Buttons, hasBassUpButton: false,
            flagCommands: flags([.ldac, .touchTone, .lowBatteryPrompt, .wearingTone, .wearingDetection, .soundLeakCompensation, .gamingMode],
                                overrides: [.gamingMode: Command(0x10, 0x85)]),
            autoPowerOffMinutes: tenToSixty, hasLimitHighVolume: true, hasDualConnections: true, hasSoundModeCycle: true,
            hasSpatialAudio: false, canResetButtons: true, requestsLdac: false)
    }

    private static func parseA3957(_ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: .a3957)
        let scale = BatteryScale(max: 10, offset: 1)
        try s.readDualHeader(&r, battery: scale)
        try r.skip(5)
        s.caseBattery = Battery(rawLevel: try r.u8(), scale: scale)
        var eq = try EqualizerState.read(&r, channels: 2, bands: 10)
        eq.ageRange = try r.u8()
        eq.hearID = try HearID.readGenreAtEnd(&r, channels: 2, bands: 10)
        s.equalizer = eq
        try r.skip(1)
        s.buttons = try ButtonState.read(&r, spec: a3957Buttons)
        s.soundModeCycle = AmbientSoundModeCycle(byte: try r.u8())
        s.soundModes = try SoundModeSpecs.a3957.decode(&r)
        try r.skip(1)
        s.flagValues[.wearingTone] = try r.bool()
        s.flagValues[.lowBatteryPrompt] = try r.bool()
        s.flagValues[.ldac] = try r.bool()
        s.dualConnections = try r.bool()
        s.autoPowerOff = try AutoPowerOff.read(&r)
        s.limitHighVolume = try LimitHighVolume.read(&r)
        try r.skip(1 + 6)  // immersive experience, unknown
        s.flagValues[.soundLeakCompensation] = try r.bool()
        s.flagValues[.wearingDetection] = try r.bool()
        s.flagValues[.touchTone] = try r.bool()
        s.flagValues[.gamingMode] = try r.bool()
        try r.skip(1 + 6)  // pressure sensitivity, unknown
        return s
    }

    static let a3955Buttons = ButtonSpec.fourPress(ignoreEnabled: false)

    private static func a3955() -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: .a3955, soundModes: SoundModeSpecs.a3955,
            equalizer: EqualizerSpec(channels: 2, bands: 10, presets: EqualizerPresets.type2,
                                     customPresetID: EqualizerState.customPresetID, requiresBothEarbuds: true, writer: .p40i),
            buttons: a3955Buttons, hasBassUpButton: false, flagCommands: flags([.touchTone, .lowBatteryPrompt]),
            autoPowerOffMinutes: tenToSixty, hasLimitHighVolume: true, hasDualConnections: true, hasSoundModeCycle: true,
            hasSpatialAudio: false, canResetButtons: true, requestsLdac: false)
    }

    private static func parseA3955(_ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: .a3955)
        try s.readDualHeader(&r, battery: BatteryScale(max: 5))
        try r.skip(5)
        s.caseBattery = Battery(rawLevel: try r.u8(), scale: BatteryScale(max: 5))
        var eq = try EqualizerState.read(&r, channels: 2, bands: 10)
        let hearIDStatus = try r.u8()
        eq.isHearIDInitialized = hearIDStatus != 255
        if hearIDStatus == 255 {
            try r.skip(48)
            eq.hearID = HearID(channels: 2)
        } else {
            eq.hearID = try HearID.readGenreAtEnd(&r, channels: 2, bands: 10)
        }
        s.equalizer = eq
        try r.skip(1)
        s.buttons = try ButtonState.read(&r, spec: a3955Buttons)
        s.soundModeCycle = AmbientSoundModeCycle(byte: try r.u8())
        s.soundModes = try SoundModeSpecs.a3955.decode(&r)
        try r.skip(6 + 1 + 1)  // unknown, ANC personalised to ear canal, unknown
        s.flagValues[.touchTone] = try r.bool()
        s.dualConnections = try r.bool()
        s.limitHighVolume = try LimitHighVolume.read(&r)
        s.autoPowerOff = try AutoPowerOff.read(&r)
        try r.skip(1)
        s.flagValues[.lowBatteryPrompt] = try r.bool()
        return s
    }

    static let a3936Buttons = ButtonSpec(
        order: [.init(.left, .single), .init(.right, .single), .init(.left, .double), .init(.right, .double),
                .init(.left, .long), .init(.right, .long)],
        presses: [
            ButtonSpec.press(.single, .twsLowBits, id: 2, ButtonAction.minimal, .disablingOneSideDisablesOther),
            ButtonSpec.press(.double, .twsLowBits, id: 0, ButtonAction.withGamingMode, .disablingOneSideDisablesOther),
            ButtonSpec.press(.long, .twsLowBits, id: 1, ButtonAction.withGamingMode, .disablingOneSideDisablesOther),
        ],
        ignoreEnabledFlag: false, supportsSetAll: false)

    private static func a3936() -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: .a3936, soundModes: SoundModeSpecs.a3936,
            equalizer: EqualizerSpec(channels: 2, bands: 10, presets: EqualizerPresets.type2,
                                     customPresetID: EqualizerState.customPresetID, requiresBothEarbuds: true,
                                     writer: .customHearID(forceSupportsHearID: true)),
            buttons: a3936Buttons, hasBassUpButton: false, flagCommands: flags([.ldac, .touchTone, .gamingMode]),
            autoPowerOffMinutes: halfHours, hasLimitHighVolume: false, hasDualConnections: true, hasSoundModeCycle: true,
            hasSpatialAudio: false, canResetButtons: true, requestsLdac: false)
    }

    private static func parseA3936(_ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: .a3936)
        try s.readDualHeader(&r, battery: BatteryScale(max: 5))
        var eq = try EqualizerState.read(&r, channels: 2, bands: 10)
        eq.ageRange = try r.u8()
        eq.hearID = try HearID.readGenreAtEnd(&r, channels: 2, bands: 10)
        s.equalizer = eq
        try r.skip(1)
        s.buttons = try ButtonState.read(&r, spec: a3936Buttons)
        s.soundModeCycle = AmbientSoundModeCycle(byte: try r.u8())
        s.soundModes = try SoundModeSpecs.a3936.decode(&r)
        s.flagValues[.touchTone] = try r.bool()
        s.caseBattery = Battery(rawLevel: try r.u8(), scale: BatteryScale(max: 10))
        try r.skip(1)  // color
        s.flagValues[.ldac] = try r.bool()
        s.dualConnections = try r.bool()
        s.autoPowerOff = try AutoPowerOff.read(&r)
        s.flagValues[.gamingMode] = try r.bool()
        return s
    }

    static let d1202Buttons = ButtonSpec.fourPress(ignoreEnabled: false, single: ButtonAction.minimal)

    private static func d1202() -> DeviceProfile.Storage {
        DeviceProfile.Storage(
            model: .d1202, soundModes: SoundModeSpecs.d1202,
            equalizer: EqualizerSpec(channels: 2, bands: 10, presets: EqualizerPresets.type2,
                                     customPresetID: EqualizerState.customPresetID, requiresBothEarbuds: true, writer: .interleaved),
            buttons: d1202Buttons, hasBassUpButton: false, flagCommands: flags([.ldac, .touchTone, .lowBatteryPrompt]),
            autoPowerOffMinutes: tenToSixty, hasLimitHighVolume: true, hasDualConnections: true, hasSoundModeCycle: false,
            hasSpatialAudio: true, canResetButtons: true, requestsLdac: false)
    }

    private static func parseD1202(_ r: inout ByteReader) throws -> DeviceState {
        var s = DeviceState(model: .d1202)
        let scale = BatteryScale(max: 10, offset: 1)
        try s.readDualHeader(&r, battery: scale)
        try r.skip(5)
        s.caseBattery = Battery(rawLevel: try r.u8(), scale: scale)
        var eq = try EqualizerState.read(&r, channels: 2, bands: 10)
        try r.skip(1)
        eq.hearID = try HearID.readGenreAtEnd(&r, channels: 2, bands: 10)
        s.equalizer = eq
        try r.skip(1)
        s.buttons = try ButtonState.read(&r, spec: d1202Buttons)
        try r.skip(1)
        s.soundModes = try SoundModeSpecs.d1202.decode(&r)
        try r.skip(1)
        s.flagValues[.touchTone] = try r.bool()
        s.flagValues[.lowBatteryPrompt] = try r.bool()
        s.flagValues[.ldac] = try r.bool()
        s.dualConnections = try r.bool()
        s.autoPowerOff = try AutoPowerOff.read(&r)
        s.limitHighVolume = try LimitHighVolume.read(&r)
        s.spatialAudio = SpatialAudio(isEnabled: try r.bool(), mode: SpatialAudioMode(rawValue: try r.u8()) ?? .music)
        return s
    }
}
