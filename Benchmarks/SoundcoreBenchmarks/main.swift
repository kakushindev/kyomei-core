import Foundation
import SoundcoreKit

@inline(never)
func blackHole<T>(_ value: T) -> Int {
    withUnsafeBytes(of: value) { raw in
        var h = 0
        for b in raw { h = (h &* 31) &+ Int(b) }
        return h
    }
}

func hex(_ s: String) -> [UInt8] {
    s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map { UInt8($0, radix: 16)! }
}

struct BenchResult {
    let name: String
    let iterations: Int
    let medianNs: Double
    let minNs: Double
    let p95Ns: Double
    let checksum: Int
}

func benchmark(
    _ name: String,
    iterations: Int,
    samples: Int = 7,
    _ body: () -> Int
) -> BenchResult {
    var sink = 0
    // Warmup
    let warmup = max(1, iterations / 5)
    for _ in 0..<warmup { sink &+= body() }

    let clock = ContinuousClock()
    var timings: [Double] = []
    timings.reserveCapacity(samples)

    for _ in 0..<samples {
        let elapsed = clock.measure {
            var local = 0
            for _ in 0..<iterations { local &+= body() }
            sink &+= local
        }
        let secs = Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) * 1e-18
        timings.append((secs * 1e9) / Double(iterations))
    }
    timings.sort()
    let median = timings[samples / 2]
    let minNs = timings[0]
    let p95 = timings[min(samples - 1, Int(Double(samples) * 0.95))]
    return BenchResult(
        name: name,
        iterations: iterations,
        medianNs: median,
        minNs: minNs,
        p95Ns: p95,
        checksum: sink
    )
}

// Real R60i NC (D1202C, fw 03.89) captured 01 01 frame (162 bytes)
let capturedR60iFrame: [UInt8] = hex("""
    09 ff 00 00 01 01 01 a2 00 01 01 09 09 00 00 30 33 2e 38 39 30 33 2e 38 39 31 32 30 32 30 30 30 30 30 30 30 30 30 30 30
    30 30 33 2e 38 39 03 01 00 a0 82 8c 8c a0 a0 a0 8c 78 00 ff ff ff ff ff ff ff ff ff ff ff 00 ff ff ff ff ff ff ff ff ff
    00 ff ff ff ff ff ff ff ff ff 00 00 00 00 00 00 ff ff ff ff ff ff ff ff ff 00 ff ff ff ff ff ff ff ff ff 00 00 00 0a ff
    ff 63 66 ff ff 44 44 33 01 50 00 00 00 00 00 00 31 01 01 00 01 01 02 00 5a 00 00 00 01 00 00 00 00 00 00 00 ff ff ff ff
    ff 27
    """)

// Real Life Q30 (A3028, fw 02.30) frame (70 bytes)
let capturedQ30Frame: [UInt8] = [
    0x09, 0xff, 0x00, 0x00, 0x01, 0x01, 0x01, 0x46, 0x00, 0x05, 0x00, 0x01, 0x00, 0x3c,
    0xb4, 0x8f, 0xa0, 0x8e, 0xb4, 0x74, 0x88, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x02, 0x00, 0x01, 0x00, 0x30, 0x32, 0x2e, 0x33, 0x30, 0x33, 0x30, 0x32,
    0x39, 0x30, 0x38, 0x36, 0x45, 0x43, 0x38, 0x32, 0x46, 0x31, 0x32, 0x41, 0x43, 0x35,
]

var initParser = PacketStreamParser()
let r60iBody = initParser.feed(capturedR60iFrame)[0].body
let q30Body = initParser.feed(capturedQ30Frame)[0].body

