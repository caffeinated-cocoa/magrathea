import AppKit
import PhotosUI
import SwiftUI

/// Behind the photo. It has the keyboard while a photo's open, and watches the keys, the pointer and scrolling.
struct ViewerEvents: NSViewRepresentable {
    let isOpen: Bool
    let key: (NSEvent) -> Bool
    /// Whether the pointer moved over the photo, or somewhere else in the window.
    let moved: (Bool) -> Void
    let wheel: (NSEvent) -> Bool

    func makeNSView(context: Context) -> EventView { EventView() }

    func updateNSView(_ view: EventView, context: Context) {
        view.key = key
        view.moved = moved
        view.wheel = wheel
        view.isOpen = isOpen
    }

    final class EventView: NSView {
        var key: ((NSEvent) -> Bool)?
        var moved: ((Bool) -> Void)?
        var wheel: ((NSEvent) -> Bool)?
        private var monitor: Any?
        /// Who had the keyboard before.
        private weak var last: NSResponder?

        var isOpen = false {
            didSet {
                guard isOpen != oldValue else { return }
                if isOpen { takeKeyboard() } else { giveBack() }
            }
        }

        override var acceptsFirstResponder: Bool { isOpen }
        /// Not somewhere to Tab to, and nothing to put a ring around.
        override var canBecomeKeyView: Bool { false }
        override var focusRingType: NSFocusRingType { get { .none } set {} }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func takeKeyboard() {
            // After whatever opened the photo has finished with it.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isOpen, let window = self.window, window.firstResponder !== self else { return }
                let current = window.firstResponder
                self.last = (current as? EventView)?.last ?? current
                window.makeFirstResponder(self)
            }
        }

        private func giveBack() {
            // Unless you've taken it somewhere else since.
            guard let window, window.firstResponder === self || window.firstResponder === window else { return }
            // Never back to text, which would look like you're about to search.
            let view = last as? NSView
            window.makeFirstResponder(view?.window === window && !(view is NSText) ? view : nil)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            if isOpen { takeKeyboard() }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .scrollWheel]) { [weak self] event in
                guard let self, event.window === self.window, self.window?.attachedSheet == nil else { return event }
                let inside = self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                switch event.type {
                // The sidebar beside the photo scrolls as ever.
                case .scrollWheel: if inside, self.wheel?(event) == true { return nil }
                case .keyDown: if self.key?(event) == true { return nil }
                case .mouseMoved: self.moved?(inside)
                default: break
                }
                return event
            }
        }
    }
}

struct ViewerPicture: NSViewRepresentable {
    let image: NSImage?
    let live: PHLivePhoto?
    let active: Bool
    let label: String
    let anchor: ViewerAnchor?
    let onMenu: () -> NSMenu
    let onDrag: (CGSize) -> Void
    let onFinish: (CGSize, CGSize) -> Void
    let onClose: () -> Void

    func makeNSView(context: Context) -> PhotoScrollView { PhotoScrollView() }

    func updateNSView(_ view: PhotoScrollView, context: Context) {
        anchor?.view = view
        view.onMenu = onMenu
        view.onDrag = onDrag
        view.onFinish = onFinish
        view.onClose = onClose
        view.setActive(active)
        view.show(live)
        if view.picture.image !== image { view.picture.image = image }
        view.picture.setAccessibilityLabel(label)
    }
}

/// Let AppKit handle magnification and panning. At fit size, scroll gestures page the browser.
final class PhotoScrollView: NSScrollView {
    let picture = NSImageView()
    private var liveView: PHLivePhotoView?
    private var badge: NSView?
    var onMenu: (() -> NSMenu)?
    var onDrag: ((CGSize) -> Void)?
    var onFinish: ((CGSize, CGSize) -> Void)?
    var onClose: (() -> Void)?
    private var active = false
    private var axis: NSLayoutConstraint.Orientation?
    private var movement = CGSize.zero
    private var velocity: CGFloat = 0
    private var time: TimeInterval = 0
    private var pinch: CGFloat = 0
    private var tracksPage = false
    private var lastDragPoint: CGPoint?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = 8
        automaticallyAdjustsContentInsets = false
        picture.imageScaling = .scaleProportionallyUpOrDown
        // Only the page in front animates. It's on by default.
        picture.animates = false
        picture.setAccessibilityRole(.image)
        documentView = picture

