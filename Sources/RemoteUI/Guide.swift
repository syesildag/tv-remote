import AppKit
import WebKit

/// The user guide: a page inside the app, in the language of the app.
@MainActor
enum Guide {
    private static var window: NSWindow?

    static func show() {
        guard let page = Bundle.main.url(forResource: "Guide", withExtension: "html") else { return }
        let window = window ?? make()
        self.window = window
        (window.contentView as? WKWebView)?.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private static func make() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 720), styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = String(localized: "User guide")
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        let web = WKWebView()
        web.underPageBackgroundColor = NSColor(Palette.night)
        window.contentView = web
        window.center()
        return window
    }
}
