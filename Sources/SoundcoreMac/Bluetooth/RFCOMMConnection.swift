import Foundation
import IOBluetooth
import SoundcoreKit
import os

let log = Logger(subsystem: "dev.kakushin.kyomei", category: "bluetooth")

enum TransportError: LocalizedError {
    case openFailed(IOReturn)
    case openTimedOut
    case notOpen
    case writeFailed(IOReturn)
    case timedOut(Command)

    var errorDescription: String? {
        switch self {
        case .openFailed(let r): "Could not open the control channel (0x\(String(UInt32(bitPattern: r), radix: 16)))."
        case .openTimedOut: "The headphones did not open the control channel in time."
        case .notOpen: "The headphones are not connected."
        case .writeFailed(let r): "Bluetooth write failed (0x\(String(UInt32(bitPattern: r), radix: 16)))."
        case .timedOut(let c): "The headphones did not answer command \(c)."
        }
    }
}

/// One RFCOMM control channel to a Soundcore device. Requests are serialised, each waits for an
/// acknowledgement carrying the same command and is retried up to three times, mirroring the
/// timing used by the Soundcore protocol implementations. Everything runs on the main actor,
/// which is also where IOBluetooth delivers its delegate callbacks.
@MainActor
final class RFCOMMConnection: NSObject {
    let device: IOBluetoothDevice
    let channelID: BluetoothRFCOMMChannelID

    /// Packets that were not consumed as a response to a request.
    var onPacket: ((Packet) -> Void)?
    var onClose: (() -> Void)?

    private var channel: IOBluetoothRFCOMMChannel?
    private var parser = PacketStreamParser()
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var openTimeoutTask: Task<Void, Never>?
    private var reply: Reply?
    private var requestInFlight = false
    private var requestQueue: [CheckedContinuation<Void, Never>] = []
    private var closed = false

    private final class Reply {
        let id: UUID
        let command: Command
        let continuation: CheckedContinuation<[Packet], Error>
        let silence: Duration
        let isLast: ((Packet) -> Bool)?
        var packets: [Packet] = []
        var silenceTask: Task<Void, Never>?
        var deadlineTask: Task<Void, Never>?

        init(id: UUID, command: Command, continuation: CheckedContinuation<[Packet], Error>,
             silence: Duration, isLast: ((Packet) -> Bool)?) {
            self.id = id
            self.command = command
            self.continuation = continuation
            self.silence = silence
            self.isLast = isLast
        }
    }

    init(device: IOBluetoothDevice, channelID: BluetoothRFCOMMChannelID) {
        self.device = device
        self.channelID = channelID
    }

    var isOpen: Bool { channel?.isOpen() == true && !closed }

    func open() async throws {
        try Task.checkCancellation()
        guard device.isConnected(), !closed, openContinuation == nil else { throw TransportError.notOpen }
        if isOpen { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                openContinuation = c
                let deadline = ContinuousClock.now.advanced(by: .seconds(8))
                openTimeoutTask = Task { [weak self] in
                    guard (try? await Task.sleep(until: deadline)) != nil else { return }
                    self?.close(reason: TransportError.openTimedOut)
                }
                var openedChannel: IOBluetoothRFCOMMChannel?
                let result = device.openRFCOMMChannelAsync(&openedChannel, withChannelID: channelID, delegate: self)
                // IOBluetooth can complete the open before returning its channel out-parameter.
                if closed {
                    openedChannel?.setDelegate(nil)
                    openedChannel?.close()
                    return
                }
                channel = openedChannel
                if result != kIOReturnSuccess {
                    close(reason: TransportError.openFailed(result))
                } else if isOpen {
                    finishOpen(.success(()))
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard self.openContinuation != nil else { return }
                self.close(reason: CancellationError())
            }
        }
        if Task.isCancelled {
            close()
            throw CancellationError()
        }
    }

    func close() { close(reason: TransportError.notOpen) }

    private func close(reason: Error, channelAlreadyClosed: Bool = false) {
        guard !closed else { return }
        closed = true
        let closingChannel = channel
        channel = nil
        finishOpen(.failure(reason))
        finishReply(.failure(reason))
        closingChannel?.setDelegate(nil)
        if !channelAlreadyClosed { closingChannel?.close() }
    }

    private func finishOpen(_ result: Result<Void, Error>) {
        let pending = openContinuation
        openContinuation = nil
        openTimeoutTask?.cancel()
        openTimeoutTask = nil
        pending?.resume(with: result)
    }

    // MARK: Requests

    /// Sends a packet and returns the device's response with the same command.
    @discardableResult
    func request(_ packet: Packet) async throws -> Packet {
        try await serialized {
            try await sendWithRetries(packet)
        }
    }

    /// Sends a logical sequence of packets atomically without interleaving other requests.
    func requestBatch(_ packets: [Packet]) async throws {
        try await serialized {
            for packet in packets {
                try Task.checkCancellation()
                _ = try await sendWithRetries(packet)
            }
        }
    }

