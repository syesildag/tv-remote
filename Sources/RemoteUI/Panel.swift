import AppKit
import SwiftUI

/// The remote's window. It takes the keyboard without bringing the whole app to the front.
/// Not final, because the tests pretend that it has the keyboard.
public class Panel: NSPanel, NSWindowDelegate {
    private let model: Model

    public init(_ model: Model) {
        self.model = model
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 560),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false
        )
        let content = Content(rootView: PanelView(model: model))
        content.safeAreaRegions = [] // The header stands in the title bar.
        contentView = content
        title = "Salon Remote"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = NSColor(Palette.night)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        delegate = self
        followSettings()
    }

    private func followSettings() {
        withObservationTracking {
            level = model.staysOnTop ? .floating : .normal
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSettings() }
        }
    }

    public override var canBecomeKey: Bool { true }

    private var isEditing: Bool { firstResponder is NSText }

    public override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown where isEditing && event.keyCode == 53 && !event.isARepeat:
            model.stopTyping()
            makeFirstResponder(nil)
            return
        case .keyDown, .keyUp: if model.handle(event, isEditing: isEditing) { return }
        // While Command is down, macOS does not tell when other keys are let go.
        case .flagsChanged where event.modifierFlags.contains(.command):
            model.presser.releaseAll()
            model.useTrackpad(false) // Also when it is about to come back after a gap.
        default: break
        }
        super.sendEvent(event)
    }

    /// Command keys arrive here before the menus see them.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), model.screen == .remote, model.handle(event, isEditing: isEditing) { return true }
        return super.performKeyEquivalent(with: event)
    }

    public override func close() {
        letGo()
        super.close()
    }

    public func windowDidResignKey(_ notification: Notification) { letGo() }

    private func letGo() {
        model.useTrackpad(false)
        model.presser.releaseAll()
        model.gestures.end()
    }

    public func open() {
        makeKeyAndOrderFront(nil)
        // Otherwise the text box would take the keyboard at once.
        if !model.isTyping { makeFirstResponder(nil) }
        model.refresh()
    }
}

/// The first click works, also while another window has the keyboard.
private final class Content: NSHostingView<PanelView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
