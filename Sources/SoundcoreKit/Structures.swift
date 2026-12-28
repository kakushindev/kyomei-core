import Foundation

@inline(__always)
private func hexCharUpper(_ nibble: UInt8) -> UInt8 {
    nibble < 10 ? (0x30 &+ nibble) : (0x37 &+ nibble)
}

// Building blocks shared by every model's state packet. Layouts follow OpenSCQ30's
// `common::structures` module.

// MARK: - Battery

public struct BatteryScale: Sendable, Equatable {
    public var max: UInt8
    public var offset: UInt8
    public init(max: UInt8, offset: UInt8 = 0) {
        self.max = max
        self.offset = offset
    }
}

public struct Battery: Sendable, Equatable {
    public var rawLevel: UInt8
    public var isCharging: Bool
    public var scale: BatteryScale

    public init(rawLevel: UInt8 = 0, isCharging: Bool = false, scale: BatteryScale = BatteryScale(max: 5)) {
        self.rawLevel = rawLevel
        self.isCharging = isCharging
        self.scale = scale
    }

    /// Level as the Soundcore app shows it, e.g. 4 of 5.
    public var level: Int { min(Int(scale.max), Int(rawLevel) + Int(scale.offset)) }

    public var percent: Int { scale.max == 0 ? 0 : level * 100 / Int(scale.max) }
}

public enum HostSide: UInt8, Sendable {
    case left = 0
    case right = 1
}

public struct TwsStatus: Sendable, Equatable {
    public var host: HostSide
    public var isConnected: Bool
    public init(host: HostSide = .left, isConnected: Bool = true) {
        self.host = host
        self.isConnected = isConnected
    }

    @inline(__always)
    static func read(_ r: inout ByteReader) throws -> TwsStatus {
        TwsStatus(host: HostSide(rawValue: try r.u8()) ?? .left, isConnected: try r.bool())
    }
}

// MARK: - Firmware / serial

enum Firmware {
    @inline(__always)
    private static func isDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    @inline(__always)
    static func isValid(_ ptr: UnsafePointer<UInt8>) -> Bool {
        ptr[2] == 0x2E && isDigit(ptr[0]) && isDigit(ptr[1]) && isDigit(ptr[3]) && isDigit(ptr[4])
    }

    @inline(__always)
    static func isAbsent(_ ptr: UnsafePointer<UInt8>) -> Bool {
        let b0 = ptr[0]
        return (b0 == 0x00 || b0 == 0xFF) &&
               ptr[1] == b0 && ptr[2] == b0 && ptr[3] == b0 && ptr[4] == b0
    }

    @inline(__always)
    static func isValidDual(_ ptr: UnsafePointer<UInt8>) -> Bool {
        let lValid = isValid(ptr)
        let rValid = isValid(ptr + 5)
        if !lValid && !isAbsent(ptr) { return false }
        if !rValid && !isAbsent(ptr + 5) { return false }
        return lValid || rValid
    }

    @inline(__always)
    private static func makeString(_ ptr: UnsafePointer<UInt8>) -> String {
        String(unsafeUninitializedCapacity: 5) { dst in
            guard let out = dst.baseAddress else { return 0 }
            out[0] = ptr[0]
            out[1] = ptr[1]
            out[2] = ptr[2]
            out[3] = ptr[3]
            out[4] = ptr[4]
            return 5
        }
    }

    /// "03.89". Throws on anything else, which is what makes trial parsing reliable.
    static func read(_ r: inout ByteReader) throws -> String {
        let raw = try r.slice(5)
        guard let ptr = raw.baseAddress, isValid(ptr) else { throw ParseError.invalid("firmware") }
        return makeString(ptr)
    }

    /// Dual firmware: either side may be absent (all 0x00 or 0xFF), but not both.
    static func readDual(_ r: inout ByteReader) throws -> (String?, String?) {
        let left = try r.slice(5)
        let right = try r.slice(5)
        guard let lPtr = left.baseAddress, let rPtr = right.baseAddress else {
            throw ParseError.invalid("dual firmware")
        }
        let lValid = isValid(lPtr)
        let rValid = isValid(rPtr)
        if (!lValid && !isAbsent(lPtr)) || (!rValid && !isAbsent(rPtr)) || (!lValid && !rValid) {
            throw ParseError.invalid("dual firmware")
        }
        return (lValid ? makeString(lPtr) : nil, rValid ? makeString(rPtr) : nil)
    }

