import Foundation

public struct EqualizerPreset: Sendable, Identifiable, Hashable {
    public let id: UInt16
    public let name: String
    /// Ten bands in tenths of a dB.
    public let bands: [Int16]
    public let visibleBands: [Int16]

    init(id: UInt16, name: String, bands: [Int16]) {
        self.id = id
        self.name = name
        self.bands = bands
        visibleBands = bands.count <= 8 ? bands : Array(bands.prefix(8))
    }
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
        let drcCount = max(8, values.count)
        let eqCount = channels * values.count
        let hearID = state.hearID

        switch writer {
        case .basic:
            return makePacket(Commands.setEqualizerBasic, presetID: presetID, payloadCount: eqCount) { out in
                out.equalizer(values, channels: channels)
            }

        case .drc:
            return makePacket(Commands.setEqualizerDRC, presetID: presetID, payloadCount: eqCount + channels * drcCount) { out in
                out.equalizer(values, channels: channels)
                out.drc(values, count: drcCount, channels: channels)
            }

        case .customHearID(let force):
            let supports = state.ageRange != 0xFF || force
            let hearIDCount = supports
                ? 2 + adjustmentCount(hearID?.volumeAdjustments) + adjustmentCount(hearID?.customVolumeAdjustments)
                : 2 * channels * bands
            let command = supports ? Commands.setEqualizerHearID : Command(0x03, 0x86)
            return makePacket(command, presetID: presetID, payloadCount: eqCount + channels * drcCount + hearIDCount + 8) { out in
                if supports { out.littleEndian(hearID?.musicGenre ?? 0) }
                out.equalizer(values, channels: channels)
                out.write(supports ? state.gender : 0xFF)
                out.write(supports ? state.ageRange : 0xFF)
                out.write(0)  // Disable HearID so the chosen EQ takes effect.
                writeAdjustments(supports ? hearID?.volumeAdjustments : nil, to: &out)
                out.timeAndType(hearID, includeTime: supports)
                writeAdjustments(supports ? hearID?.customVolumeAdjustments : nil, to: &out)
                out.drc(values, count: drcCount, channels: channels)
            }

        case .spaceQ45:
            let volumeCount = adjustmentCount(hearID?.volumeAdjustments)
            let customCount = min(bands, adjustmentCount(hearID?.customVolumeAdjustments))
            let eqAndDRCCount = channels == 0 ? 2 * bands : values.count + drcCount
            let payloadCount = 11 + 2 * (eqAndDRCCount + customCount) + volumeCount
            return makePacket(Commands.setEqualizerHearID, presetID: presetID, payloadCount: payloadCount) { out in
                out.littleEndian(hearID?.musicGenre ?? 0)
                if channels == 0 {
                    out.fill(0xFF, count: 2 * bands)
                } else {
                    out.equalizer(values, channels: 2)
                }
                out.write(0)
                out.write(1)
                out.write(0)
                writeAdjustments(hearID?.volumeAdjustments, to: &out)
                out.timeAndType(hearID)
                writeQ45Custom(hearID?.customVolumeAdjustments, count: customCount, to: &out)
                if channels == 0 {
                    out.fill(0xFF, count: 2 * bands)
                } else {
                    out.drc(values, count: drcCount, channels: 2)
                }
                out.write(0)
            }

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

            let tailCount = interleaved ? 2 * eqCount + 2 : channels * drcCount + 1
            let hearIDCount = adjustmentCount(hearID?.volumeAdjustments) + adjustmentCount(hearID?.customVolumeAdjustments)
            return makePacket(Commands.setEqualizerHearID, presetID: presetID, payloadCount: 10 + eqCount + hearIDCount + tailCount) { out in
                out.littleEndian(hearID?.musicGenre ?? 0)
                let eqStart = out.cursor
                out.equalizer(values, channels: channels)
                out.fill(demographicByte, count: 2)
                out.write(0)
                writeAdjustments(hearID?.volumeAdjustments, blankTail: blankTail, to: &out)
                out.timeAndType(hearID)
                writeAdjustments(hearID?.customVolumeAdjustments, blankTail: blankTail, to: &out)
                if interleaved {
                    for i in 0..<eqCount {
                        out.write(eqStart[i])
                        out.write(0)
                    }
                    out.write(0)
                } else {
                    out.drc(values, count: drcCount, channels: channels, zeroTenthBand: zeroDRCTail)
                }
                out.write(0)
            }
        }
    }

    private func makePacket(_ command: Command, presetID: UInt16, payloadCount: Int,
                            write: (inout EqualizerBodyWriter) -> Void) -> Packet {
        let totalCount = 2 + payloadCount
        let body = Array<UInt8>(unsafeUninitializedCapacity: totalCount) { buffer, initializedCount in
            let start = buffer.baseAddress!
            var out = EqualizerBodyWriter(cursor: start)
            out.littleEndian(presetID)
            write(&out)
            assert(out.cursor == start + totalCount)
            initializedCount = totalCount
        }
        return Packet(command, body)
    }

    private func adjustmentCount(_ adjustments: [[Int16]?]?) -> Int {
        adjustments?.reduce(0) { $0 + ($1?.count ?? bands) } ?? channels * bands
    }

    private func writeAdjustments(_ adjustments: [[Int16]?]?, blankTail: Bool = false, to out: inout EqualizerBodyWriter) {
        if let adjustments {
            for adjustment in adjustments {
                if let adjustment {
                    for value in adjustment { out.write(Volume.byte(value)) }
                } else {
                    out.blankAdjustment(bands: bands, zeroLast: blankTail)
                }
            }
        } else if blankTail {
            for _ in 0..<channels { out.blankAdjustment(bands: bands, zeroLast: true) }
        } else {
            out.fill(0xFF, count: channels * bands)
        }
    }

    private func writeQ45Custom(_ adjustments: [[Int16]?]?, count: Int, to out: inout EqualizerBodyWriter) {
        let start = out.cursor
        var remaining = count
        if let adjustments {
            for adjustment in adjustments where remaining > 0 {
                guard let adjustment else { break }
                let length = min(remaining, adjustment.count)
                for i in 0..<length { out.write(Volume.byte(adjustment[i])) }
                remaining -= length
            }
        }
        out.fill(0xFF, count: remaining)
        out.repeatChannel(from: start, count: count, channels: 2)
    }
}

