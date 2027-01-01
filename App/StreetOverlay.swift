import MapKit
import MagratheaKit

/// An immutable picture of where you've been: walked streets lit like neon, hotter the more days you've been there.
/// Build a new one off the main thread whenever the inputs change.
final class StreetOverlay: NSObject, MKOverlay, @unchecked Sendable {
    let coordinate: CLLocationCoordinate2D
    let boundingMapRect = MKMapRect.world

    fileprivate let selected: [Int]
    /// Streets you've walked, but not since the cutoff.
    fileprivate let faded: [Bool]
    fileprivate let index: StreetIndex
    /// 0 for no visit since the cutoff, then rising with the number of days there.
    fileprivate let warmth: [Float]
    /// What it takes to make the shortest lit bits about a block long, so a photo or two still shows from across town.
    /// Only for show. They don't count as explored.
    fileprivate let extensions: [Extension]
    /// The same places for the fog and light above the map.
    let atmosphere: Atmosphere
    /// The island they're on, if it is one.
    let whole: MKMapRect?

    fileprivate struct Extension {
        let points: [MKMapPoint]
        let warmth: Float
        let box: MKMapRect
    }

    /// `visits` holds one per segment per local day. Places not visited since `cutoff` fade and fog over.
    /// `explored` is how much of the city you've ever seen. Once that's most of it, the fog clears street by street,
    /// so you can find the rest. Until then, seeing some of a neighborhood counts for all of it.
    convenience init(segments: [StreetSegment], visits: [StreetVisit], cutoff: Date?,
                     referenceDate: Date, selected: Set<Int>, geometry: StreetIndex? = nil, places: Places? = nil, explored: Double = 1, whole: MKMapRect? = nil, city: City? = nil) {
        self.init(segments: StreetSegments(segments), visits: visits, cutoff: cutoff, referenceDate: referenceDate,
                  selected: selected, geometry: geometry, places: places, explored: explored, whole: whole, city: city)
    }

    init(segments: StreetSegments, visits: [StreetVisit], cutoff: Date?,
         referenceDate: Date, selected: Set<Int>, geometry: StreetIndex? = nil, places: Places? = nil, explored: Double = 1, whole: MKMapRect? = nil, city: City? = nil) {
        self.whole = whole
        self.selected = selected.filter(segments.indices.contains).sorted()
        index = geometry ?? StreetIndex(segments)
        coordinate = index.points.first?.coordinate ?? .init()

        var counts = [Int](repeating: 0, count: segments.count)
        var latest = [Date](repeating: .distantPast, count: segments.count)
        for visit in visits where segments.indices.contains(visit.segment) && visit.date <= referenceDate {
            if visit.date >= cutoff ?? .distantPast { counts[visit.segment] += 1 }
            latest[visit.segment] = max(latest[visit.segment], visit.date)
        }
        // Relative to the busiest streets in this period, so a month looks as alive as a lifetime.
        let walked = counts.filter { $0 > 0 }.sorted()
        let busiest = walked.isEmpty ? 4 : min(64, max(4, walked[walked.count * 99 / 100]))
        let warmth = counts.map { $0 == 0 ? 0 : min(1, 0.04 + 0.96 * log2(Float($0)) / log2(Float(busiest))) }
        self.warmth = warmth
        let faded = counts.indices.map { counts[$0] == 0 && latest[$0] > .distantPast }
        self.faded = faded
        extensions = Self.extensions(segments, index: index, warmth: warmth)
        let span = cutoff.map { max(1, referenceDate.timeIntervalSince($0)) }
        let reveal = counts.indices.map { i -> Float in
            guard counts[i] > 0 else { return 0 }
            guard let span else { return 1 }
            // The fog creeps back in toward the end.
            return 1 - 0.5 * smooth(0.6, 1, Float(referenceDate.timeIntervalSince(latest[i]) / span))
        }
        let stops = places.map { [index] in Self.stops($0, index: index, warmth: warmth, cutoff: cutoff, referenceDate: referenceDate) } ?? []
        let grid = CityGrid(index: index, reveal: reveal, remembered: latest.map { $0 > .distantPast }, stops: stops, broad: 1 - smooth(0.4, 0.6, Float(explored)))
        let chosen = Set(self.selected)
        var strands: [Atmosphere.Strand] = []
        for segment in counts.indices where warmth[segment] > 0 || faded[segment] || chosen.contains(segment) {
            let heat = chosen.contains(segment) ? 2 : faded[segment] ? -1 : warmth[segment]
            let seed = Float((segment &* 2_654_435_761) >> 8 & 0xFFFF) / 65_535
            let points = index.points[index.range(segment)]
            for (a, b) in zip(points, points.dropFirst()) {
                strands.append(.init(ax: Float(a.x - grid.origin.x), ay: Float(a.y - grid.origin.y),
                                     bx: Float(b.x - grid.origin.x), by: Float(b.y - grid.origin.y), warmth: heat, seed: seed))
            }
        }
        for piece in extensions {
            for (a, b) in zip(piece.points, piece.points.dropFirst()) {
                strands.append(.init(ax: Float(a.x - grid.origin.x), ay: Float(a.y - grid.origin.y),
                                     bx: Float(b.x - grid.origin.x), by: Float(b.y - grid.origin.y), warmth: piece.warmth, seed: 0.5))
            }
        }
        let beacons = stops.filter { $0.needed > 0.05 && !$0.isBrief }.map { stop in
            // The grid clears the fog near the city. Farther out it takes a light of its own.
            let near = grid.contains(stop.center)
            // Around its dot, not somewhere in between the places in it, where there may be nothing.
            return Atmosphere.Beacon(x: Float(stop.middle.x - grid.origin.x), y: Float(stop.middle.y - grid.origin.y), reach: Float(stop.reach * (near ? 1.3 : 1)),
                                     clear: near || !stop.isMarked ? 0 : stop.weight * stop.needed * (1 - 0.5 * smooth(0.6, 1, stop.age)),
                                     warmth: min(1, 0.04 + 0.96 * log2(Float(stop.days)) / log2(Float(busiest))),
                                     alone: stop.alone, crowd: stop.crowd, glow: stop.weight * stop.needed * (near ? 0.6 : 1) * (0.4 + 0.6 * smooth(3, 15, Float(stop.photos))))
        }
        var atmosphere = grid.atmosphere(strands: strands, beacons: beacons)
        atmosphere.dots = Self.dots(stops, hubs: places?.hubs ?? [], index: index, warmth: warmth, cutoff: cutoff, referenceDate: referenceDate)
        atmosphere.city = city
        self.atmosphere = atmosphere
        super.init()
    }

