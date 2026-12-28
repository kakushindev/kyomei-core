import Foundation
import IOBluetooth
import SoundcoreKit

/// A paired Bluetooth device that exposes the Soundcore vendor RFCOMM service.
struct SoundcoreEndpoint: Identifiable, Equatable {
    let address: String
    let name: String
    let channelID: BluetoothRFCOMMChannelID
    /// Last five hex digits of the vendor service UUID, e.g. "1202c" for the R60i NC (D1202C).
    let modelCode: String
    var id: String { address }
}

/// A paired Soundcore device, whether or not it is in range right now.
struct PairedDevice: Identifiable, Equatable {
    let address: String
    let name: String
    let isConnected: Bool
    let endpoint: SoundcoreEndpoint?
    var id: String { address }

    var guessedModel: DeviceModel? { DeviceModel.guess(name: name, serviceCode: endpoint?.modelCode) }
}

/// Finds Soundcore devices through their SDP records. The vendor service class UUID is
/// `0cf12d31-fac3-4553-bd80-d6832e7XXXXX`, where the masked tail encodes the model.
@MainActor
enum DeviceDiscovery {
    private static let vendorPrefix: [UInt8] = [0x0C, 0xF1, 0x2D, 0x31, 0xFA, 0xC3, 0x45, 0x53, 0xBD, 0x80, 0xD6, 0x83, 0x2E]
    private static let hexDigits = Array("0123456789abcdef".utf8)

    static func pairedDevices() -> [PairedDevice] {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        return paired.compactMap { device in
            let endpoint = endpoint(fromCachedRecordsOf: device)
            let name = device.name ?? ""
            guard endpoint != nil || isSoundcoreName(name) || cachedEndpoint(for: device) != nil else { return nil }
            return PairedDevice(address: device.addressString ?? "", name: name.isEmpty ? "Soundcore" : name,
                                isConnected: device.isConnected(), endpoint: endpoint)
        }
        .sorted { ($0.isConnected ? 0 : 1, $0.name) < ($1.isConnected ? 0 : 1, $1.name) }
    }

    static func isSoundcoreCandidate(_ device: IOBluetoothDevice) -> Bool {
        if let name = device.name, isSoundcoreName(name) { return true }
        for case let record as IOBluetoothSDPServiceRecord in device.services ?? [] {
            if vendorUUID(in: record) != nil { return true }
        }
        return cachedEndpoint(for: device) != nil
    }

    private static func isSoundcoreName(_ name: String) -> Bool {
        name.localizedCaseInsensitiveContains("soundcore") || DeviceModel.guess(name: name) != nil
    }

    static func cachedEndpoint(for device: IOBluetoothDevice) -> SoundcoreEndpoint? {
        ChannelCache.cachedEndpoint(for: device)
    }

    static func saveCachedEndpoint(_ endpoint: SoundcoreEndpoint) { ChannelCache.save(endpoint) }

    static func invalidateCachedEndpoint(address: String) { ChannelCache.invalidate(address: address) }

    private static func vendorUUID(in record: IOBluetoothSDPServiceRecord) -> IOBluetoothSDPUUID? {
        func matchingUUID(_ element: IOBluetoothSDPDataElement) -> IOBluetoothSDPUUID? {
            guard let uuid = element.getUUIDValue(), uuid.length == 16 else { return nil }
            return withExtendedLifetime(uuid) {
                let bytes = uuid.bytes.assumingMemoryBound(to: UInt8.self)
                guard bytes[13] >> 4 == 0x7 else { return nil }
                for index in vendorPrefix.indices where bytes[index] != vendorPrefix[index] { return nil }
                return uuid
            }
        }

        guard let list = record.getAttributeDataElement(1) else { return nil }
        guard let elements = list.getValue() as? NSArray else { return matchingUUID(list) }
        for index in 0..<elements.count {
            if let element = elements.object(at: index) as? IOBluetoothSDPDataElement,
               let uuid = matchingUUID(element) { return uuid }
        }
        return nil
    }

    /// Refreshes SDP records and resolves the vendor channel.
    static func endpoint(for device: IOBluetoothDevice) async -> SoundcoreEndpoint? {
        await SDPQuery.run(on: device)
        guard !Task.isCancelled else { return nil }
        return endpoint(fromCachedRecordsOf: device)
    }

