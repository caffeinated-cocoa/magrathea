import AppKit
import MagratheaKit
import MapKit
import SwiftUI

extension PhotoMap: NSViewRepresentable {
    func makeNSView(context: Context) -> MKMapView {
        let map = TrackingMap()
        AdventureRouteView.prepare()
        let coordinator = context.coordinator
        map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        // Neon needs the night.
        map.appearance = NSAppearance(named: .darkAqua)
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.open(on: Opening.region)
        map.delegate = coordinator
        map.onLayout = { [weak coordinator] in
            coordinator?.closeDot()
            coordinator?.adventureView?.needsDisplay = true
            coordinator?.overviewView?.mapMoved()
            coordinator?.photoLines?.place()
            coordinator?.scheduleSettle()
        }
        map.onPointer = { [weak coordinator] point in coordinator?.pointerMoved(to: point) }
        if let atmosphere = AtmosphereView(map: map) {
            // Directly above the map itself, below photos and controls.
            if let base = map.subviews.first { map.addSubview(atmosphere, positioned: .above, relativeTo: base) } else { map.addSubview(atmosphere) }
            coordinator.atmosphere = atmosphere
            atmosphere.onHandover = { [weak coordinator] in coordinator?.handOver() }
        }
        let overview = OverviewMapView(map: map)
        overview.onTags = { [weak coordinator] tags in
            // Not while SwiftUI is still updating the map.
            DispatchQueue.main.async { coordinator?.parent.onTags(tags) }
        }
        overview.heading = { [weak coordinator, weak map] in
            guard let map, map.bounds.width > 0, let goal = coordinator?.destination, goal.width > 0 else { return nil }
            return map.bounds.width / goal.width
        }
        overview.onHold = { [weak coordinator] points in coordinator?.atmosphere?.held = points }
        overview.onReach = { [weak coordinator] in coordinator?.reachedPlace() }
        map.addSubview(overview, positioned: .above, relativeTo: coordinator.atmosphere)
        coordinator.overviewView = overview
        let click = MapClick(target: coordinator, action: #selector(Coordinator.clicked(_:)))
        map.addGestureRecognizer(click)
        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        (map as? TrackingMap)?.apply(self, to: context.coordinator)
    }

    static func dismantleNSView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
        coordinator.stop()
    }
}

extension PhotoMap.Coordinator {
    /// How close thumbnails can come while you zoom, their size, and how far a photo can be from the one it's behind.
    nonisolated static let spacing = 114.0, card = 82.0, reach = 208.0

    static func curtain(over map: MKMapView, color: CGColor) -> NSView {
        let curtain = NSView(frame: map.bounds)
        curtain.wantsLayer = true
        curtain.layer?.backgroundColor = color
        curtain.autoresizingMask = [.width, .height]
        curtain.alphaValue = 0
        map.addSubview(curtain)
        return curtain
    }

    static func fade(_ curtain: NSView, to alpha: CGFloat, _ seconds: Double) {
        NSAnimationContext.runAnimationGroup({
            $0.duration = seconds
            $0.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            curtain.animator().alphaValue = alpha
        }, completionHandler: nil)
    }

    /// Zooms in on a place, beside its panel. If you're already close, only makes sure the panel doesn't cover it.
    func show(_ area: MKMapRect, clicked point: CGPoint, in map: MKMapView) {
        let insets = map.safeAreaInsets, covered = PlacePanel.width + 16
        let room = CGSize(width: map.bounds.width - insets.left - insets.right - covered, height: map.bounds.height - insets.top - insets.bottom)
        guard room.width > 100, room.height > 100 else { return }
        // Close enough for photos, but never closer than about a kilometer across.
        let least = 1_000 / MKMetersPerMapPointAtLatitude(MKMapPoint(x: area.midX, y: area.midY).coordinate.latitude) / min(room.width, room.height)
        let scale = max(least, area.width * 1.3 / room.width, area.height * 1.3 / room.height)
        if scale < 0.8 * map.drawnMapRect.width / max(1, map.bounds.width) {
            isGliding = true
            return map.setVisibleMapRect(MKMapRect(x: area.midX - (covered + room.width / 2) * scale, y: area.midY - room.height / 2 * scale,
                                                   width: (covered + room.width) * scale, height: room.height * scale), animated: true)
        }
        uncover(point, in: map)
    }

