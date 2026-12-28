import Testing
import SoundcoreKit

@Test func graphicEQPreservesDeviceBands() throws {
    let bands: [Int16] = [-60, -39, -2, 0, 15, 20, 55, 60]
    let curve = try GraphicEQ(GraphicEQ.encode(bands))
    #expect(curve.gains == bands)
    #expect(!curve.clipped)
}

@Test func graphicEQInterpolatesByOctaveAndClips() throws {
    let curve = try GraphicEQ("# Voice\nGraphicEQ: 400 8; 100 -8;")
    #expect(curve.gains == [-60, 0, 60, 60, 60, 60, 60, 60])
    #expect(curve.clipped)
}

@Test func graphicEQRejectsInvalidInput() {
    for input in ["", "100 1", "100 nan; 200 3", "20 1; 20 2", "0 1; 400 2",
                  "100 1; inf 3", "20 2;; 200 3", String(repeating: "100 1; ", count: 10000)] {
        #expect(throws: (any Error).self) { try GraphicEQ(input) }
    }
}
