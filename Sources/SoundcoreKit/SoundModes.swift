import Foundation

public enum AmbientSoundMode: UInt8, Sendable, CaseIterable, Identifiable {
    case noiseCanceling = 0
    case transparency = 1
    case normal = 2
    public var id: UInt8 { rawValue }
}

/// Union of the noise cancelling sub-modes used across models.
public enum NoiseCancelingMode: String, Sendable, CaseIterable, Identifiable {
    // First generation (Life Q30/Q35): fixed scenes plus a custom level.
    case transport, outdoor, indoor, custom
    // Later models.
    case adaptive, manual, multiScene, transportation
    public var id: String { rawValue }
}

public enum TransparencyMode: String, Sendable, CaseIterable, Identifiable {
    case fullyTransparent, vocal, talk, manual
    public var id: String { rawValue }
}

public enum MultiSceneMode: UInt8, Sendable, CaseIterable, Identifiable {
    case transport = 0
    case outdoor = 1
    case indoor = 2
    public var id: UInt8 { rawValue }
}

public enum TransportationMode: UInt8, Sendable, CaseIterable, Identifiable {
    case plane = 0
    case train = 1
    case bus = 2
    case car = 3
    public var id: UInt8 { rawValue }
}

/// Model independent view of a device's sound mode block. Each model's codec maps its own
/// byte layout onto the fields it supports and leaves the rest untouched.
public struct SoundModes: Sendable, Equatable {
    public var ambient: AmbientSoundMode = .normal
    public var noiseCanceling: NoiseCancelingMode = .adaptive
    public var manualLevel: UInt8 = 1
    /// Read-only on most models: the level the earbuds picked.
    public var adaptiveLevel: UInt8 = 0
    /// First generation custom ANC strength, 0...10.
    public var customLevel: UInt8 = 0
    public var transparency: TransparencyMode = .fullyTransparent
    public var manualTransparencyLevel: UInt8 = 1
    public var multiScene: MultiSceneMode = .transport
    public var transportation: TransportationMode = .plane
    public var windNoiseSuppression = false
    public var windNoiseDetected = false
    public var environmentDetection = false
    public var realTimeAdaptive = false
    public var adaptiveSensitivity: UInt8 = 0

    public init() {}
}

/// How a level is presented: plain numbers or named steps (raw value -> name).
public enum LevelStyle: Sendable, Equatable {
    case numeric(ClosedRange<UInt8>)
    case named([(UInt8, String)])

    public static func == (a: LevelStyle, b: LevelStyle) -> Bool {
        switch (a, b) {
        case let (.numeric(x), .numeric(y)): x == y
        case let (.named(x), .named(y)):
            x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: false
        }
    }
}

public struct SoundModeSpec: Sendable {
    public let ambientModes: [AmbientSoundMode]
    public let noiseCancelingModes: [NoiseCancelingMode]
    public let manualLevel: LevelStyle?
    public let adaptiveLevel: LevelStyle?
    public let customLevel: ClosedRange<UInt8>?
    public let transparencyModes: [TransparencyMode]
    /// Shown when the transparency mode is `.manual`, or always when there are no transparency modes.
    public let manualTransparency: ClosedRange<UInt8>?
    public let multiSceneModes: [MultiSceneMode]
    public let transportationModes: [TransportationMode]
    public let windNoise: Bool
    public let windNoiseDetection: Bool
    public let environmentDetection: Bool
    public let realTimeAdaptive: Bool
    public let adaptiveSensitivity: ClosedRange<UInt8>?

    let size: Int
    let codec: SoundModeCodec
    let transition: Transition

    enum Transition: Sendable {
        /// Send the target in one packet.
        case direct
        /// First generation firmware bug workaround (see `packets(from:to:)`).
        case firstGeneration
        /// Fields that may only change while a parent field has given values.
        case migration([MigrationField])
    }

    public func decode(body: [UInt8]) throws -> SoundModes {
        try ByteReader.withBytes(body) { try decode(&$0) }
    }

    func decode(_ r: inout ByteReader) throws -> SoundModes { try codec.decode(&r) }

