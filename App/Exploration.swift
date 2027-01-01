import Foundation
import SwiftUI
import MagratheaKit
import MapKit
import Observation

/// How long a place stays clear before the fog returns, in months.
enum TimeWindow: Int, CaseIterable {
    case month = 1, sixMonths = 6, year = 12, twoYears = 24, threeYears = 36, fiveYears = 60, lifetime = 0

    /// Follows "Past", except for "All Time".
    var span: String {
        switch self {
        case .month: "Month"
        case .sixMonths: "6 Months"
        case .year: "Year"
        case .twoYears: "2 Years"
        case .threeYears: "3 Years"
        case .fiveYears: "5 Years"
        case .lifetime: "All Time"
        }
    }

    var description: String {
        self == .lifetime ? "Visited at any time" : "Visited in the past \(span.lowercased())"
    }

    func start(ending date: Date, calendar: Calendar) -> Date? {
        self == .lifetime ? nil : calendar.date(byAdding: .month, value: -rawValue, to: calendar.startOfDay(for: date))
    }
}

/// The first day of the latest trip. Days a week or more apart are separate trips, and three weeks is plenty of a long stay.
func startOfLastTrip(in dates: [Date], calendar: Calendar) -> Date? {
    guard let last = dates.max() else { return nil }
    let limit = last.addingTimeInterval(-21 * 86_400)
    var start = last
    for date in dates.filter({ $0 >= limit }).sorted(by: >) {
        guard start.timeIntervalSince(date) < 7 * 86_400 else { break }
        start = date
    }
    return calendar.startOfDay(for: start)
}

struct StreetSource: Equatable {
    let city: City
    let version: Int
}

/// A place from Apple Maps that most of a spot's photos are in.
struct Landmark: Equatable {
    let name: String
    /// Whether it's a building or an airport, which says more than the street it's on. A big park doesn't.
    let isCompact: Bool

    /// `areas` has everything around the middle of the spot, smallest first. `circle` goes around the first of them, or
    /// just the address. `broad` are names that say no more than where you already are.
    init?(areas: [String], circle: CLCircularRegion?, broad: [String?], town: String? = nil, neighborhood: String? = nil, around spot: Vicinity) {
        // MapKit's circle for an address.
        let outlined = circle.map { $0.radius > 75 } ?? false
        let known = Set(broad.compactMap { $0?.lowercased() })
        let useful = areas.enumerated().filter {
            !known.contains($1.lowercased()) && !Self.isStop($1) && !(outlined && $0 == 0 ? $1 == "Manhattan" : Self.isVast($1))
        }
        // An airport says more than one of its terminals or stations. The last is the whole of it.
        let airport = useful.last { Self.isAirport($0.element) }
        guard let (order, found) = airport ?? useful.first else { return nil }
        let outline = outlined && order == 0 ? circle : nil
        let center = outline.map { MKMapPoint($0.center) } ?? spot.center
        let reach = max(outline?.radius ?? 400, airport == nil ? 0 : 2_500)
        let inside = spot.photos.count { MKMapPoint($0.coordinate).distance(to: center) <= reach }
        guard inside * 5 >= spot.photos.count * 3 else { return nil }
        name = airport != nil ? Self.airport(found, town: town) : Self.plain(found, town: town, neighborhood: neighborhood)
        // Most museums, stations and squares come without a size, only the point you're at.
        let venue = ["Museum", "Stadium", "Arena", "Center", "Mall", "Castle"].contains { found.contains($0) }
        isCompact = airport != nil || (outline.map { $0.radius <= (venue ? 1_500 : 600) } ?? (!outlined && order == 0))
    }

    static func isAirport(_ name: String) -> Bool {
        ["Airport", "Airfield", "Aeropuerto", "Aeroporto", "Aéroport", "Flughafen"].contains { name.contains($0) } && !name.contains("TGV")
    }

