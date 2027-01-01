#if os(macOS)
import MagratheaKit
import MapKit

/// Where a day's thumbnails go: around its route, never on it or on each other, each as near as it can be to where its
/// photos were taken. Like the groups themselves, it's worked out from the photos and the zoom, never from what was on
/// screen before.
enum AdventurePhotos {
    /// The size of a thumbnail, and how far a photo can be from the middle of its group, in points.
    static let card = 64.0, reach = 22.0
    /// Between thumbnails, and between one and the route's light.
    static let gap = 8.0
    private static let neighborhood = 68.0, dotSpacing = 14.0
    /// How far a thumbnail can be from its photos, in points.
    private static let farthest = 130.0

    static func make(_ shots: PhotoClusters.Shots, level: Int, route: AdventureRoute?) -> [PhotoClusters.Cluster] {
        let clusters = PhotoClusters.make(shots, reach: PhotoClusters.reach(level: level, points: reach), since: nil)
        // Zoomed out as far as this level goes, where there's the least room.
        let scale = pow(2, Double(level) / 4)
        guard let route else { return clusters }
        return place(clusters, beside: route.line(scale: scale), drawings: route.drawings, finest: route.finest, scale: scale,
                     photoPlaces: route.photoPlaces)
    }

    private struct Cell: Hashable { let x, y: Int }

