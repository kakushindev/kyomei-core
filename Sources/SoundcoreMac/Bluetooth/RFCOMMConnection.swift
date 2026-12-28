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
        case .openFailed(let r): localized("Could not open the control channel (0x\(String(UInt32(bitPattern: r), radix: 16))).")
        case .openTimedOut: localized("The headphones did not open the control channel in time.")
        case .notOpen: localized("The headphones are not connected.")
        case .writeFailed(let r): localized("Bluetooth write failed (0x\(String(UInt32(bitPattern: r), radix: 16))).")
        case .timedOut(let c): localized("The headphones did not answer command \(c.description).")
        }
    }
}

/// One RFCOMM control channel to a Soundcore device. Requests are serialised, each waits for an
/// acknowledgement carrying the same command and is retried up to three times, mirroring the
/// timing used by the Soundcore protocol implementations. Dispatch delegate callbacks to the
/// main queue in order, copying the borrowed data before returning to IOBluetooth.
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
    private var writeContinuation: (id: ObjectIdentifier, continuation: CheckedContinuation<Void, Error>)?
    private var outstandingWrites = 0
    private var reply: Reply?
    private var requestInFlight = false
    private var requestQueue: [CheckedContinuation<Void, Never>] = []
    private var closed = false

    private final class WriteBox {
        // IOBluetooth does not retain its delegate. Keep it alive until the last callback.
        let owner: RFCOMMConnection
        let bytes: UnsafeMutablePointer<UInt8>
        let count: Int

        init(_ packet: Packet, owner: RFCOMMConnection) {
            self.owner = owner
            let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: Packet.overhead + packet.body.count)
            self.bytes = bytes
            count = packet.encode(into: bytes)
        }

        deinit { bytes.deallocate() }
    }

    private enum Response {
        case single(Packet)
        case pages([Packet])
    }

    @MainActor
    private final class Reply {
        enum State {
            case receiving
            case waiting(CheckedContinuation<Response, Error>)
            case finished(Result<Response, Error>)
        }

        let command: Command
        let silence: Duration
        let isLast: ((Packet) -> Bool)?
        var state = State.receiving
        var packets: [Packet] = []
        var silenceTask: Task<Void, Never>?
        var deadlineTask: Task<Void, Never>?

        init(command: Command, silence: Duration, isLast: ((Packet) -> Bool)?) {
            self.command = command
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
        finishOpen(.failure(reason))
        finishWrite(.failure(reason))
        finishReply(.failure(reason))
        detachClosedChannel()
        if !channelAlreadyClosed { closingChannel?.close() }
    }

    private func detachClosedChannel() {
        guard closed, outstandingWrites == 0 else { return }
        channel?.setDelegate(nil)
        channel = nil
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
                let response = try await collect(packet, silence: .milliseconds(500 * attempt))
                guard case .single(let ack) = response else { preconditionFailure("Expected one acknowledgement") }
                return ack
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
            let response = try await collect(packet, silence: .seconds(2), isLast: isLast)
            guard case .pages(let pages) = response else { preconditionFailure("Expected response pages") }
            return pages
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

    private func write(_ packet: Packet) async throws {
        guard let channel, isOpen else { throw TransportError.notOpen }
        let mtu = Int(channel.getMTU())
        guard mtu > 0 else { throw TransportError.notOpen }
        let box = WriteBox(packet, owner: self)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        let timeout = Task { [weak self] in
            guard (try? await Task.sleep(until: deadline)) != nil, let self, !closed else { return }
            close(reason: TransportError.writeFailed(kIOReturnTimeout))
            onClose?()
        }
        defer { timeout.cancel() }
        log.debug("TX \(packet.description, privacy: .public)")

        var offset = 0
        do {
            while offset < box.count {
                let length = min(box.count - offset, mtu)
                try await writeChunk(box, offset: offset, length: length, on: channel)
                offset += length
            }
        } catch {
            // A partially sent frame cannot share the channel with the next request.
            if !closed, offset > 0 || (error is CancellationError && box.count > mtu) {
                close(reason: error)
                onClose?()
            }
            throw error
        }
    }

    private func writeChunk(_ box: WriteBox, offset: Int, length: Int, on channel: IOBluetoothRFCOMMChannel) async throws {
        let id = ObjectIdentifier(box)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard !closed else { throw TransportError.notOpen }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                writeContinuation = (id, continuation)
                let retained = Unmanaged.passRetained(box)
                outstandingWrites += 1
                let result = channel.writeAsync(box.bytes + offset, length: UInt16(length), refcon: retained.toOpaque())
                if result != kIOReturnSuccess {
                    retained.release()
                    outstandingWrites -= 1
                    finishWrite(.failure(TransportError.writeFailed(result)))
                    detachClosedChannel()
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard self.writeContinuation?.id == id else { return }
                self.finishWrite(.failure(CancellationError()))
            }
        }
    }

    private func finishWrite(_ result: Result<Void, Error>) {
        let pending = writeContinuation
        writeContinuation = nil
        pending?.continuation.resume(with: result)
    }

    private func collect(_ packet: Packet, silence: Duration, isLast: ((Packet) -> Bool)? = nil) async throws -> Response {
        let pending = Reply(command: packet.command, silence: silence, isLast: isLast)
        reply = pending
        do {
            // Register the reply before writing because it may arrive before write completion.
            try await write(packet)
            try Task.checkCancellation()
            if case .finished(let result) = pending.state { return try result.get() }
            if reply === pending {
                if isLast != nil { pending.deadlineTask = replyTimer(for: pending, after: .seconds(10)) }
                resetSilenceTimer(pending)
            }
            let response = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Response, Error>) in
                    if case .finished(let result) = pending.state {
                        continuation.resume(with: result)
                    } else {
                        pending.state = .waiting(continuation)
                    }
                }
            } onCancel: {
                Task { @MainActor in
                    guard self.reply === pending else { return }
                    self.finishReply(.failure(CancellationError()))
                }
            }
            try Task.checkCancellation()
            return response
        } catch {
            if reply === pending { finishReply(.failure(error)) }
            throw error
        }
    }

    private func resetSilenceTimer(_ pending: Reply) {
        pending.silenceTask?.cancel()
        pending.silenceTask = replyTimer(for: pending, after: pending.silence)
    }

    private func replyTimer(for pending: Reply, after duration: Duration) -> Task<Void, Never> {
        let deadline = ContinuousClock.now.advanced(by: duration)
        return Task { [weak self, weak pending] in
            guard (try? await Task.sleep(until: deadline)) != nil, !Task.isCancelled,
                  let self, let pending, reply === pending else { return }
            finishReply(pending.packets.isEmpty
                        ? .failure(TransportError.timedOut(pending.command))
                        : .success(.pages(pending.packets)))
        }
    }

    private func finishReply(_ result: Result<Response, Error>) {
        guard let pending = reply else { return }
        reply = nil
        pending.silenceTask?.cancel()
        pending.deadlineTask?.cancel()
        let state = pending.state
        pending.state = .finished(result)
        if case .waiting(let continuation) = state {
            continuation.resume(with: result)
        }
    }

    // MARK: Inbound

    private func received(_ bytes: [UInt8]) {
        guard !closed else { return }
        bytes.withUnsafeBytes { buffer in
            parser.feed(buffer) { command, body in received(command, body) }
        }
    }

    private func received(_ command: Command, _ body: UnsafeBufferPointer<UInt8>) {
        guard !closed else { return }
        let packet = Packet(command, body.isEmpty ? [] : Array(body))
        log.debug("RX \(packet.description, privacy: .public)")
        if let reply, reply.command == command {
            guard let isLast = reply.isLast else {
                finishReply(.success(.single(packet)))
                return
            }
            reply.packets.append(packet)
            if isLast(packet) || reply.packets.count == 32 {
                finishReply(.success(.pages(reply.packets)))
            } else if self.reply === reply {
                resetSilenceTimer(reply)
            }
        } else {
            onPacket?(packet)
        }
    }

    private func writeCompleted(_ refcon: UnsafeMutableRawPointer, status: IOReturn) {
        let box = Unmanaged<WriteBox>.fromOpaque(refcon).takeRetainedValue()
        outstandingWrites -= 1
        if writeContinuation?.id == ObjectIdentifier(box) {
            finishWrite(status == kIOReturnSuccess ? .success(()) : .failure(TransportError.writeFailed(status)))
        }
        detachClosedChannel()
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
        // The buffer belongs to IOBluetooth, so copy it before leaving its callback thread.
        let bytes = Array(UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        DispatchQueue.main.async { [weak self] in self?.received(bytes) }
    }

    nonisolated func rfcommChannelWriteComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status: IOReturn) {
        guard let refcon else { return }
        // The retained WriteBox keeps the connection alive until this block releases it.
        nonisolated(unsafe) let box = refcon
        DispatchQueue.main.async { [self] in writeCompleted(box, status: status) }
    }

    nonisolated func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        DispatchQueue.main.async { [weak self] in self?.openCompleted(error) }
    }

    nonisolated func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        DispatchQueue.main.async { [weak self] in self?.channelClosed() }
    }
}