    /// Lights connected bits of street shorter than a block a little farther each way, the way you'd keep walking.
    private static func extensions(_ segments: StreetSegments, index: StreetIndex, warmth: [Float]) -> [Extension] {
        let block = 110.0
        // Which lit sections touch.
        var parent: [Int: Int] = [:], length: [Int: Double] = [:]
        func root(_ node: Int) -> Int {
            var node = node
            while let up = parent[node], up != node { parent[node] = parent[up] ?? up; node = up }
            return node
        }
        let lit = segments.indices.filter { warmth[$0] > 0 }
        for i in lit {
            let a = root(segments[i].a), b = root(segments[i].b)
            parent[a] = a
            parent[b] = a
            length[a] = (length[a] ?? 0) + (a == b ? 0 : length[b] ?? 0) + segments[i].meters
        }
        let short = Dictionary(grouping: lit) { root(segments[$0].a) }.filter { (length[$0.key] ?? block) < block }
        return short.values.flatMap { group -> [Extension] in
            guard let first = group.first, let start = index.points[index.range(first)].first else { return [] }
            let unit = 1 / MKMetersPerMapPointAtLatitude(start.coordinate.latitude)
            var nearby: [Int: [Int]] = [:]
            index.visit(MKMapRect(x: start.x - 2 * block * unit, y: start.y - 2 * block * unit, width: 4 * block * unit, height: 4 * block * unit)) { i in
                nearby[segments[i].a, default: []].append(i)
                if segments[i].b != segments[i].a { nearby[segments[i].b, default: []].append(i) }
            }
            var ends: [Int: (count: Int, segment: Int)] = [:]
            for i in group { for node in [segments[i].a, segments[i].b] { ends[node] = ((ends[node]?.count ?? 0) + 1, i) } }
            let loose = ends.filter { $0.value.count == 1 }.sorted { $0.key < $1.key }
            guard !loose.isEmpty else { return [] }
            let missing = block - group.reduce(0) { $0 + segments[$1].meters }
            let heat = group.map { warmth[$0] }.max() ?? 0
            var used = Set(group)
            return loose.prefix(2).compactMap { end in
                var node = end.key, last = end.value.segment, left = missing / Double(min(2, loose.count)) * unit, line: [MKMapPoint] = []
                /// The points of a section, starting at a node.
                func points(_ i: Int, from node: Int) -> [MKMapPoint] {
                    let points = Array(index.points[index.range(i)])
                    return segments[i].a == node ? points : points.reversed()
                }
                while left > 0 {
                    let arriving = points(last, from: node)
                    guard arriving.count > 1 else { break }
                    let heading = atan2(arriving[0].y - arriving[1].y, arriving[0].x - arriving[1].x)
                    func turn(_ i: Int) -> Double {
                        let next = points(i, from: node)
                        guard next.count > 1 else { return .infinity }
                        // Staying on the street beats going straight.
                        let same = !segments[i].name.isEmpty && segments[i].name == segments[last].name
                        return abs(remainder(atan2(next[1].y - next[0].y, next[1].x - next[0].x) - heading, 2 * .pi)) - (same ? 1.2 : 0)
                    }
                    guard let next = (nearby[node] ?? []).filter({ !used.contains($0) }).min(by: { (turn($0), $0) < (turn($1), $1) }) else { break }
                    used.insert(next)
                    let path = points(next, from: node)
                    if line.isEmpty { line = [path[0]] }
                    for point in path.dropFirst() where left > 0 {
                        let from = line[line.count - 1], gap = hypot(point.x - from.x, point.y - from.y), part = gap > left ? left / gap : 1
                        line.append(MKMapPoint(x: from.x + (point.x - from.x) * part, y: from.y + (point.y - from.y) * part))
                        left -= gap
                    }
                    (node, last) = (segments[next].a == node ? segments[next].b : segments[next].a, next)
                }
                guard line.count > 1 else { return nil }
                let box = line.dropFirst().reduce(MKMapRect(origin: line[0], size: .init())) { $0.union(MKMapRect(origin: $1, size: .init())) }
                return Extension(points: line, warmth: heat, box: box)
            }
        }
    }