let d1202Profile = DeviceProfile.profile(for: .d1202)
let q30Profile = DeviceProfile.profile(for: .a3028)
let a3947Profile = DeviceProfile.profile(for: .a3947)
let a3040Profile = DeviceProfile.profile(for: .a3040)
let a3035Profile = DeviceProfile.profile(for: .a3035)
let a3959Profile = DeviceProfile.profile(for: .a3959)
let r60iState = try! d1202Profile.parse(r60iBody)
let q30State = try! q30Profile.parse(q30Body)

// Burst stream: 500 concatenated 12-byte battery frames (6,000 bytes)
let smallFrame = Packet(Commands.batteryLevelUpdate, [9, 8]).encoded(.inbound)
var burst500: [UInt8] = []
burst500.reserveCapacity(smallFrame.count * 500)
for _ in 0..<500 { burst500.append(contentsOf: smallFrame) }

// Burst stream: 100 concatenated 162-byte R60i state frames (16,200 bytes)
var burst100R60i: [UInt8] = []
burst100R60i.reserveCapacity(capturedR60iFrame.count * 100)
for _ in 0..<100 { burst100R60i.append(contentsOf: capturedR60iFrame) }

// Noisy split stream (17-byte chunks with garbage, false 0x09 bytes, corrupt frames, and 10 valid frames)
var noisyStream: [UInt8] = []
var corruptFrame = smallFrame
corruptFrame[corruptFrame.count - 1] &+= 1
for i in 0..<10 {
    for j in 0..<128 { noisyStream.append(j % 19 == 0 ? 0x09 : UInt8((i * 31 + j) & 0xFF)) }
    noisyStream.append(contentsOf: corruptFrame)
    noisyStream.append(contentsOf: i % 2 == 0 ? capturedR60iFrame : smallFrame)
}
var noisyChunks: [[UInt8]] = []
var idx = 0
while idx < noisyStream.count {
    let end = min(noisyStream.count, idx + 17)
    noisyChunks.append(Array(noisyStream[idx..<end]))
    idx = end
}

let customBands: [Int16] = [40, 25, 10, -5, 0, 15, 30, 45, 0, 0]
let encodePacket152 = Packet(Commands.state, r60iBody)
let encodePacket10 = Commands.requestState()
let sampleDualDevice = DualConnectionDevice.parsePage([1, 1, 13, 1, 0xA4, 0xC1, 0x39, 0xFF, 0x05, 0x7E, 0x4D, 0x61, 0x63, 0, 0])!.devices[0]
let modelNames = [
    "soundcore R60i NC", "soundcore P31i", "soundcore Liberty 4 NC",
    "soundcore Liberty 5", "soundcore P40i", "soundcore R50i NC",
    "soundcore R50i", "soundcore Space Q45", "soundcore Space One",
    "Soundcore Life Q30", "Soundcore Life Q35", "soundcore Space A40",
    "soundcore Q20i", "Unknown Headphones"
]

var a3035Start = SoundModes()
a3035Start.ambient = .normal
a3035Start.noiseCanceling = .adaptive
a3035Start.transparency = .vocal
var a3035Goal = SoundModes()
a3035Goal.ambient = .noiseCanceling
a3035Goal.noiseCanceling = .manual
a3035Goal.manualLevel = 4
a3035Goal.windNoiseSuppression = true

var a3947Start = SoundModes()
a3947Start.ambient = .normal
a3947Start.noiseCanceling = .adaptive
a3947Start.transparency = .fullyTransparent
var a3947Goal = SoundModes()
a3947Goal.ambient = .noiseCanceling
a3947Goal.noiseCanceling = .manual
a3947Goal.manualLevel = 3
a3947Goal.windNoiseSuppression = true

let d1202EQ = d1202Profile.equalizer!
let a3947EQ = a3947Profile.equalizer!
let a3040EQ = a3040Profile.equalizer!
let a3959EQ = a3959Profile.equalizer!

let d1202EqState = r60iState.equalizer!
let a3947DummyEqState = d1202EqState
let a3040DummyEqState = d1202EqState

let a3035SM = a3035Profile.soundModes!
let a3947SM = a3947Profile.soundModes!

