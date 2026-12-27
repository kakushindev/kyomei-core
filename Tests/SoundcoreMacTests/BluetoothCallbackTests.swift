import Foundation
import IOBluetooth
import SoundcoreKit
import Testing
@testable import SoundcoreMac

private final class FakeDevice: IOBluetoothDevice {
    override var addressString: String! { "preview" }
    override func isConnected() -> Bool { true }

    override func openConnection(_ target: Any!) -> IOReturn {
        let connector = target as! BasebandConnector
        DispatchQueue(label: "test.bluetooth").async {
            connector.connectionComplete(nil, status: kIOReturnError)
            connector.connectionComplete(nil, status: kIOReturnSuccess)
        }
        return kIOReturnSuccess
    }

    override func openRFCOMMChannelAsync(_ channel: AutoreleasingUnsafeMutablePointer<IOBluetoothRFCOMMChannel?>!,
                                        withChannelID id: BluetoothRFCOMMChannelID, delegate: Any!) -> IOReturn {
        let connection = delegate as! RFCOMMConnection
        DispatchQueue.main.async {
            connection.close()
            connection.rfcommChannelOpenComplete(nil, status: kIOReturnSuccess)
        }
        return kIOReturnSuccess
    }
}

#if DEBUG
private let endpoint = SoundcoreEndpoint(address: "preview", name: "Preview", channelID: 1, modelCode: "1202c")

private final class FakeNotification: IOBluetoothUserNotification {
    let done: CheckedContinuation<Void, Never>

    init(_ done: CheckedContinuation<Void, Never>) {
        self.done = done
        super.init()
    }

    override func unregister() {
        MainActor.preconditionIsolated()
    }

    @objc func fire(_ controller: DeviceController) {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let device = FakeDevice()
        for _ in 0..<10 {
            _ = controller.perform(NSSelectorFromString("deviceDidConnect:device:"), with: self, with: device)
            _ = controller.perform(NSSelectorFromString("deviceDidDisconnect:device:"), with: self, with: device)
        }
        DispatchQueue.main.async { [done] in done.resume() }
    }
}

@MainActor
@Test func backgroundConnect() async {
    let controller = DeviceController()
    await withCheckedContinuation { done in
        let notification = FakeNotification(done)
        controller.loadPreview(state: DeviceState(model: .d1202), endpoint: endpoint, disconnectNotification: notification)
        notification.performSelector(inBackground: #selector(FakeNotification.fire(_:)), with: controller)
    }
    #expect(controller.status == .noDevice)
    #expect(controller.state == nil)
}

@MainActor
@Test func rapidReconnectIgnoresQueuedDisconnect() async {
    let controller = DeviceController()
    let old = IOBluetoothUserNotification()
    let state = DeviceState(model: .d1202)
    controller.loadPreview(state: state, endpoint: endpoint, disconnectNotification: old)
    _ = controller.perform(NSSelectorFromString("deviceDidDisconnect:device:"), with: old, with: FakeDevice())
    controller.loadPreview(state: state, endpoint: endpoint, disconnectNotification: IOBluetoothUserNotification())
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    #expect(controller.status == .connected)
    #expect(controller.state == state)
}
#endif

@MainActor
@Test func firstBasebandResultWins() async {
    let connected = await BasebandConnector.open(FakeDevice())
    #expect(!connected)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func closeWhileOpening() async throws {
    let connection = RFCOMMConnection(device: FakeDevice(), channelID: 1)
    do {
        try await connection.open()
        Issue.record("A late open callback revived a closed channel")
    } catch TransportError.openFailed(let code) {
        #expect(code == kIOReturnNotOpen)
    }
}

@MainActor
@Test func backgroundChannelCallbacks() async {
    let connection = RFCOMMConnection(device: FakeDevice(), channelID: 1)
    let packet = Packet(Commands.batteryLevelUpdate, [5, 6])
    var packets: [Packet] = []
    var closes = 0
    connection.onPacket = {
        MainActor.preconditionIsolated()
        packets.append($0)
    }
    connection.onClose = {
        MainActor.preconditionIsolated()
        closes += 1
    }
    await withCheckedContinuation { done in
        DispatchQueue(label: "test.bluetooth").async {
            connection.rfcommChannelOpenComplete(nil, status: kIOReturnSuccess)
            var bytes = packet.encoded(.inbound)
            bytes.withUnsafeMutableBytes { buffer in
                connection.rfcommChannelData(nil, data: buffer.baseAddress, length: 3)
                connection.rfcommChannelData(nil, data: buffer.baseAddress! + 3, length: buffer.count - 3)
                connection.rfcommChannelClosed(nil)
                connection.rfcommChannelClosed(nil)
                connection.rfcommChannelData(nil, data: buffer.baseAddress, length: buffer.count)
            }
            DispatchQueue.main.async { done.resume() }
        }
    }
    #expect(packets == [packet])
    #expect(closes == 1)
}
