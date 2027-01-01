#if os(macOS)
import AppKit
import MapKit

/// What Trips and Adventures put on the map: lines from home, or how many adventures there are in each city.
enum OverviewMap {
    case trips([TripJourney], highlighted: Set<DateInterval>)
    case adventures([Count], highlighted: City.ID?)

    struct Count: Sendable {
        let city: City
        let entries: Int
    }
}

/// A name next to something on the map.
struct MapTag: Equatable, Identifiable {
    let id, title: String
    var detail: String?
    /// In the map's points, from its top left.
    var point: CGPoint
    /// Where a line comes in, a name goes below, out of its way.
    var below = false
    /// Along the lines that are lit, to stay off if there's room.
    var lines: [CGPoint] = []
}

/// What's under the pointer on Trips or Adventures.
struct OverviewHit {
    let id: String
    var trips: [TripJourney] = []
    var cities: [City] = []
    /// Where they all went, for a label when there are several.
    var place: String?
    /// Where the place is, on a trip's own journey.
    var at: MKMapPoint?
}

/// Above the fog and under the photos, like the adventure route. The lines are drawn in one go, and homes and counts
/// are small pictures that only move.
@MainActor
final class OverviewMapView: NSView {
    private struct Line {
        var trips: Set<DateInterval>
        /// Where its ends are now, and where they're going.
        var a, b: MKMapPoint
        var goalA, goalB: TripNetwork.Spot
        /// Whether it grows from `a`, and which ends are home.
        var forward: Bool, homeA: Bool, homeB: Bool
        var width: Double
        var arch: Double, goalArch: Double
        var isMain = true
        /// How much of it is out. It grows toward 1, or draws back toward its start, from `begins` on, and the whole way
        /// takes `lasts` seconds.
        var begins = 0.0, lasts = 0.3, grown = 1.0
        var retracting = false
        /// Drawing back to wait, hidden, until it's pointed at. There's room for it again closer in.
        var hiding = false
        /// When it's all there, counted from when its network starts to grow. Drawing back goes in the opposite order.
        var ends = 0.0
        var alpha = 1.0, bright = OverviewMapView.resting
        var shown = true
        /// Another line is there to take over once it arrives.
        var joins = false
    }
    private struct Dot {
        let name: String?
        var trips: Set<DateInterval>
        var at: MKMapPoint
        var goal: TripNetwork.Spot
        var size, goalSize: Double
        var begins = 0.0, lit = 1.0
        var alpha = 0.0, bright = 1.0
        /// How much it glows because it's pointed at, on a trip's own journey.
        var glow = 0.0
        var shown = true
        /// Only a home has one.
        var marker: CALayer?
    }
    private struct Badge {
        let layer: CALayer
        var group: CountGroup
        var at: MKMapPoint
        var goal: MKMapPoint
        /// When it starts to pop in, or out.
        var begins: Double
        /// How far along the pop is.
        var age = 0.0
        /// It's leaving the way it came, rather than fading into another.
        var popping = false
        var alpha = 0.0, bright = 1.0
        var shown = true
    }

    /// The name of a place, beside its dot or its count.
    private struct Name {
        let text: String
        let layer: CALayer
        let size: CGSize
        /// From the place to the middle of the name.
        var offset = CGPoint.zero
        var at: MKMapPoint
        var alpha = 0.0
        var shown = true
        /// Which was named first, and keeps its name when they run together.
        var rank = 0
    }

    /// How bright a line is with nothing under the pointer, and while it's another one.
    private nonisolated static let resting = 0.8, dimmed = 0.12
    /// How near a line you can point, in points.
    private nonisolated static let near = 8.0

    weak var map: MKMapView?
    /// The names to show, when they change.
    var onTags: (([MapTag]) -> Void)?
    private let canvas: TripLinesView?
    private let markers = NSView()
    private var journeys: [DateInterval: TripJourney] = [:]
    private var order: [TripJourney] = []
    private var counts: [OverviewMap.Count] = []
    private var network: TripNetwork?
    private var working: Task<Void, Never>?
    /// For counts, which join and part as you zoom.
    private var zoom = ZoomStep()
    /// The lines hold still while the zoom is changing. This waits for it to stop.
    private var zooming: Task<Void, Never>?
    /// Points per map unit: last seen, and what the lines were worked out for.
    private var seen = 0.0, arranged = 0.0
    /// When the lines came up afresh, and the last zoom began and moved.
    private var cameUp = 0.0, zoomBegan = 0.0, zoomedAt = 0.0
    /// Where the map is flying to, in points per map unit.
    var heading: (() -> Double?)?
    private var lines: [TripNetwork.Edge.ID: Line] = [:]
    private var dots: [TripNetwork.Spot: Dot] = [:]
    private var badges: [City.ID: Badge] = [:]
    private var titles: [String: Name] = [:]
    private var pictures: [Int: CGImage] = [:]
    /// Names' pictures are kept, as they come and go with the zoom.
    private var written: [String: (image: CGImage?, size: CGSize)] = [:]
    private var house: CGImage?
    /// Pointed at in the list.
    private var preview: (trips: Set<DateInterval>, city: City.ID?) = ([], nil)
    /// Pointed at on the map, and exactly where.
    private var hit: (hit: OverviewHit, point: CGPoint)?
    private var tags: [MapTag] = []
    /// Places that are leaving, whose names and clearings wait for their lines to draw back.
    private var lingering: [String: Double] = [:]
    private var holds: [(point: MKMapPoint, until: Double)] = []
    /// Where the fog shouldn't close yet.
    var onHold: (([MKMapPoint]) -> Void)?
    /// A journey's line got to another of its places.
    var onReach: (() -> Void)?
    private var reached = 0
    private var link: CADisplayLink?
    private var lastTick = 0.0