let d1202ButtonsSpec = d1202Profile.buttons!
let d1202Buttons = r60iState.buttons!
let d1202Tws = r60iState.tws!

let results: [BenchResult] = [
    benchmark("StreamParser/Burst500Small", iterations: 200) {
        var p = PacketStreamParser()
        let out = p.feed(burst500)
        return out.count &+ Int(out.last?.body.first ?? 0)
    },
    benchmark("StreamParser/Burst100R60i", iterations: 200) {
        var p = PacketStreamParser()
        let out = p.feed(burst100R60i)
        return out.count &+ Int(out.last?.body.count ?? 0)
    },
    benchmark("StreamParser/NoisySplit17B", iterations: 500) {
        var p = PacketStreamParser()
        var c = 0
        for chunk in noisyChunks { c &+= p.feed(chunk).count }
        return c
    },
    benchmark("Packet/Encode152B", iterations: 50_000) {
        let b = encodePacket152.encoded(.outbound)
        return b.count &+ Int(b[b.count - 1])
    },
    benchmark("Packet/Encode10B", iterations: 100_000) {
        let b = encodePacket10.encoded(.outbound)
        return b.count &+ Int(b[b.count - 1])
    },
    benchmark("StateParse/R60i_D1202", iterations: 20_000) {
        let s = try! d1202Profile.parse(r60iBody)
        return Int(s.left.level) &+ s.flags.count
    },
    benchmark("StateParse/LifeQ30_A3028", iterations: 20_000) {
        let s = try! q30Profile.parse(q30Body)
        return Int(s.left.level) &+ Int(s.equalizer?.presetID ?? 0)
    },
    benchmark("Profile/DetectNoHint_D1202", iterations: 5_000) {
        let p = DeviceProfile.detect(stateBody: r60iBody, preferred: nil)
        return p?.model.rawValue.count ?? 0
    },
    benchmark("Profile/LookupAll12", iterations: 50_000) {
        var acc = 0
        for m in DeviceModel.allCases {
            acc &+= DeviceProfile.profile(for: m).flags.count
        }
        return acc
    },
    benchmark("Model/Guess14Names", iterations: 10_000) {
        var acc = 0
        for n in modelNames {
            if let m = DeviceModel.guess(name: n) { acc &+= m.isHeadphones ? 1 : 2 }
        }
        return acc
    },
    benchmark("EQ/Packet_R60i_Interleaved", iterations: 20_000) {
        let pkt = d1202EQ.packet(presetID: 0xFEFE, bands: customBands, state: d1202EqState)
        return pkt.body.count &+ Int(pkt.body.last ?? 0)
    },
    benchmark("EQ/Packet_Liberty4NC_DRC", iterations: 10_000) {
        let pkt = a3947EQ.packet(presetID: 0xFEFE, bands: customBands, state: a3947DummyEqState)
        return pkt.body.count &+ Int(pkt.body.last ?? 0)
    },
    benchmark("EQ/Packet_SpaceQ45_DRC", iterations: 10_000) {
        let pkt = a3040EQ.packet(presetID: 0xFEFE, bands: customBands, state: a3040DummyEqState)
        return pkt.body.count &+ Int(pkt.body.last ?? 0)
    },
    benchmark("EQ/ApplyDRC_Standalone", iterations: 20_000) {
        let out = Volume.applyDRC(customBands)
        return out.count &+ Int(out[0])
    },
    benchmark("SoundModes/Migration_A3035", iterations: 10_000) {
        let pkts = a3035SM.packets(from: a3035Start, to: a3035Goal)
        return pkts.count &+ Int(pkts.last?.body.first ?? 0)
    },
    benchmark("SoundModes/Migration_A3947", iterations: 10_000) {
        let pkts = a3947SM.packets(from: a3947Start, to: a3947Goal)
        return pkts.count &+ Int(pkts.last?.body.first ?? 0)
    },
    benchmark("Buttons/SetAndDiff_D1202", iterations: 20_000) {
        let next = d1202Buttons.setting(ButtonKey(.left, .double), to: .volumeUp, spec: d1202ButtonsSpec, tws: d1202Tws)
        let pkts = d1202Buttons.packets(to: next, spec: d1202ButtonsSpec)
        return pkts.count &+ Int(pkts.first?.body.last ?? 0)
    },
    benchmark("Format/PacketDesc152B", iterations: 5_000) {
        encodePacket152.description.utf8.count
    },
    benchmark("Format/MacAddressString", iterations: 50_000) {
        sampleDualDevice.macAddressString.utf8.count
    },
    benchmark("Widget/FileURL", iterations: 20_000) {
        WidgetSnapshot.fileURL.path.utf8.count
    },
]

