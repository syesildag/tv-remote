import AppKit
import Carbon.HIToolbox
import Observation

/// Lives in the menu bar and opens the panel.
@MainActor
public final class RemoteApp: NSObject, NSApplicationDelegate {
    private var model: Model!
    private var panel: Panel!
    private var item: NSStatusItem!
    private var hotKey: HotKey?

    public static func run() {
        let app = NSApplication.shared
        let delegate = RemoteApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            // Another folder, to try the app without touching the real TVs.
            let other = ProcessInfo.processInfo.environment["SALON_REMOTE_DATA"]
            let folder = other.map { URL(filePath: $0) } ?? URL.applicationSupportDirectory.appending(path: "Salon Remote")
            let settings = other == nil ? UserDefaults.standard : UserDefaults(suiteName: "fr.salon.remote.trial")!
            model = try Model(folder: folder, settings: settings)
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Salon Remote cannot start")
            alert.informativeText = "\(error)"
            alert.runModal()
            return NSApp.terminate(nil)
        }
        NSApp.mainMenu = Self.menu()
        panel = Panel(model)
        if !panel.setFrameUsingName("panel") { panel.center() }
        panel.setFrameAutosaveName("panel")

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "appletvremote.gen4.fill", accessibilityDescription: "Salon Remote")
        item.button?.target = self
        item.button?.action = #selector(toggle)
        followSettings()
        panel.open()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        panel?.open()
        return false
    }

    public func applicationWillTerminate(_ notification: Notification) { panel?.close() }

    @objc private func toggle() {
        if panel.isVisible, panel.isKeyWindow { panel.close() } else { panel.open() }
    }

    private func followSettings() {
        let isWanted = withObservationTracking { model.usesHotKey } onChange: { [weak self] in
            Task { @MainActor in self?.followSettings() }
        }
        hotKey = isWanted ? HotKey(code: kVK_ANSI_R, modifiers: controlKey | optionKey) { [weak self] in self?.toggle() } : nil
    }

    /// Never seen, but without it ⌘C, ⌘V and ⌘W do nothing.
    private static func menu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let app = NSMenu(title: "Salon Remote")
        app.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        app.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        let menu = NSMenu()
        for part in [app, edit] { menu.addItem(withTitle: part.title, action: nil, keyEquivalent: "").submenu = part }
        return menu
    }
}

/// A key that works in every app. Carbon is old, but it is the only way that needs no special permission.
@MainActor
final class HotKey {
    private static var action: (() -> Void)?
    private static var isListening = false
    private nonisolated(unsafe) var reference: EventHotKeyRef?

    init(code: Int, modifiers: Int, action: @escaping () -> Void) {
        Self.action = action
        if !Self.isListening {
            Self.isListening = true
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                MainActor.assumeIsolated { HotKey.action?() }
                return noErr
            }, 1, &kind, nil, nil)
        }
        RegisterEventHotKey(UInt32(code), UInt32(modifiers), EventHotKeyID(signature: 0x53_4C_4F_4E, id: 1), GetApplicationEventTarget(), 0, &reference)
    }

    deinit { if let reference { UnregisterEventHotKey(reference) } }
}