    /// `06 81` packets moving the device from `current` to `target`.
    public func packets(from current: SoundModes, to target: SoundModes) -> [Packet] {
        guard current != target else { return [] }
        switch transition {
        case .direct:
            return [Commands.soundModes(codec.encode(target))]
        case .firstGeneration:
            // Changing the noise cancelling mode outside of noise cancelling puts the device in
            // noise cancelling without reporting it, so step through noise cancelling first.
            let needsNoiseCanceling = current.ambient != .noiseCanceling && current.noiseCanceling != target.noiseCanceling
            var packets: [Packet] = []
            if needsNoiseCanceling {
                var step = current
                step.ambient = .noiseCanceling
                packets.append(Commands.soundModes(codec.encode(step)))
            }
            var step = target
            if needsNoiseCanceling { step.ambient = .noiseCanceling }
            packets.append(Commands.soundModes(codec.encode(step)))
            if needsNoiseCanceling { packets.append(Commands.soundModes(codec.encode(target))) }
            return packets
        case .migration(let fields):
            let steps = MigrationPlanner(fields: fields, codec: codec).path(from: current, to: target)
            return steps.map { Commands.soundModes(codec.encode($0)) }
        }
    }
}

struct MigrationField: Sendable {
    enum Kind: UInt8, Sendable {
        case ambient, noiseCanceling, manualLevel, adaptiveLevel, vocalTransparency, manualTransparency
        case manualTransparencyLevel, multiScene, transportation, carTransportation, wind
        case windNoiseSuppression, environmentDetection, adaptiveSensitivity
    }

    let kind: Kind
    let parent: UInt8?
    /// Bit n allows parent byte n. Candidates are visited in ascending byte order.
    let parentValues: UInt8

    init(_ kind: Kind, requires parent: UInt8? = nil, in parentValues: UInt8 = 0) {
        self.kind = kind
        self.parent = parent
        self.parentValues = parentValues
    }

    func value(in modes: SoundModes, codec: SoundModeCodec) -> UInt8 {
        switch kind {
        case .ambient: modes.ambient.rawValue
        case .noiseCanceling: codec.ncByte(modes.noiseCanceling)
        case .manualLevel: modes.manualLevel
        case .adaptiveLevel: modes.adaptiveLevel
        case .vocalTransparency: modes.transparency == .vocal ? 1 : 0
        case .manualTransparency: modes.transparency == .manual ? 1 : 0
        case .manualTransparencyLevel: modes.manualTransparencyLevel
        case .multiScene: modes.multiScene.rawValue
        case .transportation: modes.transportation.rawValue
        case .carTransportation: modes.transportation == .car ? 3 : 0
        case .wind: modes.windByte
        case .windNoiseSuppression: modes.windNoiseSuppression ? 1 : 0
        case .environmentDetection: modes.environmentDetection ? 1 : 0
        case .adaptiveSensitivity: modes.adaptiveSensitivity
        }
    }

    func set(_ value: UInt8, in modes: inout SoundModes, codec: SoundModeCodec) {
        switch kind {
        case .ambient: modes.ambient = ambient(value)
        case .noiseCanceling: modes.noiseCanceling = codec.ncMode(value)
        case .manualLevel: modes.manualLevel = value
        case .adaptiveLevel: modes.adaptiveLevel = value
        case .vocalTransparency: modes.transparency = value == 1 ? .vocal : .fullyTransparent
        case .manualTransparency: modes.transparency = value == 1 ? .manual : .talk
        case .manualTransparencyLevel: modes.manualTransparencyLevel = value
        case .multiScene: modes.multiScene = MultiSceneMode(rawValue: value) ?? .transport
        case .transportation: modes.transportation = TransportationMode(rawValue: value) ?? .plane
        case .carTransportation: modes.transportation = value == 3 ? .car : .plane
        case .wind: modes.setWind(value)
        case .windNoiseSuppression: modes.windNoiseSuppression = value != 0
        case .environmentDetection: modes.environmentDetection = value != 0
        case .adaptiveSensitivity: modes.adaptiveSensitivity = value
        }
    }
}

/// Breadth-first search over field assignments, mirroring OpenSCQ30's migration planner.
struct MigrationPlanner {
    let fields: [MigrationField]
    let codec: SoundModeCodec

    init(fields: [MigrationField], codec: SoundModeCodec) {
        precondition(fields.count <= 8)
        self.fields = fields
        self.codec = codec
    }

