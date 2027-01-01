#if os(macOS)
import MagratheaKit
import MapKit
import simd

/// A stop outside the city catalog. The same ground keeps its ID as the time range and the map change.
struct RemotePlace: Identifiable, Sendable {
    let id: String
    let center: MKMapPoint
    let photos: [Photo]
    let name: PlaceNames.Name
    var photoCount: Int { photos.count }
    var dates: [Date] { photos.map(\.date) }

    /// A grid in meters on the sphere, so there's no seam or narrowing at high latitudes.
    private struct Cell: Hashable {
        static let side = 650.0
        let x, y, z: Int

        init(_ point: SIMD3<Double>) {
            (x, y, z) = (Int(floor(point.x / Self.side)), Int(floor(point.y / Self.side)), Int(floor(point.z / Self.side)))
        }

        init(x: Int, y: Int, z: Int) { (self.x, self.y, self.z) = (x, y, z) }
        var id: String { "remote \(x) \(y) \(z)" }
    }

    private static func position(_ photo: Photo) -> SIMD3<Double> {
        let lat = photo.latitude * .pi / 180, lon = photo.longitude * .pi / 180
        return SIMD3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat)) * 6_371_000
    }

    static func mapPoint(_ photo: Photo) -> MKMapPoint {
        let point = MKMapPoint(photo.coordinate)
        let edge = MKMapSize.world.height
        return MKMapPoint(x: wrappedX(point.x), y: max(0.001, min(edge - 0.001, point.y)))
    }

    /// Use the whole day's photos to recognize arrivals and departures even at the edge of a catalog city.
    static func find(outside: [Photo], among photos: [Photo], catalog: PlaceNames.Catalog = .init([])) -> [RemotePlace] {
        guard !outside.isEmpty else { return [] }
        let wanted = Set(outside.map(\.id))
        let sorted = photos.filter { CLLocationCoordinate2DIsValid($0.coordinate) }
            .sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        let points = sorted.map(position)
        let still = Places.stops(in: sorted) { simd_distance(points[$0], points[$1]) }
        let stops = still.filter { wanted.contains($0.id) }.map { (photo: $0, point: position($0)) }
        let cells = Dictionary(grouping: stops) { Cell($0.point) }
        let centers = cells.mapValues { stops in
            let middle = stops.reduce(SIMD3<Double>.zero) { $0 + $1.point } / Double(stops.count)
            // Put the light on one of the photos instead of in the water between them.
            return stops.min { simd_distance_squared($0.point, middle) < simd_distance_squared($1.point, middle) }!
        }
        let order = cells.keys.sorted {
            (cells[$0]!.count, $0.x, $0.y, $0.z) > (cells[$1]!.count, $1.x, $1.y, $1.z)
        }
        var waiting = cells
        return order.compactMap { cell in
            guard let anchor = waiting.removeValue(forKey: cell) else { return nil }
            let center = centers[cell]!
            var here = anchor.map(\.photo)
            // Gather immediate neighbors around the busiest square, without chaining down a road.
            for x in cell.x - 1...cell.x + 1 {
                for y in cell.y - 1...cell.y + 1 {
                    for z in cell.z - 1...cell.z + 1 {
                        let next = Cell(x: x, y: y, z: z)
                        guard let neighbor = centers[next], simd_distance_squared(center.point, neighbor.point) <= Cell.side * Cell.side,
                              let taken = waiting.removeValue(forKey: next) else { continue }
                        here.append(contentsOf: taken.lazy.map(\.photo))
                    }
                }
            }
            return RemotePlace(id: cell.id, center: mapPoint(center.photo), photos: here.sorted { ($0.date, $0.id) < ($1.date, $1.id) },
                               name: catalog.name(at: center.photo.coordinate))
        }
    }

    /// A city with a light covers the small catalog stops inside it too.
    static func eligible(outside: [Photo], own: [[Photo]], cities: [City]) -> [Photo] {
        let bright = cities.indices.filter { own[$0].count > CityList.few }.map { cities[$0] }
        let lookup = CityLookup(bright)
        let faint = own.filter { 1...CityList.few ~= $0.count }.joined().filter { photo in
            !lookup.near(latitude: photo.latitude, longitude: photo.longitude).contains { bright[$0].contains(photo.coordinate) }
        }
        return outside + faint
    }

    /// A few representatives for framing Earth, even if a library has thousands of stops.
    static func overview(_ places: [RemotePlace]) -> [MKMapPoint] {
        struct Tile: Hashable { let x, y: Int }
        let side = MKMapSize.world.width / 90
        var taken: Set<Tile> = []
        var points: [MKMapPoint] = []
        // The places are already ordered by their busiest square.
        for place in places {
            let point = place.center
            if taken.insert(Tile(x: Int(point.x / side), y: Int(point.y / side))).inserted { points.append(point) }
            if points.count == 48 { break }
        }
        return points
    }
}