    private func sendWithRetries(_ packet: Packet) async throws -> Packet {
        for attempt in 1...3 {
            do {
                let packets = try await collect(packet, silence: .milliseconds(500 * attempt))
                return packets[0]
            } catch TransportError.timedOut {
                if attempt == 3 { break }
                log.debug("retrying \(packet.command.description, privacy: .public) (\(attempt))")
            }
        }
        throw TransportError.timedOut(packet.command)
    }

    /// Collects all matching pages until the last page, 2 s of silence, or a 10 s deadline.
    func requestMany(_ packet: Packet, isLast: @escaping (Packet) -> Bool) async throws -> [Packet] {
        try await serialized {
            try await collect(packet, silence: .seconds(2), isLast: isLast)
        }
    }

    private func serialized<T>(_ operation: () async throws -> T) async throws -> T {
        if requestInFlight {
            await withCheckedContinuation { requestQueue.append($0) }
        } else {
            requestInFlight = true
        }
        defer {
            if requestQueue.isEmpty {
                requestInFlight = false
            } else {
                requestQueue.removeFirst().resume()
            }
        }
        try Task.checkCancellation()
        return try await operation()
    }

    private func write(_ packet: Packet) throws {
        guard let channel, isOpen else { throw TransportError.notOpen }
        var bytes = packet.encoded()
        let mtu = Int(channel.getMTU())
        guard mtu > 0 else { throw TransportError.notOpen }
        log.debug("TX \(packet.description, privacy: .public)")
        try bytes.withUnsafeMutableBytes { buffer in
            for offset in stride(from: 0, to: buffer.count, by: mtu) {
                guard !closed else { throw TransportError.notOpen }
                let length = min(buffer.count - offset, mtu)
                let result = channel.writeSync(buffer.baseAddress?.advanced(by: offset), length: UInt16(length))
                guard result == kIOReturnSuccess else { throw TransportError.writeFailed(result) }
            }
        }
    }

    private func collect(_ packet: Packet, silence: Duration, isLast: ((Packet) -> Bool)? = nil) async throws -> [Packet] {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let pending = Reply(id: id, command: packet.command, continuation: continuation,
                                    silence: silence, isLast: isLast)
                reply = pending
                if isLast != nil { pending.deadlineTask = replyTimer(id: id, after: .seconds(10)) }
                resetSilenceTimer(pending)
                do {
                    try write(packet)
                } catch {
                    finishReply(.failure(error))
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard self.reply?.id == id else { return }
                self.finishReply(.failure(CancellationError()))
            }
        }
    }

    private func resetSilenceTimer(_ pending: Reply) {
        pending.silenceTask?.cancel()
        pending.silenceTask = replyTimer(id: pending.id, after: pending.silence)
    }

    private func replyTimer(id: UUID, after duration: Duration) -> Task<Void, Never> {
        let deadline = ContinuousClock.now.advanced(by: duration)
        return Task { [weak self] in
            guard (try? await Task.sleep(until: deadline)) != nil, let self, let reply, reply.id == id else { return }
            finishReply(reply.packets.isEmpty ? .failure(TransportError.timedOut(reply.command)) : .success(reply.packets))
        }
    }

    private func finishReply(_ result: Result<[Packet], Error>) {
        guard let pending = reply else { return }
        reply = nil
        pending.silenceTask?.cancel()
        pending.deadlineTask?.cancel()
        pending.continuation.resume(with: result)
    }

    // MARK: Inbound

    fileprivate func received(_ bytes: UnsafeRawBufferPointer) {
        guard !closed else { return }
        for packet in parser.feed(bytes) {
            log.debug("RX \(packet.description, privacy: .public)")
            if let reply, reply.command == packet.command {
                reply.packets.append(packet)
                if (reply.isLast?(packet) ?? true) || reply.packets.count == 32 {
                    finishReply(.success(reply.packets))
                } else if self.reply === reply {
                    resetSilenceTimer(reply)
                }
            } else {
                onPacket?(packet)
            }
        }
    }

    fileprivate func openCompleted(_ status: IOReturn) {
        guard openContinuation != nil else { return }
        if status == kIOReturnSuccess {
            finishOpen(.success(()))
        } else {
            close(reason: TransportError.openFailed(status))
        }
    }

    fileprivate func channelClosed() {
        guard !closed else { return }
        let wasOpening = openContinuation != nil
        close(reason: TransportError.notOpen, channelAlreadyClosed: true)
        if !wasOpening { onClose?() }
    }
}

extension RFCOMMConnection: IOBluetoothRFCOMMChannelDelegate {
    nonisolated func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        // The buffer belongs to IOBluetooth and is consumed synchronously on its callback thread.
        nonisolated(unsafe) let callbackPointer = dataPointer
        MainActor.assumeIsolated {
            received(UnsafeRawBufferPointer(start: callbackPointer, count: dataLength))
        }
    }

    nonisolated func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        MainActor.assumeIsolated { openCompleted(error) }
    }

    nonisolated func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        MainActor.assumeIsolated { channelClosed() }
    }
}