private struct EqualizerBodyWriter {
    var cursor: UnsafeMutablePointer<UInt8>

    mutating func write(_ byte: UInt8) {
        cursor.pointee = byte
        cursor += 1
    }

    mutating func fill(_ byte: UInt8, count: Int) {
        memset(cursor, Int32(byte), count)
        cursor += count
    }

    mutating func littleEndian(_ value: UInt16) {
        write(UInt8(truncatingIfNeeded: value))
        write(UInt8(value >> 8))
    }

    mutating func timeAndType(_ hearID: HearID?, includeTime: Bool = true) {
        if includeTime, let time = hearID?.time {
            write(UInt8(time >> 24))
            write(UInt8(truncatingIfNeeded: time >> 16))
            write(UInt8(truncatingIfNeeded: time >> 8))
            write(UInt8(truncatingIfNeeded: time))
        } else {
            fill(0, count: 4)
        }
        write(hearID?.type ?? 0)
    }

    mutating func blankAdjustment(bands: Int, zeroLast: Bool) {
        fill(0xFF, count: bands)
        if zeroLast && bands > 0 { cursor[-1] = 0 }
    }

    mutating func repeatChannel(from start: UnsafePointer<UInt8>, count: Int, channels: Int) {
        guard count > 0 else { return }
        for _ in 1..<channels {
            memcpy(cursor, start, count)
            cursor += count
        }
    }

    mutating func equalizer(_ values: [Int16], channels: Int) {
        guard channels > 0 else { return }
        let start = cursor
        for value in values { write(Volume.byte(value)) }
        repeatChannel(from: start, count: values.count, channels: channels)
    }

    mutating func drc(_ values: [Int16], count: Int, channels: Int, zeroTenthBand: Bool = false) {
        guard channels > 0 else { return }
        let start = cursor
        Volume.writeDRCBytes(values, bands: count, intoPointer: start)
        if zeroTenthBand && count > 9 { start[9] = 0 }
        cursor += count
        repeatChannel(from: start, count: count, channels: channels)
    }
}
