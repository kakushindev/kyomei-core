import Foundation

public let equalizerFrequencies = [100, 200, 400, 800, 1600, 3200, 6400, 12800]
public let customGainRange: ClosedRange<Int16> = -60...60

public struct GraphicEQ: Sendable {
    private static let prefix = "GraphicEQ:"

    public enum ParseError: LocalizedError {
        case tooLarge
        case missingPairs
        case invalidPair(Int)
        case duplicateFrequency

        public var errorDescription: String? {
            switch self {
            case .tooLarge:
                "Use a GraphicEQ curve smaller than 64 KB."
            case .missingPairs:
                "Enter at least two frequency and gain pairs, such as 100 2; 200 -1."
            case .invalidPair(let number):
                "Pair \(number) needs a positive frequency in Hz and a finite gain in dB. Use only GraphicEQ text."
            case .duplicateFrequency:
                "Each frequency must appear only once."
            }
        }
    }

    public let gains: [Int16]
    public let clipped: Bool

    public static func encode(_ gains: [Int16]) -> String {
        let pairs = zip(equalizerFrequencies, gains).map { frequency, gain in
            "\(frequency) \(Double(gain) / 10)"
        }
        return "\(prefix) " + pairs.joined(separator: "; ")
    }

    public init(_ text: String) throws {
        guard text.utf8.count < 65536 else { throw ParseError.tooLarge }
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("#") }
        var payload = lines.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if payload.prefix(Self.prefix.count).lowercased() == Self.prefix.lowercased() {
            payload = String(payload.dropFirst(Self.prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        if payload.last == ";" { payload.removeLast() }
        guard !payload.isEmpty else { throw ParseError.missingPairs }

        var points: [(frequency: Double, gain: Double)] = []
        var frequencies: Set<Double> = []
        for (index, pair) in payload.split(separator: ";", omittingEmptySubsequences: false).enumerated() {
            let fields = pair.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2,
                  let frequency = Double(fields[0]), frequency.isFinite, frequency > 0,
                  let gain = Double(fields[1]), gain.isFinite else {
                throw ParseError.invalidPair(index + 1)
            }
            guard frequencies.insert(frequency).inserted else { throw ParseError.duplicateFrequency }
            points.append((frequency, gain))
        }
        guard points.count >= 2 else { throw ParseError.missingPairs }
        points.sort { $0.frequency < $1.frequency }

        let lowerLimit = Double(customGainRange.lowerBound) / 10
        let upperLimit = Double(customGainRange.upperBound) / 10
        var clipped = false
        var upperIndex = 0
        self.gains = equalizerFrequencies.map { band in
            let frequency = Double(band)
            while upperIndex < points.count - 1, points[upperIndex].frequency < frequency {
                upperIndex += 1
            }
            let upper = points[upperIndex]
            let gain: Double
            if upperIndex == 0 || frequency >= upper.frequency {
                gain = upper.gain
            } else {
                let lower = points[upperIndex - 1]
                let below = Self.octaves(from: lower.frequency, to: frequency)
                let above = Self.octaves(from: frequency, to: upper.frequency)
                let fraction = below / (below + above)
                gain = (1 - fraction) * lower.gain + fraction * upper.gain
            }
            if gain < lowerLimit || gain > upperLimit { clipped = true }
            return Int16((min(upperLimit, max(lowerLimit, gain)) * 10).rounded())
        }
        self.clipped = clipped
    }

    private static func octaves(from lower: Double, to upper: Double) -> Double {
        let ratio = upper / lower
        return ratio.isFinite ? log2(ratio) : log2(upper) - log2(lower)
    }
}
