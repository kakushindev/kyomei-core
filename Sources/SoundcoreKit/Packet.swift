import Foundation
@_exported import SoundcoreShared

@inline(__always)
private func hexCharLower(_ nibble: UInt8) -> UInt8 {
    nibble < 10 ? (0x30 &+ nibble) : (0x57 &+ nibble)
}

/// Two-byte command identifier. Requests and their acknowledgements share the same command.
public struct Command: Hashable, Sendable, CustomStringConvertible {
    public let group: UInt8
    public let id: UInt8

    public init(_ group: UInt8, _ id: UInt8) {
        self.group = group
        self.id = id
    }

    public var description: String {
        String(unsafeUninitializedCapacity: 5) { dst in
            guard let out = dst.baseAddress else { return 0 }
            out[0] = hexCharLower(group >> 4)
            out[1] = hexCharLower(group & 0x0F)
            out[2] = 0x20
            out[3] = hexCharLower(id >> 4)
            out[4] = hexCharLower(id & 0x0F)
            return 5
        }
    }
}

/// A Soundcore RFCOMM frame:
///
///     [direction: 5][command: 2][total length: u16 LE][body: n][checksum: 1]
///
/// The checksum is the wrapping sum of every preceding byte. The length counts the whole frame.
public struct Packet: Sendable, Equatable, CustomStringConvertible {
    public enum Direction: Sendable {
        case outbound
        case inbound

        private static let outboundHeader: [UInt8] = [0x08, 0xEE, 0x00, 0x00, 0x00]
        private static let inboundHeader: [UInt8] = [0x09, 0xFF, 0x00, 0x00, 0x01]

        public var header: [UInt8] {
            switch self {
            case .outbound: Self.outboundHeader
            case .inbound: Self.inboundHeader
            }
        }
    }

    public static let overhead = 5 + 2 + 2 + 1

    public var command: Command
    public var body: [UInt8]

    public init(_ command: Command, _ body: [UInt8] = []) {
        self.command = command
        self.body = body
    }

    public func encoded(_ direction: Direction = .outbound) -> [UInt8] {
        Array<UInt8>(unsafeUninitializedCapacity: Self.overhead + body.count) { dst, initializedCount in
            initializedCount = encode(into: dst.baseAddress!, direction: direction)
        }
    }

    /// Writes a complete frame into storage for at least `Packet.overhead + body.count` bytes.
    public func encode(into base: UnsafeMutablePointer<UInt8>, direction: Direction = .outbound) -> Int {
        let bodyCount = body.count
        let totalLength = Self.overhead + bodyCount
        let len16 = UInt16(totalLength)
        let lenLo = UInt8(len16 & 0xFF)
        let lenHi = UInt8(len16 >> 8)
        let cmdGroup = command.group
        let cmdId = command.id

        var sum: UInt8
        switch direction {
        case .outbound:
            base[0] = 0x08
            base[1] = 0xEE
            base[2] = 0x00
            base[3] = 0x00
            base[4] = 0x00
            sum = 0xF6
        case .inbound:
            base[0] = 0x09
            base[1] = 0xFF
            base[2] = 0x00
            base[3] = 0x00
            base[4] = 0x01
            sum = 0x09
        }
        base[5] = cmdGroup
        base[6] = cmdId
        base[7] = lenLo
        base[8] = lenHi
        sum = sum &+ cmdGroup &+ cmdId &+ lenLo &+ lenHi

        if bodyCount > 0 {
            body.withUnsafeBufferPointer { src in
                if let srcBase = src.baseAddress {
                    let dstBody = base + 9
                    var i = 0
                    while i < bodyCount {
                        let b = srcBase[i]
                        dstBody[i] = b
                        sum &+= b
                        i &+= 1
                    }
                }
            }
        }
        base[totalLength &- 1] = sum
        return totalLength
    }

    public static func checksum<S: Sequence>(_ bytes: S) -> UInt8 where S.Element == UInt8 {
        if let fast = bytes.withContiguousStorageIfAvailable({ buf -> UInt8 in
            var sum: UInt8 = 0
            let count = buf.count
            if let base = buf.baseAddress {
                var i = 0
                while i < count {
                    sum &+= base[i]
                    i &+= 1
                }
            }
            return sum
        }) {
            return fast
        }
        var sum: UInt8 = 0
        for b in bytes { sum &+= b }
        return sum
    }

