import AppKit
import Darwin
import Observation
import SoundcoreKit
import SwiftUI

@MainActor
@main
enum SoundcoreMacMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate.shared
        app.delegate = delegate
        app.run()
    }
}

@MainActor
@Observable
final class NavigationModel {
    var selectedPane: Pane = .overview
}

@MainActor
private struct MainWindowRoot: View {
    @Bindable var navigation: NavigationModel
    let controller: DeviceController

    var body: some View {
        MainView(selection: $navigation.selectedPane)
            .environment(controller)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSMenuDelegate {
    static let shared = AppDelegate()
    static var controller: DeviceController { shared.controller }

    static let showBatteryInMenuBarKey = "showBatteryInMenuBar"
    static let showInDockKey = "showInDock"

    let controller = DeviceController()
    let navigation = NavigationModel()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var reclaimTask: Task<Void, Never>?
    private var mainWindowController: MainWindowController?
    private var settingsWindowController: SettingsWindowController?

    private var didFinishLaunching = false
    private var pendingURLs: [URL] = []
    private var launchedWithAmbientURL = false
    private var isObservingMenus = false
    private var showBatteryInMenuBar = true
    private lazy var headphonesStatusImage = makeStatusImage("headphones")
    private lazy var earbudsStatusImage = makeStatusImage("earbuds")

    private var headphonesMenu: NSMenu?
    private var ambientMenuItems: [(AmbientSoundMode, NSMenuItem)] = []
    private var cycleSoundModeItem: NSMenuItem?
    private var spatialAudioItem: NSMenuItem?
    private var spatialAudioSeparator: NSMenuItem?
    private var appearanceMenu: NSMenu?
    private var appearanceMenuItems: [(AppAppearance, NSMenuItem)] = []

    private override init() {
        super.init()
    }

    // MARK: - Application Lifecycle

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Handle kyomei:// ourselves so widget clicks do not force a main window open.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if SnapshotRenderer.runIfRequested() {
            NSApp.terminate(nil)
            return
        }
        #endif

        SettingsMigration.runOnce()
        setupMainMenu()
        applyAppearance(AppAppearance.current)

        let showInDock = UserDefaults.standard.object(forKey: Self.showInDockKey) as? Bool ?? true
        NSApp.setActivationPolicy(showInDock ? .regular : .accessory)

        setupStatusItem()
        controller.start()
        didFinishLaunching = true

        let queued = pendingURLs
        pendingURLs.removeAll()
        if !queued.isEmpty {
            for url in queued {
                handleURL(url)
            }
        } else if showInDock && !launchedWithAmbientURL {
            showMainWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        isObservingMenus = false
        closePopover()
        controller.flushWidgetOnTerminate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            receiveURL(url)
        }
    }

