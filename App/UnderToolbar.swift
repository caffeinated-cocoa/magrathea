#if os(macOS)
import AppKit
import SwiftUI

/// The window's toolbar lies over the top of the map and takes the clicks there, even where it's empty. Behind a button,
/// this passes on the ones meant for it.
struct UnderToolbar: NSViewRepresentable {
    /// Not while a photo's open. The toolbar has buttons of its own then.
    let isOn: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> Host { Host() }
    /// Nor in a panel that another has opened over, whose own buttons are in the same place.
    func updateNSView(_ host: Host, context: Context) { host.action = isOn && context.environment.isEnabled ? action : nil }

    final class Host: NSView {
        var action: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                self?.takes(event) == true ? nil : event
            }
        }

        private func takes(_ event: NSEvent) -> Bool {
            // In full screen, the toolbar is a window of its own.
            guard let action, let window, window.attachedSheet == nil, let source = event.window,
                  source === window || source.className == "NSToolbarFullScreenWindow" else { return false }
            let point = window.convertPoint(fromScreen: source.convertPoint(toScreen: event.locationInWindow))
            // Below the toolbar, the button gets its own clicks.
            // A hidden sidebar's buttons are still in the window.
            guard source !== window || point.y > window.contentLayoutRect.maxY,
                  !isHiddenOrHasHiddenAncestor, bounds.contains(convert(point, from: nil)) else { return false }
            action()
            return true
        }
    }
}
#endif