    static func parse(_ raw: [UInt8]) -> String? {
        guard raw.count == 5 else { return nil }
        return raw.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress, isValid(ptr) else { return nil }
            return makeString(ptr)
        }
    }

    static func isAbsent(_ raw: [UInt8]) -> Bool {
        guard let first = raw.first else { return true }
        guard first == 0x00 || first == 0xFF else { return false }
        for b in raw where b != first { return false }
        return true
    }

    static func number(_ s: String?) -> Int? {
        guard let s else { return nil }
        let utf8 = s.utf8
        if utf8.count == 5 {
            var it = utf8.makeIterator()
            let b0 = it.next()!
            let b1 = it.next()!
            let b2 = it.next()!
            let b3 = it.next()!
            let b4 = it.next()!
            if b2 == 0x2E, isDigit(b0), isDigit(b1), isDigit(b3), isDigit(b4) {
                return Int(b0 &- 0x30) * 1000 + Int(b1 &- 0x30) * 100 + Int(b3 &- 0x30) * 10 + Int(b4 &- 0x30)
            }
        }
        guard let major = Int(s.prefix(2)), let minor = Int(s.suffix(2)) else { return nil }
        return major * 100 + minor
    }
}

enum Serial {
    @inline(__always)
    private static func isAlnum(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    @inline(__always)
    static func isValid(_ ptr: UnsafePointer<UInt8>) -> Bool {
        var i = 0
        while i < 16 {
            if !isAlnum(ptr[i]) { return false }
            i &+= 1
        }
        return true
    }

    static func readStorage(_ r: inout ByteReader) throws -> SerialStorage {
        let raw = try r.slice(16)
        guard let ptr = raw.baseAddress, isValid(ptr) else { throw ParseError.invalid("serial number") }
        let bytes = UnsafeRawBufferPointer(raw)
        return .ascii16(bytes.loadUnaligned(as: UInt64.self),
                        bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
    }

    static func read(_ r: inout ByteReader) throws -> String {
        try readStorage(&r).string!
    }
}

internal enum SerialStorage: Sendable, Equatable {
    case none
    case ascii16(UInt64, UInt64)
    case custom(String)

    init(_ value: String?) {
        guard let value else {
            self = .none
            return
        }
        var utf8Source = value
        self = utf8Source.withUTF8 { bytes in
            guard bytes.count == 16, bytes.allSatisfy({ $0 < 0x80 }) else { return .custom(value) }
            let raw = UnsafeRawBufferPointer(bytes)
            return .ascii16(raw.loadUnaligned(as: UInt64.self),
                            raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
        }
    }

    var string: String? {
        switch self {
        case .none: nil
        case let .custom(value): value
        case let .ascii16(first, second):
            String(unsafeUninitializedCapacity: 16) { bytes in
                let raw = UnsafeMutableRawBufferPointer(bytes)
                raw.storeBytes(of: first, as: UInt64.self)
                raw.storeBytes(of: second, toByteOffset: 8, as: UInt64.self)
                return 16
            }
        }
    }

    static func == (lhs: SerialStorage, rhs: SerialStorage) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none): true
        case let (.ascii16(a, b), .ascii16(c, d)): a == c && b == d
        case let (.custom(a), .custom(b)): a == b
        case (.ascii16, .custom), (.custom, .ascii16): lhs.string == rhs.string
        default: false
        }
    }
}

// MARK: - Equalizer

public enum Volume {
    public static let min: Int16 = -120
    public static let max: Int16 = 134

    private struct DRCColumns: Sendable {
        let c0, c1, c2, c3, c4, c5, c6, c7: SIMD8<Double>
    }

