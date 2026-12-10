import Foundation

public struct EqualizerPreset: Sendable, Identifiable, Hashable {
    public let id: UInt16
    public let name: String
    /// Ten bands in tenths of a dB.
    public let bands: [Int16]
}

public enum EqualizerPresets {
    private static func p(_ id: UInt16, _ name: String, _ v: [Int16]) -> EqualizerPreset {
        EqualizerPreset(id: id, name: name, bands: v + [0, -120])
    }

    /// OpenSCQ30 `common_settings_type_2` (newer earbuds).
    public static let type2: [EqualizerPreset] = [
        p(0, "Soundcore Signature", [0, 0, 0, 0, 0, 0, 0, 0]),
        p(1, "Acoustic", [40, 10, 20, 20, 40, 40, 40, 20]),
        p(2, "Bass Booster", [40, 30, 10, 0, 0, 0, 0, 0]),
        p(3, "Bass Reducer", [-40, -30, -10, 0, 0, 0, 0, 0]),
        p(4, "Classical", [30, 30, -20, -20, 0, 20, 30, 40]),
        p(5, "Podcast", [-30, 20, 40, 40, 30, 20, 0, -20]),
        p(6, "Dance", [20, -30, -10, 10, 20, 20, 10, -30]),
        p(7, "Deep", [20, 10, 30, 30, 20, -20, -40, -50]),
        p(8, "Electronic", [30, 20, -20, 20, 10, 20, 30, 30]),
        p(9, "Flat", [-20, -20, -10, 0, 0, 0, -20, -20]),
        p(10, "Hip-Hop", [20, 30, -10, -10, 20, -10, 20, 30]),
        p(11, "Jazz", [20, 20, -20, -20, 0, 20, 30, 40]),
        p(12, "Latin", [0, 0, -20, -20, -20, 0, 30, 50]),
        p(13, "Lounge", [-10, 20, 40, 30, 0, -20, 20, 10]),
        p(14, "Piano", [0, 30, 30, 20, 40, 50, 30, 40]),
        p(15, "Pop", [-10, 10, 30, 30, 10, -10, -20, -30]),
        p(16, "R&B", [60, 20, -20, -20, 20, 30, 30, 40]),
        p(17, "Rock", [30, 20, -10, -10, 10, 30, 40, 50]),
        p(18, "Small Speakers", [40, 30, 10, 0, -20, -30, -40, -40]),
        p(19, "Spoken Word", [-30, -20, 10, 20, 20, 10, 0, -30]),
        p(20, "Treble Booster", [-20, -20, -20, -10, 10, 20, 20, 40]),
        p(21, "Treble Reducer", [0, 0, 0, -20, -30, -40, -40, -60]),
    ]

    /// OpenSCQ30 `common_settings` (Life Q30 generation): identical except for Rock.
    public static let common: [EqualizerPreset] = type2.map {
        $0.id == 17 ? p(17, "Rock", [30, 20, -10, -10, 10, 30, 30, 30]) : $0
    }

    /// Space Q45: bass boost is a separate control, so no Bass Booster preset.
    public static let spaceQ45: [EqualizerPreset] = type2.filter { $0.id != 2 }

    /// Space One: like Space Q45 with Bass Booster under its own id.
    public static let spaceOne: [EqualizerPreset] = spaceQ45 + [p(0x7E7E, "Bass Booster", [40, 30, 10, 0, 0, 0, 0, 0])]
}

/// How a model writes its equalizer.
public enum EqualizerWriter: Sendable {
    /// `02 81`: preset id + channels.
    case basic
    /// `02 83`: preset id + channels + DRC of each channel.
    case drc
    /// `03 87` / `03 86` with HearID, gender and age (Space A40).
    case customHearID(forceSupportsHearID: Bool)
    /// `03 87` with HearID and DRC, last DRC band zeroed (Liberty 4 NC).
    case liberty4NC
    /// `03 87` with HearID and the effective EQ interleaved with zeros (R60i NC, Liberty 5).
    case interleaved
    /// `03 87` P40i variant.
    case p40i
    /// `03 87` Space Q45 variant (one channel, DRC in place of the right channel).
    case spaceQ45
    /// `03 87` Space One variant.
    case spaceOne
}

public struct EqualizerSpec: Sendable {
    public let channels: Int
    public let bands: Int
    public let presets: [EqualizerPreset]
    /// `nil` when the device only accepts presets.
    public let customPresetID: UInt16?
    /// Only editable while both earbuds are connected.
    public let requiresBothEarbuds: Bool
    let writer: EqualizerWriter

