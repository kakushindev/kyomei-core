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
    public let ambientModeRawValues: [UInt8]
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

    init(
        ambientModes: [AmbientSoundMode], noiseCancelingModes: [NoiseCancelingMode],
        manualLevel: LevelStyle?, adaptiveLevel: LevelStyle?, customLevel: ClosedRange<UInt8>?,
        transparencyModes: [TransparencyMode], manualTransparency: ClosedRange<UInt8>?,
        multiSceneModes: [MultiSceneMode], transportationModes: [TransportationMode],
        windNoise: Bool, windNoiseDetection: Bool, environmentDetection: Bool, realTimeAdaptive: Bool,
        adaptiveSensitivity: ClosedRange<UInt8>?, size: Int, codec: SoundModeCodec, transition: Transition
    ) {
        self.ambientModes = ambientModes
        ambientModeRawValues = ambientModes.map(\.rawValue)
        self.noiseCancelingModes = noiseCancelingModes
        self.manualLevel = manualLevel
        self.adaptiveLevel = adaptiveLevel
        self.customLevel = customLevel
        self.transparencyModes = transparencyModes
        self.manualTransparency = manualTransparency
        self.multiSceneModes = multiSceneModes
        self.transportationModes = transportationModes
        self.windNoise = windNoise
        self.windNoiseDetection = windNoiseDetection
        self.environmentDetection = environmentDetection
        self.realTimeAdaptive = realTimeAdaptive
        self.adaptiveSensitivity = adaptiveSensitivity
        self.size = size
        self.codec = codec
        self.transition = transition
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
            return MigrationPlanner(fields: fields, codec: codec).packets(from: current, to: target)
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
        plan(from: current, to: target) { $0 }
    }

    func packets(from current: SoundModes, to target: SoundModes) -> [Packet] {
        plan(from: current, to: target) { Commands.soundModes(codec.encode($0)) }
    }

    private func plan<Step>(from current: SoundModes, to target: SoundModes,
                            makeStep: (SoundModes) -> Step) -> [Step] {
        guard current != target else { return [] }
        let start = packed(current)
        let goal = packed(target)
        let diff = start ^ goal
        guard diff != 0 else { return [makeStep(target)] }
        let lane = diff.trailingZeroBitCount / 8
        if diff >> (lane * 8) <= 0xFF, canChange(lane, in: start) {
            return [makeStep(target)]
        }

        return searchSteps(from: start, to: goal, target: target, makeStep: makeStep)
    }

    @inline(never)
    private func searchSteps<Step>(from start: UInt64, to goal: UInt64, target: SoundModes,
                                   makeStep: (SoundModes) -> Step) -> [Step] {
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: 256) { table in
            withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 128) { states in
                withUnsafeTemporaryAllocation(of: Int32.self, capacity: 128) { parents in
                    var queue = MigrationQueue(table: table.baseAddress!, states: states.baseAddress!,
                                               parents: parents.baseAddress!, capacity: states.count)
                    defer { queue.releaseHeapStorage() }
                    let goalIndex = search(from: start, to: goal, queue: &queue)
                    guard goalIndex >= 0 else { return [makeStep(target)] }

                    var length = 0
                    var index = goalIndex
                    while index > 0 {
                        length += 1
                        index = Int(queue.parents[index])
                    }

                    var steps: [Step] = []
                    steps.reserveCapacity(length)
                    index = goalIndex
                    while index > 0 {
                        let node = queue.states[index]
                        var modes = target
                        for i in fields.indices {
                            fields[i].set(Self.value(in: node, at: i), in: &modes, codec: codec)
                        }
                        steps.append(makeStep(modes))
                        index = Int(queue.parents[index])
                    }
                    steps.reverse()
                    return steps
                }
            }
        }
    }

    private func canChange(_ lane: Int, in state: UInt64) -> Bool {
        var index = lane
        while let parent = fields[index].parent {
            let parentIndex = Int(parent)
            guard parentIndex < index,
                  fields[index].parentValues & (1 << Self.value(in: state, at: parentIndex)) != 0 else { return false }
            index = parentIndex
        }
        return true
    }

    private func search(from start: UInt64, to goal: UInt64, queue: inout MigrationQueue) -> Int {
        _ = queue.insertIfNew(start, parent: -1)
        var head = 0
        let fieldCount = fields.count

        while head < queue.count {
            let state = queue.states[head]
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
                            if next != state, let idx = queue.insertIfNew(next, parent: parentIdx), next == goal {
                                return idx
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
                if next != state, let idx = queue.insertIfNew(next, parent: parentIdx), next == goal {
                    return idx
                }
            }
            head &+= 1
        }
        return -1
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

private struct MigrationQueue {
    private var table: UnsafeMutablePointer<Int32>
    private(set) var states: UnsafeMutablePointer<UInt64>
    private(set) var parents: UnsafeMutablePointer<Int32>
    private(set) var count = 0
    private var capacity: Int
    private var ownsStorage = false

    init(table: UnsafeMutablePointer<Int32>, states: UnsafeMutablePointer<UInt64>,
         parents: UnsafeMutablePointer<Int32>, capacity: Int) {
        self.table = table
        self.states = states
        self.parents = parents
        self.capacity = capacity
        memset(table, -1, 2 * capacity * MemoryLayout<Int32>.stride)
    }

    func releaseHeapStorage() {
        guard ownsStorage else { return }
        table.deallocate()
        states.deallocate()
        parents.deallocate()
    }

    private func slotIndex(_ key: UInt64, mask: Int) -> Int {
        Int(truncatingIfNeeded: (key &* 0x9E37_79B9_7F4A_7C15) >> mask.leadingZeroBitCount) & mask
    }

    mutating func insertIfNew(_ key: UInt64, parent: Int32) -> Int? {
        let mask = 2 * capacity - 1
        var slot = slotIndex(key, mask: mask)
        while table[slot] != -1 {
            if states[Int(table[slot])] == key { return nil }
            slot = (slot + 1) & mask
        }
        if count == capacity {
            grow()
            return insertIfNew(key, parent: parent)
        }
        let index = count
        table[slot] = Int32(index)
        states[index] = key
        parents[index] = parent
        count += 1
        return index
    }

    private mutating func grow() {
        let newCapacity = 2 * capacity
        let newTable = UnsafeMutablePointer<Int32>.allocate(capacity: 2 * newCapacity)
        let newStates = UnsafeMutablePointer<UInt64>.allocate(capacity: newCapacity)
        let newParents = UnsafeMutablePointer<Int32>.allocate(capacity: newCapacity)
        memset(newTable, -1, 2 * newCapacity * MemoryLayout<Int32>.stride)
        newStates.initialize(from: states, count: count)
        newParents.initialize(from: parents, count: count)
        let newMask = 2 * newCapacity - 1
        for i in 0..<count {
            var slot = slotIndex(states[i], mask: newMask)
            while newTable[slot] != -1 { slot = (slot + 1) & newMask }
            newTable[slot] = Int32(i)
        }
        releaseHeapStorage()
        table = newTable
        states = newStates
        parents = newParents
        capacity = newCapacity
        ownsStorage = true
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
        let count: Int
        switch self {
        case .firstGeneration: count = 4
        case .a3936, .a3040, .a3035: count = 6
        case .a3959, .a3947, .a3957, .a3955: count = 7
        case .d1202: count = 8
        }
        return Array(unsafeUninitializedCapacity: count) { buffer, initializedCount in
            let out = buffer.baseAddress!
            let ambient = m.ambient.rawValue
            let vocal: UInt8 = m.transparency == .vocal ? 1 : 0
            out[0] = ambient
            if self == .firstGeneration {
                out[1] = ncByte(m.noiseCanceling)
                out[2] = vocal
                out[3] = m.customLevel
            } else {
                let manual = self == .d1202 ? min(5, max(1, m.manualLevel)) : m.manualLevel
                out[1] = (manual << 4) | m.adaptiveLevel
                out[3] = ncByte(m.noiseCanceling)
                switch self {
                case .firstGeneration:
                    break
                case .d1202:
                    out[2] = vocal
                    out[4] = m.windByte
                    out[5] = 0
                    out[6] = m.multiScene.rawValue
                    out[7] = m.realTimeAdaptive ? 1 : 0
                case .a3959:
                    out[2] = ambient
                    out[4] = m.windByte
                    out[5] = m.adaptiveSensitivity
                    out[6] = m.multiScene.rawValue
                case .a3947:
                    out[2] = vocal
                    out[4] = m.windByte
                    out[5] = m.environmentDetection ? 1 : 0
                    out[6] = m.transportation.rawValue
                case .a3957, .a3955, .a3936:
                    out[2] = vocal
                    out[4] = m.windByte
                    out[5] = m.adaptiveSensitivity
                    if self == .a3957 {
                        out[6] = m.transportation == .car ? 3 : 0
                    } else if self == .a3955 {
                        out[6] = m.multiScene.rawValue
                    }
                case .a3040, .a3035:
                    out[2] = self == .a3035 ? ambient : (m.transparency == .manual ? 1 : 0)
                    out[4] = m.windNoiseSuppression ? 1 : 0
                    out[5] = m.manualTransparencyLevel
                }
            }
            initializedCount = count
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