    private static let drcS = 0.85
    private static let drcL = 0.95
    private static let drcCols = DRCColumns(
        c0: SIMD8<Double>(1.26, -0.71 * 0.85, 0.177, -0.0494, 0.0345, -0.0197, 0.0075, -0.00217),
        c1: SIMD8<Double>(-0.71 * 0.85, 1.73 * 0.95, -0.81 * 0.85, 0.204, -0.068, 0.045, -0.0235, 0.0075),
        c2: SIMD8<Double>(0.177, 0, 1.73 * 0.95, 0, 0.208, -0.07, 0.045, -0.0197),
        c3: SIMD8<Double>(-0.0494, 0.204, -0.81 * 0.85, 1.73 * 0.95, -0.82 * 0.85, 0.208, -0.068, 0.0345),
        c4: SIMD8<Double>(0.0345, -0.068, 0.208, -0.82 * 0.85, 1.73 * 0.95, -0.81 * 0.85, 0.204, -0.0494),
        c5: SIMD8<Double>(-0.0197, 0.045, -0.07, 0.208, 0, 1.73 * 0.95, 0, 0.177),
        c6: SIMD8<Double>(0.0075, -0.0235, 0.045, -0.068, 0.204, -0.81 * 0.85, 1.83 * 0.95, -0.71 * 0.85),
        c7: SIMD8<Double>(-0.00217, 0.0075, -0.0197, 0.0345, -0.0494, 0.177, -0.71 * 0.85, 1.5)
    )

    @inline(__always)
    static func tenths(_ byte: UInt8) -> Int16 { Swift.min(max, Int16(byte) + min) }

    @inline(__always)
    static func byte(_ tenths: Int16) -> UInt8 { UInt8(Swift.max(min, Swift.min(max, tenths)) - min) }

    /// One channel, `nil` when the device reports it absent (first byte 0xFF).
    static func readOptional(_ r: inout ByteReader, bands: Int) throws -> [Int16]? {
        let raw = try r.slice(bands)
        guard bands > 0, let ptr = raw.baseAddress else { return [] }
        if ptr[0] == 0xFF { return nil }
        return Array<Int16>(unsafeUninitializedCapacity: bands) { dst, initializedCount in
            if let out = dst.baseAddress {
                var i = 0
                while i < bands {
                    out[i] = tenths(ptr[i])
                    i &+= 1
                }
            }
            initializedCount = bands
        }
    }

    static func bytes(_ channel: [Int16]?, bands: Int) -> [UInt8] {
        guard let channel else { return Array(repeating: 0xFF, count: bands) }
        let n = channel.count
        return Array<UInt8>(unsafeUninitializedCapacity: n) { dst, initializedCount in
            if let out = dst.baseAddress {
                channel.withUnsafeBufferPointer { src in
                    if let s = src.baseAddress {
                        var i = 0
                        while i < n {
                            out[i] = byte(s[i])
                            i &+= 1
                        }
                    }
                }
            }
            initializedCount = n
        }
    }

    internal static func appendBytes(_ channel: [Int16]?, bands: Int, to out: inout [UInt8]) {
        guard let channel else {
            for _ in 0..<bands { out.append(0xFF) }
            return
        }
        channel.withUnsafeBufferPointer { src in
            if let s = src.baseAddress {
                let n = src.count
                var i = 0
                while i < n {
                    out.append(byte(s[i]))
                    i &+= 1
                }
            }
        }
    }

