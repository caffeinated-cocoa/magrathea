import MagratheaKit
import MapKit
import SwiftUI

extension PhotoMap: UIViewRepresentable {
    func makeUIView(context: Context) -> MKMapView {
        let map = PhoneMapView()
        let coordinator = context.coordinator
        map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        // Neon needs the night.
        map.overrideUserInterfaceStyle = .dark
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.showsCompass = false
        map.cover = context.environment.mapCover
        map.card = context.environment.mapCard
        map.setRegion(Self.framing(Opening.region), animated: false)
        map.delegate = coordinator
        map.onLayout = { [weak coordinator] in coordinator?.scheduleSettle() }
        NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.forgetMapCaches),
                                               name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
#if DEBUG
        TestMarks.start(on: map) { [weak coordinator] in coordinator?.parent.lights }
#endif
        if let atmosphere = AtmosphereView(map: map) {
            // Directly above the map itself, below photos and controls.
            if let base = map.subviews.first { map.insertSubview(atmosphere, aboveSubview: base) } else { map.addSubview(atmosphere) }
            coordinator.atmosphere = atmosphere
        }
        // A double tap zooms, so a single tap waits to be sure it's not the start of one.
        let double = UITapGestureRecognizer(target: map, action: #selector(PhoneMapView.moved(_:)))
        double.numberOfTapsRequired = 2
        double.cancelsTouchesInView = false
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.require(toFail: double)
        let pan = UIPanGestureRecognizer(target: map, action: #selector(PhoneMapView.moved(_:)))
        let pinch = UIPinchGestureRecognizer(target: map, action: #selector(PhoneMapView.moved(_:)))
        for recognizer in [double, tap, pan, pinch] {
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = coordinator
            map.addGestureRecognizer(recognizer)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let phone = map as? PhoneMapView
        // Going somewhere, so there's nothing to go back to.
        if let target, Self.lastFramed?.asked != target.id { phone?.moveOn() }
        phone?.place = context.environment.mapPlace
        // Before framing, so that going somewhere lands in the part you can see.
        phone?.cover = context.environment.mapCover
        phone?.card = context.environment.mapCard
        phone?.side = context.environment.mapSide
        context.coordinator.update(framed(in: map), map: map)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
        coordinator.stop()
    }
}

extension EnvironmentValues {
    /// How much of the bottom of the map is under the sheet.
    @Entry var mapCover: CGFloat = 0
    /// How much of the leading side is under the card, when it's open in landscape, and how much it would be.
    @Entry var mapSide: CGFloat = 0
    @Entry var mapCard: CGFloat = 0
    /// The spot that's open in the sheet, which stays in sight above it.
    @Entry var mapPlace: CLLocationCoordinate2D?
}

extension Atlas {
    /// As many of your cities as fit, with room at the sides for their dots and names.
    func openAll(_ cities: [City]) {
        // MapKit can't show half of the world across on a screen this tall, so ask for a bit less.
        if let everywhere = City.overview(of: cities, share: 0.8) { navigate(to: everywhere) }
    }
}

extension PhotoMap {
    private static var lastFramed: (asked: UUID, used: MapTarget)?

    /// The same place, framed for a tall, narrow screen.
    private func framed(in map: MKMapView) -> PhotoMap {
        if let target, Self.lastFramed?.asked != target.id {
            Self.lastFramed = (target.id, MapTarget(region: Self.framing(target.region)))
            // Somewhere new goes above the sheet, wherever that is now.
            (map as? PhoneMapView)?.fitSheet()
        }
        return PhotoMap(photos: photos, revision: revision, selection: selection, target: target == nil ? nil : Self.lastFramed?.used,
                        showPhotos: showPhotos, streetLayer: streetLayer, lights: lights, since: since, onPlace: onPlace,
                        onGroup: onGroup, onLight: onLight, onBounds: { [weak map] bounds, share in
                            // Slid up to stay in sight above the sheet, you're still looking at the same place.
                            if (map as? PhoneMapView)?.isLifted != true { onBounds(bounds, share) }
                        }, onPick: onPick, onGlance: onGlance, onFlight: onFlight)
    }

    /// All of San Francisco would leave most of a tall screen to fog, so go a little closer and lose some water
    /// at the sides. Other cities are framed around your photos, which shouldn't be cut off.
    /// Far away, the dots and their names need more room at the sides.
    static func framing(_ region: MKCoordinateRegion) -> MKCoordinateRegion {
        var region = region
        let whole = City.sanFrancisco
        if region.span.longitudeDelta > 1.5 {
            region.span.longitudeDelta = min(150, region.span.longitudeDelta * 1.2)
            region.span.latitudeDelta = min(region.span.latitudeDelta, region.span.longitudeDelta)
        } else if abs(region.center.longitude - whole.center.longitude) < 0.001, abs(region.span.longitudeDelta - whole.span.longitudeDelta) < 0.001 {
            region.span.longitudeDelta *= 0.9
            region.span.latitudeDelta *= 0.9
        }
        return region
    }
}

extension PhotoMap.Coordinator {
    /// How close thumbnails can come while you zoom, their size, and how far a photo can be from the one it's behind.
    nonisolated static let spacing = 96.0, card = 72.0, reach = 192.0

    static func curtain(over map: MKMapView, color: CGColor) -> UIView {
        let curtain = UIView(frame: map.bounds)
        curtain.backgroundColor = UIColor(cgColor: color)
        curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        curtain.isUserInteractionEnabled = false
        curtain.alpha = 0
        map.addSubview(curtain)
        return curtain
    }

    static func fade(_ curtain: UIView, to alpha: CGFloat, _ seconds: Double) {
        UIView.animate(withDuration: seconds, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) { curtain.alpha = alpha }
    }

    @objc func tapped(_ tap: UITapGestureRecognizer) {
        guard let map, tap.state == .ended else { return }
        pick(at: tap.location(in: map))
    }

    /// There's no pointer on iPhone. What VoiceOver can find on the map is kept up to date here instead.
    func refreshHover() {
        (map as? PhoneMapView)?.markCities(moving ? nil : parent.lights) { [weak self] in self?.parent.onLight($0) }
    }

    /// Zooms in on a place from far away, as on the Mac. Otherwise the sheet coming up takes care of keeping it in sight.
    func show(_ area: MKMapRect, clicked point: CGPoint, in map: MKMapView) {
        (map as? PhoneMapView)?.zoom(to: area)
    }

    func uncover(_ point: CGPoint, in map: MKMapView) {}

    /// Its thumbnail on the map, unless that's under the sheet.
    func origin(of photo: Photo) -> PhotoOrigin? {
        PhotoOrigin { [weak self, weak map] in
            guard let marker = self?.highlights[photo.id] else { return nil }
            return (map?.view(for: marker) as? PhotoView)?.source
        }
    }

    /// MapKit keeps photos in a container deep inside it. The glow goes under that.
    func keepGlowBelowPhotos(in map: MKMapView) {
        guard let atmosphere, let marker = highlights.values.lazy.compactMap({ map.view(for: $0) }).first else { return }
        var view: UIView = marker
        while let parent = view.superview, parent !== atmosphere.superview { view = parent }
        guard let glow = map.subviews.firstIndex(of: atmosphere), let above = map.subviews.firstIndex(of: view), glow > above else { return }
        map.insertSubview(atmosphere, belowSubview: view)
    }
}

extension PhotoMap.Coordinator: UIGestureRecognizerDelegate {
    /// The map keeps its own gestures. Ours only listen.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

private final class PhoneMapView: MKMapView {
    var onLayout: (() -> Void)?
    private var lastSize = CGSize.zero
    /// How much of the bottom is under the sheet, at rest or pulled halfway up. Pulling it up slides the map so what
    /// was in the middle stays in the middle of what you can see, without zooming, and pulling it down slides it back.
    var cover: CGFloat = 0 {
        didSet {
            guard cover != oldValue else { return }
            defer { setNeedsLayout() }
            guard cover > 0, margin > 0, window != nil else {
                lifted = nil
                return setMargin(cover)
            }
            // A zoom to a place has already allowed for the sheet coming up.
            if zoomed {
                zoomed = false
                return
            }
            let rise = (cover - oldValue) / 2
            if rise > 0 {
                if lifted == nil { lifted = centerCoordinate }
                slide(up: rise)
            } else if let center = lifted {
                lifted = nil
                setMargin(cover)
                setCenter(center, animated: !Platform.reduceMotion)
            } else {
                // Framed for the raised sheet, or moved since. Moved, it stays where you put it.
                setMargin(cover)
                if framed { slide(up: rise) }
                framed = false
            }
        }
    }

    /// How wide the card is in landscape, or nothing in portrait.
    var card: CGFloat = 0
    /// How much of the leading side is under it now. Opening it slides the map over, as the sheet slides it up.
    var side: CGFloat = 0 {
        didSet {
            guard side != oldValue else { return }
            setMargin(margin)
            // A zoom to a place has already allowed for the card, and turning the phone isn't opening it.
            if zoomed {
                zoomed = false
                return
            }
            guard window != nil, card > 0 else { return }
            var by = (side - oldValue) / 2
            if let place {
                let spot = convert(place, toPointTo: self)
                if bounds.contains(spot) { by = max(by, side + 40 - spot.x) }
            }
            var middle = convert(centerCoordinate, toPointTo: self)
            middle.x -= by
            setCenter(convert(middle, toCoordinateFrom: self), animated: !Platform.reduceMotion)
        }
    }

    /// The spot that's open in the sheet.
    var place: CLLocationCoordinate2D? {
        didSet {
            // Another spot, with the sheet already up.
            guard let place, place.latitude != oldValue?.latitude || place.longitude != oldValue?.longitude,
                  card == 0, cover > PhonePanel.cover(DynamicTypeSize(traitCollection.preferredContentSizeCategory) ?? .large), !zoomed else { return }
            if lifted == nil { lifted = centerCoordinate }
            slide(up: 0)
        }
    }

    /// Where the middle was before the map slid up to stay above the sheet. Nil once you've moved it.
    private var lifted: CLLocationCoordinate2D?
    /// Whether the map was last framed to be seen above the raised sheet.
    private var framed = false
    private var zoomed = false
    var isLifted: Bool { lifted != nil }

    /// Slides the map up this far, or down if negative. An open place is kept in the part you can see.
    private func slide(up rise: CGFloat) {
        var by = CGPoint(x: 0, y: rise)
        if let place {
            let spot = convert(place, toPointTo: self)
            if bounds.contains(spot) {
                let highest = super.safeAreaInsets.top + 50, lowest = bounds.height - cover - 40
                by.y = min(max(rise, spot.y - lowest), spot.y - highest)
                if spot.x < 40 || spot.x > bounds.width - 40 { by.x = spot.x - bounds.midX }
            }
        }
        guard by != .zero else { return }
        var middle = convert(centerCoordinate, toPointTo: self)
        middle.x += by.x
        middle.y += by.y
        setCenter(convert(middle, toCoordinateFrom: self), animated: !Platform.reduceMotion)
    }

    /// Far from a place you tapped, goes closer, above where the sheet is about to be.
    func zoom(to area: MKMapRect) {
        guard let window else { return }
        let sheet = card > 0 ? 0 : max(cover, PhonePanel.half(window.bounds.height))
        let room = bounds.inset(by: UIEdgeInsets(top: super.safeAreaInsets.top, left: card, bottom: sheet, right: 0))
        guard room.width > 100, room.height > 100 else { return }
        // Close enough for photos, but never closer than about a kilometer across.
        let meters = MKMetersPerMapPointAtLatitude(MKMapPoint(x: area.midX, y: area.midY).coordinate.latitude)
        let scale = max(1_000 / meters / min(room.width, room.height), area.width * 1.3 / room.width, area.height * 1.3 / room.height)
        guard scale < 0.8 * drawnMapRect.width / max(1, bounds.width) else { return }
        zoomed = card > 0 ? side < card : cover < sheet
        lifted = nil
        framed = card == 0
        setMargin(sheet)
        setVisibleMapRect(MKMapRect(x: area.midX - room.width / 2 * scale, y: area.midY - room.height / 2 * scale,
                                    width: room.width * scale, height: room.height * scale), animated: !Platform.reduceMotion)
    }

    /// What the map leaves out of what it says you're looking at, which decides the city.
    private var margin: CGFloat = 0, sideMargin: CGFloat = 0

    /// Changes the margin without moving what's on screen.
    private func setMargin(_ next: CGFloat) {
        guard margin != next || sideMargin != side else { return }
        let spot = CGPoint(x: bounds.midX, y: bounds.midY)
        let coordinate = bounds.isEmpty ? nil : convert(spot, toCoordinateFrom: self)
        margin = next
        sideMargin = side
        fitMargins()
        if let coordinate {
            layoutIfNeeded()
            let now = convert(coordinate, toPointTo: self)
            if hypot(now.x - spot.x, now.y - spot.y) > 1 {
                var middle = convert(centerCoordinate, toPointTo: self)
                middle.x += now.x - spot.x
                middle.y += now.y - spot.y
                setCenter(convert(middle, toCoordinateFrom: self), animated: false)
            }
        }
        setNeedsLayout()
        onLayout?()
    }

    func fitSheet() { setMargin(cover) }

    /// Going somewhere, so where the map was no longer matters.
    func moveOn() {
        lifted = nil
        framed = false
    }

    /// You're looking around in what you can see.
    @objc func moved(_ recognizer: UIGestureRecognizer) {
        guard recognizer.state == .began || recognizer is UITapGestureRecognizer else { return }
        moveOn()
        fitSheet()
    }

    /// The fog works out what's drawn from the safe area, so the sheet counts as part of it.
    override var safeAreaInsets: UIEdgeInsets {
        var insets = super.safeAreaInsets
        insets.bottom = max(insets.bottom, margin)
        insets.left = max(insets.left, sideMargin)
        return insets
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        fitMargins()
    }

    private func fitMargins() {
        insetsLayoutMarginsFromSafeArea = false
        layoutMargins = safeAreaInsets
    }

    /// Apple's logo and legal link stay above the sheet.
    private func liftAttribution() {
        for view in subviews {
            let name = String(describing: type(of: view))
            guard name.contains("Attribution") || name.contains("Logo") else { continue }
            view.transform = CGAffineTransform(translationX: 0, y: margin - cover)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        liftAttribution()
        guard lastSize != bounds.size else { return }
        lastSize = bounds.size
        onLayout?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onLayout?()
    }

    private var cityMarks: [CityMark] = []

    /// The neon over each city from far away is drawn, not made of views. So that VoiceOver can find one and open it,
    /// something invisible sits on each.
    func markCities(_ lights: NightLights?, open: @escaping (City) -> Void) {
        for mark in cityMarks { mark.removeFromSuperview() }
        cityMarks = []
        guard let lights, !bounds.isEmpty else { return }
        let scale = bounds.width / drawnMapRect.width
        for city in lights.cities {
            // The ones you could tap.
            let place = MKMapPoint(city.region.center)
            guard lights.city(at: place, scale: scale)?.city.id == city.id else { continue }
            let point = convert(place.coordinate, toPointTo: self)
            guard bounds.contains(point) else { continue }
            let mark = CityMark(frame: CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44))
            mark.isUserInteractionEnabled = false
            mark.isAccessibilityElement = true
            mark.accessibilityTraits = .button
            mark.accessibilityLabel = city.title
            mark.open = { open(city) }
            addSubview(mark)
            cityMarks.append(mark)
        }
    }
}

private final class CityMark: UIView {
    var open: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        open?()
        return true
    }
}

/// Eases in and out of place.
final class PhotoView: MKAnnotationView, Thumbnail {
    private var appeared = false, leaving = false
    private(set) var isShown = true
    private var badge: PhotoBadge?

    /// How many photos there are here. One needs no badge.
    func badge(_ count: Int) {
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "Photo"
        accessibilityLabel = (annotation as? PhotoMarker)?.photo.date.formatted(date: .long, time: .omitted)
        accessibilityValue = count > 1 ? "\(count.formatted()) photos" : nil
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
        badge.frame.origin = CGPoint(x: bounds.maxX - badge.frame.width - 5, y: 5)
    }

    func show(_ shown: Bool) {
        guard !leaving, shown != isShown else { return }
        isShown = shown
        UIView.animate(withDuration: shown ? 0.2 : 0.14) { self.alpha = shown ? 1 : 0 }
    }

    /// VoiceOver's double tap does what yours does.
    override func accessibilityActivate() -> Bool {
        guard let map = sequence(first: superview, next: { $0?.superview }).lazy.compactMap({ $0 as? MKMapView }).first,
              let coordinator = map.delegate as? PhotoMap.Coordinator else { return false }
        coordinator.pick(at: convert(CGPoint(x: bounds.midX, y: bounds.midY), to: map))
        return true
    }

    func leave(_ done: @escaping @MainActor () -> Void) {
        leaving = true
        guard alpha > 0.02, window != nil else { return done() }
        if !Platform.reduceMotion { spring(from: 1, to: 0.86) }
        UIView.animate(withDuration: 0.25) { self.alpha = 0 } completion: { _ in done() }
    }

    var shownPhoto: Photo.ID? { (annotation as? PhotoMarker)?.photo.id }
    var isAway = false { didSet { isHidden = isAway } }

    /// The picture inside the white rim, if it's clear of the sheet.
    var source: PhotoSource? {
        guard let window, alpha > 0.4, let shownPhoto, let image = PhotoLibrary.cachedImage(for: shownPhoto, pixels: 320),
              let map = sequence(first: superview, next: { $0?.superview }).lazy.compactMap({ $0 as? PhoneMapView }).first else { return nil }
        let frame = convert(bounds.insetBy(dx: 14.5, dy: 14.5), to: window)
        guard frame.minY > 0, frame.maxY < window.bounds.height - map.cover else { return nil }
        return PhotoSource(windowNumber: 0, frame: frame, image: image, radius: 12.5, rim: 2.5, thumbnail: self)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { Thumbnails.add(self) }
        guard window != nil, !appeared, !Platform.reduceMotion else { return }
        appeared = true
        DispatchQueue.main.async { [weak self] in
            self?.spring(from: 0.8, to: 1)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = 0.16
            self?.layer.add(fade, forKey: "fade")
        }
    }

    private func spring(from: CGFloat, to: CGFloat) {
        func scaled(_ s: CGFloat) -> CATransform3D { CATransform3DMakeScale(s, s, 1) }
        let animation = CASpringAnimation(keyPath: "sublayerTransform")
        animation.fromValue = scaled(from)
        animation.toValue = scaled(to)
        animation.damping = 24
        animation.stiffness = 260
        animation.duration = animation.settlingDuration
        layer.sublayerTransform = scaled(to)
        layer.add(animation, forKey: "spring")
    }
}

/// A count, like the ones on groups of photos in Maps.
private final class PhotoBadge: UIView {
    private static let font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
    private var label = NSAttributedString()

    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            label = NSAttributedString(string: count.formatted(.number.notation(.compactName)),
                                       attributes: [.font: Self.font, .foregroundColor: UIColor.white])
            frame.size = CGSize(width: max(22, ceil(label.size().width) + 13), height: 22)
            setNeedsDisplay()
        }
    }

    init() {
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        UIColor.white.setFill()
        UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2).fill()
        let inside = bounds.insetBy(dx: 1.75, dy: 1.75)
        UIColor.systemBlue.setFill()
        UIBezierPath(roundedRect: inside, cornerRadius: inside.height / 2).fill()
        let size = label.size()
        label.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}
