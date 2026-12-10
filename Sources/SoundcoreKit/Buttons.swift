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
    public var statuses: [ButtonStatus]

    static func read(_ r: inout ByteReader, spec: ButtonSpec) throws -> ButtonState {
        var statuses: [ButtonStatus] = []
        statuses.reserveCapacity(spec.order.count)
        for (enabledFlag, actionKind) in spec.readPlan {
            statuses.append(try ButtonStatus.read(&r, enabledFlag: enabledFlag, actionKind: actionKind))
        }
        guard statuses.count == spec.order.count else { throw ParseError.invalid("button settings") }
        return ButtonState(statuses: statuses)
    }

    public func action(_ key: ButtonKey, spec: ButtonSpec, tws: TwsStatus) -> ButtonAction? {
        guard let i = spec.keyIndex(key) else { return nil }
        let status = statuses[i]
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
        var next = statuses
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
        return ButtonState(statuses: next)
    }

    /// Packets that turn `self` into `target`.
    public func packets(to target: ButtonState, spec: ButtonSpec) -> [Packet] {
        var packets: [Packet] = []
        var firstChange: Int?
        for (i, (current, wanted)) in zip(statuses, target.statuses).enumerated() where current != wanted {
            if spec.supportsSetAll {
                if firstChange != nil {
                    var body: [UInt8] = []
                    body.reserveCapacity(target.statuses.count * 2)
                    for status in target.statuses { status.appendBytes(to: &body) }
                    return [Packet(Command(0x04, 0x84), body)]
                }
                firstChange = i
            } else {
                appendChange(at: i, from: current, to: wanted, spec: spec, packets: &packets)
            }
        }
        if let i = firstChange {
            appendChange(at: i, from: statuses[i], to: target.statuses[i], spec: spec, packets: &packets)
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