    func path(from current: SoundModes, to target: SoundModes) -> [SoundModes] {
        let start = packed(current)
        let goal = packed(target)
        guard start != goal else { return current == target ? [] : [target] }

        // Flat open-addressed hash table (slot -> queue index, -1 = empty) avoids Dictionary SipHash.
        var tableMask = 63
        var table = [Int32](repeating: -1, count: tableMask + 1)
        var queueState: [UInt64] = []
        var queueParent: [Int32] = []
        queueState.reserveCapacity(32)
        queueParent.reserveCapacity(32)

        @inline(__always)
        func slotIndex(_ key: UInt64, _ mask: Int) -> Int {
            Int(truncatingIfNeeded: (key &* 0x9E37_79B9_7F4A_7C15) >> 52) & mask
        }

        func insertIfNew(_ key: UInt64, parent: Int32) -> Int32? {
            if (queueState.count &+ 1) &* 2 > table.count {
                let newCount = table.count &* 2
                let newMask = newCount &- 1
                var newTable = [Int32](repeating: -1, count: newCount)
                for idx in 0..<queueState.count {
                    var s = slotIndex(queueState[idx], newMask)
                    while newTable[s] != -1 { s = (s &+ 1) & newMask }
                    newTable[s] = Int32(idx)
                }
                table = newTable
                tableMask = newMask
            }
            var s = slotIndex(key, tableMask)
            while true {
                let existing = table[s]
                if existing == -1 {
                    let newIndex = Int32(queueState.count)
                    table[s] = newIndex
                    queueState.append(key)
                    queueParent.append(parent)
                    return newIndex
                }
                if queueState[Int(existing)] == key { return nil }
                s = (s &+ 1) & tableMask
            }
        }

        _ = insertIfNew(start, parent: -1)
        var head = 0
        var goalIndex: Int32 = -1
        let fieldCount = fields.count

        outer: while head < queueState.count {
            let state = queueState[head]
            let parentIdx = Int32(head)

            // A child can change only if its parent is editable and has an allowed value.
            var editable: UInt8 = 0
            for i in 0..<fieldCount {
                let field = fields[i]
                if let parent = field.parent {
                    let pIdx = Int(parent)
                    guard editable & (1 << pIdx) != 0 else { continue }
                    let parentValue = Self.value(in: state, at: pIdx)
                    if field.parentValues & (1 << parentValue) == 0 {
                        var allowed = field.parentValues
                        let pShift = pIdx &* 8
                        let pClear = ~(UInt64(0xFF) << pShift)
                        while allowed != 0 {
                            let value = UInt8(allowed.trailingZeroBitCount)
                            let next = (state & pClear) | (UInt64(value) << pShift)
                            if next != state, let idx = insertIfNew(next, parent: parentIdx), next == goal {
                                goalIndex = idx
                                break outer
                            }
                            allowed &= allowed &- 1
                        }
                        continue
                    }
                }
                editable |= 1 << i
                let shift = i &* 8
                let gVal = Self.value(in: goal, at: i)
                let next = (state & ~(UInt64(0xFF) << shift)) | (UInt64(gVal) << shift)
                if next != state, let idx = insertIfNew(next, parent: parentIdx), next == goal {
                    goalIndex = idx
                    break outer
                }
            }
            head &+= 1
        }
        guard goalIndex != -1 else { return [target] }

        var steps: [SoundModes] = []
        steps.reserveCapacity(4)
        var idx = Int(goalIndex)
        while idx > 0 {
            let node = queueState[idx]
            var modes = target
            for i in 0..<fieldCount {
                fields[i].set(Self.value(in: node, at: i), in: &modes, codec: codec)
            }
            steps.append(modes)
            idx = Int(queueParent[idx])
        }
        steps.reverse()
        return steps
    }

    private func packed(_ modes: SoundModes) -> UInt64 {
        var state: UInt64 = 0
        for (i, field) in fields.enumerated() {
            state |= UInt64(field.value(in: modes, codec: codec)) << (i * 8)
        }
        return state
    }

    private static func value(in state: UInt64, at index: Int) -> UInt8 {
        UInt8(truncatingIfNeeded: state >> (index * 8))
    }
}

// MARK: - Byte helpers

private func ambient(_ b: UInt8) -> AmbientSoundMode { AmbientSoundMode(rawValue: b) ?? .noiseCanceling }

private extension SoundModes {
    var windByte: UInt8 { (windNoiseSuppression ? 1 : 0) | (windNoiseDetected ? 2 : 0) }

    mutating func setWind(_ b: UInt8) {
        windNoiseSuppression = b & 1 != 0
        windNoiseDetected = b & 2 != 0
    }
}