    @inline(__always)
    private static func computeDRC8(_ tenths: [Int16]) -> SIMD8<Int16> {
        let n = tenths.count
        let a0 = n > 0 ? Double(tenths[0]) / 10 : 0.0
        let a1 = n > 1 ? Double(tenths[1]) / 10 : 0.0
        let a2 = n > 2 ? Double(tenths[2]) / 10 : 0.0
        let a3 = n > 3 ? Double(tenths[3]) / 10 : 0.0
        let a4 = n > 4 ? Double(tenths[4]) / 10 : 0.0
        let a5 = n > 5 ? Double(tenths[5]) / 10 : 0.0
        let a6 = n > 6 ? Double(tenths[6]) / 10 : 0.0
        let a7 = n > 7 ? Double(tenths[7]) / 10 : 0.0
        let lows = a2 * 0.81 * drcS
        let highs = a5 * 0.81 * drcS

        let cols = drcCols
        // The low and high corrections occupy their original summation positions.
        var v2 = cols.c2 * a2
        v2[1] = -lows
        v2[3] = -lows
        var v5 = cols.c5 * a5
        v5[4] = -highs
        v5[6] = -highs

        var acc = cols.c0 * a0
        acc += cols.c1 * a1
        acc += v2
        acc += cols.c3 * a3
        acc += cols.c4 * a4
        acc += v5
        acc += cols.c6 * a6
        acc += cols.c7 * a7
        let rounded = (acc / 10.0 * 10.0).rounded(.toNearestOrAwayFromZero)
        let clamped = pointwiseMax(SIMD8<Double>(repeating: -120.0), pointwiseMin(SIMD8<Double>(repeating: 134.0), rounded))
        return SIMD8<Int16>(
            Int16(clamped[0]), Int16(clamped[1]), Int16(clamped[2]), Int16(clamped[3]),
            Int16(clamped[4]), Int16(clamped[5]), Int16(clamped[6]), Int16(clamped[7])
        )
    }

    /// The Soundcore apps' dynamic range compression over the first eight bands.
    /// Port of OpenSCQ30's `VolumeAdjustments::apply_drc`.
    public static func applyDRC(_ tenths: [Int16]) -> [Int16] {
        let gains = computeDRC8(tenths)
        let totalCount = Swift.max(8, tenths.count)
        return Array<Int16>(unsafeUninitializedCapacity: totalCount) { dst, initializedCount in
            if let out = dst.baseAddress {
                out[0] = gains[0]
                out[1] = gains[1]
                out[2] = gains[2]
                out[3] = gains[3]
                out[4] = gains[4]
                out[5] = gains[5]
                out[6] = gains[6]
                out[7] = gains[7]
                if totalCount > 8 {
                    out[8] = 0
                    var i = 9
                    while i < totalCount {
                        out[i] = -120
                        i &+= 1
                    }
                }
            }
            initializedCount = totalCount
        }
    }

    /// Computes bit-exact DRC for 8 bands on the stack and appends `bands` encoded bytes directly into `out`.
    internal static func writeDRCBytes(_ tenths: [Int16], bands: Int, into out: inout [UInt8]) {
        writeDRCBytes(tenths, bands: bands) { _, value in out.append(value) }
    }

    internal static func writeDRCBytes(_ tenths: [Int16], bands: Int, intoPointer out: UnsafeMutablePointer<UInt8>) {
        writeDRCBytes(tenths, bands: bands) { index, value in out[index] = value }
    }

    @inline(__always)
    private static func writeDRCBytes(_ tenths: [Int16], bands: Int, write: (Int, UInt8) -> Void) {
        let gains = computeDRC8(tenths)
        if bands <= 0 { return }
        if bands >= 1 { write(0, byte(gains[0])) }
        if bands >= 2 { write(1, byte(gains[1])) }
        if bands >= 3 { write(2, byte(gains[2])) }
        if bands >= 4 { write(3, byte(gains[3])) }
        if bands >= 5 { write(4, byte(gains[4])) }
        if bands >= 6 { write(5, byte(gains[5])) }
        if bands >= 7 { write(6, byte(gains[6])) }
        if bands >= 8 { write(7, byte(gains[7])) }
        if bands >= 9 { write(8, 120) }  // byte(0) == 120
        if bands >= 10 {
            var i = 9
            while i < bands {
                write(i, 0)  // byte(-120) == 0
                i &+= 1
            }
        }
    }
}

/// HearID data is never edited here, but most EQ packets echo it back, so it is kept.
public struct HearID: Sendable, Equatable {
    public var isEnabled = false
    public var volumeAdjustments: [[Int16]?]
    public var time: UInt32 = 0
    public var type: UInt8 = 0
    public var customVolumeAdjustments: [[Int16]?]
    public var musicGenre: UInt16 = 0

    internal static let nilChannels1: [[Int16]?] = [nil]
    internal static let nilChannels2: [[Int16]?] = [nil, nil]