func pad(_ s: String, _ w: Int) -> String {
    s.count >= w ? s : s + String(repeating: " ", count: w - s.count)
}
func rpad(_ s: String, _ w: Int) -> String {
    s.count >= w ? s : String(repeating: " ", count: w - s.count) + s
}

var totalChecksum = 0
print("\(pad("Benchmark", 30)) \(rpad("Median ns", 10)) \(rpad("Min ns", 10)) \(rpad("P95 ns", 10))")
print(String(repeating: "-", count: 64))
for r in results {
    totalChecksum &+= r.checksum
    print("\(pad(r.name, 30)) \(rpad(String(format: "%.1f", r.medianNs), 10)) \(rpad(String(format: "%.1f", r.minNs), 10)) \(rpad(String(format: "%.1f", r.p95Ns), 10))")
}
print("checksum=\(totalChecksum)")

var a3947SingleStepGoal = a3947Start
a3947SingleStepGoal.ambient = .noiseCanceling
let round2Results = [
    benchmark("StreamParser/Burst500_ZeroCopy", iterations: 200) {
        var parser = PacketStreamParser()
        var count = 0
        var last: UInt8 = 0
        parser.feed(burst500) { _, body in
            count &+= 1
            last = body.first ?? 0
        }
        return count &+ Int(last)
    },
    benchmark("SoundModes/SingleStep_A3947", iterations: 10_000) {
        let packets = a3947SM.packets(from: a3947Start, to: a3947SingleStepGoal)
        return packets.count &+ Int(packets.last?.body.first ?? 0)
    },
]
print("\n--- Round 2 New APIs ---")
for r in round2Results {
    print("\(pad(r.name, 30)) \(rpad(String(format: "%.1f", r.medianNs), 10)) \(rpad(String(format: "%.1f", r.minNs), 10)) \(rpad(String(format: "%.1f", r.p95Ns), 10))")
}

// Apply the same stereo edit and check a saved profile, as the EQ editor does during a drag.
let editBands = d1202EQ.customBands([5, 10, 15, 20, 25, 30, 35, 40])
let savedBands = Array(editBands.prefix(8))
let arrayEdit = benchmark("EQ/ArrayEdit", iterations: 100_000) {
    var eq = d1202EqState
    eq.channels = Array(repeating: editBands, count: d1202EQ.channels)
    return eq.visible == savedBands ? 1 : 0
}
let inlineEdit = benchmark("EQ/InlineEdit", iterations: 100_000) {
    var eq = d1202EqState
    eq.setBands(editBands, channels: d1202EQ.channels)
    return eq.visibleEquals(savedBands) ? 1 : 0
}
precondition(arrayEdit.checksum == inlineEdit.checksum && inlineEdit.checksum == 720_000)
for r in [arrayEdit, inlineEdit] {
    print("\(pad(r.name, 30)) \(rpad(String(format: "%.1f", r.medianNs), 10)) \(rpad(String(format: "%.1f", r.minNs), 10)) \(rpad(String(format: "%.1f", r.p95Ns), 10))")
}