/// The places with something to see in the time range, laid out before the map needs them.
struct RemoteLights: Sendable {
    let dots: NeonDots
    let byPhoto: [Photo.ID: RemotePlace.ID]
    private let places: [RemotePlace]
    private let room: [Double]
    private let northToSouth: [Int]
    private struct Evidence: Sendable {
        let stop: String
        let point: MKMapPoint
        let reach: Double
    }
    /// Coarser and coarser, for looking from farther up: each step leaves squares twice as wide.
    private let evidence: [[Evidence]]
    private static let cell = 150.0, reach = 200.0, steps = 9
    /// Never a smaller clearing than this around a photo, in points.
    private let least: Double
    /// Whether they dim from far away, beside your cities. On a trip's own map they're what there is to see.
    private let dims: Bool

    /// `cities` are the lights these are shown beside, which come first. `spacing` is how far apart they all have to be,
    /// in points: a few dozen, so that from far away there's only a light where there's nothing else around.
    init(_ places: [RemotePlace], beside cities: NeonDots? = nil, since: Date?, until: Date, spacing: Double = 36, least: Double = 15, dims: Bool = true) {
        self.least = least
        self.dims = dims
        let start = since ?? .distantPast
        let active = places.compactMap { place -> (place: RemotePlace, days: Int, photos: Int)? in
            if place.photos.count == 1, let photo = place.photos.first {
                return start <= photo.date && photo.date <= until ? (place, 1, 1) : nil
            }
            let photos = place.photos.lazy.filter { start <= $0.date && $0.date <= until }
            let days = Set(photos.map { Int(floor($0.date.timeIntervalSinceReferenceDate / 86_400)) }).count
            return days > 0 ? (place, days, photos.count) : nil
        }.sorted { ($0.days, $0.photos, $1.place.id) > ($1.days, $1.photos, $0.place.id) }
        self.places = active.map(\.place)
        var byPhoto: [Photo.ID: RemotePlace.ID] = [:]
        var evidence = [[Evidence]](repeating: [], count: Self.steps)
        struct Square: Hashable { let x, y: Int }
        for (place, _, _) in active {
            let unit = MKMapPointsPerMeterAtLatitude(place.center.coordinate.latitude)
            if place.photos.count == 1, let photo = place.photos.first {
                byPhoto[photo.id] = place.id
                for step in evidence.indices { evidence[step].append(Evidence(stop: place.id, point: place.center, reach: Self.reach * unit)) }
                continue
            }
            var marks: [Evidence] = [], seen: Set<Square> = []
            for photo in place.photos where start <= photo.date && photo.date <= until {
                byPhoto[photo.id] = place.id
                let point = RemotePlace.mapPoint(photo)
                let x = remainder(point.x - place.center.x, MKMapSize.world.width), cell = Self.cell * unit
                if seen.insert(Square(x: Int(floor(x / cell)), y: Int(floor((point.y - place.center.y) / cell)))).inserted {
                    marks.append(Evidence(stop: place.id, point: point, reach: Self.reach * MKMapPointsPerMeterAtLatitude(point.coordinate.latitude)))
                }
            }
            evidence[0] += marks
            for step in 1..<Self.steps {
                let cell = Self.cell * unit * Double(1 << step)
                seen = []
                marks = marks.filter { mark in
                    let x = remainder(mark.point.x - place.center.x, MKMapSize.world.width)
                    return seen.insert(Square(x: Int(floor(x / cell)), y: Int(floor((mark.point.y - place.center.y) / cell)))).inserted
                }
                evidence[step] += marks
            }
        }
        self.byPhoto = byPhoto
        self.evidence = evidence.map { $0.sorted { $0.point.y < $1.point.y } }
        let items = active.map { place, days, photos in
            let part = min(1, log2(Float(days)) / log2(100))
            let light = photos <= 3 ? 0.22 : 0.42 + 0.36 * max(part, smooth(3, 30, Float(photos)))
            // As clear as a city you spent as many days in, however faint its own light is.
            return NeonDots.Item(id: place.id, place: place.center, power: pow(part, 2 / 3), light: light, clears: max(1, (0.35 + 0.65 * part) / light))
        }
        let admitting = Self.admit(items, beside: cities, spacing: spacing)
        room = admitting
        dots = NeonDots(items, room: admitting)
        northToSouth = items.indices.sorted { items[$0].place.y < items[$1].place.y }
    }