// MARK: - Codecs

enum SoundModeCodec: UInt8, Sendable {
    case firstGeneration, d1202, a3959, a3947, a3957, a3955, a3936, a3040, a3035

    func decode(_ r: inout ByteReader) throws -> SoundModes {
        var m = SoundModes()
        m.ambient = ambient(try r.u8())
        let levels = try r.u8()
        switch self {
        case .firstGeneration:
            m.noiseCanceling = ncMode(levels)
            m.transparency = try r.u8() == 1 ? .vocal : .fullyTransparent
            let level = try r.u8()
            m.customLevel = level == 255 ? level : min(10, level)
        case .d1202:
            m.manualLevel = min(5, max(1, levels >> 4))
            m.adaptiveLevel = (levels & 0x0F) <= 2 ? levels & 0x0F : 0
            m.transparency = try r.u8() == 1 ? .vocal : .fullyTransparent
            m.noiseCanceling = ncMode(try r.u8())
            m.setWind(try r.u8())
            try r.skip(1)
            m.multiScene = MultiSceneMode(rawValue: try r.u8()) ?? .transport
            m.realTimeAdaptive = try r.bool()
        case .a3959:
            m.manualLevel = min(5, max(1, levels >> 4))
            m.adaptiveLevel = min(5, max(1, levels & 0x0F))
            try r.skip(1)
            m.noiseCanceling = ncMode(try r.u8())
            m.setWind(try r.u8())
            m.adaptiveSensitivity = try r.u8()
            m.multiScene = MultiSceneMode(rawValue: try r.u8()) ?? .transport
        case .a3947:
            m.manualLevel = min(5, levels >> 4)
            m.adaptiveLevel = min(5, levels & 0x0F)
            m.transparency = try r.u8() == 1 ? .vocal : .fullyTransparent
            m.noiseCanceling = ncMode(try r.u8())
            m.setWind(try r.u8())
            m.environmentDetection = try r.bool()
            m.transportation = TransportationMode(rawValue: try r.u8()) ?? .plane
        case .a3957:
            m.manualLevel = min(5, max(1, levels >> 4))
            m.adaptiveLevel = (levels & 0x0F) <= 2 ? levels & 0x0F : 0
            m.transparency = try r.u8() == 1 ? .vocal : .fullyTransparent
            m.noiseCanceling = ncMode(try r.u8())
            m.setWind(try r.u8())
            m.adaptiveSensitivity = try r.u8()
            m.transportation = try r.u8() == 3 ? .car : .plane
        case .a3955:
            m.manualLevel = min(5, max(1, levels >> 4))
            m.adaptiveLevel = (1...3).contains(levels & 0x0F) ? levels & 0x0F : 1
            m.transparency = try r.u8() == 1 ? .vocal : .fullyTransparent
            m.noiseCanceling = ncMode(try r.u8())
            m.setWind(try r.u8())
            m.adaptiveSensitivity = try r.u8()
            m.multiScene = MultiSceneMode(rawValue: try r.u8()) ?? .transport
        case .a3936:
            m.manualLevel = (1...3).contains(levels >> 4) ? levels >> 4 : 1
            m.adaptiveLevel = (levels & 0x0F) <= 2 ? levels & 0x0F : 0
            m.transparency = try r.u8() == 1 ? .vocal : .fullyTransparent
            m.noiseCanceling = ncMode(try r.u8())
            m.setWind(try r.u8())
            m.adaptiveSensitivity = try r.u8()
        case .a3040:
            m.manualLevel = min(5, max(1, levels >> 4))
            m.adaptiveLevel = min(5, levels & 0x0F)
            m.transparency = try r.u8() == 1 ? .manual : .talk
            m.noiseCanceling = ncMode(try r.u8())
            m.windNoiseSuppression = try r.bool()
            m.manualTransparencyLevel = min(5, max(1, try r.u8()))
        case .a3035:
            m.manualLevel = min(5, max(1, levels >> 4))
            m.adaptiveLevel = min(5, max(1, levels & 0x0F))
            try r.skip(1)
            m.noiseCanceling = ncMode(try r.u8())
            m.windNoiseSuppression = try r.bool()
            m.manualTransparencyLevel = min(5, max(1, try r.u8()))
        }
        return m
    }