    /// Where you took a lot of photos, and where there's hardly anything around.
    private static func dots(_ stops: [Stop], hubs: [Places.Hub], index: StreetIndex, warmth: [Float], cutoff: Date?,
                             referenceDate: Date) -> NeonDots {
        let since = cutoff ?? .distantPast
        let busy = hubs.map { hub in (hub, hub.dates.count { $0 >= since && $0 <= referenceDate }) }.filter { $0.1 >= 20 }
        let most = log2(1 + Float(max(400, busy.map(\.1).max() ?? 0)))
        var items = busy.map { hub, count in NeonDots.Item(id: hub.id, place: hub.center, power: log2(1 + Float(count)) / most) }
        for stop in stops where stop.isMarked {
            if stop.isBrief {
                // Often through a plane window. Barely there, and only once about 6 km fits on screen.
                items.append(.init(id: stop.id, place: stop.middle, power: 0.2, light: 0.35 + 0.35 * stop.scarce,
                                   from: MKMetersPerMapPointAtLatitude(stop.middle.coordinate.latitude) / 9))
                continue
            }
            // Up to the size of a middling city.
            let power = 0.3 + 0.3 * min(1, log2(Float(stop.photos)) / 7) + 0.1 * min(1, Float(stop.days - 1) / 4)
            items.append(.init(id: stop.id, place: stop.middle, power: power, light: 0.55 + 0.45 * smooth(3, 15, Float(stop.photos))))
        }
        return NeonDots(items.map { item in
            var item = item
            item.around = around(item.place, index: index, warmth: warmth)
            return item
        })
    }

    private static func around(_ place: MKMapPoint, index: StreetIndex, warmth: [Float]) -> NeonDots.Around {
        let unit = MKMapPointsPerMeterAtLatitude(place.coordinate.latitude)
        var around = NeonDots.Around(nearest: 25 * unit)
        let reach = around.farthest
        index.visit(MKMapRect(x: place.x - reach, y: place.y - reach, width: 2 * reach, height: 2 * reach)) { segment in
            guard warmth[segment] > 0.25 else { return }
            let points = index.points[index.range(segment)]
            for (a, b) in zip(points, points.dropFirst()) {
                // In short steps, or a long block would count all at one distance.
                let length = hypot(b.x - a.x, b.y - a.y), steps = max(1, Int((length / (15 * unit)).rounded(.up)))
                for step in 0..<steps {
                    let t = (Double(step) + 0.5) / Double(steps)
                    around.add(length: length / Double(steps), at: hypot(a.x + (b.x - a.x) * t - place.x, a.y + (b.y - a.y) * t - place.y),
                               warmth: warmth[segment])
                }
            }
        }
        return around
    }

    /// A neighborhood where you took photos, whether or not it has mapped streets.
    fileprivate struct Stop {
        let id: String
        let center: MKMapPoint
        /// Where most of the photos are, instead of somewhere in between.
        let middle: MKMapPoint
        let photos: Int
        /// Too few photos to point out from far away.
        var isBrief: Bool { photos <= 3 }
        /// Whether it gets a dot. A walk shows well enough on its own. A photo or two doesn't, even on a street, and
        /// neither does anywhere off the streets, however much is around it.
        var isMarked: Bool { !adrift && (offStreet > 0.4 || alone > 0.5 && squares.count <= 3) }
        let adrift: Bool
        /// 1 if there's hardly anything else in the city, and 0 if there's plenty.
        let scarce: Float
        /// The middles of the squares in it.
        let squares: [MKMapPoint]
        let days: Int
        /// 0 to 1 for how surely you were there, rather than passing through.
        let weight: Float
        /// 0 to 1 for how much it takes a light to find it. Lit streets speak for themselves.
        let needed: Float
        /// 1 where none of your streets are nearby.
        let offStreet: Float
        let alone: Float, crowd: Float
        /// 0 for just now, 1 for the cutoff.
        let age: Float
        /// In map units.
        let reach: Double
    }

