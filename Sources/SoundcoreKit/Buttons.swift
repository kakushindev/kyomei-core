import Foundation

public enum ButtonSide: UInt8, Sendable, CaseIterable, Identifiable {
    case left = 0
    case right = 1
    public var id: UInt8 { rawValue }
}

public enum PressKind: Int, Sendable, CaseIterable, Identifiable {
    case single, double, triple, long
    public var id: Int { rawValue }
}

public enum ButtonAction: UInt8, Sendable, CaseIterable, Identifiable {
    case volumeUp = 0
    case volumeDown = 1
    case previousSong = 2
    case nextSong = 3
    case ambientSoundMode = 4
    case voiceAssistant = 5
    case playPause = 6
    case bassUp = 7
    case gamingMode = 9
    public var id: UInt8 { rawValue }

    public static let minimal: [ButtonAction] = [.volumeUp, .volumeDown, .previousSong, .nextSong, .playPause]
    public static let common: [ButtonAction] = [.volumeUp, .volumeDown, .previousSong, .nextSong, .ambientSoundMode, .voiceAssistant, .playPause]
    public static let withoutSoundModes: [ButtonAction] = [.volumeUp, .volumeDown, .previousSong, .nextSong, .voiceAssistant, .playPause]
    public static let withGamingMode: [ButtonAction] = common + [.gamingMode]
}

public struct ButtonKey: Hashable, Sendable {
    public var side: ButtonSide
    public var press: PressKind
    public init(_ side: ButtonSide, _ press: PressKind) {
        self.side = side
        self.press = press
    }
}

public enum EnabledFlagKind: Sendable { case none, single, twsLowBits }
public enum ActionKind: Sendable { case single, twsLowBits }

public enum ButtonDisableMode: Sendable {
    case notDisablable
    case individual
    case disablingOneSideDisablesOther
}

public struct PressSettings: Sendable {
    public let press: PressKind
    public let enabledFlag: EnabledFlagKind
    public let action: ActionKind
    public let buttonID: UInt8
    public let actions: [ButtonAction]
    public let disableMode: ButtonDisableMode
}

public struct ButtonSpec: Sendable {
    /// Order of the buttons in the state packet.
    public let order: [ButtonKey]
    public let presses: [PressSettings]
    /// Disable buttons through action 0xF instead of the enabled flag.
    public let ignoreEnabledFlag: Bool
    public let supportsSetAll: Bool
    public let pressKinds: [PressKind]
    let readPlan: [(EnabledFlagKind, ActionKind)]
    private let pressLookup: [PressSettings?]
    private let keyIndices: [Int8]

    init(order: [ButtonKey], presses: [PressSettings], ignoreEnabledFlag: Bool, supportsSetAll: Bool) {
        self.order = order
        self.presses = presses
        self.ignoreEnabledFlag = ignoreEnabledFlag
        self.supportsSetAll = supportsSetAll

        var pressLookup = [PressSettings?](repeating: nil, count: 4)
        for settings in presses where pressLookup[settings.press.rawValue] == nil {
            pressLookup[settings.press.rawValue] = settings
        }
        self.pressLookup = pressLookup

        var keyIndices = [Int8](repeating: -1, count: 8)
        var pressMask: UInt8 = 0
        var readPlan: [(EnabledFlagKind, ActionKind)] = []
        readPlan.reserveCapacity(order.count)
        for (i, key) in order.enumerated() {
            let slot = Self.slot(for: key)
            if keyIndices[slot] == -1 { keyIndices[slot] = Int8(i) }
            pressMask |= 1 << key.press.rawValue
            // Stop the plan at the first missing press setting, where reading would fail.
            if readPlan.count == i, let settings = pressLookup[key.press.rawValue] {
                readPlan.append((settings.enabledFlag, settings.action))
            }
        }
        self.keyIndices = keyIndices
        self.readPlan = readPlan
        pressKinds = PressKind.allCases.filter { pressMask & (1 << $0.rawValue) != 0 }
    }

    public func settings(for press: PressKind) -> PressSettings? { pressLookup[press.rawValue] }