    /// `scale` is in map units per point. `drawings` are the same line at other zooms, the closest at `finest`, for where
    /// on it each one is.
    static func place(_ clusters: [PhotoClusters.Cluster], beside line: [MKMapPoint], drawings: [[MKMapPoint]] = [],
                      finest: Double = RouteShape.closest, scale: Double, photoPlaces: [Photo.ID: Double] = [:]) -> [PhotoClusters.Cluster] {
        guard let start = line.first, scale > 0 else { return clusters }
        let world = MKMapSize.world.width
        func local(_ point: MKMapPoint) -> SIMD2<Double> {
            SIMD2(remainder(point.x - start.x, world), point.y - start.y) / scale
        }

        // The route as dots a few points apart, by square, so only the ones near a thumbnail are looked at.
        let square = 24.0
        func cell(_ p: SIMD2<Double>) -> Cell { Cell(x: Int((p.x / square).rounded(.down)), y: Int((p.y / square).rounded(.down))) }
        var dots: [Cell: [SIMD2<Double>]] = [:]
        // The line can carry on past the date line, so it isn't wrapped around.
        let path = line.map { SIMD2($0.x - start.x, $0.y - start.y) / scale }
        var last = path[0], middle = SIMD2<Double>.zero, count = 0.0
        func mark(_ p: SIMD2<Double>) {
            dots[cell(p), default: []].append(p)
            middle += p
            count += 1
        }
        mark(last)
        for next in path.dropFirst() {
            let away = next - last, length = (away * away).sum().squareRoot()
            guard length >= 4 else { continue }
            let steps = Int((length / 6).rounded(.up))
            for step in 1...steps { mark(last + away * Double(step) / Double(steps)) }
            last = next
        }
        // Start and end have markers, a little bigger than the line.
        let ends = [path[0], path[path.count - 1]]
        middle /= count

        let half = card / 2
        func isClear(of p: SIMD2<Double>) -> Bool {
            for end in ends where abs(end.x - p.x) < half + gap + 8 && abs(end.y - p.y) < half + gap + 8 { return false }
            let low = cell(p - (half + gap)), high = cell(p + (half + gap))
            for x in low.x...high.x {
                for y in low.y...high.y {
                    for dot in dots[Cell(x: x, y: y)] ?? [] where abs(dot.x - p.x) < half + gap && abs(dot.y - p.y) < half + gap { return false }
                }
            }
            return true
        }

        let pitch = card + gap
        func slot(_ p: SIMD2<Double>) -> Cell { Cell(x: Int((p.x / pitch).rounded(.down)), y: Int((p.y / pitch).rounded(.down))) }
        var taken: [Cell: [SIMD2<Double>]] = [:]
        func hasRoom(at p: SIMD2<Double>) -> Bool {
            let here = slot(p)
            for x in here.x - 1...here.x + 1 {
                for y in here.y - 1...here.y + 1 {
                    for other in taken[Cell(x: x, y: y)] ?? [] where abs(other.x - p.x) < pitch && abs(other.y - p.y) < pitch { return false }
                }
            }
            return true
        }

        var placed: [PhotoClusters.Cluster] = [], left: [(PhotoClusters.Cluster, Double)] = []
        var featured: [Cell: [SIMD2<Double>]] = [:]
        // The best photos choose first.
        for cluster in clusters.sorted(by: { $0.rank < $1.rank }) {
            let anchor = local(cluster.center)
            let here = slot(anchor)
            let crowded = (here.x - 1...here.x + 1).contains { x in
                (here.y - 1...here.y + 1).contains { y in
                    (featured[Cell(x: x, y: y)] ?? []).contains { ((anchor - $0) * (anchor - $0)).sum() < neighborhood * neighborhood }
                }
            }
            var item = cluster
            let at = photoPlaces[cluster.cover.id] ?? closest(to: anchor)
            item.routePlace = at
            (item.spots, item.finest) = (drawings.map { Self.point(on: $0, at: at) }, finest)
            if crowded { left.append((item, at)); continue }
            var outward = anchor - middle
            let length = (outward * outward).sum().squareRoot()
            outward = length > 1 ? outward / length : SIMD2(0, -1)
            var spot: SIMD2<Double>?
            // Rings around where it was taken. On the closest one with any room, the side that faces away from the rest.
            for ring in stride(from: 0, through: farthest, by: 7) where spot == nil {
                var best = -Double.infinity
                for turn in 0..<(ring == 0 ? 1 : 32) {
                    let angle = Double(turn) * .pi / 16, way = SIMD2(cos(angle), sin(angle)), p = anchor + way * ring
                    let facing = (way * outward).sum()
                    if facing > best, isClear(of: p), hasRoom(at: p) { (spot, best) = (p, facing) }
                }
            }
            guard let spot else { left.append((item, at)); continue }
            taken[slot(spot), default: []].append(spot)
            featured[here, default: []].append(anchor)
            let center = MKMapPoint(x: wrappedX(start.x + spot.x * scale), y: start.y + spot.y * scale)
            placed.append(.init(cover: item.cover, second: item.second, center: center, photos: item.photos,
                                radius: item.radius, rank: item.rank, spots: item.spots, finest: finest, routePlace: item.routePlace))
        }
        // Keep dots far enough apart to click. Several shots at the same spot share one dot.
        var stops: [Cell: [Int]] = [:]
        let firstClear = clearance(from: 0, step: 1), lastClear = clearance(from: path.count - 1, step: -1)
        func stopCell(_ p: SIMD2<Double>) -> Cell {
            Cell(x: Int((p.x / dotSpacing).rounded(.down)), y: Int((p.y / dotSpacing).rounded(.down)))
        }
        for (item, anchor) in left {
            // The start and end markers sit above the dots. Leave enough route showing beside them to click.
            let at = firstClear < lastClear ? min(lastClear, max(firstClear, anchor)) : anchor
            let point = Self.point(on: line, at: at)
            let p = local(point), here = stopCell(p)
            var nearest: Int?, best = dotSpacing * dotSpacing
            for x in here.x - 1...here.x + 1 {
                for y in here.y - 1...here.y + 1 {
                    for i in stops[Cell(x: x, y: y)] ?? [] {
                        let off = local(placed[i].center) - p, distance = (off * off).sum()
                        if distance < best { (nearest, best) = (i, distance) }
                    }
                }
            }
            if let nearest {
                let old = placed[nearest]
                placed[nearest] = .init(cover: old.cover, second: old.second, center: old.center, photos: old.photos + item.photos,
                                        radius: old.radius, rank: old.rank, spots: old.spots, finest: finest, isRouteDot: true, routePlace: old.routePlace)
            } else {
                var wrapped = point
                wrapped.x = wrappedX(wrapped.x)
                stops[here, default: []].append(placed.count)
                let spots = drawings.map { Self.point(on: $0, at: at) }
                placed.append(.init(cover: item.cover, second: item.second, center: wrapped, photos: item.photos, radius: item.radius,
                                    rank: item.rank, spots: spots.isEmpty ? [point] : spots, finest: finest,
                                    isRouteDot: true, routePlace: at))
            }
        }
        return placed

        func closest(to p: SIMD2<Double>) -> Double {
            var best = Double.infinity, piece = 0, part = 0.0
            for (i, (a, b)) in zip(path, path.dropFirst()).enumerated() {
                let way = b - a, length = (way * way).sum()
                let t = length > 0 ? min(1, max(0, ((p - a) * way).sum() / length)) : 0
                let off = a + way * t - p, away = (off * off).sum()
                if away < best { (best, piece, part) = (away, i, t) }
            }
            return Double(piece) + part
        }

        func clearance(from end: Int, step: Int) -> Double {
            let space = RouteEnd.size / 2 + 6
            var distance = 0.0
            for i in stride(from: end, to: path.count - 1 - end, by: step) {
                let edge = path[i + step] - path[i], length = (edge * edge).sum().squareRoot()
                if distance + length >= space { return Double(i) + Double(step) * (space - distance) / length }
                distance += length
            }
            return Double(path.count - 1 - end)
        }
    }