    public var allowsCustom: Bool { customPresetID != nil }

    /// Bands for a preset, trimmed or padded to this device's band count.
    public func bands(for preset: EqualizerPreset) -> [Int16] {
        preset.bands.count == bands ? preset.bands : fit(preset.bands)
    }

    /// Eight visible bands plus fixed invisible bands, as the Soundcore app sends them.
    public func customBands(_ visible: [Int16]) -> [Int16] {
        let visibleCount = min(8, visible.count, bands)
        return Array(unsafeUninitializedCapacity: bands) { buffer, initializedCount in
            for i in 0..<visibleCount { buffer.initializeElement(at: i, to: visible[i]) }
            for i in visibleCount..<bands { buffer.initializeElement(at: i, to: 0) }
            initializedCount = bands
        }
    }

    private func fit(_ values: [Int16]) -> [Int16] {
        if values.count == bands { return values }
        var out = Array(values.prefix(bands))
        out.append(contentsOf: repeatElement(0, count: bands - out.count))
        return out
    }

    public func packet(presetID: UInt16, bands values: [Int16], state: EqualizerState) -> Packet {
        switch writer {
        case .basic:
            var body = presetBody(presetID, payloadCount: channels * values.count)
            appendEQ(values, channels: channels, to: &body)
            return Packet(Commands.setEqualizerBasic, body)

        case .drc:
            var body = presetBody(presetID, payloadCount: channels * (values.count + max(8, values.count)))
            appendEQ(values, channels: channels, to: &body)
            appendDRC(values, channels: channels, to: &body)
            return Packet(Commands.setEqualizerDRC, body)

        case .customHearID(let force):
            let supports = state.ageRange != 0xFF || force
            let hearID = state.hearID ?? HearID(channels: channels)
            let hearIDCount = supports ? 2 + hearIDByteCount(hearID) : 2 * channels * bands
            var body = presetBody(presetID, payloadCount: channels * (values.count + max(8, values.count)) + hearIDCount + 8)
            if supports { hearID.appendMusicGenreBytes(to: &body) }
            appendEQ(values, channels: channels, to: &body)
            body.append(supports ? state.gender : 0xFF)
            body.append(supports ? state.ageRange : 0xFF)
            body.append(0)  // Disable HearID so the chosen EQ takes effect.
            if supports {
                hearID.appendVolumeBytes(bands: bands, to: &body)
                hearID.appendTimeBytes(to: &body)
                body.append(hearID.type)
                hearID.appendCustomBytes(bands: bands, to: &body)
            } else {
                body.append(contentsOf: repeatElement(0xFF, count: channels * bands))
                body.append(contentsOf: repeatElement(0, count: 4))
                body.append(hearID.type)
                body.append(contentsOf: repeatElement(0xFF, count: channels * bands))
            }
            appendDRC(values, channels: channels, to: &body)
            return Packet(supports ? Commands.setEqualizerHearID : Command(0x03, 0x86), body)

        case .spaceQ45:
            let hearID = state.hearID ?? HearID(channels: channels)
            let volumeCount = encodedCount(hearID.volumeAdjustments)
            let customCount = min(bands, encodedCount(hearID.customVolumeAdjustments))
            let eqAndDRCCount = channels == 0 ? 2 * bands : values.count + max(8, values.count)
            var body = presetBody(presetID, payloadCount: 11 + 2 * (eqAndDRCCount + customCount) + volumeCount)
            hearID.appendMusicGenreBytes(to: &body)
            if channels == 0 {
                body.append(contentsOf: repeatElement(0xFF, count: 2 * bands))
            } else {
                appendEQ(values, channels: 2, to: &body)
            }
            body.append(0)
            body.append(1)
            body.append(0)
            hearID.appendVolumeBytes(bands: bands, to: &body)
            hearID.appendTimeBytes(to: &body)
            body.append(hearID.type)
            appendQ45Custom(hearID.customVolumeAdjustments, count: customCount, to: &body)
            if channels == 0 {
                body.append(contentsOf: repeatElement(0xFF, count: 2 * bands))
            } else {
                appendDRC(values, channels: 2, to: &body)
            }
            body.append(0)
            return Packet(Commands.setEqualizerHearID, body)

        case .liberty4NC, .interleaved, .p40i, .spaceOne:
            let demographicByte: UInt8
            let blankTail: Bool
            let interleaved: Bool
            let zeroDRCTail: Bool
            switch writer {
            case .interleaved:
                (demographicByte, blankTail, interleaved, zeroDRCTail) = (0, false, true, false)
            case .p40i:
                (demographicByte, blankTail, interleaved, zeroDRCTail) = (state.isHearIDInitialized ? 0 : 0xFF, true, false, false)
            case .spaceOne:
                (demographicByte, blankTail, interleaved, zeroDRCTail) = (0xFF, true, false, false)
            default:  // Liberty 4 NC
                (demographicByte, blankTail, interleaved, zeroDRCTail) = (0, false, false, true)
            }

            let hearID = state.hearID ?? HearID(channels: channels)
            let eqCount = channels * values.count
            let tailCount = interleaved ? 2 * eqCount + 2 : channels * max(8, values.count) + 1
            var body = presetBody(presetID, payloadCount: 10 + eqCount + hearIDByteCount(hearID) + tailCount)
            hearID.appendMusicGenreBytes(to: &body)
            let eqStart = body.count
            appendEQ(values, channels: channels, to: &body)
            body.append(demographicByte)
            body.append(demographicByte)
            body.append(0)
            if blankTail {
                appendChannelsWithBlankTail(hearID.volumeAdjustments, to: &body)
            } else {
                hearID.appendVolumeBytes(bands: bands, to: &body)
            }
            hearID.appendTimeBytes(to: &body)
            body.append(hearID.type)
            if blankTail {
                appendChannelsWithBlankTail(hearID.customVolumeAdjustments, to: &body)
            } else {
                hearID.appendCustomBytes(bands: bands, to: &body)
            }
            if interleaved {
                for i in eqStart..<(eqStart + eqCount) {
                    body.append(body[i])
                    body.append(0)
                }
                body.append(0)
            } else {
                appendDRC(values, channels: channels, zeroTenthBand: zeroDRCTail, to: &body)
            }
            body.append(0)
            return Packet(Commands.setEqualizerHearID, body)
        }
    }