    func encode(_ m: SoundModes) -> [UInt8] {
        switch self {
        case .firstGeneration:
            [m.ambient.rawValue, ncByte(m.noiseCanceling),
             m.transparency == .vocal ? 1 : 0, m.customLevel]
        case .d1202:
            [m.ambient.rawValue, (min(5, max(1, m.manualLevel)) << 4) | m.adaptiveLevel,
             m.transparency == .vocal ? 1 : 0, ncByte(m.noiseCanceling), m.windByte, 0,
             m.multiScene.rawValue, m.realTimeAdaptive ? 1 : 0]
        case .a3959:
            [m.ambient.rawValue, (m.manualLevel << 4) | m.adaptiveLevel, m.ambient.rawValue,
             ncByte(m.noiseCanceling), m.windByte, m.adaptiveSensitivity, m.multiScene.rawValue]
        case .a3947:
            [m.ambient.rawValue, (m.manualLevel << 4) | m.adaptiveLevel, m.transparency == .vocal ? 1 : 0,
             ncByte(m.noiseCanceling), m.windByte, m.environmentDetection ? 1 : 0, m.transportation.rawValue]
        case .a3957:
            [m.ambient.rawValue, (m.manualLevel << 4) | m.adaptiveLevel, m.transparency == .vocal ? 1 : 0,
             ncByte(m.noiseCanceling), m.windByte, m.adaptiveSensitivity, m.transportation == .car ? 3 : 0]
        case .a3955:
            [m.ambient.rawValue, (m.manualLevel << 4) | m.adaptiveLevel, m.transparency == .vocal ? 1 : 0,
             ncByte(m.noiseCanceling), m.windByte, m.adaptiveSensitivity, m.multiScene.rawValue]
        case .a3936:
            [m.ambient.rawValue, (m.manualLevel << 4) | m.adaptiveLevel, m.transparency == .vocal ? 1 : 0,
             ncByte(m.noiseCanceling), m.windByte, m.adaptiveSensitivity]
        case .a3040:
            [m.ambient.rawValue, (m.manualLevel << 4) | m.adaptiveLevel, m.transparency == .manual ? 1 : 0,
             ncByte(m.noiseCanceling), m.windNoiseSuppression ? 1 : 0, m.manualTransparencyLevel]
        case .a3035:
            [m.ambient.rawValue, (m.manualLevel << 4) | m.adaptiveLevel, m.ambient.rawValue,
             ncByte(m.noiseCanceling), m.windNoiseSuppression ? 1 : 0, m.manualTransparencyLevel]
        }
    }

    func ncByte(_ mode: NoiseCancelingMode) -> UInt8 {
        switch (self, mode) {
        case (.firstGeneration, .outdoor): 1
        case (.firstGeneration, .indoor): 2
        case (.firstGeneration, .custom): 3
        case (.firstGeneration, _): 0
        case (_, .adaptive): 1
        case (.d1202, .multiScene), (.a3959, .multiScene), (.a3955, .multiScene): 2
        case (.a3947, .transportation), (.a3957, .transportation): 2
        default: 0
        }
    }

    func ncMode(_ byte: UInt8) -> NoiseCancelingMode {
        switch (self, byte) {
        case (.firstGeneration, 1): .outdoor
        case (.firstGeneration, 2): .indoor
        case (.firstGeneration, 3): .custom
        case (.firstGeneration, _): .transport
        case (_, 1): .adaptive
        case (.d1202, 2), (.a3959, 2), (.a3955, 2): .multiScene
        case (.a3947, 2), (.a3957, 2): .transportation
        default: .manual
        }
    }
}

public enum SoundModeSpecs {
    static let strengthNames: LevelStyle = .named([(0, "Light"), (1, "Moderate"), (2, "Strong")])

    static func decodeFirstGeneration(_ r: inout ByteReader) throws -> SoundModes {
        try SoundModeCodec.firstGeneration.decode(&r)
    }

    /// Life Q30 / Q35 / Q20i: `[ambient, nc mode, transparency, custom level]`.
    static func firstGeneration(noiseCancelingModes: [NoiseCancelingMode]) -> SoundModeSpec {
        SoundModeSpec(
            ambientModes: [.noiseCanceling, .transparency, .normal],
            noiseCancelingModes: noiseCancelingModes, manualLevel: nil, adaptiveLevel: nil,
            customLevel: noiseCancelingModes.contains(.custom) ? 0...10 : nil,
            transparencyModes: [], manualTransparency: nil, multiSceneModes: [], transportationModes: [],
            windNoise: false, windNoiseDetection: false, environmentDetection: false, realTimeAdaptive: false,
            adaptiveSensitivity: nil, size: 4,
            codec: .firstGeneration,
            transition: .firstGeneration)
    }