    private static func point(on line: [MKMapPoint], at place: Double) -> MKMapPoint {
        let index = max(0, min(line.count - 1, Int(place))), part = min(1, max(0, place - Double(index)))
        let a = line[index], b = line[min(index + 1, line.count - 1)]
        return MKMapPoint(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part)
    }
}

extension AdventureRoute {
    /// The line at every zoom, closest first, each with the same number of places.
    var drawings: [[MKMapPoint]] {
        guard levels > 0 else { return [] }
        let count = places.count / levels
        return (0..<levels).map { level in
            places[count * level..<count * (level + 1)].map { MKMapPoint(x: origin.x + Double($0.at.x), y: origin.y + Double($0.at.y)) }
        }
    }
}

/// A thin line from each of a day's thumbnails to where on the route it was taken. They're all under the thumbnails and
/// the markers at the ends, so none crosses a photo.
final class PhotoLines: NSView {
    private struct Line {
        let layer = CAShapeLayer()
        var shown = false, leaving = false
    }
    private weak var map: MKMapView?
    private var lines: [PhotoMarker: Line] = [:]
    private let dotLayer = CAShapeLayer()
    private var stops: [PhotoClusters.Cluster] = []
    private var drawnStops: [(spot: CGPoint, stop: PhotoClusters.Cluster)] = []
    private var revealedThrough: Double?
    private static let width = 2.2, dot = 8.0