    /// Nearby squares share the light of the busiest one, so an afternoon in a neighborhood isn't a string of dots.
    private static func stops(_ places: Places, index: StreetIndex, warmth: [Float], cutoff: Date?, referenceDate: Date) -> [Stop] {
        struct Square: Hashable { let x, y: Int }
        let since = cutoff ?? .distantPast
        var recent: [(spot: Places.Spot, days: [Date])] = []
        for spot in places.spots {
            let days = spot.days.filter { $0 >= since && $0 <= referenceDate }
            if !days.isEmpty { recent.append((spot, days)) }
        }
        recent.sort { ($0.days.count, $0.spot.photos, $0.spot.x, $0.spot.y) > ($1.days.count, $1.spot.photos, $1.spot.x, $1.spot.y) }
        let known = Set(recent.map { Square(x: $0.spot.x, y: $0.spot.y) })
        var waiting = Dictionary(uniqueKeysWithValues: recent.enumerated().map { (Square(x: $1.spot.x, y: $1.spot.y), $0) })
        var lit = Set<Square>()
        for segment in warmth.indices where warmth[segment] > 0 {
            for point in index.points[index.range(segment)] { lit.insert(Square(x: Int(point.x / places.cell), y: Int(point.y / places.cell))) }
        }
        /// 1 if there's hardly anything to show, and 0 if there's plenty.
        let scarce = 1 - smooth(8, 50, Float(recent.count))
        return recent.compactMap { spot, _ in
            guard waiting[Square(x: spot.x, y: spot.y)] != nil else { return nil }
            var center = MKMapPoint(), mass = 0.0, squares: [MKMapPoint] = [], days = Set<Int>(), last = since, photos = 0, stay = 0.0, adrift = true
            var neighbors = -1, streets = 0
            for x in spot.x - 4...spot.x + 4 {
                for y in spot.y - 4...spot.y + 4 {
                    let square = Square(x: x, y: y)
                    if known.contains(square) { neighbors += 1 }
                    if lit.contains(square) { streets += 1 }
                    guard (x - spot.x) * (x - spot.x) + (y - spot.y) * (y - spot.y) <= 10, let i = waiting.removeValue(forKey: square) else { continue }
                    let part = recent[i], share = sqrt(Double(part.spot.photos))
                    center.x += part.spot.center.x * share
                    center.y += part.spot.center.y * share
                    mass += share
                    squares.append(part.spot.center)
                    days.formUnion(part.days.map { Int($0.timeIntervalSinceReferenceDate / 86_400) })
                    last = max(last, part.days.max() ?? last)
                    photos += part.spot.photos
                    stay = max(stay, part.spot.stay)
                    adrift = adrift && part.spot.adrift
                }
            }
            let crowd = Float(neighbors) / 80, alone = 1 - smooth(0.04, 0.2, crowd)
            // One photo, or a burst of them, could be from a passing ferry. Staying a while or coming back makes it a place.
            // When that's nearly all there is, it's what you remember the city by.
            let weight = max(0.6 * scarce, min(1, 0.1 + 0.03 * Float(min(8, photos - 1)) + 0.75 * smooth(60, 480, Float(stay)) + 0.2 * Float(days.count - 1)))
                * (adrift ? 0.3 : 1)
            let offStreet = 1 - smooth(0, 6, Float(streets))
            return Stop(id: "stop \(spot.x) \(spot.y)", center: MKMapPoint(x: center.x / mass, y: center.y / mass), middle: spot.center,
                        photos: photos, adrift: adrift, scarce: scarce, squares: squares, days: days.count, weight: weight,
                        needed: max(alone, offStreet), offStreet: offStreet, alone: alone, crowd: crowd,
                        age: cutoff.map { Float(referenceDate.timeIntervalSince(last) / max(1, referenceDate.timeIntervalSince($0))) } ?? 0,
                        reach: places.cell * (0.85 + 0.5 * Double(alone)) * (1 + 0.7 * Double(smooth(1, 6, Float(squares.count)))))
        }
    }

    func makeRenderer() -> MKOverlayRenderer { StreetRenderer(overlay: self) }

    /// Cyan, electric blue, violet, then hot pink for the streets you know best. AtmosphereView uses the same colors.
    static func color(_ warmth: Float) -> SIMD3<Float> {
        let t = max(0, min(0.9999, warmth)) * Float(palette.count - 1)
        let i = Int(t)
        return palette[i] + (palette[i + 1] - palette[i]) * (t - Float(i))
    }
    private static let palette: [SIMD3<Float>] = [
        [0, 0.85, 1], [0.16, 0.45, 1], [0.55, 0.25, 1], [1, 0.18, 0.78], [1, 0.36, 0.42]
    ]

    /// Points across for an average street. Grows as blocks become readable.
    static func baseWidth(zoomScale: Double) -> Double { 1.5 + 3.1 * Double(smooth(-7, -3, Float(log2(zoomScale)))) }

    func nearest(to point: MKMapPoint, tolerance: Double) -> Int? { index.nearest(to: point, tolerance: tolerance) }
}

/// Projected geometry in flat arrays, under a packed R-tree built in Morton order.
struct StreetIndex: Sendable {
    private struct Box {
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity

        mutating func add(_ other: Box) {
            minX = min(minX, other.minX); minY = min(minY, other.minY)
            maxX = max(maxX, other.maxX); maxY = max(maxY, other.maxY)
        }

        func intersects(_ rect: MKMapRect) -> Bool {
            maxX >= rect.minX && minX <= rect.maxX && maxY >= rect.minY && minY <= rect.maxY
        }
    }

    private static let fanout = 16
    private(set) var points: [MKMapPoint] = []
    // Half-size, since the largest has nearly a million sections.
    private var starts: [Int32] = [0]
    private var order: [Int32] = []
    /// The four points with the smallest x, smallest y, largest x and largest y, relative to the section.
    private var extrema: [SIMD4<UInt8>] = []
    private var wideBounds: [Int: Box] = [:]
    private var extent = Box()
    /// `levels[0]` bounds runs of `order`; each later level bounds runs of the one before.
    private var levels: [[Box]] = []

    init(_ segments: [StreetSegment]) {
        self.init(StreetSegments(segments))
    }

    init(_ segments: StreetSegments) {
        self.init(segments, checkCancellation: {})
    }