    public init(channels: Int) {
        let empty: [[Int16]?]
        switch channels {
        case 1: empty = Self.nilChannels1
        case 2: empty = Self.nilChannels2
        default: empty = Array(repeating: nil, count: channels)
        }
        volumeAdjustments = empty
        customVolumeAdjustments = empty
    }

    internal init(
        isEnabled: Bool,
        volumeAdjustments: [[Int16]?],
        time: UInt32,
        type: UInt8,
        customVolumeAdjustments: [[Int16]?],
        musicGenre: UInt16
    ) {
        self.isEnabled = isEnabled
        self.volumeAdjustments = volumeAdjustments
        self.time = time
        self.type = type
        self.customVolumeAdjustments = customVolumeAdjustments
        self.musicGenre = musicGenre
    }

    var timeBytes: [UInt8] { [UInt8(time >> 24), UInt8((time >> 16) & 0xFF), UInt8((time >> 8) & 0xFF), UInt8(time & 0xFF)] }
    var musicGenreBytes: [UInt8] { [UInt8(musicGenre & 0xFF), UInt8(musicGenre >> 8)] }

    @inline(__always)
    static func readTime(_ r: inout ByteReader) throws -> UInt32 {
        try r.u32be()
    }

    /// `CustomHearId::take_with_music_genre_at_end`.
    static func readGenreAtEnd(_ r: inout ByteReader, channels: Int, bands: Int) throws -> HearID {
        let isEnabled = try r.bool()
        let volumeAdjustments = try readChannels(&r, channels: channels, bands: bands)
        let time = try r.u32be()
        let type = try r.u8()
        let customVolumeAdjustments = try readChannels(&r, channels: channels, bands: bands)
        let musicGenre = try r.u16le()
        return HearID(
            isEnabled: isEnabled,
            volumeAdjustments: volumeAdjustments,
            time: time,
            type: type,
            customVolumeAdjustments: customVolumeAdjustments,
            musicGenre: musicGenre
        )
    }

    static func readChannels(_ r: inout ByteReader, channels: Int, bands: Int) throws -> [[Int16]?] {
        switch channels {
        case 1:
            let first = try Volume.readOptional(&r, bands: bands)
            return first == nil ? nilChannels1 : [first]
        case 2:
            let first = try Volume.readOptional(&r, bands: bands)
            let second = try Volume.readOptional(&r, bands: bands)
            return first == nil && second == nil ? nilChannels2 : [first, second]
        default:
            var result: [[Int16]?] = []
            result.reserveCapacity(channels)
            for _ in 0..<channels { result.append(try Volume.readOptional(&r, bands: bands)) }
            return result
        }
    }

    func volumeBytes(bands: Int) -> [UInt8] { volumeAdjustments.flatMap { Volume.bytes($0, bands: bands) } }
    func customBytes(bands: Int) -> [UInt8] { customVolumeAdjustments.flatMap { Volume.bytes($0, bands: bands) } }

    internal func appendVolumeBytes(bands: Int, to out: inout [UInt8]) {
        for channel in volumeAdjustments {
            Volume.appendBytes(channel, bands: bands, to: &out)
        }
    }

    internal func appendCustomBytes(bands: Int, to out: inout [UInt8]) {
        for channel in customVolumeAdjustments {
            Volume.appendBytes(channel, bands: bands, to: &out)
        }
    }

    internal func appendTimeBytes(to out: inout [UInt8]) {
        out.append(UInt8(time >> 24))
        out.append(UInt8((time >> 16) & 0xFF))
        out.append(UInt8((time >> 8) & 0xFF))
        out.append(UInt8(time & 0xFF))
    }

    internal func appendMusicGenreBytes(to out: inout [UInt8]) {
        out.append(UInt8(musicGenre & 0xFF))
        out.append(UInt8(musicGenre >> 8))
    }
}

public struct EqualizerState: Sendable, Equatable {
    public static let customPresetID: UInt16 = 0xFEFE
    private static let defaultBands: [Int16] = Array(repeating: 0, count: 10)

    private struct FixedBands: Sendable, Equatable {
        let firstEight: SIMD8<Int16>
        let ninth: Int16
        let tenth: Int16

