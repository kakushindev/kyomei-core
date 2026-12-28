import Testing
@testable import SoundcoreKit

@Test(arguments: [0, 1, 2, 3], [0, 5, 8, 10, 12])
func setBandsRepeatsAcrossChannels(channelCount: Int, bandCount: Int) {
    let bands = (0..<bandCount).map { Int16($0 * 10 - 40) }
    var state = EqualizerState(presetID: EqualizerState.customPresetID, channels: [nil, [99]])
    state.hearID = HearID(channels: 2)
    state.gender = 1
    state.ageRange = 2
    state.isHearIDInitialized = false
    let original = state

    state.setBands(bands, channels: channelCount)

    let expectedChannels: [[Int16]?] = Array(repeating: bands, count: channelCount)
    let expectedPrimary = channelCount == 0 ? Array(repeating: Int16(0), count: 10) : bands
    let expectedVisible = Array(expectedPrimary.prefix(8))
    #expect(state.channels == expectedChannels)
    #expect(state.primary == expectedPrimary)
    #expect(state.visible == expectedVisible)
    #expect(state.visibleEquals(expectedVisible))
    #expect(!state.visibleEquals(expectedVisible + [0]))
    #expect(state.presetID == original.presetID)
    #expect(state.hearID == original.hearID)
    #expect(state.gender == original.gender)
    #expect(state.ageRange == original.ageRange)
    #expect(state.isHearIDInitialized == original.isHearIDInitialized)

    var assigned = original
    assigned.channels = expectedChannels
    #expect(state == assigned)
}

@Test func visibleEqualsUsesFirstPopulatedChannelAndIgnoresHiddenBands() {
    let visible: [Int16] = [-30, -20, -10, 0, 10, 20, 30, 40]
    let full = visible + [50, 60]
    let other = Array(repeating: Int16(90), count: 10)
    let channelSets: [[[Int16]?]] = [[full], [full, other], [nil, full], [nil, full, other]]

    for channels in channelSets {
        var state = EqualizerState(presetID: 0, channels: channels)
        #expect(state.visibleEquals(visible))
        #expect(!state.visibleEquals(full))
        #expect(!state.visibleEquals(Array(visible.dropLast())))
        #expect(!state.visibleEquals([-30, -20, -10, 0, 10, 20, 30, 41]))

        state.setBands(visible + [-50, -60], channels: channels.count)
        #expect(state.visibleEquals(visible))
        #expect(state.primary == visible + [-50, -60])
    }
}

@Test func visibleEqualsHandlesMissingAndShortChannels() {
    let zeroes = Array(repeating: Int16(0), count: 8)
    let missingChannels: [[[Int16]?]] = [[], [nil], [nil, nil], [nil, nil, nil]]

    for channels in missingChannels {
        let state = EqualizerState(presetID: 0, channels: channels)
        #expect(state.visibleEquals(zeroes))
        #expect(!state.visibleEquals([]))
        #expect(!state.visibleEquals(zeroes + [0]))
    }

    let empty = EqualizerState(presetID: 0, channels: [[], [10]])
    #expect(empty.visibleEquals([]))
    #expect(!empty.visibleEquals(zeroes))
    let short = EqualizerState(presetID: 0, channels: [nil, [10, -20], [30]])
    #expect(short.visibleEquals([10, -20]))
    #expect(!short.visibleEquals([10]))
    #expect(!short.visibleEquals([10, -20, 0]))
}