    init(_ segments: StreetSegments, checkCancellation: () throws -> Void) rethrows {
        let count = segments.count
        starts.reserveCapacity(count + 1)
        order.reserveCapacity(count)
        extrema.reserveCapacity(count)
        // Exactly, or growing it would briefly take twice the room.
        points.reserveCapacity(segments.pointCount)
        var keys = [UInt64](repeating: 0, count: count)
        for (i, segment) in segments.enumerated() {
            if i.isMultiple(of: 4096) { try checkCancellation() }
            var box = Box()
            var offsets = SIMD4<Int32>()
            let start = points.count
            for pair in segment.points {
                let coordinate = CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0])
                guard CLLocationCoordinate2DIsValid(coordinate) else { continue }
                let point = MKMapPoint(coordinate)
                let offset = Int32(points.count - start)
                if point.x < box.minX { box.minX = point.x; offsets.x = offset }
                if point.y < box.minY { box.minY = point.y; offsets.y = offset }
                if point.x > box.maxX { box.maxX = point.x; offsets.z = offset }
                if point.y > box.maxY { box.maxY = point.y; offsets.w = offset }
                points.append(point)
            }
            starts.append(Int32(points.count))
            if offsets.max() < Int32(UInt8.max) {
                extrema.append(SIMD4<UInt8>(truncatingIfNeeded: offsets))
            } else {
                extrema.append(SIMD4(repeating: UInt8.max))
                wideBounds[i] = box
            }
            guard points.count > start else { continue }
            extent.add(box)
            keys[i] = Self.spread((box.minX + box.maxX) / 2) | Self.spread((box.minY + box.maxY) / 2) << 1
            order.append(Int32(i))
        }
        try checkCancellation()
        order.sort { keys[Int($0)] < keys[Int($1)] }
        try checkCancellation()
        guard !order.isEmpty else { return }
        var level = Self.group(order.lazy.map { [self] in box(of: Int($0)) })
        levels.append(level)
        while level.count > Self.fanout {
            level = Self.group(level)
            levels.append(level)
        }
    }

    private static func spread(_ value: Double) -> UInt64 {
        var x = UInt64(max(0, min(value, 268_435_455))) >> 4
        x = (x | x << 16) & 0x0000_FFFF_0000_FFFF
        x = (x | x << 8) & 0x00FF_00FF_00FF_00FF
        x = (x | x << 4) & 0x0F0F_0F0F_0F0F_0F0F
        x = (x | x << 2) & 0x3333_3333_3333_3333
        return (x | x << 1) & 0x5555_5555_5555_5555
    }

    private static func group(_ children: some RandomAccessCollection<Box>) -> [Box] {
        stride(from: 0, to: children.count, by: fanout).map { start in
            var box = Box()
            for child in children.dropFirst(start).prefix(fanout) { box.add(child) }
            return box
        }
    }

    func range(_ segment: Int) -> Range<Int> { Int(starts[segment])..<Int(starts[segment + 1]) }

    var corners: (low: MKMapPoint, high: MKMapPoint)? {
        guard !points.isEmpty else { return nil }
        return (.init(x: extent.minX, y: extent.minY), .init(x: extent.maxX, y: extent.maxY))
    }

    private func box(of segment: Int) -> Box {
        let edge = extrema[segment]
        if edge.x == .max { return wideBounds[segment]! }
        let start = Int(starts[segment])
        return Box(minX: points[start + Int(edge.x)].x, minY: points[start + Int(edge.y)].y,
                   maxX: points[start + Int(edge.z)].x, maxY: points[start + Int(edge.w)].y)
    }

    /// The index of the closest segment within `tolerance` map units of `point`.
    func nearest(to point: MKMapPoint, tolerance: Double) -> Int? {
        guard point.x.isFinite, point.y.isFinite, tolerance >= 0 else { return nil }
        let world = MKMapSize.world.width
        var x = point.x.truncatingRemainder(dividingBy: world)
        if x < 0 { x += world }
        let place = MKMapPoint(x: x, y: point.y)
        var best: Int?, closest = tolerance
        visit(MKMapRect(x: x - tolerance, y: point.y - tolerance, width: 2 * tolerance, height: 2 * tolerance)) { segment in
            let distance = distance(from: place, to: segment)
            if distance <= closest {
                closest = distance
                best = segment
            }
        }
        return best
    }

    /// In map units.
    func distance(from point: MKMapPoint, to segment: Int) -> Double {
        let range = range(segment)
        var previous = points[range.lowerBound], closest = Double.infinity
        for next in points[range] {
            let dx = next.x - previous.x, dy = next.y - previous.y
            let length = dx * dx + dy * dy
            let t = length > 0 ? min(1, max(0, ((point.x - previous.x) * dx + (point.y - previous.y) * dy) / length)) : 0
            closest = min(closest, hypot(previous.x + t * dx - point.x, previous.y + t * dy - point.y))
            previous = next
        }
        return closest
    }

    func visit(_ rect: MKMapRect, _ body: (Int) -> Void) {
        guard let top = levels.indices.last else { return }
        for node in levels[top].indices { visit(rect, level: top, node: node, body) }
    }

    private func visit(_ rect: MKMapRect, level: Int, node: Int, _ body: (Int) -> Void) {
        guard levels[level][node].intersects(rect) else { return }
        let start = node * Self.fanout
        if level == 0 {
            for segment in order[start..<min(start + Self.fanout, order.count)]
            where box(of: Int(segment)).intersects(rect) { body(Int(segment)) }
        } else {
            for child in start..<min(start + Self.fanout, levels[level - 1].count) {
                visit(rect, level: level - 1, node: child, body)
            }
        }
    }
}

/// Coarse, soft grid of a city's streets and how well they're known. Fog has no edges, so neither does this.
private struct CityGrid {
    /// Reveal and memory, from 0 to 1.
    private var cells: [SIMD2<Float>] = []
    private(set) var origin = MKMapPoint()
    private var cell = 1.0
    private var width = 0, height = 0