    public var description: String {
        let bodyCount = body.count
        let totalLen = bodyCount == 0 ? 8 : 7 + bodyCount * 3
        return String(unsafeUninitializedCapacity: totalLen) { dst in
            guard let out = dst.baseAddress else { return 0 }
            out[0] = 0x5B  // '['
            out[1] = hexCharLower(command.group >> 4)
            out[2] = hexCharLower(command.group & 0x0F)
            out[3] = 0x20  // ' '
            out[4] = hexCharLower(command.id >> 4)
            out[5] = hexCharLower(command.id & 0x0F)
            out[6] = 0x5D  // ']'
            out[7] = 0x20  // ' '
            if bodyCount > 0 {
                body.withUnsafeBufferPointer { src in
                    if let srcBase = src.baseAddress {
                        let b0 = srcBase[0]
                        out[8] = hexCharLower(b0 >> 4)
                        out[9] = hexCharLower(b0 & 0x0F)
                        var pos = 10
                        var i = 1
                        while i < bodyCount {
                            let b = srcBase[i]
                            out[pos] = 0x20
                            out[pos &+ 1] = hexCharLower(b >> 4)
                            out[pos &+ 2] = hexCharLower(b & 0x0F)
                            pos &+= 3
                            i &+= 1
                        }
                    }
                }
            }
            return totalLen
        }
    }
}

/// Reassembles inbound frames from an RFCOMM byte stream. Resynchronises on the inbound header
/// when garbage or a corrupt frame is encountered instead of discarding the whole buffer.
public struct PacketStreamParser: Sendable {
    private var buffer: [UInt8] = []
    private var head = 0

    public init() {}

    public mutating func feed(_ bytes: [UInt8]) -> [Packet] {
        bytes.withUnsafeBytes { feed($0) }
    }

    public mutating func feed(_ bytes: UnsafeRawBufferPointer) -> [Packet] {
        var packets: [Packet] = []
        feedFrames(bytes) { command, bytes, length, remaining in
            if packets.isEmpty, remaining > length {
                packets.reserveCapacity(max(4, remaining / length))
            }
            let body: [UInt8]
            if let src = bytes.baseAddress, !bytes.isEmpty {
                body = Array<UInt8>(unsafeUninitializedCapacity: bytes.count) { dst, initializedCount in
                    let out = dst.baseAddress!
                    if bytes.count <= 8 {
                        for index in 0..<bytes.count { out[index] = src[index] }
                    } else {
                        memcpy(out, src, bytes.count)
                    }
                    initializedCount = bytes.count
                }
            } else {
                body = []
            }
            packets.append(Packet(command, body))
        }
        return packets
    }

    /// The body pointer is valid only during the callback. If it throws, that frame
    /// is consumed and unread bytes are kept for the next nonempty feed.
    public mutating func feed(
        _ bytes: UnsafeRawBufferPointer,
        onFrame: (Command, UnsafeBufferPointer<UInt8>) throws -> Void
    ) rethrows {
        try feedFrames(bytes) { command, body, _, _ in try onFrame(command, body) }
    }

    public mutating func feed(
        _ bytes: [UInt8],
        onFrame: (Command, UnsafeBufferPointer<UInt8>) throws -> Void
    ) rethrows {
        try bytes.withUnsafeBytes { try feed($0, onFrame: onFrame) }
    }

    private mutating func feedFrames(
        _ bytes: UnsafeRawBufferPointer,
        onFrame: (Command, UnsafeBufferPointer<UInt8>, Int, Int) throws -> Void
    ) rethrows {
        guard !bytes.isEmpty, let rawBase = bytes.baseAddress else { return }
        let input = rawBase.assumingMemoryBound(to: UInt8.self)
        var consumed = 0

        if head == buffer.count {
            defer {
                if consumed < bytes.count {
                    buffer.append(contentsOf: UnsafeBufferPointer(
                        start: input + consumed, count: bytes.count &- consumed
                    ))
                }
            }
            try Self.parseBytes(input, count: bytes.count, consumed: &consumed, onFrame: onFrame)
            return
        }

        if head >= 256 && head >= (buffer.count >> 1) {
            buffer.removeFirst(head)
            head = 0
        }
        buffer.append(contentsOf: UnsafeBufferPointer(start: input, count: bytes.count))
        let startHead = head
        defer {
            head = startHead &+ consumed
            if head == buffer.count {
                buffer.removeAll(keepingCapacity: buffer.capacity <= 65_536)
                head = 0
            }
        }
        try buffer.withUnsafeBufferPointer { buf in
            try Self.parseBytes(
                buf.baseAddress! + startHead, count: buf.count &- startHead,
                consumed: &consumed, onFrame: onFrame
            )
        }
    }

    @inline(__always)
    private static func findHeader(in base: UnsafePointer<UInt8>, from start: Int, count: Int) -> Int? {
        let limit = count - 5
        guard start <= limit else { return nil }

        @inline(__always)
        func hasHeaderTail(at index: Int) -> Bool {
            UInt32(littleEndian: UnsafeRawPointer(base + index + 1).loadUnaligned(as: UInt32.self)) == 0x0100_00FF
        }

        if base[start] == 0x09 && hasHeaderTail(at: start) { return start }
        var pos = start &+ 1
        while pos <= limit {
            let scanLen = (limit &- pos) &+ 1
            if scanLen < 32 {
                while pos <= limit {
                    if base[pos] == 0x09 && hasHeaderTail(at: pos) { return pos }
                    pos &+= 1
                }
                return nil
            }
            guard let found = memchr(base + pos, 0x09, scanLen) else { return nil }
            let index = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
            if hasHeaderTail(at: index) { return index }
            pos = index &+ 1
        }
        return nil
    }