    /// soundcore R60i NC / P31i (D1202).
    static let d1202 = SoundModeSpec(
        ambientModes: [.noiseCanceling, .transparency, .normal],
        noiseCancelingModes: [.adaptive, .manual, .multiScene],
        manualLevel: .numeric(1...5), adaptiveLevel: strengthNames, customLevel: nil,
        transparencyModes: [.fullyTransparent, .vocal], manualTransparency: nil,
        multiSceneModes: MultiSceneMode.allCases, transportationModes: [],
        windNoise: true, windNoiseDetection: true, environmentDetection: false, realTimeAdaptive: true,
        adaptiveSensitivity: nil, size: 8,
        codec: .d1202,
        transition: .direct)

    /// soundcore P30i / R50i NC (A3959).
    static let a3959 = SoundModeSpec(
        ambientModes: [.noiseCanceling, .transparency, .normal],
        noiseCancelingModes: [.adaptive, .manual, .multiScene],
        manualLevel: .numeric(1...5), adaptiveLevel: .numeric(1...5), customLevel: nil,
        transparencyModes: [], manualTransparency: nil,
        multiSceneModes: MultiSceneMode.allCases, transportationModes: [],
        windNoise: true, windNoiseDetection: true, environmentDetection: false, realTimeAdaptive: false,
        adaptiveSensitivity: 0...10, size: 7,
        codec: .a3959,
        transition: .migration([
            .init(.ambient),
            .init(.noiseCanceling, requires: 0, in: 0b001),
            .init(.adaptiveLevel, requires: 1, in: 0b010),
            .init(.manualLevel, requires: 1, in: 0b001),
            .init(.multiScene, requires: 1, in: 0b100),
            .init(.wind, requires: 0, in: 0b011),
            .init(.adaptiveSensitivity),
        ]))

    /// soundcore Liberty 4 NC (A3947).
    static let a3947 = SoundModeSpec(
        ambientModes: [.noiseCanceling, .transparency, .normal],
        noiseCancelingModes: [.adaptive, .manual, .transportation],
        manualLevel: .numeric(1...5), adaptiveLevel: .numeric(0...5), customLevel: nil,
        transparencyModes: [.fullyTransparent, .vocal], manualTransparency: nil,
        multiSceneModes: [], transportationModes: TransportationMode.allCases,
        windNoise: true, windNoiseDetection: true, environmentDetection: true, realTimeAdaptive: false,
        adaptiveSensitivity: nil, size: 7,
        codec: .a3947,
        transition: .migration([
            .init(.ambient),
            .init(.vocalTransparency, requires: 0, in: 0b010),
            .init(.noiseCanceling, requires: 0, in: 0b001),
            .init(.transportation, requires: 2, in: 0b100),
            .init(.manualLevel, requires: 2, in: 0b001),
            .init(.adaptiveLevel, requires: 2, in: 0b010),
            .init(.environmentDetection, requires: 2, in: 0b010),
            .init(.wind, requires: 0, in: 0b011),
        ]))

    /// soundcore Liberty 5 (A3957).
    static let a3957 = SoundModeSpec(
        ambientModes: [.noiseCanceling, .transparency, .normal],
        noiseCancelingModes: [.adaptive, .manual, .transportation],
        manualLevel: .numeric(1...5), adaptiveLevel: strengthNames, customLevel: nil,
        transparencyModes: [.fullyTransparent, .vocal], manualTransparency: nil,
        multiSceneModes: [], transportationModes: [.plane, .car],
        windNoise: true, windNoiseDetection: true, environmentDetection: false, realTimeAdaptive: false,
        adaptiveSensitivity: nil, size: 7,
        codec: .a3957,
        transition: .migration([
            .init(.ambient),
            .init(.vocalTransparency, requires: 0, in: 0b010),
            .init(.noiseCanceling, requires: 0, in: 0b001),
            .init(.adaptiveLevel, requires: 2, in: 0b010),
            .init(.manualLevel, requires: 2, in: 0b001),
            .init(.carTransportation, requires: 2, in: 0b100),
            .init(.wind, requires: 0, in: 0b011),
            .init(.adaptiveSensitivity, requires: 2, in: 0b010),
        ]))