    /// `broad` is how much a street clears the neighborhood around it.
    init(index: StreetIndex, reveal: [Float], remembered: [Bool], stops: [StreetOverlay.Stop], broad: Float) {
        guard let (low, high) = index.corners else { return }
        let metersPerPoint = MKMetersPerMapPointAtLatitude(low.coordinate.latitude)
        // Neighboring towns count too.
        let margin = 8_000 / metersPerPoint
        origin = MKMapPoint(x: low.x - margin, y: low.y - margin)
        let across = high.x - low.x + 2 * margin, down = high.y - low.y + 2 * margin
        cell = max(60 / metersPerPoint, sqrt(across * down / 400_000))
        width = Int(across / cell) + 1
        height = Int(down / cell) + 1
        cells = [SIMD2<Float>](repeating: .zero, count: width * height)
        for segment in reveal.indices {
            guard remembered[segment] else { continue }
            let value = SIMD2(reveal[segment], 1)
            let points = index.points[index.range(segment)]
            guard var last = points.first else { continue }
            for point in points {
                let steps = max(1, Int(hypot(point.x - last.x, point.y - last.y) / cell * 1.5))
                for step in 0...steps {
                    let t = Double(step) / Double(steps)
                    let x = Int((last.x + (point.x - last.x) * t - origin.x) / cell)
                    let y = Int((last.y + (point.y - last.y) * t - origin.y) / cell)
                    cells[y * width + x] = pointwiseMax(cells[y * width + x], value)
                }
                last = point
            }
        }
        let streets = cells
        for _ in 0..<3 { blur(2) }
        // One visit thins the fog. A well-walked area burns it off.
        let close = cells.map { $0 / ($0 + 0.06) }
        // Neighborhoods: half clear for a few blocks, and all of it for a good walk.
        let meters = cell * metersPerPoint, spread = 600.0
        let half = Float(300 * meters / (2 * .pi * spread * spread))
        func neighborhoods(_ marks: [SIMD2<Float>]) -> [SIMD2<Float>] {
            cells = marks
            for _ in 0..<3 { blur(max(2, Int((spread / meters).rounded()))) }
            return ragged(meters: Float(meters)) {
                let share = $0 / ($0 + half)
                // Where it's thin the edge wanders. The middle of a clearing stays clear.
                let low = 0.16 - 0.5 * $1, high = low + 0.62
                return SIMD2(smooth(low, high, share.x), smooth(low, high, share.y)) * SIMD2(smooth(0, 0.1, share.x), smooth(0, 0.1, share.y))
            }
        }
        let walked = neighborhoods(streets)
        // Places without mapped streets, each as good as a few hundred meters of walking. Passing through hardly counts.
        var marks = [SIMD2<Float>](repeating: .zero, count: cells.count)
        for stop in stops {
            let value = stop.offStreet * stop.weight * stop.weight * SIMD2(1 - 0.5 * smooth(0.6, 1, stop.age), 1)
            for square in stop.squares where contains(square) {
                let x = Int((square.x - origin.x) / cell - 0.5), y = Int((square.y - origin.y) / cell - 0.5)
                for i in [y * width + x, y * width + x + 1, (y + 1) * width + x, (y + 1) * width + x + 1] where marks.indices.contains(i) {
                    marks[i] = pointwiseMax(marks[i], value)
                }
            }
        }
        let visited = neighborhoods(marks)
        let justified = reasons(streets, stops, meters: Float(meters))
        cells = close.indices.map {
            var known = pointwiseMax(pointwiseMax(close[$0], broad * walked[$0]), visited[$0])
            known.x = min(known.x, justified[$0])
            return known
        }
    }

    /// How clear it may be at most, from 0 to 1. A clearing needs something to see in it: a lit street or a dot, no farther
    /// off than a neighborhood reaches. Blurs alone clear farther the more there is, out to places with nothing at all.
    private func reasons(_ streets: [SIMD2<Float>], _ stops: [StreetOverlay.Stop], meters: Float) -> [Float] {
        /// About how far a street or a place reaches, and a photo or two.
        let neighborhood: Float = 500, spot: Float = 190
        /// How many meters each cell is inside the reach of something, and that something's reach.
        var slack = streets.map { SIMD2($0.x > 0 ? neighborhood : -1_000, neighborhood) }
        for stop in stops where stop.isMarked {
            // A photo or two only clears the spot itself.
            let reach = stop.isBrief ? spot : neighborhood
            for square in stop.squares where contains(square) {
                let i = Int((square.y - origin.y) / cell) * width + Int((square.x - origin.x) / cell)
                if reach > slack[i].x { slack[i] = SIMD2(reach, reach) }
            }
        }
        // Carried outward from cell to cell, across and then back.
        let straight = meters, slant = meters * Float(2).squareRoot()
        slack.withUnsafeMutableBufferPointer { slack in
            for (step, rows, columns) in [(1, Array(0..<height), Array(0..<width)), (-1, Array((0..<height).reversed()), Array((0..<width).reversed()))] {
                for y in rows {
                    for x in columns {
                        let i = y * width + x
                        var best = slack[i]
                        func offer(_ from: Int, _ distance: Float) {
                            if slack[from].x - distance > best.x { best = SIMD2(slack[from].x - distance, slack[from].y) }
                        }
                        if x - step >= 0, x - step < width { offer(i - step, straight) }
                        if y - step >= 0, y - step < height {
                            let row = i - step * width
                            offer(row, straight)
                            if x > 0 { offer(row - 1, slant) }
                            if x < width - 1 { offer(row + 1, slant) }
                        }
                        slack[i] = best
                    }
                }
            }
        }
        // A plain distance would leave circles and arcs. So the reach varies from place to place, the distance is bent
        // into bays and spits, and the edge is torn. It all stays put on the ground.
        return slack.indices.map { i -> Float in
            let reach = slack[i].y, size = reach / neighborhood
            guard slack[i].x > -600 * size - 130 else { return 0 }
            let place = SIMD2(Float(i % width), Float(i / width)) * meters
            // Smaller clearings are torn finer, down to about what the grid can hold.
            let grain = max(0.45, size)
            let bend = SIMD2(Self.noise(place / (420 * grain) + 19), Self.noise(place / (420 * grain) + 101)) * (170 * size / meters)
            let x = min(max(0, Float(i % width) + bend.x), Float(width - 1) - 0.001), y = min(max(0, Float(i / width) + bend.y), Float(height - 1) - 0.001)
            let j = Int(y) * width + Int(x), tx = x - x.rounded(.down), ty = y - y.rounded(.down)
            let top = slack[j].x + (slack[j + 1].x - slack[j].x) * tx
            let bottom = slack[j + width].x + (slack[j + width + 1].x - slack[j + width].x) * tx
            let wander = 220 * Self.noise(place / (800 * grain) + 61) + 120 * Self.noise(place / (300 * grain) + 5) + 70 * Self.noise(place / (150 * grain) + 37)
            // Never so narrow that the grid shows as steps.
            let soft = max(130, 180 * size)
            return smooth(-soft, soft, top + (bottom - top) * ty + wander * size)
        }
    }