    func keyIndex(_ key: ButtonKey) -> Int? {
        let index = keyIndices[Self.slot(for: key)]
        return index == -1 ? nil : Int(index)
    }

    private static func slot(for key: ButtonKey) -> Int { Int(key.side.rawValue) * 4 + key.press.rawValue }
}

public enum EnabledStatus: Sendable, Equatable {
    case single(Bool)
    case tws(connected: Bool, disconnected: Bool)

    func current(_ tws: TwsStatus) -> Bool {
        switch self {
        case .single(let e): e
        case let .tws(c, d): tws.isConnected ? c : d
        }
    }

    func withCurrent(_ tws: TwsStatus, _ value: Bool) -> EnabledStatus {
        switch self {
        case .single: .single(value)
        case let .tws(c, d): tws.isConnected ? .tws(connected: value, disconnected: d) : .tws(connected: c, disconnected: value)
        }
    }

    var byte: UInt8 {
        switch self {
        case .single(let e): e ? 1 : 0
        case let .tws(c, d): ((d ? 1 : 0) << 4) | (c ? 1 : 0)
        }
    }
}

public enum ActionStatus: Sendable, Equatable {
    case single(UInt8)
    case tws(connected: UInt8, disconnected: UInt8)

    func current(_ tws: TwsStatus) -> UInt8 {
        switch self {
        case .single(let a): a
        case let .tws(c, d): tws.isConnected ? c : d
        }
    }

    func withCurrent(_ tws: TwsStatus, _ id: UInt8) -> ActionStatus {
        switch self {
        case .single: .single(id)
        case let .tws(c, d): tws.isConnected ? .tws(connected: id, disconnected: d) : .tws(connected: c, disconnected: id)
        }
    }

    var byte: UInt8 {
        switch self {
        case .single(let a): a
        case let .tws(c, d): (d << 4) | c
        }
    }
}

public struct ButtonStatus: Sendable, Equatable {
    public var enabled: EnabledStatus?
    public var action: ActionStatus

    static let disabled: UInt8 = 0xF

    static func read(_ r: inout ByteReader, enabledFlag: EnabledFlagKind, actionKind: ActionKind) throws -> ButtonStatus {
        var enabled: EnabledStatus?
        switch enabledFlag {
        case .none: enabled = nil
        case .single: enabled = .single(try r.bool())
        case .twsLowBits:
            let b = try r.u8()
            enabled = .tws(connected: b & 0xF == 1, disconnected: b >> 4 == 1)
        }
        let a = try r.u8()
        let action: ActionStatus = actionKind == .single ? .single(a) : .tws(connected: a & 0xF, disconnected: a >> 4)
        return ButtonStatus(enabled: enabled, action: action)
    }

    func appendBytes(to out: inout [UInt8]) {
        if let enabled { out.append(enabled.byte) }
        out.append(action.byte)
    }

    func isEnabled(_ tws: TwsStatus) -> Bool {
        enabled.map { $0.current(tws) } ?? (action.current(tws) != Self.disabled)
    }

    func withCurrentAction(_ tws: TwsStatus, _ id: UInt8?) -> ButtonStatus {
        if let id {
            return ButtonStatus(enabled: enabled.map { $0.withCurrent(tws, true) }, action: action.withCurrent(tws, id))
        }
        return ButtonStatus(enabled: enabled.map { $0.withCurrent(tws, false) },
                            action: enabled == nil ? action.withCurrent(tws, Self.disabled) : action)
    }
}

public struct ButtonState: Sendable, Equatable {
    private static let empty = ButtonStatus(enabled: nil, action: .single(0))
    private var slots: (s0: ButtonStatus, s1: ButtonStatus, s2: ButtonStatus, s3: ButtonStatus,
                        s4: ButtonStatus, s5: ButtonStatus, s6: ButtonStatus, s7: ButtonStatus) = (empty, empty, empty, empty, empty, empty, empty, empty)
    private var count: UInt8 = 0
    private var overflow: [ButtonStatus]?