    /// soundcore P40i (A3955).
    static let a3955 = SoundModeSpec(
        ambientModes: [.noiseCanceling, .transparency, .normal],
        noiseCancelingModes: [.adaptive, .manual, .multiScene],
        manualLevel: .numeric(1...5), adaptiveLevel: .named([(1, "Light"), (2, "Moderate"), (3, "Strong")]),
        customLevel: nil, transparencyModes: [.fullyTransparent, .vocal], manualTransparency: nil,
        multiSceneModes: MultiSceneMode.allCases, transportationModes: [],
        windNoise: true, windNoiseDetection: true, environmentDetection: false, realTimeAdaptive: false,
        adaptiveSensitivity: nil, size: 7,
        codec: .a3955,
        transition: .migration([
            .init(.ambient),
            .init(.vocalTransparency, requires: 0, in: 0b010),
            .init(.noiseCanceling, requires: 0, in: 0b001),
            .init(.adaptiveLevel, requires: 2, in: 0b010),
            .init(.manualLevel, requires: 2, in: 0b001),
            .init(.multiScene, requires: 2, in: 0b100),
            .init(.wind, requires: 0, in: 0b011),
            .init(.adaptiveSensitivity, requires: 2, in: 0b010),
        ]))

    /// soundcore Space A40 (A3936).
    static let a3936 = SoundModeSpec(
        ambientModes: [.noiseCanceling, .transparency, .normal],
        noiseCancelingModes: [.adaptive, .manual],
        manualLevel: .named([(1, "Light"), (2, "Moderate"), (3, "Strong")]),
        adaptiveLevel: .named([(0, "Low Noise"), (1, "Medium Noise"), (2, "High Noise")]),
        customLevel: nil, transparencyModes: [.fullyTransparent, .vocal], manualTransparency: nil,
        multiSceneModes: [], transportationModes: [],
        windNoise: true, windNoiseDetection: true, environmentDetection: false, realTimeAdaptive: false,
        adaptiveSensitivity: nil, size: 6,
        codec: .a3936,
        transition: .direct)

    /// soundcore Space Q45 (A3040).
    static let a3040 = SoundModeSpec(
        ambientModes: [.noiseCanceling, .transparency, .normal],
        noiseCancelingModes: [.adaptive, .manual],
        manualLevel: .numeric(1...5), adaptiveLevel: .numeric(0...5), customLevel: nil,
        transparencyModes: [.talk, .manual], manualTransparency: 1...5,
        multiSceneModes: [], transportationModes: [],
        windNoise: true, windNoiseDetection: false, environmentDetection: false, realTimeAdaptive: false,
        adaptiveSensitivity: nil, size: 6,
        codec: .a3040,
        transition: .migration([
            .init(.ambient),
            .init(.noiseCanceling, requires: 0, in: 0b001),
            .init(.manualLevel, requires: 1, in: 0b001),
            .init(.adaptiveLevel, requires: 1, in: 0b010),
            .init(.manualTransparency, requires: 0, in: 0b010),
            .init(.manualTransparencyLevel, requires: 4, in: 0b010),
            .init(.windNoiseSuppression, requires: 0, in: 0b011),
        ]))

    /// soundcore Space One (A3035). Its "custom" ANC is presented as manual.
    static let a3035 = SoundModeSpec(
        ambientModes: [.noiseCanceling, .transparency, .normal],
        noiseCancelingModes: [.adaptive, .manual],
        manualLevel: .numeric(1...5), adaptiveLevel: .numeric(1...5), customLevel: nil,
        transparencyModes: [], manualTransparency: 1...5,
        multiSceneModes: [], transportationModes: [],
        windNoise: true, windNoiseDetection: false, environmentDetection: false, realTimeAdaptive: false,
        adaptiveSensitivity: nil, size: 6,
        codec: .a3035,
        transition: .migration([
            .init(.ambient),
            .init(.noiseCanceling, requires: 0, in: 0b001),
            .init(.adaptiveLevel, requires: 1, in: 0b010),
            .init(.manualLevel, requires: 1, in: 0b001),
            .init(.manualTransparencyLevel, requires: 0, in: 0b010),
            .init(.windNoiseSuppression, requires: 0, in: 0b011),
        ]))
}