    func contains(_ point: MKMapPoint) -> Bool {
        (origin.x + cell..<origin.x + cell * Double(max(3, width) - 1)).contains(point.x) && (origin.y + cell..<origin.y + cell * Double(max(3, height) - 1)).contains(point.y)
    }

    func atmosphere(strands: [Atmosphere.Strand], beacons: [Atmosphere.Beacon]) -> Atmosphere {
        guard !cells.isEmpty else { return .empty }
        var pixels = Data(count: cells.count * 2)
        pixels.withUnsafeMutableBytes { bytes in
            for (i, known) in cells.enumerated() {
                bytes[i * 2] = UInt8(known.x * 255)
                bytes[i * 2 + 1] = UInt8(known.y * 255)
            }
        }
        return Atmosphere(pixels: pixels, width: width, height: height, origin: origin,
                          size: MKMapSize(width: Double(width) * cell, height: Double(height) * cell), strands: strands, beacons: beacons)
    }

    /// Blurs spread evenly in every direction, so they leave circles. This pulls their edges into bays and spits that
    /// stay put on the ground. `shape` gets what's there, and noise from about -1 to 1.
    private func ragged(meters: Float, _ shape: (SIMD2<Float>, Float) -> SIMD2<Float>) -> [SIMD2<Float>] {
        var result = [SIMD2<Float>](repeating: .zero, count: cells.count)
        let reach = 420 / meters
        cells.withUnsafeBufferPointer { cells in
            for y in 0..<height {
                for x in 0..<width where cells[y * width + x].y > 1e-5 {
                    let place = SIMD2(Float(x), Float(y)) * meters
                    let bend = SIMD2(Self.noise(place / 1_300 + 11) + 0.5 * Self.noise(place / 520 + 47), Self.noise(place / 1_300 + 83) + 0.5 * Self.noise(place / 520 + 131))
                    let fx = min(max(0, Float(x) + bend.x * reach), Float(width - 1) - 0.001), fy = min(max(0, Float(y) + bend.y * reach), Float(height - 1) - 0.001)
                    let i = Int(fy) * width + Int(fx), tx = fx - fx.rounded(.down), ty = fy - fy.rounded(.down)
                    let right = min(i + 1, cells.count - 1), below = min(i + width, cells.count - 1), across = min(i + width + 1, cells.count - 1)
                    let top = cells[i] + (cells[right] - cells[i]) * tx, bottom = cells[below] + (cells[across] - cells[below]) * tx
                    result[y * width + x] = shape(top + (bottom - top) * ty, 0.6 * Self.noise(place / 900 + 29) + 0.4 * Self.noise(place / 340 + 7))
                }
            }
        }
        return result
    }

    /// Smooth random values from -1 to 1, one unit apart.
    private static func noise(_ p: SIMD2<Float>) -> Float {
        let floor = p.rounded(.down), f = p - floor, u = f * f * (3 - 2 * f)
        let x = Int32(floor.x), y = Int32(floor.y)
        func corner(_ x: Int32, _ y: Int32) -> Float {
            var h = UInt32(bitPattern: x) &* 374_761_393 &+ UInt32(bitPattern: y) &* 668_265_263
            h = (h ^ (h >> 13)) &* 1_274_126_177
            return Float((h ^ (h >> 16)) & 0xFFFF) / 32_767.5 - 1
        }
        let top = corner(x, y) + (corner(x + 1, y) - corner(x, y)) * u.x
        let bottom = corner(x, y + 1) + (corner(x + 1, y + 1) - corner(x, y + 1)) * u.x
        return top + (bottom - top) * u.y
    }

    /// One box blur in each direction. Three passes look Gaussian.
    private mutating func blur(_ radius: Int) {
        let scale = 1 / Float(2 * radius + 1)
        func pass(_ source: [SIMD2<Float>], lines: Int, length: Int, line: Int, step: Int) -> [SIMD2<Float>] {
            var result = source
            source.withUnsafeBufferPointer { source in
                result.withUnsafeMutableBufferPointer { result in
                    for l in 0..<lines {
                        let start = l * line
                        var sum = SIMD2<Float>.zero
                        for i in 0..<min(radius, length) { sum += source[start + i * step] }
                        for i in 0..<length {
                            if i + radius < length { sum += source[start + (i + radius) * step] }
                            if i - radius - 1 >= 0 { sum -= source[start + (i - radius - 1) * step] }
                            result[start + i * step] = pointwiseMax(sum * scale, .zero)
                        }
                    }
                }
            }
            return result
        }
        cells = pass(cells, lines: height, length: width, line: width, step: 1)
        cells = pass(cells, lines: width, length: height, line: 1, step: width)
    }
}