        let double = NSClickGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        double.numberOfClicksRequired = 2
        addGestureRecognizer(double)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ live: PHLivePhoto?) {
        guard liveView?.livePhoto !== live else { return }
        liveView?.stopPlayback()
        liveView?.removeFromSuperview()
        liveView = nil
        badge?.removeFromSuperview()
        badge = nil
        guard let live else { return }
        // PhotosUI owns the badge and playback. Keep it inside the same zoomable document as the still.
        let view = PHLivePhotoView(frame: picture.bounds)
        view.autoresizingMask = [.width, .height]
        view.livePhoto = live
        picture.addSubview(view)
        liveView = view
        needsLayout = true
    }

    /// PhotosUI offers its badge for use outside a scroll view, so zooming doesn't blow it up.
    private func placeBadge() {
        guard let live = liveView?.livePhoto, let badge = badge ?? liveView?.livePhotoBadgeView,
              live.size.width > 0, live.size.height > 0 else { return }
        if badge.superview !== self {
            // It's only as wide as its word once PhotosUI has laid it out.
            liveView?.layoutSubtreeIfNeeded()
            addSubview(badge)
            self.badge = badge
        }
        let scale = min(bounds.width / live.size.width, bounds.height / live.size.height)
        let width = live.size.width * scale, height = live.size.height * scale
        // The top leading corner of the picture, as in Photos.
        badge.setFrameOrigin(CGPoint(x: (bounds.width - width) / 2 + 10, y: (bounds.height - height) / 2 + 10))
        updateBadge()
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        updateBadge()
    }

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        picture.animates = active
        if !active {
            magnification = 1
            tracksPage = false
        }
    }

    override func layout() {
        super.layout()
        if picture.frame.size != bounds.size { picture.setFrameSize(bounds.size) }
        placeBadge()
    }

    override func menu(for event: NSEvent) -> NSMenu? { active ? onMenu?() : nil }

    @objc private func toggleZoom(_ click: NSClickGestureRecognizer) {
        setZoom(center: click.location(in: picture))
    }

    override func smartMagnify(with event: NSEvent) {
        setZoom(center: picture.convert(event.locationInWindow, from: nil))
    }

    private func setZoom(center: CGPoint) {
        let target: CGFloat = magnification > 1.01 ? 1 : 2.5
        zoom(to: target, center: center)
    }

    func zoomKey(_ key: String?) -> Bool {
        let target: CGFloat
        switch key {
        case "+", "=": target = magnification * 1.5
        case "-": target = magnification / 1.5
        case "0": target = 1
        default: return false
        }
        let visible = picture.visibleRect
        zoom(to: min(maxMagnification, max(minMagnification, target)), center: CGPoint(x: visible.midX, y: visible.midY))
        return true
    }

    private func zoom(to target: CGFloat, center: CGPoint) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            setMagnification(target, centeredAt: center)
        } else {
            // The last scroll report can come before the new size does, so look again once it's there.
            NSAnimationContext.runAnimationGroup { _ in
                animator().setMagnification(target, centeredAt: center)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.updateBadge() }
            }
        }
        if target > 1.01 { badge?.isHidden = true }
    }

    private func updateBadge() { badge?.isHidden = magnification > 1.01 }

    override func magnify(with event: NSEvent) {
        if event.phase == .began { pinch = 0 }
        if magnification <= 1.01 { pinch = min(0, pinch + event.magnification) }
        else { pinch = 0 }
        super.magnify(with: event)
        if pinch < -0.18 {
            pinch = 0
            onClose?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if magnification > 1.01 { lastDragPoint = event.locationInWindow }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let previous = lastDragPoint, magnification > 1.01 else { return super.mouseDragged(with: event) }
        let point = event.locationInWindow
        var origin = contentView.bounds.origin
        origin.x -= (point.x - previous.x) / magnification
        origin.y -= (point.y - previous.y) / magnification * (contentView.isFlipped ? -1 : 1)
        contentView.scroll(to: origin)
        reflectScrolledClipView(contentView)
        lastDragPoint = point
    }

    override func mouseUp(with event: NSEvent) {
        lastDragPoint = nil
        super.mouseUp(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard active else { return }
        if magnification > 1.01 { return super.scrollWheel(with: event) }
        guard event.momentumPhase.isEmpty else { return }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if event.phase.isEmpty {
            if abs(dx) > abs(dy) {
                let delta = CGSize(width: dx < 0 ? -210 : 210, height: 0)
                onFinish?(delta, delta)
            }
            return
        }
        if event.phase == .began || (!tracksPage && event.phase == .changed) {
            axis = nil
            movement = .zero
            velocity = 0
            time = event.timestamp - 1 / 60
            tracksPage = true
        }
        guard tracksPage else { return }
        if event.phase == .ended || event.phase == .cancelled {
            tracksPage = false
            let coast = event.timestamp - time < 0.10 ? velocity * 0.14 : 0
            let delta = event.phase == .cancelled ? .zero : movement
            let projected = CGSize(width: delta.width + (axis == .horizontal ? coast : 0),
                                   height: delta.height + (axis == .vertical ? coast : 0))
            onFinish?(delta, projected)
            return
        }
        if axis == nil, max(abs(dx), abs(dy)) > 2 { axis = abs(dx) >= abs(dy) ? .horizontal : .vertical }
        guard let axis else { return }
        let amount = axis == .horizontal ? dx : dy
        velocity = 0.55 * velocity + 0.45 * amount / max(1 / 120, event.timestamp - time)
        time = event.timestamp
        if axis == .horizontal { movement.width += dx }
        else { movement.height = max(0, movement.height + dy) }
        onDrag?(movement)
    }
}