    /// Start with just the strongest lights. In each finer grid, keep the ones already showing and make room
    /// for neighbors in priority order. This gives a monotonic layout without comparing all pairs of stops.
    private static func admit(_ items: [NeonDots.Item], beside cities: NeonDots?, spacing: Double) -> [Double] {
        let world = MKMapSize.world.width
        let points = items.map(\.place)
        var room = [Double](repeating: .infinity, count: items.count)
        var showing: [Int] = [], waiting = Array(items.indices)
        for level in 0...26 {
            guard !waiting.isEmpty, !Task.isCancelled else { break }
            let across = 1 << level, side = world / Double(across), scale = spacing / side
            // Two of these in the same tile can't fit alongside each other, but a couple of cities can.
            var grid: [Int: [MKMapPoint]] = [:]
            func add(_ point: MKMapPoint) { grid[Int(point.y / side) * across + Int(wrappedX(point.x) / side), default: []].append(point) }
            for i in showing { add(points[i]) }
            // Closer in, a city's streets take over from its light.
            if let cities, NightLights.distance(at: scale) > 0.3 {
                for city in cities.items where city.power != nil { add(city.place) }
            }
            var next: [Int] = []
            for i in waiting {
                let point = points[i], x = Int(point.x / side), y = Int(point.y / side)
                let tile = y * across + x
                if grid[tile] != nil {
                    next.append(i)
                    continue
                }
                var crowded = false
                neighbors: for row in y - 1...y + 1 {
                    for column in x - 1...x + 1 {
                        let wrapped = column & (across - 1)
                        for there in grid[row * across + wrapped] ?? [] {
                            let dx = abs(there.x - point.x)
                            if max(min(dx, world - dx), abs(there.y - point.y)) < side {
                                crowded = true
                                break neighbors
                            }
                        }
                    }
                }
                if crowded { next.append(i) }
                else {
                    showing.append(i)
                    add(point)
                    room[i] = level == 0 ? 0 : scale
                }
            }
            waiting = next
        }
        return room
    }

    /// Look only around the view, even when there are thousands of stops at this zoom. Without a scale, it's all of them.
    func indices(in rect: MKMapRect, scale: Double = .infinity) -> [Int] {
        var first = 0, end = northToSouth.count
        while first < end {
            let middle = (first + end) / 2
            if dots.items[northToSouth[middle]].place.y < rect.minY { first = middle + 1 }
            else { end = middle }
        }
        return northToSouth[first...].prefix { dots.items[$0].place.y <= rect.maxY }
            .filter { scale > room[$0] && rect.shows(dots.items[$0].place) }
    }

    func place(at point: MKMapPoint, scale: Double, without hidden: Set<String>) -> (stop: RemotePlace, place: MKMapPoint)? {
        let reach = 24 / scale
        let rect = MKMapRect(x: point.x - reach, y: point.y - reach, width: 2 * reach, height: 2 * reach)
        return dots.nearest(to: point, scale: scale, without: hidden, among: indices(in: rect, scale: scale))
            .map { (places[$0.index], $0.place) }
    }

    /// Like the city's evidence grid, start with where the photos actually were, not the center of the light.
    private func clearing(in rect: MKMapRect, scale: Double, strength: Float, reason: (String) -> Float) -> [Atmosphere.Beacon] {
        let latitude = MKMapPoint(x: 0, y: rect.midY).coordinate.latitude, unit = MKMapPointsPerMeterAtLatitude(latitude)
        // Squares no more than half as wide as a clearing, so they run together at any height.
        let step = min(Self.steps - 1, max(0, Int(floor(log2(least / 2 / max(1e-12, Self.cell * unit * scale))))))
        let evidence = evidence[step]
        guard strength > 0, !evidence.isEmpty else { return [] }
        let pad = max(300 * unit, 1.5 * least / scale)
        let area = rect.insetBy(dx: -pad, dy: -pad)
        var first = 0, end = evidence.count
        while first < end {
            let middle = (first + end) / 2
            if evidence[middle].point.y < area.minY { first = middle + 1 }
            else { end = middle }
        }
        return evidence[first...].prefix { $0.point.y <= area.maxY }.compactMap { mark in
            guard area.shows(mark.point) else { return nil }
            let visible = reason(mark.stop)
            guard visible > 0 else { return nil }
            let point = rect.point(of: mark.point, scale: scale)
            // As with the city's ragged edges, seed them from the ground, not the screen.
            let seedX = Float((mark.point.x * 0.00137).truncatingRemainder(dividingBy: 200))
            let seedY = Float((mark.point.y * 0.00219).truncatingRemainder(dividingBy: 200))
            return Atmosphere.Beacon(x: Float(point.x), y: Float(point.y), reach: Float(max(least, mark.reach * scale)),
                                     clear: 4 * strength * visible, warmth: seedX, alone: seedY, crowd: 0, glow: 0)
        }
    }