        init(_ band: (Int) -> Int16) {
            firstEight = SIMD8(band(0), band(1), band(2), band(3), band(4), band(5), band(6), band(7))
            ninth = band(8)
            tenth = band(9)
        }

        static func read(_ r: inout ByteReader) throws -> FixedBands? {
            let bytes = try r.slice(10)
            guard bytes[0] != 0xFF else { return nil }
            return FixedBands { Volume.tenths(bytes[$0]) }
        }

        func array(visibleOnly: Bool = false) -> [Int16] {
            let count = visibleOnly ? 8 : 10
            return Array(unsafeUninitializedCapacity: count) { out, initializedCount in
                for index in 0..<8 { out[index] = firstEight[index] }
                if !visibleOnly {
                    out[8] = ninth
                    out[9] = tenth
                }
                initializedCount = count
            }
        }

        func visibleEquals(_ bands: [Int16]) -> Bool {
            guard bands.count == 8 else { return false }
            for index in 0..<8 {
                if firstEight[index] != bands[index] { return false }
            }
            return true
        }
    }

    private enum ChannelStorage: Sendable, Equatable {
        case mono(FixedBands?)
        case stereo(FixedBands?, FixedBands?)
        case array([[Int16]?])

        init(_ channels: [[Int16]?]) {
            guard channels.count == 1 || channels.count == 2,
                  channels.allSatisfy({ $0 == nil || $0?.count == 10 })
            else {
                self = .array(channels)
                return
            }

            let first = channels[0].map { bands in FixedBands { bands[$0] } }
            if channels.count == 1 {
                self = .mono(first)
            } else {
                let second = channels[1].map { bands in FixedBands { bands[$0] } }
                self = .stereo(first, second)
            }
        }

        init(repeating bands: [Int16], count: Int) {
            if bands.count == 10 {
                switch count {
                case 1:
                    self = .mono(FixedBands { bands[$0] })
                    return
                case 2:
                    let fixed = FixedBands { bands[$0] }
                    self = .stereo(fixed, fixed)
                    return
                default:
                    break
                }
            }
            self = .array(Array(repeating: bands, count: count))
        }

        var channels: [[Int16]?] {
            switch self {
            case .mono(nil): HearID.nilChannels1
            case .stereo(nil, nil): HearID.nilChannels2
            case let .mono(first): [first?.array()]
            case let .stereo(first, second): [first?.array(), second?.array()]
            case let .array(channels): channels
            }
        }

        func primary(visibleOnly: Bool) -> [Int16] {
            switch self {
            case let .mono(first):
                return first?.array(visibleOnly: visibleOnly) ?? EqualizerState.defaultChannel(visibleOnly: visibleOnly)
            case let .stereo(first, second):
                return (first ?? second)?.array(visibleOnly: visibleOnly)
                    ?? EqualizerState.defaultChannel(visibleOnly: visibleOnly)
            case let .array(channels):
                if let first = channels.first(where: { $0 != nil }).flatMap({ $0 }) {
                    return visibleOnly && first.count > 8 ? Array(first.prefix(8)) : first
                }
                return EqualizerState.defaultChannel(visibleOnly: visibleOnly)
            }
        }

        func visibleEquals(_ bands: [Int16]) -> Bool {
            switch self {
            case let .mono(first):
                if let first { return first.visibleEquals(bands) }
            case let .stereo(first, second):
                if let primary = first ?? second { return primary.visibleEquals(bands) }
            case let .array(channels):
                if let first = channels.first(where: { $0 != nil }).flatMap({ $0 }) {
                    return bands.elementsEqual(first.prefix(8))
                }
            }
            return bands == EqualizerState.defaultVisibleBands
        }
    }

    private static let defaultVisibleBands = Array(repeating: Int16(0), count: 8)

    private static func defaultChannel(visibleOnly: Bool) -> [Int16] {
        visibleOnly ? defaultVisibleBands : defaultBands
    }

    public var presetID: UInt16
    private var channelStorage: ChannelStorage
    public var channels: [[Int16]?] {
        get { channelStorage.channels }
        set { channelStorage = ChannelStorage(newValue) }
    }
    public var hearID: HearID?
    public var gender: UInt8 = 0
    public var ageRange: UInt8 = 0xFF
    /// P40i: HearID was never set up (status byte 0xFF).
    public var isHearIDInitialized = true