    private var showsTrips = false, showsCounts = false
    /// Whether new lines grow, or are just there.
    private var grows = true
    /// One trip on its own, from its first place: its places can be picked, and each is named as the line gets there.
    private var isJourney: Bool { order.count == 1 && !order[0].fromHome }
    var isShowing: Bool { showsTrips || showsCounts }
    /// What's in front of the map, measured back from its bottom trailing corner.
    var covered: [CGRect] = []
    /// How much of the left a panel covers, past the sidebar.
    var aside = 0.0 {
        didSet {
            guard aside != oldValue, isShowing else { return }
            write()
            report()
        }
    }
    /// The part of the map nothing's in front of.
    private var sight: CGRect {
        guard let insets = map?.safeAreaInsets else { return bounds }
        return CGRect(x: insets.left + aside, y: insets.top, width: bounds.width - insets.left - aside - insets.right, height: bounds.height - insets.top - insets.bottom)
    }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(map: MKMapView) {
        self.map = map
        canvas = TripLinesView(covering: map.bounds)
        super.init(frame: map.bounds)
        // Its own layers, so nothing's drawn again when they move.
        markers.layer = CALayer()
        markers.wantsLayer = true
        for view in [canvas, markers].compactMap({ $0 }) {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        canvas?.content = { [weak self] in self?.content() ?? ([], []) }
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
        isHidden = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    func show(_ overview: OverviewMap?, growing: Bool = true) {
        switch overview {
        case .trips(let next, let highlighted):
            let changed = !showsTrips || order.count != next.count || !zip(order, next).allSatisfy { a, b in
                a.id == b.id && a.title == b.title && zip(a.points, b.points).allSatisfy { $0.x == $1.x && $0.y == $1.y } && a.points.count == b.points.count
            }
            if preview.trips != highlighted { (preview, hit) = ((highlighted, nil), nil); write() }
            if changed {
                grows = growing
                hold(leaving: order, for: next)
                (order, journeys) = (next, Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
                hit = nil
                cameUp = CACurrentMediaTime()
                showsTrips = true
                seen = scale ?? 0
                leaveCounts()
                begin()
                arrange()
            }
        case .adventures(let next, let highlighted):
            let changed = !showsCounts || counts.count != next.count || !zip(counts, next).allSatisfy { $0.city.id == $1.city.id && $0.entries == $1.entries }
            if preview.city != highlighted { (preview, hit) = (([], highlighted), nil); write() }
            if changed {
                counts = next
                hit = nil
                showsCounts = true
                leaveTrips()
                begin()
                group()
            }
        case nil:
            guard isShowing else { return }
            leaveTrips()
            leaveCounts()
            for id in titles.keys { titles[id]!.shown = false }
            wake()
        }
        report()
    }

    /// Follows the map, and takes places apart or puts them together.
    func mapMoved() {
        guard !isHidden else { return }
        canvas?.needsDisplay = true
        place()
        guard let scale else { return }
        if showsCounts, zoom.update(scale) { group() }
        guard showsTrips else { return }
        // Panning leaves the scale as it is, and changes nothing.
        if seen <= 0 || abs(log2(scale / seen)) > 0.001 {
            seen = scale
            hold()
        }
        if zooming != nil { makeRoom() }
    }

    /// Names can fit differently once the map holds still.
    func mapSettled() {
        guard isShowing else { return }
        write()
    }

    /// What thumbnails beside a journey keep clear of: its names, and its line as points along it. Nil until they're worked out.
    var surroundings: (names: [CGRect], line: [CGPoint])? {
        guard isJourney, network != nil, zooming == nil, let map, let scale else { return nil }
        let rect = map.drawnMapRect
        return (titles.values.filter(\.shown).map { name in
            let point = rect.point(of: name.at, scale: scale)
            return CGRect(x: point.x + name.offset.x - name.size.width / 2, y: point.y + name.offset.y - name.size.height / 2,
                          width: name.size.width, height: name.size.height)
        }, lit(nil))
    }

    /// The dot one of a journey's places is at, which it may share with another.
    private func dot(for place: MKMapPoint) -> (spot: TripNetwork.Spot, dot: Dot)? {
        let spot = TripNetwork.Spot(place), host = network?.hosts[spot] ?? spot
        if let dot = dots[host] { return (host, dot) }
        return dots.filter(\.value.shown).min { $0.key.gap(spot) < $1.key.gap(spot) }.map { ($0.key, $0.value) }
    }

    /// Whether a journey's line has got to one of its places.
    func hasReached(_ place: MKMapPoint) -> Bool {
        dot(for: place).map { CACurrentMediaTime() >= $0.dot.begins } ?? true
    }

    // MARK: What goes where

    private var pixels: Double { Double(window?.backingScaleFactor ?? 2) }

    /// Points per map unit.
    private var scale: Double? {
        guard let map, bounds.width > 0 else { return nil }
        let width = map.drawnMapRect.width
        return width > 0 ? Double(bounds.width) / width : nil
    }

    private func begin() {
        isHidden = false
        if let scale { _ = zoom.update(scale) }
        wake()
    }

    private func leaveTrips() {
        guard showsTrips else { return }
        showsTrips = false
        working?.cancel()
        zooming?.cancel()
        zooming = nil
        network = nil
        (order, journeys, hit) = ([], [:], nil)
        preview.trips = []
        // All at once, and quickly.
        for id in lines.keys { (lines[id]!.shown, lines[id]!.joins, lines[id]!.retracting) = (false, false, false) }
        for spot in dots.keys { (dots[spot]!.shown, dots[spot]!.begins) = (false, 0) }
        (lingering, holds) = ([:], [])
        onHold?([])
    }

    /// Keeps the fog off where a shorter time range takes places away, until their lines have left.
    private func hold(leaving: [TripJourney], for next: [TripJourney]) {
        func points(_ journeys: [TripJourney]) -> [TripNetwork.Spot: MKMapPoint] {
            Dictionary(journeys.flatMap { [$0.home] + $0.places.map(\.point) }.map { (TripNetwork.Spot($0), $0) }, uniquingKeysWith: { first, _ in first })
        }
        let staying = points(next)
        holds.removeAll { staying[TripNetwork.Spot($0.point)] != nil }
        guard showsTrips, !Platform.reduceMotion else { return }
        let held = Set(holds.map { TripNetwork.Spot($0.point) })
        holds += points(leaving).filter { staying[$0.key] == nil && !held.contains($0.key) }.map { ($0.value, .infinity) }
        onHold?(holds.map(\.point))
    }

    private func leaveCounts() {
        guard showsCounts else { return }
        showsCounts = false
        (counts, hit) = ([], nil)
        preview.city = nil
        for id in badges.keys { (badges[id]!.shown, badges[id]!.popping) = (false, false) }
        lingering = [:]
    }

    /// Nothing about the lines changes until the zoom has been still for a quarter of a second.
    private func hold() {
        zoomedAt = CACurrentMediaTime()
        guard zooming == nil else { return }
        zoomBegan = zoomedAt
        zooming = Task { [weak self] in
            while let self, CACurrentMediaTime() - zoomedAt < 0.25 || heading?() != nil {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            self?.settled()
        }
    }

    private func settled() {
        zooming = nil
        guard showsTrips, let scale else { return }
        seen = scale
        // A zoom that came with the lines themselves, like a jump to the view of everything, starts clean too.
        if arranged <= 0 || abs(log2(scale / arranged)) > 0.04 { arrange(keeping: zoomBegan - cameUp > 0.5) } else { write() }
    }

    /// Works out the lines off the main thread: clean, or changing as little as it can from what's showing.
    private func arrange(keeping: Bool = false) {
        working?.cancel()
        let journeys = order, previous = keeping ? network : nil
        working = Task { [weak self] in
            // A flight that comes with this has set off by now, and it's where it lands that counts.
            guard let self, !Task.isCancelled, let scale = heading?() ?? self.scale else { return }
            let made = await Task.detached(priority: .userInitiated) { TripNetwork(journeys, scale: scale, after: previous) }.value
            // If the zoom has set off again, this waits for it too.
            guard !Task.isCancelled, showsTrips, !keeping || zooming == nil else { return }
            arranged = scale
            take(made, gently: keeping)
        }
    }

    /// `gently` is after a zoom: what changes fades from one to the other, all at once.
    private func take(_ next: TripNetwork, gently: Bool) {
        let last = network, now = CACurrentMediaTime(), still = Platform.reduceMotion || !grows
        network = next
        // Where a place was shown until now, by itself or as part of another.
        func was(_ spot: TripNetwork.Spot) -> MKMapPoint? { (dots[spot] ?? last?.hosts[spot].flatMap { dots[$0] }).flatMap { $0.shown ? $0.at : nil } }
        func joined(_ id: TripNetwork.Edge.ID, in network: TripNetwork?) -> Bool {
            guard let network, let a = network.hosts[id.a], let b = network.hosts[id.b] else { return false }
            return a == b || network.edges[.init(a, b)] != nil
        }
        let zoomed = last != nil && Set(last!.hosts.keys) == Set(next.hosts.keys)
        /// Lines that change which way they're going, or are new.
        var growing: [TripNetwork.Edge.ID] = [], retracting: [TripNetwork.Edge.ID] = []
        for (id, edge) in next.edges {
            let homes = (next.nodes[id.a]!.isHome, next.nodes[id.b]!.isHome)
            if var line = lines[id], line.shown || line.alpha > 0.5 {
                (line.trips, line.width, line.goalA, line.goalB, line.shown, line.joins) = (edge.trips, edge.width, id.a, id.b, true, false)
                (line.homeA, line.homeB, line.goalArch) = (homes.0, homes.1, edge.arch)
                line.ends = edge.begins + edge.lasts
                if edge.isMain {
                    // Back the other way, from wherever it is. One that was waiting out of sight grows from the start.
                    if line.retracting {
                        (line.lasts, line.retracting, line.hiding) = (edge.lasts, false, false)
                        growing.append(id)
                    } else if !line.isMain, !still, !gently, line.bright < 0.05 {
                        (line.lasts, line.grown) = (edge.lasts, 0)
                        growing.append(id)
                    }
                    line.isMain = true
                } else if line.isMain, !line.retracting {
                    if still || gently || line.grown == 0 || highlightedTrips?.isDisjoint(with: line.trips) == false {
                        line.isMain = false
                    } else {
                        (line.retracting, line.hiding) = (true, true)
                        retracting.append(id)
                    }
                } else if line.retracting {
                    line.hiding = true
                }
                lines[id] = line
                continue
            }
            var line = Line(trips: edge.trips, a: id.a.point, b: id.b.point, goalA: id.a, goalB: id.b, forward: edge.from == id.a,
                            homeA: homes.0, homeB: homes.1, width: edge.width, arch: edge.arch, goalArch: edge.arch, isMain: edge.isMain)
            line.ends = edge.begins + edge.lasts
            if !edge.isMain { (line.alpha, line.bright) = (0, 0) }
            else if let a = was(id.a), let b = was(id.b), joined(id, in: last) {
                (line.a, line.b) = (a, b)
            } else if still || gently {
                line.alpha = 0
            } else {
                (line.lasts, line.grown) = (edge.lasts, 0)
                growing.append(id)
            }
            lines[id] = line
        }
        for id in lines.keys where next.edges[id] == nil && lines[id]!.shown {
            (lines[id]!.shown, lines[id]!.hiding) = (false, false)
            if let a = next.hosts[id.a], let b = next.hosts[id.b], joined(id, in: next) {
                (lines[id]!.goalA, lines[id]!.goalB, lines[id]!.joins) = (a, b, true)
            } else if !still, !gently, lines[id]!.isMain, !lines[id]!.retracting, lines[id]!.grown > 0 {
                lines[id]!.retracting = true
                retracting.append(id)
            }
        }
        schedule(growing, backwards: false, in: next, at: now)
        schedule(retracting, backwards: true, in: next, at: now)

        // When the lines get to a place, or leave it.
        func ends(_ line: Line) -> (from: TripNetwork.Spot, to: TripNetwork.Spot) {
            line.forward ? (line.goalA, line.goalB) : (line.goalB, line.goalA)
        }
        var arrives: [TripNetwork.Spot: Double] = [:], left: [TripNetwork.Spot: Double] = [:], emptied: [TripNetwork.Spot: Double] = [:]
        for line in lines.values where line.grown < 1 && !line.retracting && line.isMain {
            let to = ends(line).to, there = line.begins + line.lasts * (1 - line.grown)
            arrives[to] = min(arrives[to] ?? .infinity, there)
        }
        for line in lines.values where line.retracting && !line.hiding {
            let (from, to) = ends(line)
            left[to] = max(left[to] ?? 0, line.begins)
            emptied[from] = max(emptied[from] ?? 0, line.begins + line.lasts * line.grown)
        }
        for (spot, node) in next.nodes {
            let size = min(1, max(0, (log2(max(1, node.days)) - 1) / 5))
            lingering["\(spot.x) \(spot.y)"] = nil
            if var dot = dots[spot], dot.shown || dot.alpha > 0.5, (dot.marker != nil) == node.isHome {
                // One that was on its way out stays, and fades back in if it had begun to.
                if !dot.shown { (dot.begins, dot.lit) = (0, 1) }
                (dot.trips, dot.goalSize, dot.goal, dot.shown) = (node.trips, size, spot, true)
                dots[spot] = dot
                continue
            }
            dots[spot]?.marker?.removeFromSuperlayer()
            var dot = Dot(name: node.name, trips: node.trips, at: was(spot) ?? spot.point, goal: spot, size: size, goalSize: size)
            if was(spot) != nil { dot.alpha = 1 }
            // Where lines set off from is there from the start, even if one comes back to it.
            else if !still, !gently, let there = zoomed ? arrives[spot] : node.arrives > 0 ? arrives[spot] ?? now + node.arrives : now { (dot.begins, dot.lit) = (there, 0) }
            if node.isHome {
                dot.marker = CALayer()
                if house == nil { house = Self.home(scale: pixels) }
                set(house, on: dot.marker!)
                dot.marker!.zPosition = 2_000
                markers.layer?.addSublayer(dot.marker!)
            }
            dots[spot] = dot
        }
        for spot in dots.keys where next.nodes[spot] == nil && dots[spot]!.shown {
            dots[spot]!.shown = false
            if let host = next.hosts[spot] {
                (dots[spot]!.goal, dots[spot]!.begins) = (host, 0)
            } else {
                // Once the line has left it, or the last one has come home.
                let when = still || gently ? now : left[spot] ?? emptied[spot] ?? now
                (dots[spot]!.begins, dots[spot]!.lit) = (when, 1)
                lingering["\(spot.x) \(spot.y)"] = when
            }
        }
        for i in holds.indices where holds[i].until == .infinity {
            let spot = TripNetwork.Spot(holds[i].point), host = last?.hosts[spot] ?? spot
            holds[i].until = dots[host].flatMap { $0.shown ? nil : $0.begins } ?? now
        }
        wake()
        write()
        report()
    }

    /// Sets the lines that change off one after another: a leg waits for the one before it to get there, and drawing
    /// back, for the ones after it to come home, in the opposite order to how they grew.
    private func schedule(_ changing: [TripNetwork.Edge.ID], backwards: Bool, in network: TripNetwork, at now: Double) {
        guard !changing.isEmpty else { return }
        // A journey's legs are in order already, and one that goes round in a circle has no other.
        if isJourney, !backwards {
            for id in changing { lines[id]!.begins = now + (network.edges[id]?.begins ?? 0) }
            return
        }
        let latest = changing.compactMap { lines[$0]?.ends }.max() ?? 0
        // Nothing waits on lines that aren't changing.
        let soonest = backwards ? 0 : changing.compactMap { id in lines[id].map { $0.ends - $0.lasts } }.min() ?? 0
        let legs = changing.map { id in
            let line = lines[id]!
            let (from, to) = line.forward ? (line.goalA, line.goalB) : (line.goalB, line.goalA)
            // One that's on its way turns around right where it is.
            let delay = !backwards ? line.ends - line.lasts - soonest : line.grown < 1 ? 0 : latest - line.ends
            return TripNetwork.Leg(from: from, to: to, delay: max(0, delay), lasts: line.lasts * (backwards ? line.grown : 1 - line.grown))
        }
        let (starts, hurry) = TripNetwork.order(legs, backwards: backwards)
        for (id, start) in zip(changing, starts) {
            lines[id]!.begins = now + start
            lines[id]!.lasts *= hurry
        }
    }

    private func group() {
        let next = CountGroup.make(counts, scale: zoom.scale), now = CACurrentMediaTime(), still = Platform.reduceMotion
        let arriving = !badges.values.contains(where: \.shown)
        var part: [City.ID: City.ID] = [:]
        for group in next { for count in group.cities { part[count.city.id] = group.city } }
        var gone: [City.ID] = []
        for id in badges.keys where !next.contains(where: { $0.city == id }) && badges[id]!.shown {
            badges[id]!.shown = false
            if let host = part[id], let place = next.first(where: { $0.city == host }) { badges[id]!.goal = place.point }
            else if !still { gone.append(id) }
        }
        // They pop out as they popped in, the last to come first.
        for (i, id) in gone.sorted(by: { (badges[$0]!.group.total, $1) < (badges[$1]!.group.total, $0) }).enumerated() {
            (badges[id]!.popping, badges[id]!.begins) = (true, now + 0.4 * Double(i) / Double(max(8, gone.count)))
            // Its name stays until it starts.
            lingering[id] = badges[id]!.begins
        }
        for (i, group) in next.enumerated() {
            if var badge = badges[group.city], badge.shown || badge.popping {
                if badge.group.total != group.total { set(picture(of: group.total), on: badge.layer) }
                lingering[group.city] = nil
                // One on its way out turns back from where it is.
                if !badge.shown { badge.begins = now }
                (badge.group, badge.goal, badge.shown, badge.popping) = (group, group.point, true, false)
                badges[group.city] = badge
                continue
            }
            // Out of the one it was part of, or popping in, the biggest first.
            let host = badges.values.first { badge in badge.group.cities.contains { $0.city.id == group.city } && badge.group.city != group.city }
            badges[group.city]?.layer.removeFromSuperlayer()
            let layer = CALayer()
            set(picture(of: group.total), on: layer)
            layer.opacity = 0
            layer.zPosition = CGFloat(group.total)
            markers.layer?.addSublayer(layer)
            let wait = arriving && !still ? 0.4 * Double(i) / Double(max(8, next.count)) : 0
            badges[group.city] = Badge(layer: layer, group: group, at: host?.at ?? group.point, goal: group.point, begins: now + wait)
        }
        wake()
        write()
        report()
    }

    /// Names every place there's room for, the ones you go to most first. Off the lines, the dots, each other, and
    /// whatever's in front of the map. While something's pointed at, only its own places.
    private func write() {
        // While the zoom changes, no name appears or moves to the other side.
        guard let map, let scale, isShowing, !showsTrips || zooming == nil else { return }
        let rect = map.drawnMapRect, insets = map.safeAreaInsets, hot = highlightedTrips, city = highlightedCity
        let sight = sight.insetBy(dx: 6, dy: 4)
        typealias Place = (id: String, name: String, at: MKMapPoint, radius: Double)
        var places: [Place] = [], taken = covered.map { $0.offsetBy(dx: bounds.width - insets.right, dy: bounds.height - insets.bottom) }
        var lines: [CGPoint] = []
        if showsTrips, let network {
            let homes = network.nodes.filter(\.value.isHome).map { rect.point(of: $0.key.point, scale: scale) }
            places = network.nodes.filter { spot, node in
                guard node.name != nil else { return false }
                if node.isHome { return true }
                // Right beside home, its name would look like home's.
                let point = rect.point(of: spot.point, scale: scale)
                return hot.map { !$0.isDisjoint(with: node.trips) } ?? !homes.contains { hypot($0.x - point.x, $0.y - point.y) < 24 }
            }
            .sorted { ($0.value.isHome ? 1 : 0, $0.value.trips.count, $0.value.days, $0.key.x) > ($1.value.isHome ? 1 : 0, $1.value.trips.count, $1.value.days, $1.key.x) }
            .map { ("\($0.key.x) \($0.key.y)", $0.value.name!, $0.key.point, $0.value.isHome ? 11 : 6) }
            lines = lit(hot)
            taken += homes.map { CGRect(x: $0.x - 12, y: $0.y - 12, width: 24, height: 24) }
        } else if showsCounts {
            let groups = badges.values.filter(\.shown).map(\.group).sorted { ($0.total, $0.city) > ($1.total, $1.city) }
            places = groups.filter { group in city == nil || group.cities.contains { $0.city.id == city } }
                .map { ($0.city, $0.cities[0].city.title, $0.point, CountGroup.radius($0.total) + 1) }
            // The ones without a name now still take up room.
            for group in groups {
                let point = rect.point(of: group.point, scale: scale), radius = CountGroup.radius(group.total) + 2
                taken.append(CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
            }
        }
        let points = places.map { rect.point(of: $0.at, scale: scale) }
        if showsTrips { taken += points.map { CGRect(x: $0.x - 5, y: $0.y - 5, width: 10, height: 10) } }
        // Ones still on their way out keep their room.
        for id in lingering.keys {
            guard let name = titles[id], name.shown else { continue }
            let point = rect.point(of: name.at, scale: scale)
            taken.append(CGRect(x: point.x + name.offset.x - name.size.width / 2, y: point.y + name.offset.y - name.size.height / 2,
                                width: name.size.width, height: name.size.height))
        }
        var written: Set<String> = []
        for (rank, (place, point)) in zip(places, points).enumerated() where sight.contains(point) {
            // The label for what you're pointing at says it already.
            if !isJourney, let hit, hit.hit.id == "place " + place.id || hit.hit.id == "count " + place.id { continue }
            let text = Self.short(place.name)
            var name = titles[place.id].flatMap { $0.text == text ? $0 : nil } ?? make(text, at: place.at)
            let size = name.size, x = place.radius + 4 + size.width / 2, y = place.radius + 2 + size.height / 2
            let offsets = [CGPoint(x: x, y: 0), CGPoint(x: -x, y: 0), CGPoint(x: 0, y: y), CGPoint(x: 0, y: -y),
                           CGPoint(x: x - 3, y: y - 5), CGPoint(x: x - 3, y: 5 - y), CGPoint(x: 3 - x, y: y - 5), CGPoint(x: 3 - x, y: 5 - y)]
            var best: (offset: CGPoint, box: CGRect, cost: Double)?
            for (i, offset) in offsets.enumerated() {
                let box = CGRect(x: point.x + offset.x - size.width / 2, y: point.y + offset.y - size.height / 2, width: size.width, height: size.height)
                guard sight.contains(box), !taken.contains(where: { $0.intersects(box) }) else { continue }
                // It stays where it is unless somewhere else is a good deal better.
                let cost = Double(lines.count { box.insetBy(dx: -2, dy: -1).contains($0) }) + Double(i) * 0.12 - (name.shown && name.offset == offset ? 0.8 : 0)
                if cost < best?.cost ?? .infinity { best = (offset, box, cost) }
            }
            // On more than a line or two it's only in the way, unless it's what you're pointing at.
            guard let best, best.cost < (hot == nil && city == nil ? 5 : 30) else { continue }
            if name.offset != best.offset, name.alpha > 0, name.offset != .zero { name.alpha = 0 }
            (name.offset, name.at, name.shown, name.rank) = (best.offset, place.at, true, rank)
            if name.layer.superlayer == nil {
                titles[place.id]?.layer.removeFromSuperlayer()
                markers.layer?.addSublayer(name.layer)
            }
            titles[place.id] = name
            taken.append(best.box.insetBy(dx: -5, dy: -4))
            written.insert(place.id)
        }
        for id in titles.keys where !written.contains(id) && lingering[id] == nil { titles[id]!.shown = false }
        wake()
    }

    /// Names keep their size as the map zooms out, so one that runs into another fades. The rest wait for it to settle.
    private func makeRoom() {
        guard let map, let scale else { return }
        let rect = map.drawnMapRect
        var taken = dots.values.filter { $0.marker != nil && $0.shown }.map { dot in
            let point = rect.point(of: dot.at, scale: scale)
            return CGRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24)
        }
        for (id, name) in titles.filter(\.value.shown).sorted(by: { ($0.value.rank, $0.key) < ($1.value.rank, $1.key) }) {
            let point = rect.point(of: name.at, scale: scale)
            let box = CGRect(x: point.x + name.offset.x - name.size.width / 2, y: point.y + name.offset.y - name.size.height / 2,
                             width: name.size.width, height: name.size.height)
            if taken.contains(where: { $0.intersects(box) }) {
                titles[id]!.shown = false
                wake()
            } else {
                taken.append(box)
            }
        }
    }

    private func make(_ text: String, at place: MKMapPoint) -> Name {
        let layer = CALayer()
        let (image, size) = written[text] ?? draw(text)
        written[text] = (image, size)
        set(image, on: layer)
        layer.opacity = 0
        layer.zPosition = 1_500
        return Name(text: text, layer: layer, size: size, at: place)
    }

    /// Like the map's own names: light gray, with only a thin dark edge to lift it off the lines.
    private func draw(_ text: String) -> (CGImage?, CGSize) {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold), dark = NSColor(srgbRed: 0.07, green: 0.09, blue: 0.17, alpha: 1)
        let title = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(srgbRed: 0.84, green: 0.86, blue: 0.9, alpha: 1)])
        // In percent of the font's size, half of it outside the letters.
        let edge = NSAttributedString(string: text, attributes: [.font: font, .strokeColor: dark.withAlphaComponent(0.75), .strokeWidth: 26])
        let size = CGSize(width: ceil(title.size().width), height: ceil(title.size().height))
        let image = Self.picture(CGSize(width: size.width + 12, height: size.height + 12), scale: pixels) { center, context in
            let corner = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
            context.setLineJoin(.round)
            context.saveGState()
            context.setShadow(offset: .zero, blur: 2 * pixels, color: dark.withAlphaComponent(0.6).cgColor)
            edge.draw(at: corner)
            context.restoreGState()
            title.draw(at: corner)
        }
        return (image, CGSize(width: size.width, height: size.height - 2))
    }

    // MARK: Moving

    private func wake() {
        guard !isHidden, link == nil else { return }
        lastTick = CACurrentMediaTime()
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        let now = CACurrentMediaTime(), elapsed = min(0.05, now - lastTick)
        lastTick = now
        let busy = advance(by: elapsed, at: now)
        canvas?.needsDisplay = true
        place()
        let there = isJourney ? dots.values.count { $0.shown && now >= $0.begins } : 0
        if there != reached {
            reached = there
            onReach?()
        }
        guard !busy else { return }
        link?.invalidate()
        link = nil
        if !isShowing, lines.isEmpty, dots.isEmpty, badges.isEmpty, titles.isEmpty { isHidden = true }
    }

    /// Moves everything along, and says whether anything's still changing.
    private func advance(by elapsed: Double, at now: Double) -> Bool {
        let still = Platform.reduceMotion, scale: Double = self.scale ?? 1
        let slide = still ? 1 : 1 - exp(-elapsed * 11), quick = 1 - exp(-elapsed * 14), step = elapsed / 0.18
        var busy = false
        func move(_ at: inout MKMapPoint, to goal: MKMapPoint) {
            let dx = remainder(goal.x - at.x, MKMapSize.world.width), dy = goal.y - at.y
            guard dx != 0 || dy != 0 else { return }
            if hypot(dx, dy) * scale < 0.4 { at = goal } else { busy = true; at = MKMapPoint(x: wrappedX(at.x + dx * slide), y: at.y + dy * slide) }
        }
        func ease(_ value: inout Double, to goal: Double) {
            guard value != goal else { return }
            if abs(goal - value) < 0.005 { value = goal } else { busy = true; value += (goal - value) * quick }
        }
        func fade(_ value: inout Double, in shown: Bool) {
            guard value != (shown ? 1 : 0) else { return }
            busy = true
            value = min(1, max(0, value + (shown ? step : -step)))
        }
        let hot = highlightedTrips
        for id in lines.keys {
            var line = lines[id]!
            move(&line.a, to: line.goalA.point)
            move(&line.b, to: line.goalB.point)
            if line.joins {
                if line.a.x == line.goalA.x, line.a.y == line.goalA.y, line.b.x == line.goalB.x, line.b.y == line.goalB.y { line.alpha = 0 }
            } else {
                fade(&line.alpha, in: line.shown || line.retracting)
            }
            if line.retracting || line.grown < 1 {
                busy = true
                if now >= line.begins {
                    let part = min(elapsed, now - line.begins) / max(0.01, line.lasts)
                    line.grown = min(1, max(0, line.grown + (line.retracting ? -part : part)))
                }
            }
            ease(&line.arch, to: line.goalArch)
            let quiet = line.isMain ? hot == nil ? Self.resting : Self.dimmed : 0
            ease(&line.bright, to: hot?.isDisjoint(with: line.trips) == false ? 1 : quiet)
            if line.retracting, line.hiding, line.grown == 0 {
                (line.retracting, line.hiding, line.isMain, line.grown, line.bright) = (false, false, false, 1, 0)
            }
            let gone = line.retracting && line.grown == 0 || line.alpha <= 0 && !line.shown && !line.retracting
            lines[id] = gone ? nil : line
        }
        let homes = hot.map { trips in Set(trips.compactMap { journeys[$0].flatMap { network?.hosts[TripNetwork.Spot($0.home)] } }) }
        for spot in dots.keys {
            var dot = dots[spot]!
            move(&dot.at, to: dot.goal.point)
            if now >= dot.begins { fade(&dot.alpha, in: dot.shown) } else { busy = true }
            // It flares as the line gets there.
            if dot.lit < 1 { busy = true; dot.lit = min(1, max(0, (now - dot.begins) / 0.45)) }
            ease(&dot.size, to: dot.goalSize)
            let used = dot.marker != nil ? homes?.contains(spot) : hot.map { !$0.isDisjoint(with: dot.trips) }
            ease(&dot.bright, to: used ?? true || !dot.shown ? 1 : dot.marker != nil ? 0.35 : 0.16)
            ease(&dot.glow, to: isJourney && hit?.hit.id == "place \(spot.x) \(spot.y)" ? 1 : 0)
            if dot.alpha > 0 || dot.shown || now < dot.begins { dots[spot] = dot } else { dot.marker?.removeFromSuperlayer(); dots[spot] = nil }
        }
        let city = highlightedCity
        for id in badges.keys {
            var badge = badges[id]!
            move(&badge.at, to: badge.goal)
            if now < badge.begins {
                busy = true
            } else if badge.popping {
                // The pop backwards, gone by the time it's smallest.
                busy = true
                badge.age = max(0, badge.age - elapsed)
                badge.alpha = min(badge.alpha, badge.age / 0.18)
            } else {
                fade(&badge.alpha, in: badge.shown)
                if badge.shown, badge.age < Self.popTime {
                    busy = true
                    badge.age = still ? Self.popTime : min(Self.popTime, badge.age + elapsed)
                }
            }
            ease(&badge.bright, to: city == nil || badge.group.cities.contains { $0.city.id == city } ? 1 : 0.22)
            if badge.alpha > 0 || badge.shown { badges[id] = badge } else { badge.layer.removeFromSuperlayer(); badges[id] = nil }
        }
        for (id, when) in lingering where now >= when {
            titles[id]?.shown = false
            lingering[id] = nil
        }
        if !lingering.isEmpty { busy = true }
        if !holds.isEmpty {
            busy = true
            if holds.contains(where: { now >= $0.until }) {
                holds.removeAll { now >= $0.until }
                onHold?(holds.map(\.point))
            }
        }
        // Names wait for the lines to get there.
        let growing = lines.values.contains { $0.isMain && !$0.retracting && $0.grown < 1 } || badges.values.contains { $0.shown && $0.age < 0.25 }
        for id in titles.keys {
            var name = titles[id]!
            // On a journey, each comes as the line gets there.
            let waiting = isJourney ? dots.contains { now < $0.value.begins && "\($0.key.x) \($0.key.y)" == id } : growing
            if name.shown, waiting, name.alpha == 0 { busy = true } else { fade(&name.alpha, in: name.shown && isShowing) }
            if name.alpha > 0 || name.shown && isShowing { titles[id] = name } else { name.layer.removeFromSuperlayer(); titles[id] = nil }
        }
        return busy
    }

    private static let popTime = 0.6

    /// Up to a little past its size, and back.
    private static func pop(_ time: Double) -> Double {
        guard time > 0 else { return 0.3 }
        guard time < popTime, !Platform.reduceMotion else { return 1 }
        return 1 - 0.7 * exp(-11 * time) * (cos(15 * time) + 0.73 * sin(15 * time))
    }

    private func place() {
        guard let map, let scale else { return }
        let rect = map.drawnMapRect, height = bounds.height
        func position(_ place: MKMapPoint) -> CGPoint {
            let point = rect.point(of: place, scale: scale)
            return CGPoint(x: point.x, y: height - point.y)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for dot in dots.values {
            guard let marker = dot.marker else { continue }
            marker.position = position(dot.at)
            marker.opacity = Float(dot.alpha * dot.bright)
        }
        for badge in badges.values {
            badge.layer.position = position(badge.at)
            badge.layer.opacity = Float(badge.alpha * badge.bright)
            let size = badge.shown || badge.popping ? Self.pop(badge.age) : 0.8 + 0.2 * badge.alpha
            badge.layer.transform = CATransform3DMakeScale(size, size, 1)
        }
        for name in titles.values {
            let point = position(name.at)
            // On whole pixels, or it's blurred.
            name.layer.position = CGPoint(x: ((point.x + name.offset.x) * pixels).rounded() / pixels, y: ((point.y - name.offset.y) * pixels).rounded() / pixels)
            name.layer.opacity = Float(name.alpha)
        }
        CATransaction.commit()
    }

    // MARK: Drawing

    private func content() -> ([TripLinesView.Piece], [TripLinesView.Light]) {
        guard let map, let scale else { return ([], []) }
        let rect = map.drawnMapRect, across = MKMapSize.world.width * scale
        let sight = bounds.insetBy(dx: -24, dy: -24)
        /// Faint under the sidebar, where it would only smudge the rows.
        let sidebar = map.safeAreaInsets.left
        func aside(_ point: CGPoint) -> Double { sidebar > 0 ? 0.12 + 0.88 * min(1, max(0, (point.x - sidebar + 30) / 30)) : 1 }
        var pieces: [TripLinesView.Piece] = [], lights: [TripLinesView.Light] = []
        pieces.reserveCapacity(lines.count * 30)
        for line in lines.values.sorted(by: { $0.bright < $1.bright }) where line.alpha > 0 && line.grown > 0 {
            let start = rect.point(of: line.a, scale: scale)
            let end = CGPoint(x: start.x + remainder(line.b.x - line.a.x, MKMapSize.world.width) * scale, y: start.y + (line.b.y - line.a.y) * scale)
            let length = hypot(end.x - start.x, end.y - start.y)
            // Too short to read as a line. The dot's enough, except on a trip's own journey, which is there whole.
            let strength = line.alpha * line.bright * min(1, max(0, isJourney ? (length - 3) / 3 : (length - 18) / 10))
            guard strength > 0.004 else { continue }
            for shift in [-across, 0, across] {
                let a = CGPoint(x: start.x + shift, y: start.y), b = CGPoint(x: end.x + shift, y: end.y)
                let range = line.forward ? 0...line.grown : 1 - line.grown...1
                guard let shown = Self.visible(a, b, range, arch: line.arch, in: sight) else { continue }
                let reach = hypot(b.x - a.x, b.y - a.y) * (shown.upperBound - shown.lowerBound)
                let steps = min(80, max(6, Int(reach / 14)))
                /// Dimmer near home, where so many start.
                func shade(_ t: Double) -> Double {
                    let near = line.homeA ? min(1, 0.22 + 1.3 * t) : 1, far = line.homeB ? min(1, 0.22 + 1.3 * (1 - t)) : 1
                    return near * far
                }
                var last = TripNetwork.arc(a, b, shown.lowerBound, arch: line.arch), lit = shade(shown.lowerBound) * aside(last)
                for i in 1...steps {
                    let t = shown.lowerBound + (shown.upperBound - shown.lowerBound) * Double(i) / Double(steps)
                    let next = TripNetwork.arc(a, b, t, arch: line.arch), then = shade(t) * aside(next)
                    pieces.append(.init(a: SIMD2(Float(last.x), Float(last.y)), b: SIMD2(Float(next.x), Float(next.y)),
                                        from: Float(lit * strength), to: Float(then * strength), width: Float(line.width),
                                        hot: Float(max(0, line.bright - Self.resting) / (1 - Self.resting))))
                    (last, lit) = (next, then)
                }
                if line.grown < 1 {
                    let front = TripNetwork.arc(a, b, line.forward ? line.grown : 1 - line.grown, arch: line.arch)
                    if sight.contains(front) {
                        lights.append(.init(at: SIMD2(Float(front.x), Float(front.y)), radius: 11, core: 2.3, light: Float(line.alpha), white: 0.55))
                    }
                }
            }
        }
        for (spot, dot) in dots where dot.marker == nil && dot.alpha > 0 {
            let point = rect.point(of: dot.at, scale: scale)
            guard sight.contains(point) else { continue }
            var flare = dot.lit < 1 ? 1 + 0.9 * sin(.pi * dot.lit) * (1 - dot.lit) : 1
            // Two places close together on a journey are smaller, to tell them and the line between them apart.
            if isJourney, let next = dots.lazy.filter({ $0.key != spot && $0.value.shown }).map({ $0.key.gap(spot) * scale }).min() {
                flare *= min(1, max(0.5, next / 26))
            }
            // As big however long you were there, or one that's large already would hardly change.
            let radius = (9.5 + 7 * dot.size) * flare, core = (1.4 + 1.2 * dot.size) * flare
            lights.append(.init(at: SIMD2(Float(point.x), Float(point.y)), radius: Float(radius + (max(26, radius * 1.4) - radius) * dot.glow),
                                core: Float(core + (max(4, core * 1.4) - core) * dot.glow), light: Float(dot.alpha * dot.bright * aside(point)),
                                white: Float(0.35 * dot.glow)))
        }
        return (pieces, lights)
    }

    /// The part of a line that's in sight. Up close, that's a sliver of one across a continent.
    private static func visible(_ a: CGPoint, _ b: CGPoint, _ range: ClosedRange<Double>, arch: Double, in sight: CGRect) -> ClosedRange<Double>? {
        let top = TripNetwork.bend(a, b, arch), left = min(a.x, b.x, top.x), high = min(a.y, b.y, top.y)
        let box = CGRect(x: left, y: high, width: max(a.x, b.x, top.x) - left, height: max(a.y, b.y, top.y) - high)
        guard box.insetBy(dx: -1, dy: -1).intersects(sight) else { return nil }
        if sight.contains(box) { return range }
        var range = range
        for _ in 0..<8 {
            let steps = 24, length = range.upperBound - range.lowerBound
            var first: Int?, last = 0
            var from = TripNetwork.arc(a, b, range.lowerBound, arch: arch)
            for i in 0..<steps {
                let to = TripNetwork.arc(a, b, range.lowerBound + length * Double(i + 1) / Double(steps), arch: arch)
                if CGRect(x: min(from.x, to.x) - 1, y: min(from.y, to.y) - 1, width: abs(to.x - from.x) + 2, height: abs(to.y - from.y) + 2).intersects(sight) {
                    first = first ?? i
                    last = i
                }
                from = to
            }
            guard let first else { return nil }
            range = range.lowerBound + length * Double(first) / Double(steps)...range.lowerBound + length * Double(last + 1) / Double(steps)
            if last + 1 - first > steps / 4 { break }
        }
        return range
    }

    // MARK: Pointing

    private var highlightedTrips: Set<DateInterval>? {
        // All the lines there are belong to an open trip. What you point at is one of its places, and only that glows.
        if isJourney { return nil }
        if let hit { return hit.hit.trips.isEmpty ? nil : Set(hit.hit.trips.map(\.id)) }
        return preview.trips.isEmpty ? nil : preview.trips
    }

    private var highlightedCity: City.ID? { hit?.hit.cities.first?.id ?? preview.city }

    /// Brightens what's under the pointer, and says what it is.
    func point(at point: CGPoint?) -> OverviewHit? { aim(at: point.flatMap { find($0) }) }

    /// The same as pointing at the dot of one of a journey's places, for its photos.
    func point(at place: MKMapPoint) -> OverviewHit? {
        guard isShowing, isJourney, let map, let scale, let (spot, dot) = dot(for: place) else { return aim(at: nil) }
        return aim(at: (hit(spot, dot), map.drawnMapRect.point(of: dot.at, scale: scale)))
    }

    private func aim(at next: (hit: OverviewHit, point: CGPoint)?) -> OverviewHit? {
        let changed = next?.hit.id != hit?.hit.id
        hit = next
        if changed { write() }
        report()
        return next?.hit
    }

    private func trips(_ ids: Set<DateInterval>) -> [TripJourney] { ids.compactMap { journeys[$0] }.sorted { $0.id.start > $1.id.start } }

    private func hit(_ spot: TripNetwork.Spot, _ dot: Dot) -> OverviewHit {
        OverviewHit(id: "place \(spot.x) \(spot.y)", trips: trips(dot.trips), place: network?.nodes[spot]?.name.map(Self.short), at: isJourney ? spot.point : nil)
    }

    private func find(_ point: CGPoint) -> (hit: OverviewHit, point: CGPoint)? {
        guard isShowing, let map, let scale, bounds.contains(point) else { return nil }
        let rect = map.drawnMapRect
        func away(_ place: MKMapPoint) -> Double {
            let there = rect.point(of: place, scale: scale)
            return hypot(there.x - point.x, there.y - point.y)
        }
        if showsCounts {
            let near = badges.values.filter { $0.shown }.map { ($0, away($0.at) - CountGroup.radius($0.group.total)) }.min { $0.1 < $1.1 }
            guard let near, near.1 < 4 else { return nil }
            return (OverviewHit(id: "count " + near.0.group.city, cities: near.0.group.cities.map(\.city)), rect.point(of: near.0.at, scale: scale))
        }
        // Everything meets at home, so there's no telling what you mean there.
        if dots.values.contains(where: { $0.marker != nil && $0.shown && away($0.at) < 13 }) { return nil }
        let place = dots.filter { $0.value.marker == nil && $0.value.shown }.map { ($0.key, $0.value, away($0.value.at)) }.min { $0.2 < $1.2 }
        if let place, place.2 < 11 { return (hit(place.0, place.1), rect.point(of: place.1.at, scale: scale)) }
        // A journey's names can be clicked like its places, and its lines can't.
        if isJourney {
            return dots.first { spot, dot in
                guard dot.shown, let name = titles["\(spot.x) \(spot.y)"], name.shown else { return false }
                let at = rect.point(of: name.at, scale: scale)
                return CGRect(x: at.x + name.offset.x - name.size.width / 2, y: at.y + name.offset.y - name.size.height / 2,
                              width: name.size.width, height: name.size.height).insetBy(dx: -3, dy: -3).contains(point)
            }.map { (hit($0.key, $0.value), rect.point(of: $0.value.at, scale: scale)) }
        }
        var best: (id: TripNetwork.Edge.ID, trips: Set<DateInterval>, distance: Double, point: CGPoint)?
        let sight = bounds.insetBy(dx: -24, dy: -24), across = MKMapSize.world.width * scale
        for (id, line) in lines where line.shown && line.grown == 1 && line.bright > 0.05 {
            let start = rect.point(of: line.a, scale: scale)
            let end = CGPoint(x: start.x + remainder(line.b.x - line.a.x, MKMapSize.world.width) * scale, y: start.y + (line.b.y - line.a.y) * scale)
            guard hypot(end.x - start.x, end.y - start.y) > 22 else { continue }
            for shift in [-across, 0, across] {
                let a = CGPoint(x: start.x + shift, y: start.y), b = CGPoint(x: end.x + shift, y: end.y)
                guard let shown = Self.visible(a, b, 0...1, arch: line.arch, in: sight) else { continue }
                let steps = 40
                var from = TripNetwork.arc(a, b, shown.lowerBound, arch: line.arch)
                for i in 1...steps {
                    let to = TripNetwork.arc(a, b, shown.lowerBound + (shown.upperBound - shown.lowerBound) * Double(i) / Double(steps), arch: line.arch)
                    let along = CGPoint(x: to.x - from.x, y: to.y - from.y), square = max(1e-9, along.x * along.x + along.y * along.y)
                    let t = min(1, max(0, ((point.x - from.x) * along.x + (point.y - from.y) * along.y) / square))
                    let on = CGPoint(x: from.x + along.x * t, y: from.y + along.y * t), distance = hypot(on.x - point.x, on.y - point.y)
                    if distance < best?.distance ?? Self.near { best = (id, line.trips, distance, on) }
                    from = to
                }
            }
        }
        return best.map { best in
            let ends = network?.edges[best.id].map { [$0.from, $0.to] } ?? []
            let away = ends.compactMap { network?.nodes[$0] }.filter { !$0.isHome }.compactMap(\.name).map(Self.short)
            return (OverviewHit(id: "line \(best.id.a.x) \(best.id.a.y) \(best.id.b.x) \(best.id.b.y)", trips: trips(best.trips), place: away.isEmpty ? nil : away.joined(separator: " · ")), best.point)
        }
    }

    // MARK: Names

    private func report() {
        let next = names()
        guard next != tags else { return }
        tags = next
        onTags?(next)
    }

    private func names() -> [MapTag] {
        guard let map, let scale, isShowing else { return [] }
        if let (hit, point) = hit {
            if !hit.cities.isEmpty {
                let total = counts.filter { count in hit.cities.contains { $0.id == count.city.id } }.reduce(0) { $0 + $1.entries }
                return [MapTag(id: hit.id, title: Self.list(hit.cities.map(\.title)), detail: "\(total.formatted()) \(total == 1 ? "adventure" : "adventures")", point: point)]
            }
            // A journey's places have their names beside them already, unless there wasn't room.
            if isJourney {
                guard let name = hit.place, titles[String(hit.id.dropFirst("place ".count))]?.shown != true else { return [] }
                return [MapTag(id: hit.id, title: name, point: point)]
            }
            return [MapTag(id: hit.id, title: hit.trips.count > 1 ? hit.place ?? Self.title(of: hit.trips) : Self.title(of: hit.trips), detail: Self.detail(of: hit.trips), point: point,
                           lines: hit.id.hasPrefix("place") ? lit(Set(hit.trips.map(\.id))) : [])]
        }
        guard preview.trips.count == 1, let trip = preview.trips.first.flatMap({ journeys[$0] }), let network else { return [] }
        let rect = map.drawnMapRect, sight = sight.insetBy(dx: 12, dy: 12)
        var seen: Set<TripNetwork.Spot> = []
        let lines = lit([trip.id])
        return trip.places.compactMap { name, place in
            guard let name, let host = network.hosts[.init(place)], seen.insert(host).inserted else { return nil }
            let point = rect.point(of: host.point, scale: scale)
            // One in sight has its name there already.
            if sight.contains(point) { return nil }
            // It's somewhere past the edge, so next to where its line leaves the view.
            for edge in network.edges.values where edge.trips.contains(trip.id) && (edge.from == host || edge.to == host) {
                let other = edge.from == host ? edge.to : edge.from, b = rect.point(of: other.point, scale: scale)
                let a = CGPoint(x: b.x + remainder(host.x - other.x, MKMapSize.world.width) * scale, y: b.y + (host.y - other.y) * scale)
                if let t = (1...60).first(where: { sight.contains(TripNetwork.arc(a, b, Double($0) / 60, arch: edge.arch)) }) {
                    return MapTag(id: "\(host.x) \(host.y)", title: name, point: TripNetwork.arc(a, b, Double(t) / 60, arch: edge.arch), below: true, lines: lines)
                }
            }
            return nil
        }
    }

    /// Points along the lines these trips take, or along all the ones that show.
    private func lit(_ trips: Set<DateInterval>?) -> [CGPoint] {
        guard let map, let scale, let network else { return [] }
        let rect = map.drawnMapRect
        return network.edges.values.filter { edge in trips.map { !edge.trips.isDisjoint(with: $0) } ?? edge.isMain }.flatMap { edge -> [CGPoint] in
            let a = rect.point(of: edge.from.point, scale: scale)
            let b = CGPoint(x: a.x + remainder(edge.to.x - edge.from.x, MKMapSize.world.width) * scale, y: a.y + (edge.to.y - edge.from.y) * scale)
            guard let shown = Self.visible(a, b, 0...1, arch: edge.arch, in: bounds) else { return [] }
            return (0...30).map { TripNetwork.arc(a, b, shown.lowerBound + (shown.upperBound - shown.lowerBound) * Double($0) / 30, arch: edge.arch) }
        }
    }

    /// The trip, or where they all went, most often first.
    static func title(of trips: [TripJourney]) -> String {
        if trips.count == 1 { return trips[0].title ?? "Trip" }
        var uses: [String: Int] = [:]
        for name in trips.flatMap({ $0.places.compactMap(\.name) }) { uses[name, default: 0] += 1 }
        return list(uses.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key))
    }

    /// As in "6 trips · 2014 – 2026".
    static func detail(of trips: [TripJourney]) -> String {
        if trips.count == 1 { return trips[0].dates }
        let years = trips.map(\.year), first = years.min() ?? 0, last = years.max() ?? 0
        return "\(trips.count) trips · \(first == last ? "\(first)" : "\(first) – \(last)")"
    }

    /// Which Portland is plain from where it is.
    private static func short(_ name: String) -> String { name.replacing(#/ \(.*\)$/#, with: "") }

    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: "Trips"
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        default: "\(names[0]) and \(names.count - 1) more"
        }
    }

    // MARK: Pictures

    private func set(_ image: CGImage?, on layer: CALayer) {
        let scale = pixels
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image
        layer.contentsScale = scale
        layer.bounds = CGRect(x: 0, y: 0, width: Double(image?.width ?? 0) / scale, height: Double(image?.height ?? 0) / scale)
        CATransaction.commit()
    }

    private static func picture(_ size: CGSize, scale: Double, _ draw: (CGPoint, CGContext) -> Void) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(CGPoint(x: Double(width) / scale / 2, y: Double(height) / scale / 2), context)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    private static func home(scale: Double) -> CGImage? {
        picture(CGSize(width: 26, height: 26), scale: scale) { center, _ in
            let circle = NSBezierPath(ovalIn: CGRect(x: center.x - 10, y: center.y - 10, width: 20, height: 20))
            NSColor(srgbRed: 0.07, green: 0.09, blue: 0.15, alpha: 0.92).setFill()
            circle.fill()
            NSColor.white.withAlphaComponent(0.92).setStroke()
            circle.lineWidth = 1.4
            circle.stroke()
            let look = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold).applying(.init(paletteColors: [.white]))
            guard let house = NSImage(systemSymbolName: "house.fill", accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return }
            house.draw(in: CGRect(x: center.x - house.size.width / 2, y: center.y - house.size.height / 2 + 0.5, width: house.size.width, height: house.size.height))
        }
    }

