#if os(macOS)
import AppKit
import SwiftUI

/// A click anywhere else takes you out of the search field. The map and most of what's on it don't take focus of their
/// own, so typing would otherwise go on there. While you type, Up and Down go to the results, and Return opens what's
/// highlighted, or the first result.
struct SearchFocus: NSViewRepresentable {
    /// One step through the results: -1 up, 1 down. False if there are none, and the key goes to the field.
    let move: (Int) -> Bool
    /// Return, with something typed: opens the highlighted result, or the first one.
    let submit: () -> Void

    func makeNSView(context: Context) -> NSView { Host() }
    func updateNSView(_ view: NSView, context: Context) {
        guard let host = view as? Host else { return }
        host.move = move
        host.submit = submit
    }

    private final class Host: NSView {
        var move: (Int) -> Bool = { _ in false }
        var submit: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                if event.type == .keyDown { return self?.key(event) == true ? nil : event }
                self?.leave(for: event)
                return event
            }
        }

        private func leave(for event: NSEvent) {
            guard let window, event.window === window, let editor = window.firstResponder as? NSText,
                  let field = editor.delegate as? NSSearchField, let frame = window.contentView?.superview else { return }
            if frame.hitTest(event.locationInWindow)?.isDescendant(of: field) != true { window.makeFirstResponder(nil) }
        }

        /// Up, Down, Return or keypad Enter in the field, with something typed, no modifiers, and no text still being
        /// composed. Returns true when the key was taken, so the field never sees it.
        private func key(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, let editor = window.firstResponder as? NSTextView,
                  editor.delegate is NSSearchField, !editor.hasMarkedText(), !editor.string.isEmpty,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad]).isEmpty
            else { return false }
            switch event.keyCode {
            case 125: return move(1)
            case 126: return move(-1)
            case 36, 76:
                submit()
                return true
            default: return false
            }
        }
    }
}
#endif