    static func endpoint(fromCachedRecordsOf device: IOBluetoothDevice) -> SoundcoreEndpoint? {
        for case let record as IOBluetoothSDPServiceRecord in device.services ?? [] {
            var channel: BluetoothRFCOMMChannelID = 0
            guard record.getRFCOMMChannelID(&channel) == kIOReturnSuccess else { continue }
            guard let uuid = vendorUUID(in: record) else { continue }
            let modelCode = withExtendedLifetime(uuid) {
                let bytes = uuid.bytes.assumingMemoryBound(to: UInt8.self)
                return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 5) { code in
                    code[0] = hexDigits[Int(bytes[13] & 0x0F)]
                    code[1] = hexDigits[Int(bytes[14] >> 4)]
                    code[2] = hexDigits[Int(bytes[14] & 0x0F)]
                    code[3] = hexDigits[Int(bytes[15] >> 4)]
                    code[4] = hexDigits[Int(bytes[15] & 0x0F)]
                    return String(decoding: code, as: UTF8.self)
                }
            }
            return SoundcoreEndpoint(
                address: device.addressString ?? "",
                name: device.name ?? "Soundcore",
                channelID: channel,
                modelCode: modelCode)
        }
        return nil
    }
}

@MainActor
private enum ChannelCache {
    private static var entries: [String: (channelID: UInt8, modelCode: String)] = [:]
    private static var misses: Set<String> = []

    private static func key(for address: String) -> String { "rfcommChannel.\(address)" }

    static func cachedEndpoint(for device: IOBluetoothDevice) -> SoundcoreEndpoint? {
        guard let address = device.addressString, !address.isEmpty, !misses.contains(address) else { return nil }
        if entries[address] == nil {
            guard let entry = UserDefaults.standard.dictionary(forKey: key(for: address)),
                  let value = entry["channelID"] as? Int, let channel = UInt8(exactly: value), channel != 0,
                  let model = entry["modelCode"] as? String else {
                misses.insert(address)
                return nil
            }
            entries[address] = (channel, model)
        }
        guard let entry = entries[address] else { return nil }
        return SoundcoreEndpoint(address: address, name: device.name ?? "Soundcore",
                                 channelID: entry.channelID, modelCode: entry.modelCode)
    }

    static func save(_ endpoint: SoundcoreEndpoint) {
        guard !endpoint.address.isEmpty else { return }
        if let old = entries[endpoint.address], old.channelID == endpoint.channelID, old.modelCode == endpoint.modelCode { return }
        misses.remove(endpoint.address)
        entries[endpoint.address] = (endpoint.channelID, endpoint.modelCode)
        UserDefaults.standard.set(["channelID": Int(endpoint.channelID), "modelCode": endpoint.modelCode],
                                  forKey: key(for: endpoint.address))
    }

    static func invalidate(address: String) {
        entries[address] = nil
        misses.insert(address)
        UserDefaults.standard.removeObject(forKey: key(for: address))
    }
}

/// Async wrapper around IOBluetooth's callback based SDP query.
@MainActor
private final class SDPQuery: NSObject {
    private var continuation: CheckedContinuation<Void, Never>?
    private var timeoutTask: Task<Void, Never>?

    static func run(on device: IOBluetoothDevice) async {
        let query = SDPQuery()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            query.continuation = c
            if device.performSDPQuery(query) != kIOReturnSuccess {
                query.finish()
                return
            }
            guard query.continuation != nil else { return }
            query.timeoutTask = Task {
                guard (try? await Task.sleep(for: .seconds(8))) != nil else { return }
                query.finish()
            }
        }
    }

    func finish() {
        let pending = continuation
        continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        pending?.resume()
    }

    @objc nonisolated func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        DispatchQueue.main.async { [weak self] in self?.finish() }
    }
}

/// Non-blocking `IOBluetoothDevice.openConnection`, which otherwise stalls the main thread for
/// the whole paging timeout when the device is out of range.
@MainActor
final class BasebandConnector: NSObject {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var timeoutTask: Task<Void, Never>?

    static func open(_ device: IOBluetoothDevice) async -> Bool {
        let connector = BasebandConnector()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            connector.continuation = c
            if device.openConnection(connector) != kIOReturnSuccess {
                connector.finish(false)
                return
            }
            guard connector.continuation != nil else { return }
            connector.timeoutTask = Task {
                guard (try? await Task.sleep(for: .seconds(10))) != nil else { return }
                connector.finish(device.isConnected())
            }
        }
    }

    func finish(_ ok: Bool) {
        let pending = continuation
        continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        pending?.resume(returning: ok)
    }

    @objc nonisolated func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        DispatchQueue.main.async { [weak self] in self?.finish(status == kIOReturnSuccess) }
    }
}