    /// The way you'd say it: "Puerto Vallarta Airport", not "Licenciado Gustavo Díaz Ordaz International Airport".
    private static func airport(_ name: String, town: String?) -> String {
        var short = name.replacing(#/ (International|Intercontinental|Municipal|Memorial) Airport$/#, with: " Airport")
        if let match = short.wholeMatch(of: #/Airport of (.+)/#) { short = "\(match.1) Airport" }
        // Nobody says the whole of a name with a title. Other long ones stay: a big airport is often in a suburb, not the city it's named for.
        if let town, short.contains(#/^(Licenciado|General|Don|Doctor|Capitán) /#) { return "\(town) Airport" }
        return short
    }

    /// Without slogans, or the town it's in, which is shown below.
    private static func plain(_ name: String, town: String?, neighborhood: String?) -> String {
        // "Massachusetts Institute of Technology" is in a neighborhood called MIT.
        let initials = String(name.split(separator: " ").filter { !["of", "the", "and"].contains($0) }.compactMap(\.first))
        if let neighborhood, neighborhood.count > 2, neighborhood == initials { return neighborhood }
        // Taglines, hotel chains, what else a resort has, a park's offices and a company's legal name.
        var short = name.replacing(#/ - An? .*$/#, with: "").replacing(#/ and Trauma Center$/#, with: "")
        short = short.replacing(#/,? [^,]*(Collection )?by (Hilton|Marriott|Hyatt|IHG|Wyndham)$/#, with: "")
        short = short.replacing(#/( Golf)? (&|and) Spa( Resort)?$| Hotel (&|and) Casino$/#, with: "")
        short = short.replacing(#/ - (Headquarters|Visitor Center|Main Entrance)$/#, with: "").replacing(#/ And Wilderness$/#, with: "")
        short = short.replacing(#/,? (Inc\.|LLC|Ltd\.?)( -)?(?= |$)/#, with: "")
        short = short.replacing(#/^University of California(, | ?- ?)/#, with: "UC ")
        // "Estación de Madrid - Puerta de Atocha - Almudena Grandes" is also named for someone.
        let parts = short.components(separatedBy: " - ")
        if parts.count > 2 { short = parts.dropLast().joined(separator: " - ") }
        // A very long "museum - building" goes by the shorter of the two.
        if parts.count == 2, short.count > 45, let brief = parts.min(by: { $0.count < $1.count }), brief.contains(" ") { short = brief }
        if let town, short.hasSuffix(" " + town) {
            let rest = String(short.dropLast(town.count + 1))
            // But not "Museum of London", or "Hotel" on its own.
            if rest.count >= 12, !["of", "de", "the", "at", "in"].contains(rest.split(separator: " ").last) { short = rest }
        }
        return short
    }

    /// Stations named after their corner, like "Church & Market/14th", "9th & Main" and "42 St–Bryant Pk".
    private static func isStop(_ name: String) -> Bool {
        name.contains("/") || name.contains(#/^\d+(st|nd|rd|th) & | & \d+(st|nd|rd|th)$/#) || name.contains(#/\b(St|Ave|Av|Blvd) ?(&|–|$)/#)
    }

    /// Islands, forests and territories count as landmarks too, which doesn't narrow it down much.
    private static func isVast(_ name: String) -> Bool {
        ["Manhattan", "Maui", "Oʻahu", "Kauaʻi", "Molokaʻi", "Lānaʻi", "Venezia", "Puerto Rico"].contains(name)
            || ["Island", "Isla ", "Île ", "Isola ", "National Forest", "Recreation Area", "Management Unit"].contains { name.contains($0) }
    }
}

struct StreetNetwork: Sendable {
    fileprivate(set) var segments: StreetSegments
    let districts: [String: MKMapRect]
    /// Everywhere there are streets, including the towns around the city.
    let bounds: Bounds

    init(data: Data) throws {
        segments = try StreetPack.compactSegments(from: data)
        try Task.checkCancellation()
        var names: [String: String] = [:]
        segments.renameDistricts { district in
            if let known = names[district] { return known }
            let name = Self.partName(district)
            names[district] = name
            return name
        }
        var regions: [String: MKMapRect] = [:]
        for (i, segment) in segments.enumerated() {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            var region = regions[segment.district] ?? .null
            for pair in segment.points {
                let coordinate = CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0])
                guard CLLocationCoordinate2DIsValid(coordinate) else { continue }
                region = region.union(.init(origin: MKMapPoint(coordinate), size: .init(width: 1, height: 1)))
            }
            regions[segment.district] = region
        }
        districts = regions
        let all = regions.values.reduce(MKMapRect.null) { $0.union($1) }
        let corner = MKMapPoint(x: all.minX, y: all.maxY).coordinate, other = MKMapPoint(x: all.maxX, y: all.minY).coordinate
        // Slightly padded, so photos just outside the edge still match streets.
        bounds = Bounds(south: corner.latitude - 0.003, north: other.latitude + 0.003, west: corner.longitude - 0.003, east: other.longitude + 0.003)
    }

    /// What people would call a part of town, or nothing if the map only has a number or another alphabet for it.
    static func partName(_ name: String) -> String {
        if name.wholeMatch(of: #/Ward \d+|\d+(st|nd|rd|th) [Dd]istrict( of .+)?|Municipio (Roma )?[IVXL]+/#) != nil
            || name.range(of: #"\p{Latin}"#, options: .regularExpression) == nil { return "" }
        return name.replacing(#/^(UPZ|Gradski kotar|Quartiere|Districte de|Distrito de|Lyon(?= \d)) /#, with: "")
            .replacing(#/ (stadsdelsområde|(City |Municipal )?Council)$/#, with: "")
            .replacing("Arrondissement of Paris", with: "Arrondissement")
    }
}

/// Everywhere you took photos in and around a city, in squares about 400 m across, whether or not there's a street nearby.
struct Places: Sendable {
    struct Spot: Sendable {
        let x: Int, y: Int
        let center: MKMapPoint
        /// One for each day.
        let days: [Date]
        let photos: Int
        /// The longest you're known to have stayed, in seconds.
        let stay: Double
        /// Within the city, but nowhere near a street or a path. That's almost always a boat.
        let adrift: Bool
    }
    /// Somewhere you took a lot of photos, like home, a favorite park or an office.
    struct Hub: Sendable {
        let id: String
        let center: MKMapPoint
        let dates: [Date]
    }
    /// The width of a square, in map units.
    let cell: Double
    let spots: [Spot]
    let hubs: [Hub]

    init(_ photos: [Photo], in city: City, streets: StreetIndex) {
        let calendar = city.calendar
        let cell = 400 / MKMetersPerMapPointAtLatitude(city.region.center.latitude)
        struct Square: Hashable { let x, y: Int }
        var squares: [Square: (x: Double, y: Double, count: Double, days: [Date: ClosedRange<Date>])] = [:]
        let still = Self.stops(photos)
        for photo in still {
            let point = MKMapPoint(photo.coordinate)
            var spot = squares[Square(x: Int(point.x / cell), y: Int(point.y / cell))] ?? (0, 0, 0, [:])
            spot.x += point.x
            spot.y += point.y
            spot.count += 1
            let day = calendar.startOfDay(for: photo.date)
            let known = spot.days[day] ?? photo.date...photo.date
            spot.days[day] = min(known.lowerBound, photo.date)...max(known.upperBound, photo.date)
            squares[Square(x: Int(point.x / cell), y: Int(point.y / cell))] = spot
        }
        self.cell = cell
        hubs = Self.hubs(photos, unit: cell / 400)
        // Each square is marked where one of its photos is, the closest to their average. Two clumps would average out
        // to somewhere in between, with nothing there.
        var middles: [Square: (point: MKMapPoint, off: Double)] = [:]
        for photo in still {
            let point = MKMapPoint(photo.coordinate), square = Square(x: Int(point.x / cell), y: Int(point.y / cell))
            guard let spot = squares[square] else { continue }
            let off = hypot(point.x - spot.x / spot.count, point.y - spot.y / spot.count)
            if off < middles[square]?.off ?? .infinity { middles[square] = (point, off) }
        }
        spots = squares.map { square, spot in
            let center = middles[square]!.point
            var ashore = !city.contains(center.coordinate)
            if !ashore { streets.visit(MKMapRect(x: center.x - cell, y: center.y - cell, width: 2 * cell, height: 2 * cell)) { _ in ashore = true } }
            return Spot(x: square.x, y: square.y, center: center, days: spot.days.values.map(\.upperBound), photos: Int(spot.count),
                        stay: spot.days.values.map { $0.upperBound.timeIntervalSince($0.lowerBound) }.max() ?? 0, adrift: !ashore)
        }
    }

    /// The busiest spots about a block across, at least half a kilometer apart. `unit` is a meter in map units.
    private static func hubs(_ photos: [Photo], unit: Double) -> [Hub] {
        struct Square: Hashable { let x, y: Int }
        let side = 60 * unit
        let squares = Dictionary(grouping: photos.filter { CLLocationCoordinate2DIsValid($0.coordinate) }) { photo in
            let point = MKMapPoint(photo.coordinate)
            return Square(x: Int(point.x / side), y: Int(point.y / side))
        }
        func block(_ square: Square) -> [Photo] {
            (-1...1).flatMap { x in (-1...1).flatMap { y in squares[Square(x: square.x + x, y: square.y + y)] ?? [] } }
        }
        let least = max(60, photos.count / 100)
        // A block can't have more than nine times its busiest square.
        let busy = squares.filter { $0.value.count * 9 >= least }.keys.map { ($0, block($0)) }.filter { $0.1.count >= least }
            .sorted { ($0.1.count, $0.0.x, $0.0.y) > ($1.1.count, $1.0.x, $1.0.y) }
        var hubs: [Hub] = []
        for (square, photos) in busy where hubs.count < 12 {
            let points = photos.map { MKMapPoint($0.coordinate) }
            let center = MKMapPoint(x: points.reduce(0) { $0 + $1.x } / Double(points.count), y: points.reduce(0) { $0 + $1.y } / Double(points.count))
            guard hubs.allSatisfy({ hypot($0.center.x - center.x, $0.center.y - center.y) > 500 * unit }) else { continue }
            hubs.append(Hub(id: "hub \(square.x) \(square.y)", center: center, dates: photos.map(\.date)))
        }
        return hubs
    }

    /// Leaves out photos taken on the way somewhere, like from a ferry or a car: far from the ones before and after
    /// for how soon they came.
    static func stops(_ photos: [Photo]) -> [Photo] {
        let sorted = photos.filter { CLLocationCoordinate2DIsValid($0.coordinate) }.sorted { $0.date < $1.date }
        let points = sorted.map { MKMapPoint($0.coordinate) }
        return stops(in: sorted) { points[$0].distance(to: points[$1]) }
    }

    /// Reuse the test worldwide with a distance that crosses the date line. The time bounds only move forward,
    /// so even a library with thousands of shots in a single burst takes one pass.
    static func stops(in sorted: [Photo], distance: (Int, Int) -> Double) -> [Photo] {
        var before = -1, after = 0
        func speed(_ i: Int, _ j: Int) -> Double? {
            guard sorted.indices.contains(j) else { return nil }
            let elapsed = abs(sorted[j].date.timeIntervalSince(sorted[i].date))
            return elapsed <= 2_400 ? distance(i, j) / elapsed : nil
        }
        return sorted.indices.compactMap { i in
            let time = sorted[i].date
            while before + 1 < i, time.timeIntervalSince(sorted[before + 1].date) >= 90 { before += 1 }
            while after < sorted.count, sorted[after].date.timeIntervalSince(time) < 90 { after += 1 }
            let back = speed(i, before), ahead = speed(i, after)
            return back == nil && ahead == nil || min(back ?? .infinity, ahead ?? .infinity) < 4 ? sorted[i] : nil
        }
    }
}

struct StreetHistory: Identifiable, Sendable {
    let id = UUID()
    let city: City
    /// What this was worked out from: the photos in and around the city.
    let evidence: [Photo]
    /// Without their points. Use `geometry` for those.
    let segments: StreetSegments
    let geometry: StreetIndex
    let districts: [String: MKMapRect]
    let visits: [StreetVisit]
    /// Photos by the section they were taken on, oldest first.
    let photos: [Int: [Photo]]
    let bySection: [Int: [StreetVisit]]
    let nearby: Familiarity
    let links: WalkLinks
    let places: Places
    /// The share of the city's streets you've ever seen, from 0 to 1. All count the same, because the fog covers them all.
    let explored: Double
    /// When your latest trip here began.
    let lastTrip: Date?
    /// The parts of the city, if the map divides it. A small town is often just one part, streets in no part are filed
    /// under the city's name, and the towns around it aren't parts of it.
    let neighborhoods: Set<String>

    init(city: City, network: consuming StreetNetwork, photos evidence: [Photo]) throws {
        self.city = city
        self.evidence = evidence
        districts = network.districts
        let calendar = city.calendar
        let local = evidence.filter { city.bounds.contains($0) || network.bounds.contains($0) }
        let walks = try WalkMatcher(segments: network.segments).history(for: local, calendar: calendar)
        visits = walks.visits
        photos = walks.photos
        bySection = Dictionary(grouping: visits.reversed(), by: \.segment)
        nearby = try Familiarity(segments: network.segments, visits: visits)
        // Project only after matching, then let the source points go. The section numbers stay the same.
        let geometry = try StreetIndex(network.segments, checkCancellation: Task.checkCancellation)
        self.geometry = geometry
        network.segments.removePoints()
        segments = network.segments
        links = WalkLinks(segments: segments, walked: bySection.keys)
        places = Places(evidence, in: city, streets: geometry)
        explored = Coverage(segments: segments, nearby: nearby, since: nil).city.streets
        lastTrip = startOfLastTrip(in: local.map(\.date), calendar: calendar)
        var parts = Set<String>()
        for segment in segments where !segment.outside && !segment.district.isEmpty { parts.insert(segment.district) }
        neighborhoods = parts.count > 1 ? parts.filter { !city.isCalled($0) } : []
    }
}

/// Photos too close together to tell apart on the map, behind the best one.
struct PhotoGroup {
    let photos: [Photo]
    let center: MKMapPoint
    /// In meters.
    let radius: Double
    /// The photo on its thumbnail.
    var cover: Photo? = nil
}

/// The photos around a spot on the map, and what you did there.
struct Vicinity: Identifiable, Sendable {
    fileprivate(set) var id = UUID()
    let center: MKMapPoint
    /// In meters.
    let radius: Double
    /// The latest day first. On the Mac each day starts with its best and bursts wait their turn.
    private(set) var photos: [Photo]
    /// Where each year is among them. Worked out once, because a city can have 50,000.
    private(set) var years: [(year: Int, photos: Range<Int>)]
    /// Set when it's everything from a city, rather than around a spot.
    private(set) var city: City?
    /// The one to stand for them: from the map, the one that was on the thumbnail.
    fileprivate(set) var cover: Photo?
    /// A city's picture can be from just outside it. Then this is that and the photos, to look through from there.
    fileprivate(set) var album: [Photo]?
    /// All of a city's photos are in, in order. Until then its page is only its name.
    fileprivate(set) var isOrdered = false
    /// The street most of the photos are on, if there is one.
    let street: String
    /// The neighborhood or town most of them are in. Empty if the map doesn't say.
    let district: String
    /// That street's sections here.
    let sections: Set<Int>
    private(set) var days: Int
    /// Whether some of those days are only a good guess.
    private(set) var inferred: Bool
    /// The last time you were probably here, with or without taking a photo.
    private(set) var lastVisit: Date?
    /// The days you walked by, with or without taking a photo.
    private var walks: Set<Date> = []
    /// The clock where this is, which the days and years go by.
    let calendar: Calendar
    /// Whether it's a group of photos on the map, rather than everything around a click.
    var isGroup: Bool { members != nil }
    /// Keep the original group so Restore can bring its photos back.
    fileprivate var members: Set<Photo.ID>?
    fileprivate var clickRadius: Double?
    /// The name it was searched for, and the sections that are that street or part of town.
    private(set) var title: String?
    fileprivate var scope: (city: City.ID, sections: Set<Int>)?
#if os(macOS)
    fileprivate var remoteName: PlaceNames.Name?
#endif

    /// Around a click. Looks a little farther if there's nothing there, and then along any walks that came through.
    init?(around center: MKMapPoint, radius: Double, in library: [Photo], history: StreetHistory?, scores: [Photo.ID: Float] = [:],
          calendar: Calendar? = nil) {
        func nearby(_ meters: Double) -> [Photo] {
            let reach = meters / MKMetersPerMapPointAtLatitude(center.coordinate.latitude)
            let low = MKMapPoint(x: center.x - reach, y: center.y + reach).coordinate, high = MKMapPoint(x: center.x + reach, y: center.y - reach).coordinate
            let bounds = Bounds(south: low.latitude, north: high.latitude, west: low.longitude, east: high.longitude)
            return library.filter {
                guard bounds.contains($0) else { return false }
                let point = MKMapPoint($0.coordinate)
                return hypot(remainder(point.x - center.x, MKMapSize.world.width), point.y - center.y) <= reach
            }
        }
        var reach = radius, found = nearby(radius)
        if found.isEmpty {
            reach = 2 * radius
            found = nearby(reach)
        }
        if found.isEmpty, let history {
            let walked = Self.walked(within: radius, of: center, in: history)
            let calendar = history.city.calendar
            let visits = walked.flatMap { history.bySection[$0] ?? [] }, days = Set(visits.map { calendar.startOfDay(for: $0.date) })
            var along = history.links.toPhotos(from: walked, visits: history.bySection, calendar: calendar)
            if along.allSatisfy({ history.photos[$0] == nil }) {
                // Trails can be joined across a gap, so go by the photo behind the visit instead.
                let evidence = Set(visits.map(\.photoID))
                along.formUnion(history.photos.filter { $0.value.contains { evidence.contains($0.id) } }.keys)
            }
            // Farther along, only the days you came this way count. A busy street would drown them out.
            found = along.flatMap { history.photos[$0] ?? [] }.filter { days.contains(calendar.startOfDay(for: $0.date)) }
            // The map can update before the walks are matched again.
            let current = Set(library)
            found.removeAll { !current.contains($0) }
        }
        guard !found.isEmpty else { return nil }
        self.init(of: found, around: center, radius: reach, history: history, isGroup: false, scores: scores, calendar: calendar)
        clickRadius = radius
    }

    /// These photos in particular.
    init(of photos: [Photo], around center: MKMapPoint, radius: Double, history: StreetHistory?, isGroup: Bool = true,
         title: String? = nil, sections scope: Set<Int>? = nil, scores: [Photo.ID: Float] = [:], calendar: Calendar? = nil) {
        self.title = title
        // Section numbers only mean something in their own city.
        self.scope = history.flatMap { history in scope.map { (history.city.id, $0) } }
        members = isGroup ? Set(photos.map(\.id)) : nil
        self.center = center
        self.radius = radius
        // The city on the map, unless this is somewhere else.
        let calendar = calendar ?? history.flatMap { $0.city.contains(center.coordinate) ? $0.city.calendar : nil }
            ?? .gregorian(in: PhotoZones.zone(at: center.coordinate))
        self.calendar = calendar
#if os(macOS)
        self.photos = Moments.ordered(photos, scores: scores, calendar: calendar)
#else
        self.photos = photos.sorted { $0.date > $1.date }
#endif
        years = Self.years(self.photos, calendar: calendar)
        cover = Moments.cover(photos, scores: scores)
        let latest = photos.map(\.date).max()
        let taken = Self.days(photos.lazy.map(\.date), calendar: calendar)
        guard let history else {
            street = ""; district = ""; sections = []
            days = taken.count; inferred = false; lastVisit = latest
            return
        }
        let ids = Set(photos.map(\.id))
        var streets: [String: Int] = [:], districts: [String: Int] = [:]
        let walked = scope ?? Self.walked(within: radius, of: center, in: history)
        for (section, there) in history.photos {
            let count = there.count { ids.contains($0.id) }
            guard count > 0 else { continue }
            let segment = history.segments[section]
            if !["", "Path", "Road", "Steps"].contains(segment.name) { streets[segment.name, default: 0] += count }
            districts[segment.district, default: 0] += count
        }
        func most(_ counts: [String: Int]) -> (key: String, value: Int)? { counts.max { ($0.value, $1.key) < ($1.value, $0.key) } }
        let top = most(streets), main = top.flatMap { 2 * $0.value >= photos.count ? $0.key : nil } ?? ""
        street = main
        var area = most(districts)?.key ?? ""
        if districts.isEmpty, let near = history.geometry.nearest(to: center, tolerance: max(radius, 300) / MKMetersPerMapPointAtLatitude(center.coordinate.latitude)) {
            area = history.segments[near].district
        }
        district = history.city.isCalled(area) ? "" : area
        sections = main.isEmpty ? [] : walked.filter { history.segments[$0].name == main }
        let visits = walked.flatMap { history.bySection[$0] ?? [] }
        walks = Self.days(visits.lazy.map(\.date), calendar: calendar)
        days = walks.union(taken).count
        inferred = !walks.isSubset(of: taken)
        lastVisit = max(latest ?? .distantPast, visits.map(\.date).max() ?? .distantPast)
    }

#if os(macOS)
    /// Everything from a city, under its name. With no photos yet, it's what shows while they're put in order.
    init(city: City, photos: [Photo], picture: Photo.ID? = nil, scores: [Photo.ID: Float] = [:]) {
        self.city = city
        title = city.title
        center = MKMapPoint(city.region.center)
        radius = 0
        calendar = city.calendar
        self.photos = Moments.ordered(photos, scores: scores, calendar: calendar)
        years = Self.years(self.photos, calendar: calendar)
        // The city's picture from the sidebar, if it's one of these. Until there is one, the best without people.
        cover = photos.first { $0.id == picture } ?? {
            let best = photos.sorted { (scores[$0.id] ?? 0, $0.date) > (scores[$1.id] ?? 0, $1.date) }.prefix(200)
            let people = PhotoLibrary.people(among: best.map(\.id))
            return Moments.cover(best.filter { !people.contains($0.id) }, scores: scores) ?? Moments.cover(photos, scores: scores)
        }()
        street = ""
        district = ""
        sections = []
        days = Self.days(photos.lazy.map(\.date), calendar: calendar).count
        inferred = false
        lastVisit = photos.map(\.date).max()
    }
#endif

#if os(macOS)
    /// One place on a trip. Without its photos, it's what shows while they're put in order.
    init(place group: TripDetail.Group, on trip: TripDetail, photos: [Photo]?, scores: [Photo.ID: Float] = [:]) {
        title = group.name ?? trip.row.title ?? "Trip"
        center = group.center
        radius = 0
        calendar = group.city?.calendar ?? .gregorian(in: PhotoZones.zone(at: group.center.coordinate))
        self.photos = Moments.ordered(photos ?? [], scores: scores, calendar: calendar)
        years = Self.years(self.photos, calendar: calendar)
        // The picture from its row, if it's from here.
        let available = photos ?? group.photos
        cover = available.first { $0 == trip.row.cover } ?? photos.flatMap { photos in
            let best = group.featured.filter(Set(photos).contains).prefix(100)
            let people = PhotoLibrary.people(among: best.map(\.id))
            return best.first { !people.contains($0.id) && $0.kind != .video } ?? Moments.cover(photos, scores: scores)
        }
        isOrdered = photos != nil
        street = ""
        district = ""
        sections = []
        days = Self.days(self.photos.lazy.map(\.date), calendar: calendar).count
        inferred = false
        lastVisit = self.photos.map(\.date).max()
    }

    /// Only what's from the time range, in the same order. It keeps its picture, whenever that's from.
    func since(_ cutoff: Date?) -> Vicinity {
        guard let cutoff, !photos.isEmpty else { return self }
        var recent = self
        recent.photos = photos.filter { $0.date >= cutoff }
        recent.years = Self.years(recent.photos, calendar: calendar)
        recent.walks = walks.filter { $0 >= cutoff }
        let taken = Self.days(recent.photos.lazy.map(\.date), calendar: calendar)
        recent.days = recent.walks.union(taken).count
        recent.inferred = !recent.walks.isSubset(of: taken)
        if let last = lastVisit, last < cutoff { recent.lastVisit = nil }
        if let cover, cover.date < cutoff || album != nil { recent.album = [cover] + recent.photos }
        return recent
    }
#endif

    /// Where each year is, in photos that are latest day first.
    private static func years(_ photos: [Photo], calendar: Calendar) -> [(year: Int, photos: Range<Int>)] {
        var years: [(year: Int, photos: Range<Int>)] = [], current: DateInterval?, first = 0
        for (i, photo) in photos.enumerated() where current.map({ photo.date < $0.start || photo.date >= $0.end }) ?? true {
            if let current { years.append((calendar.component(.year, from: current.start), first..<i)) }
            current = calendar.dateInterval(of: .year, for: photo.date)
            first = i
        }
        if let current { years.append((calendar.component(.year, from: current.start), first..<photos.count)) }
        return years
    }

    /// The start of each day among the dates. Asking the calendar is slow, and around a big set of photos there are tens
    /// of thousands of walks, so it's asked once for each day.
    static func days(_ dates: some Sequence<Date>, calendar: Calendar) -> Set<Date> {
        var days = Set<Date>(), day: DateInterval?
        for date in dates.sorted() where day.map({ date >= $0.end }) ?? true {
            day = calendar.dateInterval(of: .day, for: date)
            days.insert(day?.start ?? calendar.startOfDay(for: date))
        }
        return days
    }

    private static func walked(within meters: Double, of center: MKMapPoint, in history: StreetHistory) -> Set<Int> {
        let reach = meters / MKMetersPerMapPointAtLatitude(center.coordinate.latitude)
        var found = Set<Int>()
        history.geometry.visit(MKMapRect(x: center.x - reach, y: center.y - reach, width: 2 * reach, height: 2 * reach)) { section in
            guard history.bySection[section] != nil else { return }
            if history.geometry.distance(from: center, to: section) <= reach { found.insert(section) }
        }
        return found
    }

    /// The landmark, street or neighborhood to call it, in that order.
    func name(landmark: Landmark?, neighborhood: String?, locality: String?, city: String?) -> String {
        // A bridge's sidewalks have names of their own.
        let street = street.replacing(#/ (East |West |North |South )?Sidewalk$/#, with: "")
        // Not "1st Arr.", "I Municipio" or an airport's own neighborhood.
        // Nor "Northeast" on its own. Away from the cities, with nothing under it, "Downtown" needs its town.
        var neighborhood = neighborhood.map { $0.replacing(#/ \(.*\)$/#, with: "") }
            .flatMap { $0.contains(#/\d|Municipio|Airport|Aeropuerto|^(North|South)?(east|west)?$|^(North|South|East|West)$/#) ? nil : $0 }
        if neighborhood == "Downtown", city == nil, let locality { neighborhood = "Downtown \(locality)" }
        return [landmark.flatMap { $0.isCompact ? $0.name : nil }, street, landmark?.name, district, neighborhood, locality, city]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }

    /// Never repeats what the name already says.
    static func setting(under name: String?, district: String, city: String) -> String {
        // A neighborhood says little about an airport.
        let district = name.map(Landmark.isAirport) == true ? "" : district
        return [district, city].first { !$0.isEmpty && !" \(name ?? "") ".localizedCaseInsensitiveContains(" \($0) ") } ?? ""
    }

    /// What to show on the map.
    var area: MKMapRect {
        let reach = radius / MKMetersPerMapPointAtLatitude(center.coordinate.latitude)
        return MKMapRect(x: center.x - reach, y: center.y - reach, width: 2 * reach, height: 2 * reach)
    }

    func name(landmark: Landmark?, subLocality: String?, locality: String?, city: String?) -> String {
        // A bridge's sidewalks have names of their own.
        let road = street.replacing(#/ (East |West |North |South )?Sidewalk$/#, with: "")
        return [landmark.flatMap { $0.isCompact ? $0.name : nil }, road, landmark?.name, district,
                subLocality, locality, city].compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }
}

struct StreetDisplay: Equatable {
    let history: UUID?
    let window: TimeWindow
    let reference: Date
    let selected: Vicinity.ID?
}

@MainActor @Observable
final class Exploration {
    private struct Layer {
        let display: StreetDisplay
        let coverage: Coverage
        let overlay: StreetOverlay
    }

    let catalog: CityCatalog
    private let defaults: UserDefaults

    init(catalog: CityCatalog? = nil, defaults: UserDefaults = .standard) {
        self.catalog = catalog ?? CityCatalog()
        self.defaults = defaults
        chosen = (defaults.object(forKey: "fogRange") as? Int).flatMap(TimeWindow.init) ?? .lifetime
    }
    private(set) var city: City?
    private(set) var history: StreetHistory?
    private(set) var coverage: Coverage?
    private(set) var overlay: StreetOverlay?
    /// Every city you've been to, for when the map's too far out for streets.
    private(set) var lights: NightLights?
    /// When you took photos in each city, for the lights and the Earth view.
    @ObservationIgnored var visits: [(city: City, dates: [Date])] = [] { didSet { light() } }
#if os(macOS)
    private(set) var remotePlaces: [RemotePlace] = []
    @ObservationIgnored private var lightingRemote: Task<Void, Never>?
    private struct RemoteFilter: Equatable { let since: Date?, until: Date }
    @ObservationIgnored private var remoteFilter: RemoteFilter?

    func record(_ visits: [(city: City, dates: [Date])], remote: [RemotePlace]) {
        remotePlaces = remote
        remoteFilter = nil
        self.visits = visits
    }
#endif
    private(set) var error: String?
    /// Where you clicked.
    private(set) var vicinity: Vicinity? {
        didSet { lookBack() }
    }
#if os(macOS)
    /// The same, with only what's in the time range. It's what the panel shows.
    private(set) var panel: Vicinity?
    private(set) var cityPage: Vicinity?
    private(set) var cityPhotos: Vicinity?
#endif
    /// What to call it. Nil until that's known.
    private(set) var place: String?
    @ObservationIgnored weak var atlas: Atlas?
    @ObservationIgnored private var view: Bounds?
    @ObservationIgnored private var naming: Task<Void, Never>?
    /// How far back to look.
    var window: TimeWindow {
        get { widened ?? chosen }
        set {
            widened = nil
            chosen = newValue
#if os(iOS)
            select(nil)
#endif
            light()
        }
    }
#if os(iOS)
    /// Set once iOS says it's short of memory. From then on, only the city on the map is kept ready.
    @ObservationIgnored private var short = false
#endif
    private var chosen: TimeWindow {
        didSet { defaults.set(chosen.rawValue, forKey: "fogRange") }
    }
    /// Reaches back to your last trip to this city, when your own choice wouldn't. Never outlasts the visit.
    private var widened: TimeWindow?
    var reference = Date.now { didSet { light() } }
    var cutoff: Date? { window.start(ending: reference, calendar: city?.calendar ?? .current) }
    private(set) var center = MKMapPoint(CLLocationCoordinate2D(latitude: 37.763, longitude: -122.445))
    private var streetScale = false

    // Cities you've opened lately, newest last, so going back to one is instant.
    @ObservationIgnored private var kept: [StreetHistory] = []
    @ObservationIgnored private var layers: [UUID: Layer] = [:]
    private struct Matching {
        let city: City
        let evidence: [Photo]
        /// For a city you opened, rather than one being readied ahead of time.
        var foreground: Bool
        let job: Task<StreetHistory, any Error>
    }
    /// Streets being matched, the one wanted longest ago first. A Mac lets one you've moved on from finish beside the
    /// next. An iPhone hasn't the room, so it stops it, and waits for its buffers to go before starting another.
    @ObservationIgnored private var building: [Matching] = []
#if os(macOS)
    private static let atOnce = 2
#else
    private static let atOnce = 1
#endif
    /// How many have been started, for the tests.
    @ObservationIgnored private(set) var started = 0
    @ObservationIgnored private var shown: StreetDisplay?
    /// The library the current history was last checked against.
    @ObservationIgnored private var checked: StreetSource?

    /// The neighborhood in the middle of the map.
    var localDistrict: String? {
        guard streetScale, let history, let overlay,
              let id = overlay.nearest(to: center, tolerance: 240 / MKMetersPerMapPointAtLatitude(center.coordinate.latitude))
        else { return nil }
        let name = history.segments[id].district
        return history.neighborhoods.contains(name) ? name : nil
    }

    /// Everything that goes by the time range and isn't worked out with the streets.
    private func light() {
        let since = cutoff, until = reference
        let cities = NightLights(visits, since: since, until: until)
#if os(macOS)
        let places = remotePlaces
        if !places.isEmpty {
            // The last ones stay until the new ones are ready, or they'd all blink when a photo is hidden.
            lights = NightLights(cities, remote: lights?.remote)
            let filter = RemoteFilter(since: since, until: until)
            // A change of city doesn't require a new worldwide layout if the time range is still the same.
            if remoteFilter != filter {
                remoteFilter = filter
                lightingRemote?.cancel()
                lightingRemote = Task { [weak self] in
                    let work = Task.detached(priority: .userInitiated) { RemoteLights(places, beside: cities.dots, since: since, until: until) }
                    let remote = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                    guard !Task.isCancelled, let self, let cities = self.lights else { return }
                    self.lights = NightLights(cities, remote: remote)
                }
            }
        } else {
            lightingRemote?.cancel()
            lightingRemote = nil
            remoteFilter = nil
            lights = cities
        }
#else
        lights = cities
#endif
        lookBack()
#if os(macOS)
        filterCityPhotos()
#endif
    }

    private func lookBack() {
#if os(macOS)
        panel = vicinity?.since(cutoff)
#endif
    }

    /// The cities a view this tall can be about, those of them near a point in it, and those the point is inside of, smallest first.
    private func cities(around point: CLLocationCoordinate2D, height: Double) -> (inScale: [City], nearby: [City], around: [City]) {
        // From farther out than this, whole cities are lights.
        let inScale = catalog.cities.filter {
            let tall = $0.bounds.north - $0.bounds.south
            return height < max(min(1.4, max(0.55, tall * 3)), $0.isWhole ? tall * 2.2 : 0)
        }
        var nearby = inScale.filter { $0.surrounds(point) }
        if nearby.isEmpty { nearby = inScale.filter { $0.isBeside(point) } }
        // Bounding boxes overlap, so prefer the city that actually contains the point. If there are two, like San Francisco
        // and the Bay Area, it depends how far in you are.
        return (inScale, nearby, nearby.filter { $0.contains(point) }.sorted { $0.area < $1.area })
    }

    /// The city at a point that isn't the middle of the view.
    func city(at point: CLLocationCoordinate2D, in bounds: Bounds) -> City? {
        let height = bounds.north - bounds.south, (_, nearby, around) = cities(around: point, height: height)
        return around.first { !$0.isSmall(in: height) } ?? around.last ?? nearby.min { $0.area < $1.area }
    }

    func locate(_ bounds: Bounds, preferred: City? = nil) {
        view = bounds
        var longitude = (bounds.west + bounds.east) / 2
        if bounds.west > bounds.east { longitude += longitude < 0 ? 180 : -180 }
        center = MKMapPoint(.init(latitude: (bounds.south + bounds.north) / 2, longitude: longitude))
        streetScale = bounds.north - bounds.south < 0.055
        let point = center.coordinate, height = bounds.north - bounds.south
        let (inScale, nearby, around) = cities(around: point, height: height)
#if os(macOS)
        let page = cityPage?.city
#else
        let page = vicinity?.city
#endif
        // The open city stays while you're still on it or its middle is in sight.
        let across = ((bounds.east - bounds.west + 360).truncatingRemainder(dividingBy: 360)) * cos(point.latitude * .pi / 180)
        let open = inScale.first { $0 == page && !$0.isSmall(in: min(height, across)) && ($0.contains(point) || inView($0.region.center)) }
        let next = preferred ?? open ?? around.first { !$0.isSmall(in: bounds.north - bounds.south) } ?? around.last ?? nearby.first { $0 == city }
            ?? nearby.min { $0.area < $1.area }
        if next != city {
            city = next
#if os(iOS)
            // Finishing what's started takes more room than there is.
            for work in building where work.foreground && work.city != next { work.job.cancel() }
#endif
            let known = kept.first { $0.city == next }
            appLog.notice("City changed; has street pack: \(next != nil), ready: \(known != nil)")
            show(known)
        }
    }

#if os(iOS)
    /// Short of memory. Go back to another city and it's worked out again.
    func saveMemory() {
        short = true
        let before = kept.count
        letGo { $0 != city }
        appLog.notice("Memory warning: \(before) cities ready, now \(self.kept.count)")
    }
#endif

    /// Lets go of some cities to save memory. Go back to one and it's worked out again.
    func letGo(where unwanted: (City) -> Bool) {
        for work in building where unwanted(work.city) { work.job.cancel() }
        for old in kept where unwanted(old.city) { layers[old.id] = nil }
        kept.removeAll { unwanted($0.city) }
    }

    /// Clears everything worked out from photos.
    func forget() {
        select(nil)
#if os(macOS)
        showCity(nil)
        sorted = []
        missing = []
        remotePlaces = []
#endif
        visits = []
        kept = []
        layers = [:]
        for work in building { work.job.cancel() }
        checked = nil
        show(nil)
    }

    private func show(_ next: StreetHistory?) {
        let arriving = next?.city != history?.city
        history = next
        error = nil
        if arriving {
            // Once per visit to a city, so it never fights the slider.
            widened = nil
            if let trip = next?.lastTrip, let city {
                let reaches = { (window: TimeWindow) in window.start(ending: self.reference, calendar: city.calendar).map { $0 <= trip } ?? true }
                if !reaches(chosen) { withAnimation(.snappy(duration: 0.4)) { widened = TimeWindow.allCases.first(where: reaches) } }
            }
        }
        // That can change the time range, which the lights follow.
        if arriving { light() }
        // Clicking near the edge of a city can land you in the next one.
        // A search can pick a place before the map gets there.
        let sought = { (spot: Vicinity) in spot.title != nil && next?.city.contains(spot.center.coordinate) != false }
        if let vicinity, !arriving || inView(vicinity.center.coordinate) || sought(vicinity) {
            refresh(vicinity)
        } else {
            select(nil)
        }
        if let next, let layer = layers[next.id], layer.display == display {
            apply(layer)
        } else if arriving {
            overlay = nil
            coverage = nil
            shown = nil
        }
    }

    private func inView(_ point: CLLocationCoordinate2D) -> Bool { view?.contains(latitude: point.latitude, longitude: point.longitude) ?? false }

    /// Whether streets for the city on the map are still being read, or haven't got to the map showing these yet.
    func isComing(after shown: StreetOverlay?) -> Bool {
        overlay !== shown || overlay == nil && city?.fileURL != nil && error == nil
    }

    private func apply(_ layer: Layer) {
        coverage = layer.coverage
        overlay = layer.overlay
        shown = layer.display
    }

    func source(for atlas: Atlas) -> StreetSource? {
        guard atlas.hasAccess, let city else { return nil }
        return StreetSource(city: city, version: atlas.libraryVersion)
    }

    var display: StreetDisplay {
        // Only a spot with a street to pick out changes how the streets look.
        StreetDisplay(history: history?.id, window: window, reference: reference, selected: vicinity.flatMap { $0.sections.isEmpty ? nil : $0.id })
    }

    /// Works out the streets for the city on the map, or makes sure they still match the library.
    func load(_ atlas: Atlas) async {
        // A city you passed on the way can have taken this one's room.
        guard let source = source(for: atlas), source != checked || history?.city != source.city else { return }
        while !Task.isCancelled, self.source(for: atlas) == source {
            do {
                guard let result = try await history(of: source.city, in: atlas, priority: .userInitiated),
                      !Task.isCancelled, self.source(for: atlas) == source else { return }
                checked = source
                if result.id != history?.id { show(result) }
                return
            } catch is CancellationError {
                // A round trip may cancel the decode before the view notices its destination changed.
                continue
            } catch {
                if !Task.isCancelled, self.source(for: atlas) == source {
                    appLog.error("Streets: \(error.localizedDescription)")
                    self.error = error.localizedDescription
                }
                return
            }
        }
    }

    /// Gets a few cities ready ahead of time, one after another.
    func prepare(_ cities: [City], in atlas: Atlas) async {
        for city in cities {
            while true {
                // The city on the map comes first.
                while history == nil, self.city != nil, error == nil {
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                }
                await atlas.landing()
                guard !Task.isCancelled, kept.reduce(0, { $0 + $1.segments.count }) < Self.room else { return }
#if os(iOS)
                if short { return }
                // A very large one waits until you go there, and then there's no room for more.
                if city.isVeryLarge || kept.contains(where: { $0.city.isVeryLarge }) { break }
                _ = try? await history(of: city, in: atlas, priority: .utility)
#else
                // One that gave way to a city you opened is tried again once that's done.
                do { _ = try await history(of: city, in: atlas, priority: .utility) }
                catch is CancellationError where !Task.isCancelled { continue }
                catch {}
#endif
                break
            }
        }
    }

    private func history(of city: City, in atlas: Atlas, priority: TaskPriority) async throws -> StreetHistory? {
        let foreground = priority > .utility
        let version = atlas.libraryVersion
        guard let photos = try await atlas.locations(in: city.surroundings) else { return nil }
        let job: Task<StreetHistory, any Error>
        while true {
            guard !Task.isCancelled, atlas.libraryVersion == version, !foreground || self.city == city else { return nil }
            if let known = kept.first(where: { $0.city == city }), known.evidence == photos {
                keep(known, lately: foreground)
                return known
            }
            if let i = building.firstIndex(where: { $0.city == city && $0.evidence == photos && !$0.job.isCancelled }) {
                var work = building.remove(at: i)
                if foreground { work.foreground = true }
                building.append(work)
                job = work.job
                break
            }
            // What has to stop for a city you opened: an out of date match of it, any warmup, and then with no room
            // left the one wanted longest ago.
            let full = building.count >= Self.atOnce
            if foreground, let work = building.first(where: { $0.city == city }) ?? building.first(where: { !$0.foreground })
                ?? (full ? building.first : nil) {
                work.job.cancel()
                _ = await work.job.result
                building.removeAll { $0.job == work.job }
                continue
            }
            // A warmup waits for everything else.
            if !foreground, let work = building.first {
                _ = await work.job.result
                building.removeAll { $0.job == work.job }
                await atlas.landing()
                continue
            }
#if os(iOS)
            // A queued warmup may have waited for a large city to finish or for a memory warning.
            if !foreground, short || kept.contains(where: { $0.city.isVeryLarge }) { return nil }
            // A phone can't hold a very large city next to others.
            if city.isVeryLarge { letGo { $0 != city } } else if city == self.city { letGo(where: \.isVeryLarge) }
#endif
            job = Task.detached(priority: priority) {
                let start = Date.now
                guard let url = city.fileURL else { throw CocoaError(.fileNoSuchFile) }
                let result = try StreetHistory(city: city, network: StreetNetwork(data: Data(contentsOf: url, options: .mappedIfSafe)), photos: photos)
                appLog.notice("Matched \(photos.count) photos to \(result.visits.count) visits on \(result.segments.count) streets in \(Int(Date.now.timeIntervalSince(start) * 1000)) ms")
                return result
            }
            building.append(Matching(city: city, evidence: photos, foreground: foreground, job: job))
            started += 1
            break
        }
        let done = Platform.keepWorking("Matching streets")
        defer {
            done()
            building.removeAll { $0.job == job }
        }
        let result = try await job.value
        if job.isCancelled { throw CancellationError() }
        guard atlas.libraryVersion == version else { return nil }
        keep(result, lately: foreground)
        return result
    }

    private func keep(_ history: StreetHistory, lately: Bool) {
        let old = kept.firstIndex { $0.city == history.city }
        if let old, kept[old].id == history.id, !lately { return }
        if let old {
            let previous = kept.remove(at: old).id
            if previous != history.id { layers[previous] = nil }
        }
        kept.insert(history, at: lately ? kept.count : 0)
        // The Bay Area has over 930,000 sections, at about 0.4 KB each. San Francisco stays ready next to it.
        while kept.count > 1, kept.reduce(0, { $0 + $1.segments.count }) > Self.room { layers[kept.removeFirst().id] = nil }
    }
    private static let room = 1_100_000

    func render() async {
        let settings = display
        guard let history else { overlay = nil; return }
        guard settings != shown else { return }
        let same = shown?.history == settings.history && shown?.window == window && shown?.reference == reference
        let existing = same ? coverage : nil
        let reference = settings.reference
        let since = cutoff
        let sections = vicinity?.sections ?? []
        if let shown, shown.window != settings.window {
            // Coalesce fast slider motion without recalculating the underlying walks.
            do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
        }
        let job = Task.detached(priority: .userInitiated) {
            let summary = existing ?? Coverage(segments: history.segments, nearby: history.nearby, since: since)
            try Task.checkCancellation()
            let layer = StreetOverlay(segments: history.segments, visits: history.visits, cutoff: since,
                                      referenceDate: reference, selected: sections, geometry: history.geometry, places: history.places, explored: history.explored, whole: history.city.whole, city: history.city)
            return (summary, layer)
        }
        let result = try? await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
        guard !Task.isCancelled, let result, settings == display else { return }
        let layer = Layer(display: settings, coverage: result.0, overlay: result.1)
        if settings.selected == nil, kept.contains(where: { $0.id == history.id }) { layers[history.id] = layer }
        apply(layer)
        appLog.notice("Street layer ready")
    }

#if os(macOS)
    /// The last few cities whose photos were put in order, so opening one again is immediate.
    @ObservationIgnored private var sorted: [(revision: Int, spot: Vicinity)] = []
    @ObservationIgnored private var sorting: Task<Void, Never>?
    /// Thumbnails this Mac didn't have to hand when asked, which there's no use waiting for.
    @ObservationIgnored private var missing: Set<Photo.ID> = []

    /// Whether there's nothing more to wait for before showing a photo's thumbnail.
    func hasThumbnail(_ id: Photo.ID) -> Bool { missing.contains(id) || PhotoLibrary.cachedImage(for: id, pixels: 220) != nil }

    func fetchThumbnail(_ id: Photo.ID) async {
        guard !hasThumbnail(id) else { return }
        if await PhotoLibrary.image(for: id, pixels: 220, network: false) == nil, !Task.isCancelled { missing.insert(id) }
    }

    func showCity(_ city: City?) {
        sorting?.cancel()
        guard let city, let atlas else { return setCityPage(nil) }
        let revision = atlas.mapRevision
        let shown = cityPage.flatMap { $0.city == city ? $0 : nil } ?? Vicinity(city: city, photos: [])
        if var ready = sorted.first(where: { $0.revision == revision && $0.spot.city == city })?.spot {
            ready.id = shown.id
            return setCityPage(pictured(ready))
        }
        setCityPage(pictured(shown))
        sorting = Task {
            guard var spot = await orderCity(city, in: atlas, priority: .userInitiated),
                  !Task.isCancelled, cityPage?.id == shown.id else { return }
            spot.id = shown.id
            setCityPage(pictured(spot))
        }
    }

    func prepareCityPages(_ cities: [City], in atlas: Atlas) async {
        for city in cities {
            guard !Task.isCancelled else { return }
            guard let spot = await orderCity(city, in: atlas, priority: .utility) else { continue }
            if let cover = pictured(spot).cover {
                await atlas.mapRest()
                _ = await PhotoLibrary.image(for: cover.id, pixels: 680, network: false)
            }
            // Enough for the photos that show before the page scrolls.
            for photo in spot.photos.prefix(6) {
                await atlas.mapRest()
                guard !Task.isCancelled else { return }
                await fetchThumbnail(photo.id)
            }
        }
    }

    private func orderCity(_ city: City, in atlas: Atlas, priority: TaskPriority) async -> Vicinity? {
        let revision = atlas.mapRevision
        await atlas.mapRest()
        guard !Task.isCancelled, atlas.mapRevision == revision else { return nil }
        if let ready = sorted.first(where: { $0.revision == revision && $0.spot.city == city })?.spot { return ready }
        let photos = atlas.mapPhotos, scores = atlas.scores, picture = atlas.covers.photos[city.id]
        let work = Task.detached(priority: priority) {
            var spot = Vicinity(city: city, photos: photos.filter { city.contains($0.coordinate) }, picture: picture, scores: scores)
            spot.isOrdered = true
            return spot
        }
        let spot = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        await atlas.mapRest()
        guard !Task.isCancelled, atlas.mapRevision == revision else { return nil }
        sorted.removeAll { $0.revision != revision || $0.spot.city == city }
        sorted = sorted.suffix(5) + [(revision, spot)]
        return spot
    }

    private func setCityPage(_ spot: Vicinity?) {
        cityPage = spot
        filterCityPhotos()
    }

    private func filterCityPhotos() {
        let since = cityPage.flatMap { window.start(ending: reference, calendar: $0.calendar) }
        cityPhotos = cityPage?.since(since)
    }

    func coverage(for city: City) -> Coverage? {
        if self.city == city { return coverage }
        guard let history = kept.first(where: { $0.city == city }), let layer = layers[history.id],
              layer.display.window == window, layer.display.reference == reference else { return nil }
        return layer.coverage
    }

    func updatePicture() {
        guard let spot = cityPage else { return }
        let updated = pictured(spot)
        if updated.cover != spot.cover { setCityPage(updated) }
    }

    /// With the same picture as in the sidebar, once there is one.
    private func pictured(_ spot: Vicinity) -> Vicinity {
        guard let atlas, let city = spot.city else { return spot }
        guard let id = atlas.covers.photos[city.id],
              let picture = atlas.mapPhotos.first(where: { $0.id == id }) else {
            if let cover = spot.cover, !atlas.mapPhotos.contains(cover) {
                var spot = spot
                spot.cover = nil
                spot.album = nil
                return spot
            }
            return spot
        }
        guard picture != spot.cover else { return spot }
        var spot = spot
        spot.cover = picture
        // From just over the line, it isn't one of the city's own.
        spot.album = spot.photos.isEmpty || spot.photos.contains(picture) ? nil : [picture] + spot.photos
        return spot
    }
#endif

    /// Shows what you did around a spot, if you took any photos there.
    func select(around center: MKMapPoint, radius: Double) {
        select(Vicinity(around: center, radius: radius, in: atlas?.mapPhotos ?? [], history: history, scores: atlas?.scores ?? [:],
                        calendar: calendar(at: center)))
    }

#if os(macOS)
    /// A light opens its own photos, without picking up other stops around it.
    func select(_ place: RemotePlace) -> MKMapRect? {
        guard let atlas else { return nil }
        // A scan can publish the new photos before the lights catch up.
        let members = Set(place.photos.map(\.id))
        let photos = atlas.mapPhotos.filter { members.contains($0.id) && $0.date <= reference && !atlas.excluded.contains($0.id) }
        let since = cutoff ?? .distantPast
        let recent = photos.filter { $0.date >= since }
        guard !recent.isEmpty else { return nil }
        let extent = recent.map { photo in
            let point = RemotePlace.mapPoint(photo)
            return hypot(remainder(point.x - place.center.x, MKMapSize.world.width), point.y - place.center.y)
        }.max() ?? 0
        let radius = max(80, extent * MKMetersPerMapPointAtLatitude(place.center.coordinate.latitude))
        var spot = Vicinity(of: photos, around: place.center, radius: radius, history: nil,
                            scores: atlas.scores, calendar: calendar(at: place.center))
        spot.remoteName = place.name
        select(spot)
        return spot.area
    }
#endif

    /// Shows a group of photos from the map.
    func select(_ group: PhotoGroup) {
        var spot = Vicinity(of: group.photos, around: group.center, radius: group.radius, history: history, scores: atlas?.scores ?? [:],
                            calendar: calendar(at: group.center))
        if let cover = group.cover { spot.cover = cover }
        select(spot)
    }

    /// Shows photos a search turned up, under the name that was searched for.
    func select(_ photos: [Photo], titled title: String, sections: Set<Int>?) {
        guard !photos.isEmpty else { return }
        let points = photos.map { MKMapPoint($0.coordinate) }
        let center = MKMapPoint(x: points.reduce(0) { $0 + $1.x } / Double(points.count), y: points.reduce(0) { $0 + $1.y } / Double(points.count))
        let radius = max(80, points.map { center.distance(to: $0) }.max()!)
        select(Vicinity(of: photos, around: center, radius: radius, history: history, title: title, sections: sections,
                        scores: atlas?.scores ?? [:], calendar: calendar(at: center)))
    }

    /// The same spot, now that the photos or the city have changed.
    private func refresh(_ spot: Vicinity) {
        guard let members = spot.members else { return select(around: spot.center, radius: spot.clickRadius ?? spot.radius) }
        let left = (atlas?.mapPhotos ?? []).filter { members.contains($0.id) }
        guard !left.isEmpty else { return select(nil) }
#if os(macOS)
        if let name = spot.remoteName {
            var updated = Vicinity(of: left, around: spot.center, radius: spot.radius, history: nil,
                                   scores: atlas?.scores ?? [:], calendar: spot.calendar)
            updated.remoteName = name
            updated.members = members
            updated.id = spot.id
            vicinity = updated
            return
        }
#endif
        let scope = spot.scope.flatMap { $0.city == history?.city.id ? $0.sections : nil }
        var updated = Vicinity(of: left, around: spot.center, radius: spot.radius, history: history, title: spot.title, sections: scope,
                               scores: atlas?.scores ?? [:], calendar: calendar(at: spot.center))
        if scope == nil { updated.scope = spot.scope }
        if let cover = spot.cover, updated.photos.contains(cover) { updated.cover = cover }
        updated.members = members
        select(updated)
    }

    private func calendar(at center: MKMapPoint) -> Calendar {
        .gregorian(in: PhotoZones.zone(at: center.coordinate))
    }

    /// Puts back a place that was showing, under the name it had.
    func restore(_ spot: Vicinity, named name: String?) {
        select(spot)
        if let name {
            naming?.cancel()
            place = name
        }
    }

    func refreshPlace() {
        if let vicinity { refresh(vicinity) }
#if os(macOS)
        if let city = cityPage?.city { showCity(city) }
#endif
    }

    func select(_ next: Vicinity?) {
        guard let found = next else {
            guard vicinity != nil || place != nil else { return }
            naming?.cancel()
            vicinity = nil
            place = nil
            return
        }
        let same = vicinity.map { $0.center.x == found.center.x && $0.center.y == found.center.y } ?? false
        vicinity = found
        naming?.cancel()
        if let title = found.title {
            place = title
            return
        }
        if !same {
#if os(macOS)
            place = localName(of: found)
#else
            place = nil
#endif
        }
        naming = Task {
            guard !Task.isCancelled else { return }
#if os(macOS)
            if place == nil {
                await Task.detached(priority: .userInitiated) { PlaceNames.load() }.value
                guard !Task.isCancelled else { return }
                place = localName(of: found)
            }
#endif
            let name = await name(of: found)
            if !Task.isCancelled { place = name }
        }
    }

#if os(macOS)
    private func localName(of spot: Vicinity) -> String? {
        let known = catalog.cities.filter { $0.containsForAdventure(spot.center.coordinate) }.min { $0.area < $1.area }
        let local = spot.name(landmark: nil, neighborhood: nil, locality: nil, city: known?.title)
        return local.isEmpty ? spot.remoteName?.text ?? PlaceNames.readyName(at: spot.center.coordinate)?.text : local
    }
#endif

    /// What most of the photos have in common: an airport, a ballpark or a museum they're inside, or else the street they're
    /// on, a park, or the neighborhood. Apple Maps knows the landmarks. It only gets the spot you clicked, and nothing about
    /// your photos.
    func name(of spot: Vicinity) async -> String {
        let town: City?
#if os(macOS)
        town = spot.remoteName == nil && city?.containsForAdventure(spot.center.coordinate) == true ? city : nil
#else
        town = city
#endif
        let center = spot.center.coordinate
        let request = MKReverseGeocodingRequest(location: CLLocation(latitude: center.latitude, longitude: center.longitude))
        let deadline = Task { do { try await Task.sleep(for: .seconds(1)); request?.cancel() } catch {} }
        // Deprecated, but its replacements only give the address. This has the landmarks, their size and the neighborhood.
        let found = try? await request?.mapItems.first?.placemark
        deadline.cancel()
        let landmark = found.flatMap {
            Landmark(areas: $0.areasOfInterest ?? [], circle: $0.region as? CLCircularRegion, broad: [town?.title, $0.locality, $0.country],
                     town: town.flatMap { $0.id == "BayArea" ? nil : $0.title } ?? $0.locality, neighborhood: $0.subLocality, around: spot)
        }
        let picked = spot.name(landmark: landmark, neighborhood: found?.subLocality, locality: found?.locality, city: town?.title)
#if os(macOS)
        // A town name doesn't improve on the named park, beach or island already shown.
        let offline = spot.remoteName ?? PlaceNames.readyName(at: center)
        if let offline, offline.kind == .feature, landmark == nil, spot.street.isEmpty,
           spot.district.isEmpty, found?.subLocality?.isEmpty != false { return offline.text }
        return picked.isEmpty ? localName(of: spot) ?? place ?? "" : picked
#else
        return picked
#endif
    }

    /// The neighborhood or city to show under the name.
    var setting: String { Vicinity.setting(under: place, district: vicinity?.district ?? "", city: city?.title ?? "") }

    func focus(district: String, in atlas: Atlas) {
        guard let rect = history?.districts[district] else { return }
        select(nil)
        let coordinate = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
        let scale = MKMetersPerMapPointAtLatitude(coordinate.latitude) * 1.2
        atlas.navigate(to: MKCoordinateRegion(center: coordinate, latitudinalMeters: max(640, rect.height * scale),
                                              longitudinalMeters: max(640, rect.width * scale)))
    }
}

#if os(iOS)
extension City {
    /// The Bay Area, and anything else that size.
    var isVeryLarge: Bool { ((try? fileURL?.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > 8_000_000 }
}
#endif