    /// Moves the map just enough to keep `point`, and some room beside it, out from under the panel.
    func uncover(_ point: CGPoint, by room: Double = 60, in map: MKMapView) {
        let insets = map.safeAreaInsets
        let hidden = insets.left + PlacePanel.width + room - point.x
        guard hidden > 0 else { return }
        var center = MKMapPoint(map.centerCoordinate)
        // Past the date line there's no such coordinate without wrapping around.
        center.x = wrappedX(center.x - hidden * map.drawnMapRect.width / max(1, map.bounds.width))
        isGliding = true
        map.setCenter(center.coordinate, animated: true)
    }

    func pointerMoved(to point: CGPoint?) {
        pointer = point
        refreshHover()
    }

    /// What a line or a count stands for. One trip opens, and several are listed.
    func pickOverview(at point: CGPoint, in map: MKMapView) {
        guard let hit = overviewView?.point(at: point) else { return }
        // On a trip's own journey, to the place.
        if parent.trip != nil {
            if let place = hit.at { parent.onStop(place) }
            return
        }
        if let city = hit.cities.first {
            return hit.cities.count == 1 ? parent.onLight(city) : parent.onCities(hit.cities)
        }
        if hit.trips.count == 1 { return parent.onTrip(hit.trips[0].id) }
        if !hit.trips.isEmpty { parent.onTrips(hit.trips.map(\.id), hit.place ?? OverviewMapView.title(of: hit.trips)) }
    }

    private func refreshOverview(under photo: Photo?) {
        // Not what's under the sidebar or a panel.
        let covered = map.map { $0.safeAreaInsets.left + (($0 as? TrackingMap)?.aside ?? 0) } ?? 0
        let at = moving || photo != nil ? nil : pointer.flatMap { $0.x < covered ? nil : $0 }
        // Pointing at a city's photo on a journey is pointing at the city.
        let hit = photo.flatMap(journeyPlace).map { overviewView?.point(at: $0) } ?? overviewView?.point(at: at)
        guard hit?.id != overviewHit else { return }
        if hit != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        overviewHit = hit?.id
        parent.onPoint(hit)
    }

    func refreshHover() {
        guard let map else { return }
        let photo = moving ? nil : pointer.flatMap { hit(at: $0, in: map) }
        if parent.earthMap != nil || showsJourney || overviewHit != nil { refreshOverview(under: photo) }
        let light = moving || isAdventure || photo != nil ? nil : pointer.flatMap {
            self.light(at: MKMapPoint(map.convert($0, toCoordinateFrom: map)), scale: map.bounds.width / map.drawnMapRect.width)
        }
        // A hand, so it's plain that a light can be clicked.
        if light != nil { NSCursor.pointingHand.set() }
        else if atmosphere?.hovering != nil { NSCursor.arrow.set() }
        let rect = map.drawnMapRect
        let glance = light.map { rect.point(of: $0.place, scale: map.bounds.width / rect.width) } ?? .zero
        // The light moves under a still pointer when the window is resized or the sidebar comes and goes.
        if light?.id != atmosphere?.hovering || glance != glancePosition {
            atmosphere?.hovering = light?.id
            glancePosition = glance
            parent.onGlance(light.map { ($0.id, $0.title) }, glance)
        }
        guard photo != hover else { return }
        if let old = hover.flatMap({ highlights[$0.id] }) { (map.view(for: old) as? PhotoView)?.lift(false) }
        if let new = photo.flatMap({ highlights[$0.id] }) { (map.view(for: new) as? PhotoView)?.lift(true) }
        hover = photo
        openDot(photo)
    }

    @objc func clicked(_ click: NSClickGestureRecognizer) {
        guard let map else { return }
        pick(at: click.location(in: map))
    }

    func origin(of photo: Photo) -> PhotoOrigin? {
        PhotoOrigin { [weak self, weak map] in
            if let card = self?.dotCard, card.photo == photo { return card.source }
            guard let map, let marker = self?.highlights[photo.id],
                  let view = map.view(for: marker), let window = view.window, !view.isHidden,
                  let image = PhotoLibrary.cachedImage(for: photo.id, pixels: 320) else { return nil }
            let frame = view.bounds.insetBy(dx: 14.5, dy: 14.5)
            guard view.visibleRect.contains(frame) else { return nil }
            return PhotoSource(windowNumber: window.windowNumber, frame: view.convert(frame, to: nil),
                               image: image, radius: 12.5)
        }
    }