    public init(presetID: UInt16, channels: [[Int16]?]) {
        self.init(presetID: presetID, storage: ChannelStorage(channels))
    }

    private init(presetID: UInt16, storage: ChannelStorage) {
        self.presetID = presetID
        channelStorage = storage
    }

    public var primary: [Int16] { channelStorage.primary(visibleOnly: false) }
    public var visible: [Int16] { channelStorage.primary(visibleOnly: true) }
    public var isCustom: Bool { presetID == Self.customPresetID }

    /// Sets the same bands on every channel. The channel count must be nonnegative.
    public mutating func setBands(_ bands: [Int16], channels: Int) {
        channelStorage = ChannelStorage(repeating: bands, count: channels)
    }

    /// Compares against the bands returned by `visible` without creating a new array.
    public func visibleEquals(_ bands: [Int16]) -> Bool {
        channelStorage.visibleEquals(bands)
    }

    static func read(_ r: inout ByteReader, channels: Int, bands: Int) throws -> EqualizerState {
        let id = try r.u16le()
        if bands == 10 {
            if channels == 1 {
                return EqualizerState(presetID: id, storage: .mono(try FixedBands.read(&r)))
            }
            if channels == 2 {
                let left = try FixedBands.read(&r)
                let right = try FixedBands.read(&r)
                return EqualizerState(presetID: id, storage: .stereo(left, right))
            }
        }
        return EqualizerState(presetID: id, channels: try HearID.readChannels(&r, channels: channels, bands: bands))
    }
}

// MARK: - Sound mode cycle, power, volume limit, spatial

/// Which modes the "switch sound mode" touch action cycles through.
public struct AmbientSoundModeCycle: Sendable, Equatable {
    public var noiseCanceling: Bool
    public var transparency: Bool
    public var normal: Bool

    public init(byte: UInt8) {
        noiseCanceling = byte & 1 != 0
        transparency = byte & 2 != 0
        normal = byte & 4 != 0
    }

    public var byte: UInt8 { (noiseCanceling ? 1 : 0) | (transparency ? 2 : 0) | (normal ? 4 : 0) }
}

public struct AutoPowerOff: Sendable, Equatable {
    public var isEnabled: Bool
    public var durationIndex: UInt8
    public init(isEnabled: Bool = false, durationIndex: UInt8 = 0) {
        self.isEnabled = isEnabled
        self.durationIndex = durationIndex
    }

    @inline(__always)
    static func read(_ r: inout ByteReader) throws -> AutoPowerOff {
        AutoPowerOff(isEnabled: try r.bool(), durationIndex: try r.u8())
    }
}

public enum DecibelRefreshRate: UInt8, Sendable, CaseIterable, Identifiable {
    case realTime = 0
    case tenSeconds = 1
    case oneMinute = 2
    public var id: UInt8 { rawValue }
}

public struct LimitHighVolume: Sendable, Equatable {
    public var isEnabled: Bool
    public var dbLimit: UInt8
    public var refreshRate: DecibelRefreshRate
    public init(isEnabled: Bool = false, dbLimit: UInt8 = 85, refreshRate: DecibelRefreshRate = .realTime) {
        self.isEnabled = isEnabled
        self.dbLimit = dbLimit
        self.refreshRate = refreshRate
    }

    @inline(__always)
    static func read(_ r: inout ByteReader) throws -> LimitHighVolume {
        LimitHighVolume(isEnabled: try r.bool(), dbLimit: try r.u8(),
                        refreshRate: DecibelRefreshRate(rawValue: try r.u8()) ?? .realTime)
    }
}

public enum SpatialAudioMode: UInt8, Sendable, CaseIterable, Identifiable {
    case music = 0
    case movie = 2
    case gaming = 3
    public var id: UInt8 { rawValue }
}

public struct SpatialAudio: Sendable, Equatable {
    public var isEnabled: Bool
    public var mode: SpatialAudioMode
    public init(isEnabled: Bool = false, mode: SpatialAudioMode = .music) {
        self.isEnabled = isEnabled
        self.mode = mode
    }
}