    init(map: MKMapView) {
        self.map = map
        super.init(frame: map.bounds)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
        dotLayer.fillColor = CGColor(srgbRed: 0.97, green: 1, blue: 0.91, alpha: 1)
        dotLayer.strokeColor = CGColor(srgbRed: 0.18, green: 0.37, blue: 0.12, alpha: 1)
        dotLayer.lineWidth = 1.5
        layer?.addSublayer(dotLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func showStops(_ stops: [PhotoClusters.Cluster]) {
        self.stops = stops
        place()
    }

    @discardableResult func revealStops(through head: Double?) -> Bool {
        let previous = revealedThrough
        revealedThrough = head
        let changed = stops.contains {
            AdventureTrace.reached($0.routePlace, through: head) != AdventureTrace.reached($0.routePlace, through: previous)
        }
        if changed { place() }
        return changed
    }

    func clear() {
        for line in lines.values { line.layer.removeFromSuperlayer() }
        lines.removeAll()
        showStops([])
    }

    /// The dot at a point in the map.
    func photo(at point: CGPoint) -> Photo? {
        guard let map else { return nil }
        let here = convert(point, from: map)
        var best = 9.0, hit: Photo?
        for (spot, stop) in drawnStops {
            let distance = hypot(here.x - spot.x, here.y - spot.y)
            if distance < best { (best, hit) = (distance, stop.cover) }
        }
        return hit
    }

    /// The dot a photo has, and where it is in this view.
    func dot(of photo: Photo) -> (spot: CGPoint, stop: PhotoClusters.Cluster)? { drawnStops.first { $0.stop.cover == photo } }
    var dots: [CGPoint] { drawnStops.map(\.spot) }

    /// A line for each of these and no others. They come and go with their thumbnails.
    func show(_ markers: [PhotoMarker], shown: (PhotoMarker) -> Bool) {
        for marker in markers where lines[marker] == nil {
            let line = Line()
            Self.style(line.layer)
            line.layer.opacity = 0
            layer?.insertSublayer(line.layer, below: dotLayer)
            lines[marker] = line
        }
        place()
        let kept = Set(markers)
        for (marker, line) in lines where !line.leaving {
            let reached = AdventureTrace.reached(marker.routePlace, through: revealedThrough)
            let stays = kept.contains(marker), visible = stays && reached && shown(marker)
            lines[marker]!.leaving = !stays
            lines[marker]!.shown = visible
            guard visible != line.shown || !stays else { continue }
            CATransaction.begin()
            if !reached { CATransaction.setDisableActions(true) }
            CATransaction.setAnimationDuration(visible ? 0.2 : stays ? 0.14 : 0.25)
            if !stays {
                CATransaction.setCompletionBlock { [weak self] in
                    MainActor.assumeIsolated { self?.lines.removeValue(forKey: marker)?.layer.removeFromSuperlayer() }
                }
            }
            line.layer.opacity = visible ? 1 : 0
            CATransaction.commit()
        }
    }

    /// Follows the map.
    func place() {
        guard let map, bounds.width > 0, !lines.isEmpty || !stops.isEmpty || !drawnStops.isEmpty else { return }
        let rect = map.drawnMapRect, scale = bounds.width / rect.width
        guard scale.isFinite, scale > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (marker, line) in lines {
            let ends = Self.ends(of: marker, in: rect, scale: scale)
            line.layer.contentsScale = window?.backingScaleFactor ?? 2
            Self.draw(line.layer, from: ends.photo, to: ends.route)
        }
        let path = CGMutablePath()
        drawnStops = stops.compactMap { stop in
            guard AdventureTrace.reached(stop.routePlace, through: revealedThrough) else { return nil }
            let spot = Self.spot(on: stop.spots, finest: stop.finest, in: rect, scale: scale)
            path.addEllipse(in: CGRect(x: spot.x - 3.8, y: spot.y - 3.8, width: 7.6, height: 7.6))
            return (spot, stop)
        }
        dotLayer.path = path
        CATransaction.commit()
    }

    fileprivate static func style(_ line: CAShapeLayer) {
        line.fillColor = .white
        line.strokeColor = .white
        line.lineWidth = width
        line.lineCap = .round
        line.shadowOpacity = 0.35
        line.shadowRadius = 2.5
        line.shadowOffset = .zero
    }

    fileprivate static func draw(_ line: CAShapeLayer, from photo: CGPoint, to route: CGPoint) {
        let radius = (dot - width) / 2, path = CGMutablePath()
        path.move(to: photo)
        path.addLine(to: route)
        path.addEllipse(in: CGRect(x: route.x - radius, y: route.y - radius, width: radius * 2, height: radius * 2))
        line.path = path
        // Without this, each one is drawn an extra time to find its shadow.
        line.shadowPath = path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }

    /// From the middle of its thumbnail, which covers the start of the line, to its place on the route as drawn now.
    /// `scale` is in points per map unit.
    static func ends(of marker: PhotoMarker, in rect: MKMapRect, scale: Double) -> (photo: CGPoint, route: CGPoint) {
        (rect.point(of: MKMapPoint(marker.coordinate), scale: scale), spot(on: marker.spots, finest: marker.finest, in: rect, scale: scale))
    }

    private static func spot(on spots: [MKMapPoint], finest: Double, in rect: MKMapRect, scale: Double) -> CGPoint {
        let (level, toward) = AdventureRoute.blend(scale: 1 / scale, at: rect.midY, finest: finest, levels: spots.count)
        let a = spots[level], b = spots[min(level + 1, spots.count - 1)]
        return rect.point(of: MKMapPoint(x: a.x + (b.x - a.x) * toward, y: a.y + (b.y - a.y) * toward), scale: scale)
    }
}

/// A dot under the pointer, opened up: it grows into the same thumbnail and line as the others, over the rest.
final class DotCard: NSView {
    let photo: Photo
    /// In this view's points, which are the map's, from its top left. The card doesn't count its shadow.
    private let dot: CGPoint, card: CGRect

    init(_ stop: PhotoClusters.Cluster, image: NSImage, dot: CGPoint, card: CGRect, on map: MKMapView) {
        photo = stop.cover
        (self.dot, self.card) = (dot, card)
        super.init(frame: map.bounds)
        wantsLayer = true
        setAccessibilityElement(false)
        let line = CAShapeLayer()
        line.contentsScale = map.window?.backingScaleFactor ?? 2
        PhotoLines.style(line)
        PhotoLines.draw(line, from: CGPoint(x: card.midX, y: card.midY), to: dot)
        layer?.addSublayer(line)
        let picture = NSImageView(image: image)
        picture.imageScaling = .scaleNone
        picture.frame = CGRect(x: card.midX - image.size.width / 2, y: card.midY - image.size.height / 2,
                               width: image.size.width, height: image.size.height)
        addSubview(picture)
        guard stop.photos.count > 1 else { return }
        let badge = PhotoBadge()
        badge.count = stop.photos.count
        badge.setFrameOrigin(CGPoint(x: picture.frame.maxX - badge.frame.width - PhotoBadge.inset, y: picture.frame.minY + PhotoBadge.inset))
        addSubview(badge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func covers(_ point: CGPoint) -> Bool { card.contains(point) }

    /// Along the line, so it stays open while you go from the dot to the photo.
    func leads(_ point: CGPoint) -> Bool {
        let way = CGPoint(x: card.midX - dot.x, y: card.midY - dot.y), size = way.x * way.x + way.y * way.y
        let t = size > 0 ? min(1, max(0, ((point.x - dot.x) * way.x + (point.y - dot.y) * way.y) / size)) : 0
        return hypot(point.x - dot.x - way.x * t, point.y - dot.y - way.y * t) < 14
    }

    /// For the viewer to open from and go back to.
    var source: PhotoSource? {
        guard let window, let image = PhotoLibrary.cachedImage(for: photo.id, pixels: 320) else { return nil }
        return PhotoSource(windowNumber: window.windowNumber, frame: convert(card.insetBy(dx: 2.5, dy: 2.5), to: nil), image: image, radius: 12.5)
    }

    func grow() {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.1
        layer?.add(fade, forKey: "fade")
        guard !Platform.reduceMotion else { return }
        let spring = CASpringAnimation(keyPath: "sublayerTransform")
        spring.fromValue = scaled(0.12)
        spring.toValue = scaled(1)
        spring.damping = 26
        spring.stiffness = 380
        spring.duration = spring.settlingDuration
        layer?.add(spring, forKey: "grow")
    }

    func shrink() {
        if !Platform.reduceMotion, let layer {
            let shrink = CABasicAnimation(keyPath: "sublayerTransform")
            shrink.fromValue = layer.presentation()?.sublayerTransform ?? CATransform3DIdentity
            shrink.toValue = scaled(0.2)
            shrink.duration = 0.16
            shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
            layer.sublayerTransform = scaled(0.2)
            layer.add(shrink, forKey: "grow")
        }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.16; animator().alphaValue = 0 },
                                             completionHandler: { MainActor.assumeIsolated { self.removeFromSuperview() } })
    }

    /// Around the dot, whatever the layer's anchor.
    private func scaled(_ s: CGFloat) -> CATransform3D {
        guard let layer else { return CATransform3DIdentity }
        let x = dot.x - bounds.width * layer.anchorPoint.x, y = dot.y - bounds.height * layer.anchorPoint.y
        return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), s, s, 1), -x, -y, 0)
    }

    /// Where it has room right beside its dot: in sight, off the route, and over as little else as possible.
    static func place(at dot: CGPoint, in sight: CGRect, avoiding covered: [CGRect], route: [CGPoint], photos: [CGRect], dots: [CGPoint]) -> CGRect {
        let side = AdventurePhotos.card
        let near = CGRect(x: dot.x, y: dot.y, width: 0, height: 0).insetBy(dx: -side * 2, dy: -side * 2)
        let pieces = zip(route, route.dropFirst()).filter { length(of: $0, $1, in: near) > 0 }
        let choices = (0..<16).map { step -> (card: CGRect, cost: Double) in
            let angle = Double(step) / 8 * .pi, x = sin(angle), y = -cos(angle)
            // As far out as it takes for the line to show.
            let away = side / 2 / max(abs(x), abs(y)) + 18
            let card = CGRect(x: dot.x + x * away - side / 2, y: dot.y + y * away - side / 2, width: side, height: side)
            let room = card.insetBy(dx: -4, dy: -4)
            // Above it, if nothing else matters.
            var cost = 0.3 * y
            if !sight.contains(room) || covered.contains(where: room.intersects) { cost += 100 }
            for (a, b) in pieces { cost += 4 * length(of: a, b, in: room) / side }
            for photo in photos {
                let over = card.intersection(photo)
                if !over.isNull { cost += 3 * over.width * over.height / (side * side) }
            }
            cost += 0.4 * Double(dots.count(where: room.contains))
            return (card, cost)
        }
        return choices.min { $0.cost < $1.cost }!.card
    }

    /// How much of the way from `a` to `b` is inside.
    private static func length(of a: CGPoint, _ b: CGPoint, in rect: CGRect) -> Double {
        var from = 0.0, to = 1.0
        for (start, way, low, high) in [(a.x, b.x - a.x, rect.minX, rect.maxX), (a.y, b.y - a.y, rect.minY, rect.maxY)] {
            guard way != 0 else {
                if start < low || start > high { return 0 }
                continue
            }
            from = max(from, min((low - start) / way, (high - start) / way))
            to = min(to, max((low - start) / way, (high - start) / way))
        }
        return to > from ? hypot(b.x - a.x, b.y - a.y) * (to - from) : 0
    }
}