    /// MapKit adds its photo layer late, and under the glow. Photos go on top.
    func keepGlowBelowPhotos(in map: MKMapView) {
        guard let photos = map.subviews.first(where: { $0.subviews.contains { $0 is MKAnnotationView } }) else { return }
        for layer in [atmosphere as NSView?, overviewView as NSView?, adventureView as NSView?, photoLines as NSView?].compactMap({ $0 }) {
            if let index = map.subviews.firstIndex(of: layer), let above = map.subviews.firstIndex(of: photos), index > above {
                map.addSubview(layer, positioned: .below, relativeTo: photos)
            }
        }
    }
}

final class TrackingMap: MKMapView {
    var onLayout: (() -> Void)?
    var onPointer: ((CGPoint?) -> Void)?
    private var tracking: NSTrackingArea?
    private var lastSize = CGSize.zero, lastInsets = NSEdgeInsets()
    /// Where to be, until the map has settled there.
    private var opening: MKCoordinateRegion?
    private var pending: PhotoMap?
    /// How much of the left a panel covers. Apple's logo and the Legal link have to stay in sight, so they move over.
    /// A wider safe area would move them too, but also everything that's fitted to it.
    var aside = 0.0 {
        didSet { if aside != oldValue { moveCredits() } }
    }
    private let credits = Credits()

    func apply(_ update: PhotoMap, to coordinator: PhotoMap.Coordinator) {
        if pending == nil, update.sidebar?.needsMove != true {
            coordinator.update(update, map: self)
            aside = update.aside
            return
        }
        let scheduled = pending != nil
        pending = update
        guard !scheduled else { return }
        // Moving the sidebar lays out the window, which SwiftUI can't take while it's updating this view.
        Task { [weak self, weak coordinator] in
            guard let self, let coordinator, let update = pending else { return }
            pending = nil
            update.sidebar?.settle()
            coordinator.update(update, map: self)
            aside = update.aside
        }
    }

    /// MapKit places them on every layout, and moving them there would only start another. It leaves what they're in alone.
    private func moveCredits() {
        let found = subviews.filter { ["MKAppleLogoLabel", "MKAttributionLabel"].contains(String(describing: type(of: $0))) }
        if let last = found.last {
            if credits.superview == nil {
                credits.frame = bounds
                credits.autoresizingMask = [.width, .height]
                addSubview(credits, positioned: .above, relativeTo: last)
            }
            for view in found { credits.addSubview(view) }
        }
        NSAnimationContext.runAnimationGroup {
            $0.duration = Platform.reduceMotion ? 0 : 0.3
            credits.animator().setFrameOrigin(CGPoint(x: aside, y: 0))
        }
    }