    init(statuses: [ButtonStatus]) {
        self.statuses = statuses
    }

    private init() {}

    public var statuses: [ButtonStatus] {
        get {
            if let overflow { return overflow }
            return (0..<Int(count)).map { self[$0] }
        }
        set {
            if newValue.count <= 8 {
                overflow = nil
                count = UInt8(newValue.count)
                for i in newValue.indices { self[i] = newValue[i] }
            } else {
                overflow = newValue
                count = 0
            }
        }
    }

    private var statusCount: Int { overflow?.count ?? Int(count) }

    private subscript(_ i: Int) -> ButtonStatus {
        get {
            if let overflow { return overflow[i] }
            precondition(i >= 0 && i < Int(count))
            return switch i {
            case 0: slots.s0
            case 1: slots.s1
            case 2: slots.s2
            case 3: slots.s3
            case 4: slots.s4
            case 5: slots.s5
            case 6: slots.s6
            default: slots.s7
            }
        }
        set {
            if overflow != nil {
                overflow![i] = newValue
                return
            }
            precondition(i >= 0 && i < Int(count))
            switch i {
            case 0: slots.s0 = newValue
            case 1: slots.s1 = newValue
            case 2: slots.s2 = newValue
            case 3: slots.s3 = newValue
            case 4: slots.s4 = newValue
            case 5: slots.s5 = newValue
            case 6: slots.s6 = newValue
            default: slots.s7 = newValue
            }
        }
    }

    public static func == (lhs: ButtonState, rhs: ButtonState) -> Bool {
        let count = lhs.statusCount
        guard count == rhs.statusCount else { return false }
        for i in 0..<count where lhs[i] != rhs[i] { return false }
        return true
    }

    static func read(_ r: inout ByteReader, spec: ButtonSpec) throws -> ButtonState {
        var result = ButtonState()
        if spec.readPlan.count > 8 {
            result.overflow = []
            result.overflow!.reserveCapacity(spec.readPlan.count)
        } else {
            result.count = UInt8(spec.readPlan.count)
        }
        for (i, plan) in spec.readPlan.enumerated() {
            let status = try ButtonStatus.read(&r, enabledFlag: plan.0, actionKind: plan.1)
            if result.overflow != nil {
                result.overflow!.append(status)
            } else {
                result[i] = status
            }
        }
        guard spec.readPlan.count == spec.order.count else { throw ParseError.invalid("button settings") }
        return result
    }

    public func action(_ key: ButtonKey, spec: ButtonSpec, tws: TwsStatus) -> ButtonAction? {
        guard let i = spec.keyIndex(key) else { return nil }
        let status = self[i]
        let id: UInt8? = spec.ignoreEnabledFlag
            ? status.action.current(tws)
            : (status.isEnabled(tws) ? status.action.current(tws) : nil)
        guard let id, id != ButtonStatus.disabled else { return nil }
        return ButtonAction(rawValue: id)
    }

    /// New state after assigning `action` (nil disables) to a button, following the model's
    /// disable rules.
    public func setting(_ key: ButtonKey, to action: ButtonAction?, spec: ButtonSpec, tws: TwsStatus) -> ButtonState {
        guard let i = spec.keyIndex(key), let s = spec.settings(for: key.press) else { return self }
        var next = self
        let actionID: UInt8? = spec.ignoreEnabledFlag ? (action?.rawValue ?? ButtonStatus.disabled) : action?.rawValue
        switch s.disableMode {
        case .notDisablable:
            if let action { next[i] = next[i].withCurrentAction(tws, action.rawValue) }
        case .individual:
            next[i] = next[i].withCurrentAction(tws, actionID)
        case .disablingOneSideDisablesOther:
            next[i] = next[i].withCurrentAction(tws, actionID)
            let otherSide: ButtonSide = key.side == .left ? .right : .left
            if let other = spec.keyIndex(ButtonKey(otherSide, key.press)) {
                if !next[other].isEnabled(tws) {
                    if let action {
                        let current = next[other].action.current(tws)
                        next[other] = next[other].withCurrentAction(tws, current != ButtonStatus.disabled ? current : action.rawValue)
                    }
                } else if action == nil {
                    next[other] = next[other].withCurrentAction(tws, nil)
                }
            }
        }
        return next
    }