    private static func parseBytes(
        _ base: UnsafePointer<UInt8>,
        count: Int,
        consumed: inout Int,
        onFrame: (Command, UnsafeBufferPointer<UInt8>, Int, Int) throws -> Void
    ) rethrows {
        var cursor = 0
        defer { consumed = cursor }
        while cursor < count {
            guard let start = findHeader(in: base, from: cursor, count: count) else {
                // Keep a possible partial header (up to 4 bytes) at the tail.
                cursor = max(cursor, count - 4)
                return
            }
            cursor = start
            let remaining = count &- cursor
            guard remaining >= 9 else { return }
            let length = Int(base[cursor &+ 7]) | (Int(base[cursor &+ 8]) << 8)
            guard length >= Packet.overhead, length <= 4096 else {
                cursor &+= 1
                continue
            }
            guard remaining >= length else { return }

            // First 5 bytes are [0x09, 0xFF, 0x00, 0x00, 0x01], whose wrapping sum is 0x09.
            var sum: UInt8 = 0x09
            var i = cursor &+ 5
            let checksumIndex = cursor &+ length &- 1
            while i < checksumIndex {
                sum &+= base[i]
                i &+= 1
            }
            if sum == base[checksumIndex] {
                let command = Command(base[cursor &+ 5], base[cursor &+ 6])
                let body = UnsafeBufferPointer(start: base + (cursor &+ 9), count: length &- Packet.overhead)
                cursor &+= length
                try onFrame(command, body, length, remaining)
            } else {
                cursor &+= 1
            }
        }
    }
}

/// Cursor over a packet body. Always scoped via `withBytes` so the pointer never outlives storage.
struct ByteReader {
    private let base: UnsafePointer<UInt8>?
    private let count: Int
    private(set) var offset = 0

    @inline(__always)
    private init(base: UnsafePointer<UInt8>?, count: Int) {
        self.base = base
        self.count = count
    }

    @inline(__always)
    static func withBytes<R>(_ bytes: [UInt8], _ body: (inout ByteReader) throws -> R) rethrows -> R {
        try bytes.withUnsafeBufferPointer { buf in
            var reader = ByteReader(base: buf.baseAddress, count: buf.count)
            return try body(&reader)
        }
    }

    var remaining: Int {
        @inline(__always) get { count &- offset }
    }

    @inline(__always)
    mutating func u8() throws -> UInt8 {
        guard offset < count, let base else { throw ParseError.truncated(at: offset) }
        let v = base[offset]
        offset &+= 1
        return v
    }

    @inline(__always)
    mutating func bool() throws -> Bool { try u8() != 0 }

    @inline(__always)
    mutating func u16le() throws -> UInt16 {
        guard count &- offset >= 2, let base else { throw ParseError.truncated(at: offset) }
        let lo = UInt16(base[offset])
        let hi = UInt16(base[offset &+ 1])
        offset &+= 2
        return lo | (hi << 8)
    }

    @inline(__always)
    mutating func u32be() throws -> UInt32 {
        guard count &- offset >= 4, let base else { throw ParseError.truncated(at: offset) }
        let b0 = UInt32(base[offset])
        let b1 = UInt32(base[offset &+ 1])
        let b2 = UInt32(base[offset &+ 2])
        let b3 = UInt32(base[offset &+ 3])
        offset &+= 4
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    @inline(__always)
    mutating func slice(_ n: Int) throws -> UnsafeBufferPointer<UInt8> {
        guard n >= 0, count &- offset >= n else { throw ParseError.truncated(at: offset) }
        let start = base.map { $0 + offset }
        offset &+= n
        return UnsafeBufferPointer(start: start, count: n)
    }

    @inline(__always)
    mutating func take(_ n: Int) throws -> [UInt8] {
        let s = try slice(n)
        if n == 0 { return [] }
        return Array<UInt8>(unsafeUninitializedCapacity: n) { dst, initializedCount in
            if let dstBase = dst.baseAddress, let srcBase = s.baseAddress {
                memcpy(dstBase, srcBase, n)
            }
            initializedCount = n
        }
    }

    @inline(__always)
    mutating func skip(_ n: Int) throws {
        guard n >= 0, count &- offset >= n else { throw ParseError.truncated(at: offset) }
        offset &+= n
    }

    @inline(__always)
    mutating func string(_ n: Int) throws -> String {
        let s = try slice(n)
        guard n > 0, let ptr = s.baseAddress else { return "" }
        let len: Int
        if let nul = memchr(ptr, 0, n) {
            len = UnsafeRawPointer(ptr).distance(to: UnsafeRawPointer(nul))
        } else {
            len = n
        }
        if len == 0 { return "" }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
    }
}

public enum ParseError: Error, Equatable {
    case truncated(at: Int)
    case invalid(String)
    case unsupported
}