    /// Only the link in it takes clicks.
    private final class Credits: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            return hit === self ? nil : hit
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    /// Photos and landmarks would keep clicks to themselves, but the map decides what you clicked.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        var view = hit
        while let current = view, current !== self {
            if current is MKAnnotationView { return self }
            view = current.superview
        }
        return hit
    }

    /// For before there's a window. MapKit centers what it's asked for then on the whole map, sidebar and all, and leaves
    /// it there, so it's asked again once it knows what the sidebar covers.
    func open(on region: MKCoordinateRegion) {
        opening = region
        setRegion(region, animated: false)
    }

    func hasOpened() { opening = nil }

    override func layout() {
        super.layout()
        let insets = safeAreaInsets
        let covered = insets.left != lastInsets.left || insets.top != lastInsets.top
        guard lastSize != bounds.size || covered else { return }
        lastSize = bounds.size
        lastInsets = insets
        if opening != nil, !bounds.isEmpty {
            // Moving it lays out the window, which is what's happening now.
            Task { [weak self] in
                if let self, let opening = self.opening { self.setRegion(opening, animated: false) }
            }
        }
        onLayout?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onLayout?()
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) { onPointer?(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { onPointer?(nil) }
}

private final class MapClick: NSClickGestureRecognizer {
    override func canPrevent(_ preventedGestureRecognizer: NSGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: NSGestureRecognizer) -> Bool { false }
}

/// Eases in and out of place, and grows a little under the pointer.
final class PhotoView: MKAnnotationView {
    private var appeared = false, leaving = false
    private(set) var isShown = true
    private var badge: PhotoBadge?

    /// How many photos there are here. One needs no badge.
    func badge(_ count: Int) {
        guard count > 1 else {
            badge?.removeFromSuperview()
            badge = nil
            return
        }
        let badge = badge ?? PhotoBadge()
        if self.badge == nil {
            self.badge = badge
            addSubview(badge)
        }
        badge.count = count
        // Over the top right corner of the photo.
        let inset = PhotoBadge.inset
        badge.setFrameOrigin(CGPoint(x: bounds.maxX - badge.frame.width - inset, y: isFlipped ? inset : bounds.maxY - badge.frame.height - inset))
    }

    func show(_ shown: Bool) {
        guard !leaving, shown != isShown else { return }
        isShown = shown
        NSAnimationContext.runAnimationGroup { $0.duration = shown ? 0.2 : 0.14; animator().alphaValue = shown ? 1 : 0 }
    }

    /// Unlike thinning during zoom, a thumbnail ahead of the trace must disappear immediately. `show` brings it in.
    /// Only its opacity changes: MapKit decides for itself which annotation views are hidden.
    func waitForRoute() {
        isShown = false
        alphaValue = 0
    }

    func leave(_ done: @escaping @MainActor () -> Void) {
        leaving = true
        guard alphaValue > 0.02, window != nil else { return done() }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { spring(from: 1, to: 0.86) }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; animator().alphaValue = 0 }, completionHandler: { MainActor.assumeIsolated(done) })
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !appeared, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        appeared = true
        wantsLayer = true
        DispatchQueue.main.async { [weak self] in
            // One that slides in from past the edge is already there.
            guard let self, let window, convert(bounds, to: nil).intersects(CGRect(origin: .zero, size: window.frame.size)) else { return }
            spring(from: 0.8, to: 1)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = 0.16
            layer?.add(fade, forKey: "fade")
        }
    }

    func lift(_ up: Bool) { spring(from: up ? 1 : 1.08, to: up ? 1.08 : 1) }

    private func spring(from: CGFloat, to: CGFloat) {
        guard let layer else { return }
        // Grow from the middle whatever the layer's anchor.
        func scaled(_ s: CGFloat) -> CATransform3D {
            let x = bounds.width * (0.5 - layer.anchorPoint.x), y = bounds.height * (0.5 - layer.anchorPoint.y)
            return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), s, s, 1), -x, -y, 0)
        }
        let animation = CASpringAnimation(keyPath: "sublayerTransform")
        animation.fromValue = scaled(from)
        animation.toValue = scaled(to)
        animation.damping = 24
        animation.stiffness = 260
        animation.duration = animation.settlingDuration
        layer.masksToBounds = false
        layer.sublayerTransform = scaled(to)
        layer.add(animation, forKey: "spring")
    }
}

/// A count, like the ones on groups of photos in Maps.
final class PhotoBadge: NSView {
    nonisolated private static var font: NSFont { .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold) }
    /// From the top and side of the thumbnail's view, which has room around the photo for its shadow.
    nonisolated static let inset = 5.0

    nonisolated private static func label(_ count: Int) -> NSAttributedString {
        NSAttributedString(string: count.formatted(.number.notation(.compactName)),
                           attributes: [.font: font, .foregroundColor: NSColor.white])
    }

    nonisolated static func size(for count: Int) -> CGSize {
        CGSize(width: max(22, ceil(label(count).size().width) + 13), height: 22)
    }

    /// What a thumbnail and its badge cover, from the middle of the thumbnail, with y going up.
    nonisolated static func footprint(count: Int) -> CGRect {
        let card = PhotoMap.Coordinator.card, half = card / 2
        let photo = CGRect(x: -half, y: -half, width: card, height: card)
        guard count > 1 else { return photo }
        let size = size(for: count), edge = half + PhotoMarker.margin - inset
        return photo.union(CGRect(x: edge - size.width, y: edge - size.height, width: size.width, height: size.height))
    }
    private var label = NSAttributedString()

    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            label = Self.label(count)
            setFrameSize(Self.size(for: count))
            needsDisplay = true
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let inside = bounds.insetBy(dx: 1.75, dy: 1.75)
        NSColor.systemBlue.setFill()
        NSBezierPath(roundedRect: inside, xRadius: inside.height / 2, yRadius: inside.height / 2).fill()
        let size = label.size()
        label.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}