    /// Packets that turn `self` into `target`.
    public func packets(to target: ButtonState, spec: ButtonSpec) -> [Packet] {
        let end = min(statusCount, target.statusCount)
        var first = 0
        while first < end && self[first] == target[first] { first += 1 }
        guard first < end else { return [] }

        var second = first + 1
        while second < end && self[second] == target[second] { second += 1 }
        if second == end {
            let key = spec.order[first]
            guard let settings = spec.settings(for: key.press) else { return [] }
            let current = self[first]
            let wanted = target[first]
            let enabled = current.enabled == wanted.enabled ? nil : wanted.enabled
            if current.action != wanted.action {
                let action = Packet(Commands.setButton, [key.side.rawValue, settings.buttonID, wanted.action.byte])
                guard let enabled else { return [action] }
                return [action, Packet(Command(0x04, 0x83), [key.side.rawValue, settings.buttonID, enabled.byte])]
            }
            if let enabled {
                return [Packet(Command(0x04, 0x83), [key.side.rawValue, settings.buttonID, enabled.byte])]
            }
            return []
        }

        if spec.supportsSetAll {
            var body: [UInt8] = []
            body.reserveCapacity(target.statusCount * 2)
            for i in 0..<target.statusCount { target[i].appendBytes(to: &body) }
            return [Packet(Command(0x04, 0x84), body)]
        }

        var packets: [Packet] = []
        appendChange(at: first, from: self[first], to: target[first], spec: spec, packets: &packets)
        for i in second..<end where self[i] != target[i] {
            appendChange(at: i, from: self[i], to: target[i], spec: spec, packets: &packets)
        }
        return packets
    }

    private func appendChange(at i: Int, from current: ButtonStatus, to wanted: ButtonStatus,
                              spec: ButtonSpec, packets: inout [Packet]) {
        let key = spec.order[i]
        guard let s = spec.settings(for: key.press) else { return }
        if current.action != wanted.action {
            packets.append(Packet(Commands.setButton, [key.side.rawValue, s.buttonID, wanted.action.byte]))
        }
        if current.enabled != wanted.enabled, let enabled = wanted.enabled {
            packets.append(Packet(Command(0x04, 0x83), [key.side.rawValue, s.buttonID, enabled.byte]))
        }
    }
}

extension ButtonSpec {
    static let lr: [ButtonKey] = [.init(.left, .single), .init(.right, .single), .init(.left, .double), .init(.right, .double)]

    static func press(_ press: PressKind, _ enabled: EnabledFlagKind, id: UInt8, _ actions: [ButtonAction],
                      _ disable: ButtonDisableMode = .individual) -> PressSettings {
        PressSettings(press: press, enabledFlag: enabled, action: .twsLowBits, buttonID: id, actions: actions, disableMode: disable)
    }

    /// Single, double, triple and long press with one action byte each (R60i NC, Liberty 5, P40i, P30i).
    static func fourPress(enabled: EnabledFlagKind = .none, ignoreEnabled: Bool, single: [ButtonAction] = ButtonAction.common,
                          tripleBeforeLong: Bool = true) -> ButtonSpec {
        let tail: [ButtonKey] = tripleBeforeLong
            ? [.init(.left, .triple), .init(.right, .triple), .init(.left, .long), .init(.right, .long)]
            : [.init(.left, .long), .init(.right, .long), .init(.left, .triple), .init(.right, .triple)]
        return ButtonSpec(
            order: lr + tail,
            presses: [
                press(.single, enabled, id: 2, single),
                press(.double, enabled, id: 0, ButtonAction.common),
                press(.triple, enabled, id: 5, ButtonAction.common),
                press(.long, enabled, id: 1, ButtonAction.common),
            ],
            ignoreEnabledFlag: ignoreEnabled, supportsSetAll: false)
    }
}