    // MARK: - URL Handling

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: string) else { return }
        receiveURL(url)
    }

    private func receiveURL(_ url: URL) {
        guard Brand.acceptedURLSchemes.contains(url.scheme ?? "") else { return }
        if !didFinishLaunching {
            if url.host == "ambient" {
                launchedWithAmbientURL = true
            }
            pendingURLs.append(url)
            return
        }
        handleURL(url)
    }

    private func handleURL(_ url: URL) {
        switch url.host {
        case "ambient":
            if let raw = UInt8(url.lastPathComponent), let mode = AmbientSoundMode(rawValue: raw) {
                controller.setAmbientOrQueue(mode)
            }
            hideIfNoVisibleUI()
        default:
            showMainWindow()
        }
    }

    private var hasVisibleUI: Bool {
        let mainVisible = mainWindowController?.window.map { $0.isVisible && !$0.isMiniaturized } ?? false
        let settingsVisible = settingsWindowController?.window.map { $0.isVisible && !$0.isMiniaturized } ?? false
        let popoverVisible = popover?.isShown ?? false
        return mainVisible || settingsVisible || popoverVisible
    }

    private func hideIfNoVisibleUI() {
        guard !hasVisibleUI else { return }
        if NSApp.isActive {
            NSApp.hide(nil)
            return
        }
        // macOS may finish activating the app on the next turn after delivering kAEGetURL.
        Task { @MainActor [weak self] in
            guard let self, !self.hasVisibleUI, NSApp.isActive else { return }
            NSApp.hide(nil)
        }
    }

    // MARK: - Status Item & Popover

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        showBatteryInMenuBar = UserDefaults.standard.object(forKey: Self.showBatteryInMenuBarKey) as? Bool ?? true
        updateStatusItem()
        isObservingMenus = true
        observeStatusItem()
        observeHeadphonesMenu()
    }

    func setShowBatteryInMenuBar(_ show: Bool) {
        showBatteryInMenuBar = show
        updateStatusItem()
    }

    private func makeStatusImage(_ symbolName: String) -> NSImage? {
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: Brand.name)
        image?.isTemplate = true
        return image
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let image = controller.menuIsHeadphones ? headphonesStatusImage : earbudsStatusImage
        if button.image !== image { button.image = image }

        if let percent = controller.menuBatteryPercent {
            button.appearsDisabled = false
            button.title = showBatteryInMenuBar ? " \(percent)%" : ""
            button.toolTip = "\(controller.deviceName) — \(percent)%"
        } else {
            button.appearsDisabled = true
            button.title = ""
            button.toolTip = Brand.name
        }
    }

    private func observeStatusItem() {
        withObservationTracking {
            _ = controller.menuBatteryPercent
            _ = controller.menuIsHeadphones
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isObservingMenus else { return }
                self.updateStatusItem()
                self.observeStatusItem()
            }
        }
    }

    private func observeHeadphonesMenu() {
        withObservationTracking {
            _ = controller.menuAmbientMode
            _ = controller.hasSoundModes
            _ = controller.hasSpatialAudio
            _ = controller.profile
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isObservingMenus else { return }
                self.updateHeadphonesMenu()
                self.observeHeadphonesMenu()
            }
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover?.isShown == true {
            closePopover()
            return
        }
        guard let button = statusItem?.button else { return }
        reclaimTask?.cancel()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self

        let hosting = NSHostingController(rootView: MenuBarView().environment(controller))
        hosting.sizingOptions = [.preferredContentSize]
        pop.contentViewController = hosting
        popover = pop

        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
    }

    func closePopover() {
        guard let pop = popover else { return }
        pop.performClose(nil)
        if !pop.isShown { releasePopover(pop) }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let pop = notification.object as? NSPopover else { return }
        releasePopover(pop)
    }

    private func releasePopover(_ pop: NSPopover) {
        guard popover === pop else { return }
        popover = nil
        pop.contentViewController = nil
        pop.delegate = nil
        reclaimAllocatorPagesAfterClose()
    }

    // MARK: - On-Demand Windows

    func showMainWindow() {
        reclaimTask?.cancel()
        NSApp.unhide(nil)
        if let existing = mainWindowController, let window = existing.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            existing.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let wc = MainWindowController(controller: controller) { [weak self] in
            self?.mainWindowController = nil
            self?.reclaimAllocatorPagesAfterClose()
        }
        mainWindowController = wc
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showSettingsWindow() {
        reclaimTask?.cancel()
        NSApp.unhide(nil)
        if let existing = settingsWindowController, let window = existing.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            existing.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let wc = SettingsWindowController(controller: controller) { [weak self] in
            self?.settingsWindowController = nil
            self?.reclaimAllocatorPagesAfterClose()
        }
        settingsWindowController = wc
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Policy & Appearance

    func applyActivationPolicy(showInDock: Bool) {
        NSApp.setActivationPolicy(showInDock ? .regular : .accessory)
        if showInDock {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applyAppearance(_ appearance: AppAppearance) {
        UserDefaults.standard.set(appearance.rawValue, forKey: AppAppearance.storageKey)
        appearance.apply()
        updateAppearanceMenuState()
    }

    // MARK: - Native Main Menu

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: localized("About \(Brand.name)"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: localized("Settings…"), action: #selector(openSettingsAction(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: localized("Hide \(Brand.name)"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthersItem = NSMenuItem(title: localized("Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthersItem)
        appMenu.addItem(withTitle: localized("Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: localized("Quit \(Brand.name)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: localized("File"))
        fileMenu.addItem(withTitle: localized("Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit menu (standard responder actions for text fields)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: localized("Edit"))
        editMenu.addItem(withTitle: localized("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: localized("Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: localized("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: localized("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: localized("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: localized("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Headphones menu
        let headphonesMenuItem = NSMenuItem()
        let hpMenu = NSMenu(title: localized("Headphones"))
        hpMenu.autoenablesItems = false
        hpMenu.delegate = self

        ambientMenuItems = AmbientSoundMode.allCases.enumerated().map { index, mode in
            let item = NSMenuItem(
                title: mode.title,
                action: #selector(selectAmbientModeAction(_:)),
                keyEquivalent: "\(index + 1)"
            )
            item.keyEquivalentModifierMask = [.command]
            item.tag = Int(mode.rawValue)
            item.target = self
            hpMenu.addItem(item)
            return (mode, item)
        }

        let cycleItem = NSMenuItem(title: localized("Cycle Sound Mode"), action: #selector(cycleSoundModeAction(_:)), keyEquivalent: "m")
        cycleItem.keyEquivalentModifierMask = [.command]
        cycleItem.target = self
        hpMenu.addItem(cycleItem)
        cycleSoundModeItem = cycleItem

        let spatialSep = NSMenuItem.separator()
        hpMenu.addItem(spatialSep)
        spatialAudioSeparator = spatialSep

        let spatialItem = NSMenuItem(title: localized("Toggle Spatial Audio"), action: #selector(toggleSpatialAudioAction(_:)), keyEquivalent: "")
        spatialItem.target = self
        hpMenu.addItem(spatialItem)
        spatialAudioItem = spatialItem

        hpMenu.addItem(.separator())

        let refreshItem = NSMenuItem(title: localized("Refresh"), action: #selector(refreshAction(_:)), keyEquivalent: "r")
        refreshItem.keyEquivalentModifierMask = [.command]
        refreshItem.target = self
        hpMenu.addItem(refreshItem)

        let reconnectItem = NSMenuItem(title: localized("Reconnect"), action: #selector(reconnectAction(_:)), keyEquivalent: "r")
        reconnectItem.keyEquivalentModifierMask = [.command, .shift]
        reconnectItem.target = self
        hpMenu.addItem(reconnectItem)

        headphonesMenu = hpMenu
        headphonesMenuItem.submenu = hpMenu
        mainMenu.addItem(headphonesMenuItem)

        // View menu
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: localized("View"))
        let appearanceRootItem = NSMenuItem(title: localized("Appearance"), action: nil, keyEquivalent: "")
        let appSubmenu = NSMenu(title: localized("Appearance"))
        appSubmenu.delegate = self
        appearanceMenuItems = AppAppearance.allCases.enumerated().map { index, option in
            let item = NSMenuItem(title: option.title, action: #selector(selectAppearanceAction(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            appSubmenu.addItem(item)
            return (option, item)
        }
        appearanceMenu = appSubmenu
        appearanceRootItem.submenu = appSubmenu
        viewMenu.addItem(appearanceRootItem)
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // Window menu (no ⌘M so Headphones > Cycle Sound Mode owns ⌘M cleanly)
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: localized("Window"))
        let minimizeItem = NSMenuItem(title: localized("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        minimizeItem.keyEquivalentModifierMask = [.command, .option]
        windowMenu.addItem(minimizeItem)
        windowMenu.addItem(withTitle: localized("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: localized("Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
        updateHeadphonesMenu()
        updateAppearanceMenuState()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === headphonesMenu {
            updateHeadphonesMenu()
        } else if menu === appearanceMenu {
            updateAppearanceMenuState()
        }
    }

    private func updateHeadphonesMenu() {
        let availableModes = controller.profile?.soundModes?.ambientModes ?? []
        let currentAmbient = controller.menuAmbientMode
        for (mode, item) in ambientMenuItems {
            item.isEnabled = availableModes.contains(mode)
            item.state = (currentAmbient == mode) ? .on : .off
        }
        cycleSoundModeItem?.isEnabled = controller.hasSoundModes

        let hasSpatial = controller.hasSpatialAudio
        spatialAudioSeparator?.isHidden = !hasSpatial
        spatialAudioItem?.isHidden = !hasSpatial
        spatialAudioItem?.isEnabled = hasSpatial
        spatialAudioItem?.state = (controller.state?.spatialAudio?.isEnabled == true) ? .on : .off
    }

    private func updateAppearanceMenuState() {
        let current = AppAppearance.current
        for (option, item) in appearanceMenuItems {
            item.state = (option == current) ? .on : .off
        }
    }

    // MARK: - Menu Actions

    @objc private func openSettingsAction(_ sender: Any?) {
        showSettingsWindow()
    }

    @objc private func selectAmbientModeAction(_ sender: NSMenuItem) {
        guard let mode = AmbientSoundMode(rawValue: UInt8(sender.tag)) else { return }
        controller.setAmbient(mode)
    }

    @objc private func cycleSoundModeAction(_ sender: Any?) {
        controller.cycleAmbient()
    }

    @objc private func toggleSpatialAudioAction(_ sender: Any?) {
        guard controller.hasSpatialAudio else { return }
        controller.setSpatialAudio(enabled: !(controller.state?.spatialAudio?.isEnabled ?? true))
    }

    @objc private func refreshAction(_ sender: Any?) {
        controller.refresh()
    }

    @objc private func reconnectAction(_ sender: Any?) {
        controller.connect()
    }

    @objc private func selectAppearanceAction(_ sender: NSMenuItem) {
        let cases = AppAppearance.allCases
        guard cases.indices.contains(sender.tag) else { return }
        applyAppearance(cases[sender.tag])
    }

    private func reclaimAllocatorPagesAfterClose() {
        reclaimTask?.cancel()
        reclaimTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(2))) != nil,
                  let self, !hasVisibleUI else { return }
            DispatchQueue.global(qos: .utility).async { _ = malloc_zone_pressure_relief(nil, 0) }
        }
    }
}

// MARK: - On-Demand Window Controllers

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    static let defaultSize = NSSize(width: 940, height: 680)
    private let autosaveName: String
    private var onClose: (() -> Void)?

    init(controller: DeviceController, autosaveName: String = "KyomeiMainWindow", onClose: @escaping () -> Void) {
        self.autosaveName = autosaveName
        self.onClose = onClose

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = Brand.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed

        // Assigning the content resizes the window to the SwiftUI minimum, so the size comes after.
        window.contentViewController = NSHostingController(
            rootView: MainWindowRoot(navigation: AppDelegate.shared.navigation, controller: controller)
        )
        window.minSize = NSSize(width: 760, height: 520)
        window.setContentSize(Self.defaultSize)
        window.center()
        window.setFrameUsingName(autosaveName)
        window.setFrameAutosaveName(autosaveName)

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowWillClose(_ notification: Notification) {
        // Save explicitly: AppKit does not autosave every resize, and dropping the content below
        // must not overwrite the user's frame.
        window?.saveFrame(usingName: autosaveName)
        window?.setFrameAutosaveName("")
        window?.contentViewController = nil
        window?.contentView = nil
        window?.delegate = nil
        let callback = onClose
        onClose = nil
        callback?()
    }
}

@MainActor
private final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private var onClose: (() -> Void)?

    init(controller: DeviceController, onClose: @escaping () -> Void) {
        self.onClose = onClose

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = localized("Settings")
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()
        window.setFrameAutosaveName("KyomeiSettingsWindow")

        let hosting = NSHostingController(rootView: AppSettingsView().environment(controller))
        hosting.sizingOptions = [.preferredContentSize]
        window.contentViewController = hosting

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window?.contentView = nil
        window?.delegate = nil
        let callback = onClose
        onClose = nil
        callback?()
    }
}