@inline(__always)
func smooth(_ low: Float, _ high: Float, _ x: Float) -> Float {
    let t = max(0, min(1, (x - low) / (high - low)))
    return t * t * (3 - 2 * t)
}

private final class StreetRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard zoomScale > 0, let streets = overlay as? StreetOverlay else { return }
        let unit = 1 / Double(zoomScale) // Map units per screen point.
        let closeness = Double(smooth(-7, -3, Float(log2(Double(zoomScale)))))
        let base = StreetOverlay.baseWidth(zoomScale: Double(zoomScale))
        /// Fifteen widths, from a thread to a boulevard. AtmosphereView lights them at the same widths.
        func width(_ tier: Int) -> Double { base * (0.55 + 1.75 * Double(tier) / 14) }
        let reach = (width(14) * 2 + 14) * unit
        var tiers = [[Int]](repeating: [], count: 15), faded: [Int] = []
        streets.index.visit(mapRect.insetBy(dx: -reach, dy: -reach)) { segment in
            let warmth = streets.warmth[segment]
            if warmth > 0 { tiers[Int((warmth * 14).rounded())].append(segment) }
            else if streets.faded[segment] { faded.append(segment) }
        }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        stroke(context, paths(faded, streets.index, unit: unit), CGColor(srgbRed: 0.42, green: 0.52, blue: 0.74, alpha: 0.5), base * 0.5 * unit)
        var shapes = tiers.map { paths($0, streets.index, unit: unit) }
        for piece in streets.extensions where piece.box.insetBy(dx: -reach, dy: -reach).intersects(mapRect) {
            let path = CGMutablePath()
            path.addLines(between: piece.points.map(point(for:)))
            shapes[Int((piece.warmth * 14).rounded())].append(path)
        }
        func color(_ tier: Int, white: Float, alpha: Double) -> CGColor {
            let c = StreetOverlay.color(Float(tier) / 14)
            let mixed = c + (SIMD3(repeating: 1) - c) * white
            return CGColor(srgbRed: CGFloat(mixed.x), green: CGFloat(mixed.y), blue: CGFloat(mixed.z), alpha: alpha)
        }
        if closeness > 0.15 {
            for (tier, shape) in shapes.enumerated() {
                stroke(context, shape, color(tier, white: 0, alpha: 0.26 * closeness), (width(tier) * 1.5 + 4) * unit)
            }
        }
        // From far away the busiest streets pile up into one bright patch, so they're turned down there.
        func piled(_ tier: Int) -> Double { Double(tier) / 14 * (1 - closeness) }
        for (tier, shape) in shapes.enumerated() {
            stroke(context, shape, color(tier, white: 0, alpha: (0.68 + 0.12 * Double(tier) / 14) * (1 - 0.5 * piled(tier))), width(tier) * unit)
        }
        // The bright gas inside the tube.
        for (tier, shape) in shapes.enumerated() where tier > 2 || closeness > 0.3 {
            // From far away these run together, so they're fainter there, or a busy city would turn white.
            stroke(context, shape, color(tier, white: 0.52 - 0.14 * Float(tier) / 14, alpha: (0.32 + 0.22 * Double(tier) / 14) * (0.55 + 0.45 * closeness) * (1 - 0.9 * piled(tier))), width(tier) * 0.34 * unit)
        }
        if !streets.selected.isEmpty {
            let path = paths(streets.selected, streets.index, unit: unit)
            let width = base * 1.25 + 0.5
            stroke(context, path, CGColor(srgbRed: 0.8, green: 0.86, blue: 1, alpha: 0.08), (width + 6) * unit)
            stroke(context, path, CGColor(srgbRed: 0.80, green: 0.85, blue: 0.97, alpha: 0.70), width * unit)
        }
    }

    /// Batched, because Core Graphics slows badly when stroking one enormous path.
    private func paths(_ segments: [Int], _ index: StreetIndex, unit: Double) -> [CGPath] {
        // Small batches avoid expensive joins among thousands of overlapping
        // outlines at city scale. Larger batches work better on a sparse tile.
        let batchSize = unit > 72 ? 3 : 16
        return stride(from: 0, to: segments.count, by: batchSize).map { start in
            let path = CGMutablePath()
            for segment in segments[start..<min(start + batchSize, segments.count)] {
                let range = index.range(segment)
                guard !range.isEmpty else { continue }
                var last = index.points[range.lowerBound]
                path.move(to: point(for: last))
                for i in range.dropFirst() {
                    let next = index.points[i]
                    // Drop sub-pixel vertices, but never an endpoint.
                    if i < range.upperBound - 1, abs(next.x - last.x) + abs(next.y - last.y) < 0.75 * unit { continue }
                    path.addLine(to: point(for: next))
                    last = next
                }
            }
            return path
        }
    }

    private func stroke(_ context: CGContext, _ paths: [CGPath], _ color: CGColor, _ width: Double) {
        context.setStrokeColor(color)
        context.setLineWidth(width)
        for path in paths {
            context.addPath(path)
            context.strokePath()
        }
    }
}
