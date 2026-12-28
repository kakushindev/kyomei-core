import AppKit
import SoundcoreKit
import Testing
@testable import SoundcoreMac

@Test func queuedSoundModeExpires() {
    let queued = QueuedAmbientMode(mode: .transparency)
    #expect(queued.isCurrent(at: queued.requestedAt + .seconds(20)))
    #expect(!queued.isCurrent(at: queued.requestedAt + .seconds(3600)))
}

@MainActor
@Test func mainWindowKeepsItsSize() throws {
    _ = NSApplication.shared
    let name = "KyomeiWindowTest-\(UUID().uuidString)"
    defer { NSWindow.removeFrame(usingName: name) }
    func open() throws -> (MainWindowController, NSWindow) {
        let owner = MainWindowController(controller: DeviceController(), autosaveName: name) {}
        let window = try #require(owner.window)
        window.layoutIfNeeded()
        return (owner, window)
    }

    let (first, window) = try open()
    #expect(window.contentLayoutRect.width == MainWindowController.defaultSize.width)
    #expect(window.frame.height >= MainWindowController.defaultSize.height)
    var resized = window.frame
    resized.size = NSSize(width: 860, height: 600)
    window.setFrame(resized, display: false)
    first.close()
    let saved = UserDefaults.standard.string(forKey: "NSWindow Frame \(name)")

    let (second, reopened) = try open()
    #expect(reopened.frame.size == resized.size, "saved: \(saved ?? "nothing"), screen: \(String(describing: NSScreen.main?.visibleFrame))")
    second.close()
}