    private func picture(of total: Int) -> CGImage? {
        if let known = pictures[total] { return known }
        let radius = CountGroup.radius(total), glow = radius + 9 + 5 * min(1, log2(Double(total) + 1) / 8)
        let image = Self.picture(CGSize(width: glow * 2, height: glow * 2), scale: pixels) { center, context in
            let green = [CGColor(srgbRed: 0.35, green: 1, blue: 0.1, alpha: 0.62), CGColor(srgbRed: 0.3, green: 0.95, blue: 0.05, alpha: 0.2),
                         CGColor(srgbRed: 0.25, green: 0.9, blue: 0, alpha: 0)]
            if let light = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: green as CFArray, locations: [0, 0.42, 1]) {
                context.drawRadialGradient(light, startCenter: center, startRadius: radius - 1, endCenter: center, endRadius: glow, options: [])
            }
            let circle = NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            NSColor(srgbRed: 0.08, green: 0.2, blue: 0.055, alpha: 0.94).setFill()
            circle.fill()
            NSColor(srgbRed: 0.553, green: 1, blue: 0.165, alpha: 1).setStroke()
            circle.lineWidth = 1.6
            circle.stroke()
            let size = total > 99 ? 15 : total > 20 ? 14 : 12.5, plain = NSFont.systemFont(ofSize: size, weight: .bold)
            let font = plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
            let text = NSAttributedString(string: total.formatted(), attributes: [.font: font, .foregroundColor: NSColor.white])
            // Centered by the height of a digit, not of a line.
            text.draw(at: CGPoint(x: center.x - text.size().width / 2, y: center.y - font.capHeight / 2 + font.descender))
        }
        pictures[total] = image
        return image
    }
}
#endif
