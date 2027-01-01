import Foundation
import MagratheaKit
import MapKit
import Observation
import UniformTypeIdentifiers

/// A city with an offline street network. The bundled ones come from Cities.json, written by Tools/cities.py.
struct City: Identifiable, Codable, Sendable, Equatable {
    let id: String
    let title: String
    /// The state or country.
    let place: String
    let zone: String
    private let center: [Double]
    private let west, south, east, north: Double
    /// The key parts of the city, as west, south, east and north. See Tools/cores.swift.
    private(set) var core: [Double]?
    /// Slightly padded, so photos just outside the edge still match streets. Worked out once, because it's asked for
    /// every city for every photo.
    let bounds: Bounds
    /// Simplified boundary rings of (longitude, latitude), when known. There are tens of thousands of points among the
    /// cities, so each isn't an array of its own.
    private let outline: [[SIMD2<Double>]]
    /// The same rings, ready for asking what's inside them.
    private var rings: [Ring] = []
    var fileURL: URL?

    private enum CodingKeys: String, CodingKey {
        case id, title, place = "region", zone, center, bounds, outline, core
    }

    init(id: String, title: String, place: String, zone: String, center: [Double], bounds: Bounds, fileURL: URL) {
        self.id = id
        self.title = title
        self.place = place
        self.zone = zone
        self.center = center
        (west, south, east, north) = (bounds.west, bounds.south, bounds.east, bounds.north)
        outline = []
        self.fileURL = fileURL
        self.bounds = Self.padded(south: bounds.south, north: bounds.north, west: bounds.west, east: bounds.east, latitude: 0.003, longitude: 0.003)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        place = try c.decode(String.self, forKey: .place)
        zone = try c.decode(String.self, forKey: .zone)
        center = try c.decode([Double].self, forKey: .center)
        let box = try c.decode([Double].self, forKey: .bounds)
        outline = try c.decode([[SIMD2<Double>]].self, forKey: .outline)
        guard center.count == 2, box.count == 4, TimeZone(identifier: zone) != nil else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Invalid city \(id)"))
        }
        (west, south, east, north) = (box[0], box[1], box[2], box[3])
        bounds = Self.padded(south: south, north: north, west: west, east: east, latitude: 0.003, longitude: 0.003)
        core = try c.decodeIfPresent([Double].self, forKey: .core).flatMap { $0.count == 4 ? $0 : nil }
        rings = outline.compactMap(Ring.init)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(place, forKey: .place)
        try c.encode(zone, forKey: .zone)
        try c.encode(center, forKey: .center)
        try c.encode([west, south, east, north], forKey: .bounds)
        try c.encode(outline, forKey: .outline)
        try c.encodeIfPresent(core, forKey: .core)
    }

    /// Whether this is just the city's own name, as in "Portland" for "Portland (Oregon)" or "City of Sydney".
    func isCalled(_ name: String) -> Bool {
        let own = title.replacing(#/( \(|,).*/#, with: "")
        return (names + [own, "City of " + own]).contains { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    /// Other names people may still search for.
    var names: [String] { [title] + (Self.otherNames[id] ?? []) }
    private static let otherNames: [String: [String]] = ["Boston": ["Greater Boston"]]

    /// Reimporting a city gives it a new id.
    static func == (lhs: City, rhs: City) -> Bool { lhs.id == rhs.id }

    /// The city and about 80 km around it, for the photos you took nearby.
    var surroundings: Bounds {
        let dy = 80 / 111.0, dx = dy / max(0.2, cos(center[0] * .pi / 180))
        return padded(latitude: dy, longitude: dx)
    }

    private func padded(latitude: Double, longitude: Double) -> Bounds {
        Self.padded(south: south, north: north, west: west, east: east, latitude: latitude, longitude: longitude)
    }

    private static func padded(south: Double, north: Double, west: Double, east: Double, latitude: Double, longitude: Double) -> Bounds {
        // A padded box can cross the date line even if the city doesn't.
        Bounds(south: max(-90, south - latitude), north: min(90, north + latitude),
               west: remainder(west - longitude, 360), east: remainder(east + longitude, 360))
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .current
        return calendar
    }

    /// The first view: all of a compact city, or the middle of a sprawling one.
    var region: MKCoordinateRegion {
        let width = west <= east ? east - west : east - west + 360
        return MKCoordinateRegion(center: .init(latitude: center[0], longitude: center[1]),
                                  latitudinalMeters: min(20_000, max(4_000, (north - south) * 122_000)),
                                  longitudinalMeters: min(24_000, max(4_000, width * 122_000 * cos(center[0] * .pi / 180))))
    }

    /// The mainland, with some water on each side. The city's boundary reaches far into the bay, to Treasure Island and beyond.
    static let sanFrancisco = MKCoordinateRegion(center: .init(latitude: 37.762, longitude: -122.452),
                                                 latitudinalMeters: 13_200, longitudinalMeters: 13_400)

    /// Both sides of the bay, from San Rafael to San Jose. Where you've been would mostly be San Francisco, which has its own view.
    static let bayArea = MKCoordinateRegion(center: .init(latitude: 37.66, longitude: -122.2),
                                            latitudinalMeters: 82_000, longitudinalMeters: 76_000)

    /// A map marker need not be the center of the page it opens.
    var mapCenter: CLLocationCoordinate2D { id == "BayArea" ? Self.sanFrancisco.center : region.center }

    /// How far across it is, in map units.
    var extent: Double {
        let a = MKMapPoint(.init(latitude: north, longitude: west)), b = MKMapPoint(.init(latitude: south, longitude: east))
        let across = b.x - a.x
        return max(across < 0 ? across + MKMapSize.world.width : across, b.y - a.y)
    }

    /// An island, or another place you think of as a whole. You see all of it first, wherever on it you've been.
    var isWhole: Bool { Self.wholes.contains(id) }
    /// All of it on the map, if it's one of those.
    var whole: MKMapRect? {
        guard isWhole else { return nil }
        let a = MKMapPoint(.init(latitude: north, longitude: west)), b = MKMapPoint(.init(latitude: south, longitude: east))
        return MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }
    private static let wholes: Set = ["BigIsland", "Maui", "Kauai", "LakeTahoe", "CapeCod", "Cozumel", "Nantucket", "Santorini", "HiltonHeadIsland"]

    /// Where you've been, leaning a little toward the key parts of the city, so there's fog left to explore. Stray stops
    /// don't count for much. `shape` is the width over the height of the part of the map that's clear of the sidebars.
    func region(for photos: [Photo], shape: Double = 0.92) -> MKCoordinateRegion {
        // Framed by hand, wherever you've been.
        if id == "BayArea" { return Self.bayArea }
        if id == "SanFrancisco" { return Self.sanFrancisco }
        if isWhole {
            return MKCoordinateRegion(center: .init(latitude: (south + north) / 2, longitude: (west + east) / 2),
                                      span: .init(latitudeDelta: (north - south) * 1.14, longitudeDelta: (east - west) * 1.14))
        }
        struct Square: Hashable { let x, y: Int }
        let cell = 0.4, tall = 111.2, wide = tall * max(0.2, cos(center[0] * .pi / 180))
        // The whole bounding box, because the best of a city is often just over the line, like Santa Monica.
        var days: [Square: Set<Int>] = [:], within = Set<Square>()
        // Not what you took from the highway, unless that's all there is.
        let here = photos.filter { surrounds($0.coordinate) }, still = Places.stops(here)
        for photo in still.isEmpty ? here : still {
            // Whole turns apart, if the city crosses the date line.
            let x = remainder(photo.longitude - center[1], 360) * wide, y = (photo.latitude - center[0]) * tall
            let square = Square(x: Int((x / cell).rounded(.down)), y: Int((y / cell).rounded(.down)))
            days[square, default: []].insert(Int(photo.date.timeIntervalSinceReferenceDate / 86_400))
            if !within.contains(square), contains(photo.coordinate) { within.insert(square) }
        }
        /// In km from the center.
        let key = core.map { box in
            (x: remainder(box[0] - center[1], 360) * wide...remainder(box[2] - center[1], 360) * wide, y: (box[1] - center[0]) * tall...(box[3] - center[0]) * tall)
        }
        // Somewhere you only passed through, or saw from next door, is still all about its key parts.
        let visited = !still.isEmpty && !within.isEmpty
        /// Where you've been with room around it, leaning toward the key parts.
        func view(x: Double, y: Double, width: Double, height: Double, room: Double, least: Double) -> MKCoordinateRegion {
            /// Up to a point, but always all of it.
            func roomy(_ length: Double) -> Double { max(min(50, max(least / 1_000, length + room, min(length * 1.33, length + 5))), 1.12 * length) }
            let been = (width: width, height: height)
            var (x, y, width, height) = (x, y, roomy(width), roomy(height))
            if let key {
                let edge = (x: (key.x.upperBound - key.x.lowerBound) * 0.04, y: (key.y.upperBound - key.y.lowerBound) * 0.04)
                let left = min(x - width / 2, key.x.lowerBound - edge.x), right = max(x + width / 2, key.x.upperBound + edge.x)
                let bottom = min(y - height / 2, key.y.lowerBound - edge.y), top = max(y + height / 2, key.y.upperBound + edge.y)
                if visited {
                    // All in heights of the map, which is how far out it is. The key parts may take it to about twice
                    // what where you've been needs, or far enough to show the neighborhoods around a couple of stops,
                    // but past 30 km, twice as far is a whole region.
                    let near = max(height, width / shape)
                    let far = max(near, min(30, 2 * max(been.height, been.width / shape)), 7 / min(1, shape))
                    let tall = min(far, max(near, top - bottom, (right - left) / shape))
                    /// Toward the key parts, but never past the room there is, and never far enough that where you've
                    /// been leaves the middle.
                    func leaning(_ from: Double, toward: Double, length: Double, filled: Double) -> Double {
                        let most = max(0, min(0.15 * length, (length - filled) / 2))
                        return min(from + most, max(from - most, toward))
                    }
                    x = leaning(x, toward: (left + right) / 2, length: tall * shape, filled: width)
                    y = leaning(y, toward: (bottom + top) / 2, length: tall, filled: height)
                    (width, height) = (tall * shape, tall)
                } else {
                    (x, y, width, height) = ((left + right) / 2, (bottom + top) / 2, right - left, top - bottom)
                }
            }
            return MKCoordinateRegion(center: .init(latitude: center[0] + y / tall, longitude: remainder(center[1] + x / wide, 360)),
                                      latitudinalMeters: height * 1_000, longitudinalMeters: width * 1_000)
        }
        guard !days.isEmpty else {
            guard let key else { return region }
            return view(x: (key.x.lowerBound + key.x.upperBound) / 2, y: (key.y.lowerBound + key.y.upperBound) / 2, width: 0, height: 0, room: 1.2, least: 4_000)
        }
        // With only a few stops, leave out the odd one far from the rest.
        if days.count < 25, !within.isEmpty {
            let stops = days.map { (x: Double($0.key.x) * cell, y: Double($0.key.y) * cell, weight: sqrt(Double($0.value.count)) * (within.contains($0.key) ? 1 : 0.3)) }
            let most = stops.reduce(0) { $0 + $1.weight } * 0.88
            for size in [2.0, 3, 4.5, 7, 10, 15, 22, 33, 50] {
                let groups = stops.flatMap { left in stops.map { top in stops.filter { left.x...left.x + size ~= $0.x && top.y...top.y + size ~= $0.y } } }
                guard let best = groups.max(by: { $0.reduce(0) { $0 + $1.weight } < $1.reduce(0) { $0 + $1.weight } }), best.reduce(0, { $0 + $1.weight }) >= most else { continue }
                let x = best.map(\.x), y = best.map(\.y), left = x.min()!, top = y.min()!, width = x.max()! + cell - left, height = y.max()! + cell - top
                // Close enough to see the photos themselves, if they're all around one spot in a small town.
                return view(x: left + width / 2, y: top + height / 2, width: width, height: height, room: 0.8, least: 2_500)
            }
        }
        let total = days.values.reduce(0) { $0 + sqrt(Double($1.count)) }
        /// The middle and length in km of what's left without the outer 7% on each side.
        func span(_ axis: KeyPath<Square, Int>) -> (middle: Double, length: Double) {
            var sum = 0.0, low: Double?, high = 0.0
            for (square, visits) in days.sorted(by: { $0.key[keyPath: axis] < $1.key[keyPath: axis] }) {
                sum += sqrt(Double(visits.count))
                if low == nil, sum >= total * 0.07 { low = Double(square[keyPath: axis]) * cell }
                high = Double(square[keyPath: axis] + 1) * cell
                if sum >= total * 0.93 { break }
            }
            let start = low ?? high - cell
            return ((start + high) / 2, high - start)
        }
        let x = span(\.x), y = span(\.y)
        // If that's most of a compact city, show all of it.
        let height = (north - south) * tall, width = (west <= east ? east - west : east - west + 360) * wide
        if height < 20, width < 20, y.length > 0.6 * height, x.length > 0.6 * width {
            return MKCoordinateRegion(center: .init(latitude: (south + north) / 2, longitude: remainder(west + width / wide / 2, 360)),
                                      latitudinalMeters: height * 1_000, longitudinalMeters: width * 1_000)
        }
        return view(x: x.middle, y: y.middle, width: x.length, height: y.length, room: 3, least: 6_000)
    }

    /// As many of these cities as fit at once. `share` is how much of the map's width isn't under the sidebar.
    static func overview(of cities: [City], share: Double, including stops: [MKMapPoint] = []) -> MKCoordinateRegion? {
        let points = cities.map { MKMapPoint(.init(latitude: $0.center[0], longitude: $0.center[1])) } + stops
        // MapKit never shows more than half of the world across.
        let world = MKMapSize.world.width, most = world / 2 * share
        /// Leaves room on both sides for the names next to the lights.
        let inner = 0.78, highest = most * 0.6, above = 1.25
        var best: ArraySlice<MKMapPoint> = [], width = 0.0
        for first in points {
            // Everything within reach to the east, past the date line if need be.
            let near = points.map { MKMapPoint(x: $0.x < first.x ? $0.x + world : $0.x, y: $0.y) }
                .filter { $0.x - first.x < most * inner }.sorted { $0.y < $1.y }
            // Then as many of those as fit from north to south. One city far away would pull the view off all the others.
            var top = 0
            for bottom in near.indices {
                while (near[bottom].y - near[top].y) * above > highest { top += 1 }
                let group = near[top...bottom]
                guard group.count >= best.count else { continue }
                let reach = group.map(\.x).max()! - group.map(\.x).min()!
                if group.count > best.count || reach < width { (best, width) = (group, reach) }
            }
        }
        // A very small, isolated fringe should not make everyone else twice as far away.
        // Keep small collections and substantial groups intact, even when they span continents.
        var kept = Array(best)
        let allowance = min(2, kept.count / 5)
        func size(_ group: [MKMapPoint]) -> Double {
            max((group.map(\.x).max()! - group.map(\.x).min()!) / inner,
                (group.map(\.y).max()! - group.map(\.y).min()!) * above)
        }
        if allowance > 0, kept.count >= 6 {
            let original = kept, full = size(original)
            var candidates: [[Int]] = original.indices.map { [$0] }
            if allowance > 1 {
                for i in original.indices {
                    for j in original.indices where j > i { candidates.append([i, j]) }
                }
            }
            var smallest = full
            for removed in candidates {
                let rest = original.indices.filter { !removed.contains($0) }.map { original[$0] }
                let span = size(rest)
                guard span < full * 0.65, span < smallest else { continue }
                let isolated = removed.allSatisfy { index in
                    rest.map { hypot(original[index].x - $0.x, original[index].y - $0.y) }.min()! > span * 0.45
                }
                if isolated { kept = rest; smallest = span }
            }
            best = kept.sorted { $0.y < $1.y }[...]
            width = kept.map(\.x).max()! - kept.map(\.x).min()!
        }
        guard let left = best.map(\.x).min(), let top = best.first?.y, let bottom = best.last?.y else { return nil }
        // Never so close that one city fills the view.
        let across = min(most, max(width / inner, world / 30)), down = min(highest, max((bottom - top) * above, world / 40))
        let x = (left + width / 2).truncatingRemainder(dividingBy: world), y = (top + bottom) / 2
        let north = MKMapPoint(x: x, y: max(1, y - down / 2)).coordinate, south = MKMapPoint(x: x, y: min(world - 1, y + down / 2)).coordinate
        return MKCoordinateRegion(center: MKMapPoint(x: x, y: y).coordinate,
                                  span: .init(latitudeDelta: north.latitude - south.latitude, longitudeDelta: across / world * 360))
    }

    var area: Double { (north - south) * (west <= east ? east - west : east - west + 360) }

    func surrounds(_ point: CLLocationCoordinate2D) -> Bool {
        let box = bounds
        return (box.south...box.north).contains(point.latitude) && (box.west <= box.east
            ? (box.west...box.east).contains(point.longitude)
            : point.longitude >= box.west || point.longitude <= box.east)
    }

    /// In a neighboring town. Their streets come with the city, up to 5 km out.
    var neighboringBounds: Bounds {
        let dy = 0.045, dx = dy / max(0.2, cos(center[0] * .pi / 180))
        return padded(latitude: dy, longitude: dx)
    }

    /// Whether this is the big city and `other` is a much smaller one near it. An island or a region isn't the big city of
    /// what's around it or in it.
    func isBigCity(near other: City) -> Bool {
        area >= other.area * 5 && !isWhole && !contains(other.region.center)
            && MKMapPoint(region.center).distance(to: MKMapPoint(other.region.center)) < 45_000
    }

    /// Whether its map, with the neighboring towns on it, gets as far as the other's.
    func reaches(_ other: City) -> Bool {
        let own = neighboringBounds
        guard own.south <= other.north, other.south <= own.north else { return false }
        return own.contains(latitude: own.south, longitude: other.west) || other.bounds.contains(latitude: other.south, longitude: own.west)
    }

    func isBeside(_ point: CLLocationCoordinate2D) -> Bool {
        neighboringBounds.contains(latitude: point.latitude, longitude: point.longitude)
    }

    /// Whether a view this many degrees tall shows much more than the city, so a broader place suits it better.
    func isSmall(in height: Double) -> Bool { height > max(0.25, (north - south) * 2) }

    /// Whether the point is inside the actual boundary, rather than its bounding box.
    func contains(_ point: CLLocationCoordinate2D) -> Bool {
        guard surrounds(point) else { return false }
        return rings.contains { $0.contains(latitude: point.latitude, longitude: point.longitude) }
    }

#if os(macOS)
    func containsForAdventure(_ point: CLLocationCoordinate2D) -> Bool {
        // Imported packs have bounds but no boundary polygon.
        rings.isEmpty ? surrounds(point) : contains(point)
    }
#endif

    /// A ring's edges sorted into bands of latitude, so that only the ones level with a point are looked at. Big outlines
    /// have thousands, and every photo is tried against every city it might be in.
    private struct Ring: Sendable {
        private let low, high, height: Double
        /// Each edge is where it starts, then where it ends.
        private let bands: [[SIMD4<Double>]]

        init?(_ points: [SIMD2<Double>]) {
            guard var previous = points.last, let low = points.map({ $0[1] }).min(), let high = points.map({ $0[1] }).max(), high > low else { return nil }
            let count = max(1, points.count / 4), height = (high - low) / Double(count)
            var bands = [[SIMD4<Double>]](repeating: [], count: count)
            for next in points {
                let edge = SIMD4(previous[0], previous[1], next[0], next[1])
                for band in min(count - 1, Int((min(edge.y, edge.w) - low) / height))...min(count - 1, Int((max(edge.y, edge.w) - low) / height)) {
                    bands[band].append(edge)
                }
                previous = next
            }
            (self.low, self.high, self.height, self.bands) = (low, high, height, bands)
        }

        func contains(latitude: Double, longitude: Double) -> Bool {
            guard latitude >= low, latitude < high else { return false }
            var inside = false
            for edge in bands[min(bands.count - 1, Int((latitude - low) / height))]
            where (edge.w > latitude) != (edge.y > latitude) && longitude < (edge.x - edge.z) * (latitude - edge.w) / (edge.y - edge.w) + edge.z {
                inside.toggle()
            }
            return inside
        }
    }

    static let bundled: [City] = {
        guard let url = Bundle.main.url(forResource: "Cities", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let cities = try? JSONDecoder().decode([City].self, from: data) else {
            assertionFailure("Cities.json is missing or invalid")
            return []
        }
        return cities.compactMap { city in
            var city = city
            city.fileURL = Bundle.main.url(forResource: city.id, withExtension: "streets")
            return city.fileURL == nil ? nil : city
        }
    }()
}

/// Which cities a point could be in, without trying all of them. Each square of half a degree lists the ones whose
/// bounds reach into it.
struct CityLookup: Sendable {
    private static let size = 0.5
    private var squares: [Int: [Int]] = [:]

    init(_ cities: [City], beside: Bool = false) {
        for (i, city) in cities.enumerated() {
            let box = beside ? city.neighboringBounds : city.bounds
            let across: [(Double, Double)] = box.west <= box.east ? [(box.west, box.east)] : [(box.west, 180), (-180, box.east)]
            for (west, east) in across {
                for x in Self.square(west)...Self.square(east) {
                    for y in Self.square(box.south)...Self.square(box.north) where squares[Self.key(x, y)]?.last != i {
                        squares[Self.key(x, y), default: []].append(i)
                    }
                }
            }
        }
    }

    /// In the order given. Every city that surrounds the point is among them.
    func near(latitude: Double, longitude: Double) -> [Int] {
        // Both sides of the date line are the same place.
        if abs(longitude) == 180 {
            return Set((squares[Self.key(Self.square(180), Self.square(latitude))] ?? [])
                + (squares[Self.key(Self.square(-180), Self.square(latitude))] ?? [])).sorted()
        }
        return squares[Self.key(Self.square(longitude), Self.square(latitude))] ?? []
    }

    private static func square(_ degrees: Double) -> Int { Int((degrees / size).rounded(.down)) }
    private static func key(_ x: Int, _ y: Int) -> Int { x &* 1_000 &+ y }
}

@MainActor @Observable
final class CityCatalog {
    private(set) var cities: [City]
    private(set) var generation = 0
    private let directory: URL
    private let indexURL: URL

    private let bundled: [City]
    private var imported: ArraySlice<City> { cities.dropFirst(bundled.count) }

    init(bundled: [City] = City.bundled, directory: URL? = nil) {
        self.bundled = bundled
        self.directory = directory ?? URL.applicationSupportDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Magrathea", isDirectory: true)
            .appendingPathComponent("Cities", isDirectory: true)
        indexURL = self.directory.appendingPathComponent("index.json")
        let records = (try? Data(contentsOf: indexURL)).flatMap { try? JSONDecoder().decode([City].self, from: $0) } ?? []
        let folder = self.directory
        let saved = records.compactMap { city -> City? in
            guard UUID(uuidString: city.id) != nil else { return nil }
            var city = city
            city.fileURL = folder.appendingPathComponent("\(city.id).json")
            return FileManager.default.fileExists(atPath: city.fileURL!.path) ? city : nil
        }
        cities = bundled + saved
    }

#if os(macOS)
    func importCity() async throws -> City? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, UTType(filenameExtension: "streets") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a street pack made with Tools/cities.py or Tools/streets.py."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let (data, bounds, center) = try await Task.detached(priority: .userInitiated) {
            try Self.validate(url)
        }.value
        let title = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw ImportError.invalidFile }
        guard let zone = chooseTimeZone(for: title) else { return nil }
        try Task.checkCancellation()
        return try save(data, title: title, bounds: bounds, center: center, zone: zone)
    }

#endif

    nonisolated static func validate(_ url: URL) throws -> (Data, Bounds, [Double]) {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 256 * 1024 * 1024 else {
            throw ImportError.invalidFile
        }
        let data = try Data(contentsOf: url)
        // The biggest bundled map unpacks to 23 MB.
        guard data.count <= 256 * 1024 * 1024, try StreetPack.unpacks(data, within: 256 * 1024 * 1024) else { throw ImportError.invalidFile }
        let segments = try StreetPack.compactSegments(from: data)
        guard !segments.isEmpty, segments.count <= 2_000_000 else { throw ImportError.invalidGeometry }
        var south = 90.0, north = -90.0
        var longitudes: [Double] = []
        for segment in segments {
            guard segment.points.count >= 2, (0.001...1000).contains(segment.meters) else { throw ImportError.invalidGeometry }
            var last = segment.points[0]
            for point in segment.points {
                guard point[0].isFinite, point[1].isFinite,
                      (-180...180).contains(point[0]), (-85...85).contains(point[1]),
                      abs(point[1] - last[1]) < 0.02, abs(point[0] - last[0]) < 0.2 else { throw ImportError.invalidGeometry }
                last = point
                south = min(south, point[1]); north = max(north, point[1])
                longitudes.append(point[0] < 0 ? point[0] + 360 : point[0])
            }
        }
        longitudes.sort()
        var largestGap = -1.0, start = 0.0
        for i in longitudes.indices {
            let next = i + 1 < longitudes.count ? longitudes[i + 1] : longitudes[0] + 360
            if next - longitudes[i] > largestGap { largestGap = next - longitudes[i]; start = next.truncatingRemainder(dividingBy: 360) }
        }
        let width = 360 - largestGap
        // These are city packs, not global or continental networks.
        guard width <= 20, north - south <= 20 else { throw ImportError.invalidGeometry }
        func longitude(_ x: Double) -> Double {
            let n = (x + 360).truncatingRemainder(dividingBy: 360)
            return n > 180 ? n - 360 : n
        }
        let bounds = Bounds(south: south, north: north, west: longitude(start), east: longitude(start + width))
        return (data, bounds, [(south + north) / 2, longitude(start + width / 2)])
    }

    private func save(_ data: Data, title: String, bounds: Bounds, center: [Double], zone: TimeZone) throws -> City {
        let id = UUID().uuidString
        let destination = directory.appendingPathComponent("\(id).json")
        let city = City(id: id, title: title, place: "Imported", zone: zone.identifier, center: center,
                        bounds: bounds, fileURL: destination)
        let old = imported.filter { $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame }
        let next = imported.filter { $0.title.localizedCaseInsensitiveCompare(title) != .orderedSame } + [city]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        do {
            try JSONEncoder().encode(next).write(to: indexURL, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        cities = bundled + next
        generation += 1
        for previous in old { if let url = previous.fileURL { try? FileManager.default.removeItem(at: url) } }
        return city
    }

#if os(macOS)
    private func chooseTimeZone(for title: String) -> TimeZone? {
        let alert = NSAlert()
        alert.messageText = "Time zone for \(title)"
        alert.informativeText = "Enter an IANA time zone identifier, such as Europe/Paris. No location is sent over the network."
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: TimeZone.current.identifier)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        while alert.runModal() == .alertFirstButtonReturn {
            if let zone = TimeZone(identifier: field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) { return zone }
            alert.informativeText = "That time zone was not recognized. Enter an IANA identifier, such as Europe/Paris."
        }
        return nil
    }
#endif

    private enum ImportError: LocalizedError {
        case invalidFile, invalidGeometry
        var errorDescription: String? {
            switch self {
            case .invalidFile: "Choose a nonempty JSON file smaller than 256 MB."
            case .invalidGeometry: "The file does not contain valid city-sized street geometry."
            }
        }
    }
}