    private func presetBody(_ id: UInt16, payloadCount: Int) -> [UInt8] {
        var body: [UInt8] = []
        body.reserveCapacity(2 + payloadCount)
        body.append(UInt8(truncatingIfNeeded: id))
        body.append(UInt8(id >> 8))
        return body
    }

    private func appendEQ(_ values: [Int16], channels: Int, to body: inout [UInt8]) {
        guard channels > 0 else { return }
        let start = body.count
        for value in values { body.append(Volume.byte(value)) }
        repeatChannel(from: start, channels: channels, to: &body)
    }

    private func appendDRC(_ values: [Int16], channels: Int, zeroTenthBand: Bool = false, to body: inout [UInt8]) {
        guard channels > 0 else { return }
        let start = body.count
        Volume.writeDRCBytes(values, bands: max(8, values.count), into: &body)
        if zeroTenthBand, start + 9 < body.count { body[start + 9] = 0 }
        repeatChannel(from: start, channels: channels, to: &body)
    }

    private func repeatChannel(from start: Int, channels: Int, to body: inout [UInt8]) {
        let firstChannel = start..<body.count
        for _ in 1..<channels {
            for i in firstChannel { body.append(body[i]) }
        }
    }

    private func encodedCount(_ adjustments: [[Int16]?]) -> Int {
        adjustments.reduce(0) { $0 + ($1?.count ?? bands) }
    }

    private func hearIDByteCount(_ hearID: HearID) -> Int {
        encodedCount(hearID.volumeAdjustments) + encodedCount(hearID.customVolumeAdjustments)
    }

    private func appendChannelsWithBlankTail(_ adjustments: [[Int16]?], to body: inout [UInt8]) {
        for adjustment in adjustments {
            if let adjustment {
                for value in adjustment { body.append(Volume.byte(value)) }
            } else {
                body.append(contentsOf: repeatElement(0xFF, count: bands - 1))
                body.append(0)
            }
        }
    }

    private func appendQ45Custom(_ adjustments: [[Int16]?], count: Int, to body: inout [UInt8]) {
        let start = body.count
        var remaining = count
        for adjustment in adjustments where remaining > 0 {
            if let adjustment {
                let length = min(remaining, adjustment.count)
                for i in 0..<length { body.append(Volume.byte(adjustment[i])) }
                remaining -= length
            } else {
                body.append(contentsOf: repeatElement(0xFF, count: remaining))
                break
            }
        }
        repeatChannel(from: start, channels: 2, to: &body)
    }
}