    /// Only dots actually drawn by the city take the place of remote lights.
    private func covered(in rect: MKMapRect, scale: Double, indices: [Int], by stops: [NeonDots.Dot],
                         beside cities: [NeonDots.Dot]) -> Set<String> {
        let shown = stops.filter { $0.light > 0.12 }
        let nearby = cities.filter { $0.light > 0.18 }
        guard !shown.isEmpty || !nearby.isEmpty else { return [] }
        return Set(indices.compactMap { i in
            let item = dots.items[i], point = rect.point(of: item.place, scale: scale)
            func distance(_ dot: NeonDots.Dot) -> Double { hypot(Double(dot.x) - point.x, Double(dot.y) - point.y) }
            // From Earth there's only room for one light where a stop and a city nearly touch.
            if nearby.contains(where: { distance($0) < 12 }) { return item.id }
            let reach = min(20, 1_000 * scale / MKMetersPerMapPointAtLatitude(item.place.coordinate.latitude))
            return shown.contains(where: { distance($0) < reach }) ? item.id : nil
        })
    }

    struct Field {
        private var stops = NeonDots.Field()
        private var lonely: Float = 0
        /// How far the fog has cleared around each place, whether or not there's room for its light.
        private var open: [String: Float] = [:]
        private(set) var hidden: Set<String> = []

        /// Barely there with the whole country in view, where your cities are what to look at, and all there by the time a state fills the map.
        static func brightness(height: Double) -> Float { 1 - 0.75 * smooth(log2(900_000), log2(3_200_000), Float(log2(height))) }

        /// A light stays through the city's zoom bands. Only a visible city stop or a ready thumbnail replaces it.
        mutating func draw(_ lights: RemoteLights?, in rect: MKMapRect, sight: MKMapRect, scale: Double, by elapsed: Double,
                           hovering: String? = nil, cityStops: [NeonDots.Dot] = [], cityLights: [NeonDots.Dot] = [], cityDensity: Float = 0,
                           cityLoneliness: Float = 1, photographed: Set<String> = [],
                           height: Double = .infinity) -> (dots: [NeonDots.Dot], easing: Bool, ground: [Atmosphere.Beacon], share: Float) {
            guard scale > 0, scale.isFinite else { return ([], false, [], 0) }
            let padding = 150 / scale, area = rect.insetBy(dx: -padding, dy: -padding)
            let indices = lights?.indices(in: area, scale: scale) ?? []
            let covered = lights?.covered(in: rect, scale: scale, indices: indices, by: cityStops, beside: cityLights) ?? []
            hidden = covered.union(photographed)
            stops.putOut(covered)
            let hidden = hidden
            let easing = stops.ease(toward: lights?.dots, hovering: hovering, scale: scale, by: elapsed,
                                    among: indices, share: { hidden.contains($0) ? 0 : 1 })
            let nearby = indices.reduce(Float(0)) { count, i in
                guard let item = lights?.dots.items[i], !hidden.contains(item.id), sight.shows(item.place) else { return count }
                return count + item.light
            }
            let goal = min(1 - smooth(0.8, 3, nearby + cityDensity), cityLoneliness)
            let growing = !indices.isEmpty && lonely != goal
            if growing {
                let step = Float(elapsed / 0.6)
                lonely = lonely < goal ? min(goal, lonely + step) : max(goal, lonely - step)
            }
            let swell = lonely * lonely * (3 - 2 * lonely)
            let bright = lights?.dims == false ? 1 : Self.brightness(height: height)
            let visible = stops.visible(in: rect, scale: scale, strength: 1, clearing: 20...58, lonely: swell)
                .sorted { ($0.power, $0.seed) < ($1.power, $1.seed) }
                .map { dot in
                    // Pointing at one brings it all the way up. However dim it is, the fog stays as open around it.
                    let part = bright + (1 - bright) * min(1, max(0, dot.swell))
                    var dot = dot
                    dot.light *= part
                    dot.clears /= part
                    return dot
                }
            let share = 1 - smooth(5_500, 13_500, Float(height))
            // Where the photos were shows from a whole region up, and before that the light's own clearing covers it.
            let near = 1 - smooth(70_000, 220_000, Float(height))
            var opening = false, cleared: [String: Float] = [:]
            for i in near > 0 ? lights?.indices(in: area) ?? [] : [] {
                let id = lights!.dots.items[i].id, part = min(1, (open[id] ?? 0) + Float(elapsed / 0.4))
                cleared[id] = part
                if part < 1 { opening = true }
            }
            open = cleared
            let ground = lights?.clearing(in: rect, scale: scale, strength: near * (0.45 + 0.55 * share)) { id in
                covered.contains(id) ? 0 : cleared[id] ?? 1
            } ?? []
            return (visible, easing || growing || opening, ground, share)
        }
    }
}
#endif
