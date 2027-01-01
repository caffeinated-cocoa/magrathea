import AppKit
import SwiftUI

/// In full screen, macOS brings the window's buttons down with the menu bar, on a gray strip that covers the map.
/// This keeps the buttons and leaves out the gray. It also makes Esc close whatever is open, then leave full screen.
struct FullScreen: NSViewRepresentable {
    /// Closes the front-most thing on the map. False if there was nothing to close.
    let close: () -> Bool

    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ host: Host, context: Context) { host.close = close }

    final class Host: NSView {
        var close: () -> Bool = { false }
        private var monitor: Any?
        private var observers: [NSObjectProtocol] = []
        /// The gray parts, while they're hidden.
        private var covered: [NSView] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handles(event) == true ? nil : event
            }
            let center = NotificationCenter.default
            observers = [
                // A window saved before the minimum grew opens at the minimum, from the same left edge, so it can hang
                // off the screen. Slide it back. Not while someone's resizing it.
                center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak window] _ in
                    MainActor.assumeIsolated {
                        guard let window, !window.inLiveResize, !window.styleMask.contains(.fullScreen), window.frame.width <= window.minSize.width,
                              let screen = window.screen?.visibleFrame, window.frame.maxX > screen.maxX else { return }
                        window.setFrameOrigin(NSPoint(x: max(screen.minX, screen.maxX - window.frame.width), y: window.frame.minY))
                    }
                },
                center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.clear() }
                },
                // The strip is a window of its own, with a new background each time the sidebar opens or closes.
                center.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.clear() }
                },
                center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.covered.forEach { $0.isHidden = false }
                        self?.covered = []
                    }
                }
            ]
        }

        /// What holds the window's buttons, wherever they are.
        private var buttons: NSView? { window?.standardWindowButton(.closeButton)?.superview }

        private func clear() {
            guard let window, window.styleMask.contains(.fullScreen), let buttons, buttons.window !== window else { return }
            for view in buttons.subviews where !view.isHidden && view.className == "NSTitlebarBackgroundView" {
                view.isHidden = true
                covered.append(view)
            }
        }

        private func handles(_ event: NSEvent) -> Bool {
            guard event.keyCode == 53, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  let window, window.attachedSheet == nil,
                  event.window === window || event.window === buttons?.window else { return false }
            // While you're typing, it clears the text.
            if let text = window.firstResponder as? NSText, !text.string.isEmpty { return false }
            if close() { return true }
            // With nothing of ours to close, the key is someone else's, like an empty search field.
            guard window.styleMask.contains(.fullScreen) else { return false }
            window.toggleFullScreen(nil)
            return true
        }
    }
}