/// Where the route starts or ends, as in the Workout app: green, then red.
final class RouteEnd: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let isStart: Bool

    init(_ point: MKMapPoint, isStart: Bool) {
        coordinate = MKMapPoint(x: wrappedX(point.x), y: point.y).coordinate
        self.isStart = isStart
    }

    static let size = 20.0
    private static let start = draw(CGColor(srgbRed: 0.16, green: 0.78, blue: 0.25, alpha: 1))
    private static let end = draw(CGColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1))

    private static func draw(_ color: CGColor) -> NSImage {
        let margin = 5.0, canvas = size + 2 * margin
        return NSImage(size: CGSize(width: canvas, height: canvas), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let dot = CGRect(x: margin, y: margin, width: size, height: size)
            context.setShadow(offset: CGSize(width: 0, height: -1), blur: 4, color: CGColor(gray: 0, alpha: 0.45))
            context.setFillColor(.white)
            context.fillEllipse(in: dot)
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setFillColor(color)
            context.fillEllipse(in: dot.insetBy(dx: 3, dy: 3))
            return true
        }
    }

    func view() -> MKAnnotationView {
        let view = MKAnnotationView(annotation: self, reuseIdentifier: nil)
        view.image = isStart ? Self.start : Self.end
        view.isEnabled = false
        view.collisionMode = .none
        // Under the photos. On a loop, the end is over the start.
        view.zPriority = MKAnnotationViewZPriority(rawValue: isStart ? 40 : 50)
        view.setAccessibilityLabel(isStart ? "Start" : "End")
        return view
    }
}
#endif