// MARK: - Multipoint

public struct DualConnectionDevice: Sendable, Equatable, Identifiable {
    public var isConnected: Bool
    public var macAddress: [UInt8]
    public var name: String
    public var id: String { macAddressString }

    public var macAddressString: String {
        let n = macAddress.count
        guard n > 0 else { return "" }
        let totalLen = n * 3 - 1
        return String(unsafeUninitializedCapacity: totalLen) { dst in
            guard let out = dst.baseAddress else { return 0 }
            macAddress.withUnsafeBufferPointer { src in
                if let s = src.baseAddress {
                    let b0 = s[0]
                    out[0] = hexCharUpper(b0 >> 4)
                    out[1] = hexCharUpper(b0 & 0x0F)
                    var pos = 2
                    var i = 1
                    while i < n {
                        let b = s[i]
                        out[pos] = 0x3A  // ':'
                        out[pos &+ 1] = hexCharUpper(b >> 4)
                        out[pos &+ 2] = hexCharUpper(b & 0x0F)
                        pos &+= 3
                        i &+= 1
                    }
                }
            }
            return totalLen
        }
    }

    /// Parses one `0b 01` response body: [total][index] then length-prefixed entries.
    public static func parsePage(_ body: [UInt8]) -> (total: Int, index: Int, devices: [DualConnectionDevice])? {
        ByteReader.withBytes(body) { r in
            guard let total = try? r.u8(), let index = try? r.u8() else { return nil }
            var devices: [DualConnectionDevice] = []
            while r.remaining > 0 {
                guard let length = try? r.u8(), let connected = try? r.bool(), let mac = try? r.take(6) else { break }
                let nameLength = min(Int(length >= 8 ? length - 8 : 0), r.remaining)
                let name = (try? r.string(nameLength)) ?? ""
                devices.append(DualConnectionDevice(isConnected: connected, macAddress: mac, name: name))
            }
            return (Int(total), Int(index), devices)
        }
    }
}

// MARK: - Flags

/// Simple on/off settings. Each model maps the ones it has to its own set command.
public enum DeviceFlag: String, Sendable, CaseIterable, Identifiable {
    case ldac
    case touchTone
    case lowBatteryPrompt
    case wearingDetection
    case wearingTone
    case autoPlayPause
    case gamingMode
    case touchLock
    case soundLeakCompensation
    case surroundSound
    case voicePrompt
    case batteryAlert
    case ambientSoundModeVoicePrompt
    public var id: String { rawValue }

    internal var ordinal: UInt8 {
        switch self {
        case .ldac: 0
        case .touchTone: 1
        case .lowBatteryPrompt: 2
        case .wearingDetection: 3
        case .wearingTone: 4
        case .autoPlayPause: 5
        case .gamingMode: 6
        case .touchLock: 7
        case .soundLeakCompensation: 8
        case .surroundSound: 9
        case .voicePrompt: 10
        case .batteryAlert: 11
        case .ambientSoundModeVoicePrompt: 12
        }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ordinal)
    }
}

/// Stores each flag's presence and value independently.
public struct DeviceFlagMap: Sendable, Equatable, ExpressibleByDictionaryLiteral {
    private var present: UInt16 = 0
    private var values: UInt16 = 0

    public init() {}

    public init(dictionaryLiteral elements: (DeviceFlag, Bool)...) {
        for (flag, enabled) in elements { self[flag] = enabled }
    }

    public subscript(_ flag: DeviceFlag) -> Bool? {
        get {
            let mask = UInt16(1) << flag.ordinal
            return present & mask == 0 ? nil : values & mask != 0
        }
        set {
            let mask = UInt16(1) << flag.ordinal
            if let newValue {
                present |= mask
                if newValue { values |= mask } else { values &= ~mask }
            } else {
                present &= ~mask
                values &= ~mask
            }
        }
    }

    public var count: Int { present.nonzeroBitCount }
    public var isEmpty: Bool { present == 0 }
    public mutating func reserveCapacity(_: Int) {}
}
