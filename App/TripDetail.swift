#if os(macOS)
import MagratheaKit
import MapKit
import SwiftUI

struct TripDetail: Sendable {
    struct Group: Sendable {
        let name: String?
        let city: City?
        let photos: [Photo]
        /// Where most of them are, without a stray one from the way there.
        let region: MKCoordinateRegion
        let center: MKMapPoint
        /// The best first, which is how the map picks its thumbnails.
        let featured: [Photo]
        /// Somewhere the trip was to, and not a brief stop on the way.
        var isDestination = true
    }

    struct CityRow: Sendable {
        let cover: Photo
        let count: Int
        let elsewhere: [String]
        let dates: String
    }

    let row: TripList.Row
    let photos: [Photo]
    /// The best first, for the map.
    let featured: [Photo]
    let groups: [Group]
    let cityRows: [City.ID: CityRow]
    /// Where it opens, unless it's a journey: the one place it was to, whatever brief stops there were elsewhere.
    let destination: Int?
    /// From the first place through the others, for a trip to several.
    var journey: TripJourney? = nil

    /// This trip's lights and nobody else's: one for each place, and its stops where there are no streets to light up.
    var lights: NightLights {
        var cities: [City] = []
        let places = groups.indices.map { i in
            var id = "trip \(i)"
            // On a city's map its streets and dots are what shines, as when it's open on its own.
            if let city = groups[i].city, city.fileURL != nil, !cities.contains(city) {
                cities.append(city)
                id = city.id
            }
            return (id: id, point: groups[i].center, days: Set(groups[i].photos.map { Int($0.date.timeIntervalSinceReferenceDate / 86_400) }).count)
        }
        let outside = photos.filter { photo in !cities.contains { $0.contains(photo.coordinate) } }
        let lights = NightLights(places, cities: cities), stops = RemotePlace.find(outside: outside, among: photos)
        return NightLights(lights, remote: RemoteLights(stops, beside: lights.dots, since: nil, until: .distantFuture, spacing: 24, least: 46, dims: false))
    }

    /// All of a city, as when it's opened from the list, or the area around somewhere else, like a town on a bigger city's
    /// map. For the whole trip, that's all the places it was to, clear of the edges and the time slider.
    /// `room` is the part of the map in sight, and `covered` is measured back from its bottom right corner.
    func region(at place: Int?, familiar: [Photo], room: CGSize, covered: [CGRect] = []) -> MKCoordinateRegion {
        let shape = room.width / room.height
        func whole(_ group: Group) -> MKCoordinateRegion {
            if let city = group.city, group.name.map(city.isCalled) ?? true {
                let region = city.region(for: familiar, shape: shape)
                let seen = group.photos.count { photo in
                    abs(photo.latitude - region.center.latitude) < region.span.latitudeDelta / 2 &&
                        abs(remainder(photo.longitude - region.center.longitude, 360)) < region.span.longitudeDelta / 2
                }
                // Its photos can be all along the way there, and then there's no better place to look.
                if seen * 3 >= group.photos.count * 2 || group.region.span.latitudeDelta > 1.5 { return region }
            }
            var region = group.region
            let least = 10.0 / 111.2
            region.span.latitudeDelta = max(region.span.latitudeDelta, least / max(1, shape))
            region.span.longitudeDelta = max(region.span.longitudeDelta, least * min(1, shape) / max(0.05, cos(region.center.latitude * .pi / 180)))
            return region
        }
        if let place { return whole(groups[place]) }
        let main = groups.filter(\.isDestination), places = main.isEmpty ? groups : main
        guard places.count > 1 else { return places.first.map(whole) ?? row.region }
        // Side by side, whichever side of the date line they're on.
        let world = MKMapSize.world.width, start = places[0].center.x
        func beside(_ x: Double) -> Double { start + remainder(x - start, world) }
        let all = places.map { group in
            let region = whole(group), half = region.span.latitudeDelta / 2, width = region.span.longitudeDelta / 360 * world
            let top = MKMapPoint(.init(latitude: min(85, region.center.latitude + half), longitude: region.center.longitude))
            let bottom = MKMapPoint(.init(latitude: max(-85, region.center.latitude - half), longitude: region.center.longitude))
            return MKMapRect(x: beside(top.x) - width / 2, y: top.y, width: width, height: bottom.y - top.y)
        }.reduce(MKMapRect.null) { $0.union($1) }

        let edge = 54.0
        func frame(right: Double, bottom: Double) -> (rect: MKMapRect, scale: Double, isClear: Bool) {
            let scale = max(all.width / max(80, room.width - edge - right), all.height / max(80, room.height - edge - bottom))
            let rect = MKMapRect(x: all.midX - (room.width + edge - right) / 2 * scale, y: all.midY - (room.height + edge - bottom) / 2 * scale,
                                 width: room.width * scale, height: room.height * scale)
            let isClear = places.allSatisfy { group in
                let point = CGPoint(x: (beside(group.center.x) - rect.maxX) / scale, y: (group.center.y - rect.maxY) / scale)
                return !covered.contains { $0.insetBy(dx: -46, dy: -46).contains(point) }
            }
            return (rect, scale, isClear)
        }
        // To one side of the slider or above it, whichever's closer.
        let frames = stride(from: edge, through: 260, by: 12).flatMap { [frame(right: $0, bottom: edge), frame(right: edge, bottom: $0)] }
        let rect = (frames.filter(\.isClear).min { $0.scale < $1.scale } ?? frames[0]).rect
        let north = MKMapPoint(x: 0, y: rect.minY).coordinate.latitude, south = MKMapPoint(x: 0, y: rect.maxY).coordinate.latitude
        return MKCoordinateRegion(center: .init(latitude: (south + north) / 2, longitude: MKMapPoint(x: wrappedX(rect.midX), y: rect.midY).coordinate.longitude),
                                  span: .init(latitudeDelta: north - south, longitudeDelta: min(180, rect.width / world * 360)))
    }

    /// Around most of these, with some room. A few taken on the way there or back can be far from the rest.
    static func region(around photos: [Photo]) -> MKCoordinateRegion {
        let first = photos[0]
        func middle(_ values: [Double]) -> ClosedRange<Double> {
            let values = values.sorted(), edge = values.count / 16
            return values[edge]...values[values.count - 1 - edge]
        }
        let latitudes = middle(photos.map(\.latitude))
        // Around the first, so the date line is no different.
        let longitudes = middle(photos.map { remainder($0.longitude - first.longitude, 360) })
        return MKCoordinateRegion(center: .init(latitude: (latitudes.lowerBound + latitudes.upperBound) / 2,
                                                longitude: remainder(first.longitude + (longitudes.lowerBound + longitudes.upperBound) / 2, 360)),
                                  span: .init(latitudeDelta: (latitudes.upperBound - latitudes.lowerBound) * 1.4,
                                              longitudeDelta: (longitudes.upperBound - longitudes.lowerBound) * 1.4))
    }

    /// A city's trip can be grouped under a smaller place inside it.
    func place(in city: City) -> Int? {
        groups.firstIndex { $0.city == city } ?? groups.firstIndex { city.contains($0.center.coordinate) }
    }

    /// What search finds a trip by besides its title: each place, and the states and countries it was in. A stop
    /// without a city map gets its state or country from the names map.
    var searchNames: [String] {
        var names: [String] = []
        for group in groups {
            if let name = group.name { names.append(name) }
            if let city = group.city {
                names.append(city.title)
                names += Regions.path(to: city.place)
            } else {
                let name = PlaceNames.name(at: group.center.coordinate)
                if name.kind == .province || name.kind == .country { names.append(name.text) }
            }
        }
        return Array(Set(names))
    }
}

/// The sidebar, map and second panel use the same library snapshot.
struct TripSnapshot: Sendable {
    let years: [TripList.Year]
    let visits: [City.ID: Set<TripList.Row.ID>]
    let details: [TripList.Row.ID: TripDetail]
    let journeys: [TripList.Row.ID: TripJourney]
    let searchPlaces: [TripList.Row.ID: [String]]

    static let empty = TripSnapshot(years: [], visits: [:], details: [:], journeys: [:])

    private init(years: [TripList.Year], visits: [City.ID: Set<TripList.Row.ID>],
                 details: [TripList.Row.ID: TripDetail], journeys: [TripList.Row.ID: TripJourney]) {
        (self.years, self.visits, self.details, self.journeys) = (years, visits, details, journeys)
        searchPlaces = details.mapValues(\.searchNames)
    }

    init(_ years: [TripList.Year], journeys: [Trips.Trip], photos: [Photo],
         familiar: [CityList.Familiar], cities: [City], scores: [Photo.ID: Float]) throws {
        let origins = Dictionary(journeys.map { ($0.dates, $0) }, uniquingKeysWith: { first, _ in first })
        let photos = photos.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        let catalog = cities.sorted { ($0.area, $0.id) < ($1.area, $1.id) }
        let byTitle = Dictionary(catalog.map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })
        let lookup = CityLookup(catalog)
        func cityAt(_ point: CLLocationCoordinate2D) -> City? {
            lookup.near(latitude: point.latitude, longitude: point.longitude).first { catalog[$0].contains(point) }.map { catalog[$0] }
        }
        /// A city's center can be just outside its own outline. A town elsewhere can have the same name.
        func city(called title: String, at point: CLLocationCoordinate2D) -> City? {
            if let named = byTitle[title], MKMapPoint(named.region.center).distance(to: MKMapPoint(point)) < 100_000 { return named }
            return cityAt(point)
        }
        let home = familiar.filter(\.isAroundHome).map(\.city)
        var visited: [DateInterval: [City]] = [:]
        for item in familiar where !item.isAroundHome {
            for trip in item.trips { visited[trip, default: []].append(item.city) }
        }
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        func best(_ shots: [Photo]) -> Photo? {
            shots.max { (scores[$0.id] ?? 0, $0.date) < (scores[$1.id] ?? 0, $1.date) }
        }
        func featured(_ shots: [Photo]) -> [Photo] {
            shots.map { ($0, scores[$0.id] ?? 0) }.sorted { ($0.1, $0.0.date, $0.0.id) > ($1.1, $1.0.date, $1.0.id) }.map(\.0)
        }
        var details: [DateInterval: TripDetail] = [:], routes: [DateInterval: TripJourney] = [:]
        var first = 0, last = 0
        for row in years.flatMap(\.rows).sorted(by: { $0.trip.start < $1.trip.start }) {
            try Task.checkCancellation()
            while first < photos.count, photos[first].date < row.trip.start { first += 1 }
            last = max(last, first)
            while last < photos.count, photos[last].date <= row.trip.end { last += 1 }
            let taken = photos[first..<last].filter { photo in !home.contains { $0.contains(photo.coordinate) } }
            let shots = taken.isEmpty ? Array(photos[first..<last]) : taken
            guard !shots.isEmpty else { continue }

            var stops = row.places.map { place in
                (name: Optional(place.title), point: MKMapPoint(place.coordinate), city: city(called: place.title, at: place.coordinate))
            }
            // Brief stops, like an airport connection, keep their photos but aren't somewhere the trip went.
            let main = stops.count
            let tripCities = (visited[row.id] ?? []).sorted { ($0.area, $0.id) < ($1.area, $1.id) }
            for city in tripCities where !stops.contains(where: { $0.city == city || city.contains($0.point.coordinate) }) {
                stops.append((city.title, MKMapPoint(city.mapCenter), city))
            }
            if stops.isEmpty {
                stops = [(row.title, MKMapPoint(row.cover.coordinate), cityAt(row.cover.coordinate))]
            }
            var buckets = [[Photo]](repeating: [], count: stops.count)
            var path: [Int] = []
            for shot in shots {
                let point = MKMapPoint(shot.coordinate)
                let there = stops.indices.min { a, b in
                    func rank(_ i: Int) -> (Int, Double) {
                        (stops[i].city?.contains(shot.coordinate) == true ? 0 : 1,
                         hypot(remainder(stops[i].point.x - point.x, MKMapSize.world.width), stops[i].point.y - point.y))
                    }
                    return rank(a) < rank(b)
                }!
                buckets[there].append(shot)
                if path.last != there { path.append(there) }
            }
            // A title only has room for a few. Anywhere else well away from those with this many photos was a stop too.
            let farther = Set(stops.indices.dropFirst(main).filter { stop in
                buckets[stop].count >= 24 && stops[..<main].allSatisfy { $0.point.distance(to: stops[stop].point) > 50_000 }
            })
            /// The places it was to, in the order you were at each, going back included.
            let visits = path.filter { main == 0 || $0 < main || farther.contains($0) }.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } }
            let order = buckets.indices.filter { !buckets[$0].isEmpty }.sorted { buckets[$0][0].date < buckets[$1][0].date }
            let groups = order.map { index in
                let stop = stops[index], photos = Array(buckets[index].reversed())
                return TripDetail.Group(name: stop.name, city: stop.city, photos: photos, region: TripDetail.region(around: photos), center: stop.point,
                                        featured: featured(photos), isDestination: index < main || farther.contains(index))
            }
            var cityRows: [City.ID: TripDetail.CityRow] = [:]
            for city in tripCities {
                let there = photos[first..<last].filter { city.contains($0.coordinate) }
                guard let first = there.first, let last = there.last, let cover = best(there) else { continue }
                formatter.timeZone = city.calendar.timeZone
                cityRows[city.id] = .init(cover: cover, count: there.count, elsewhere: zip(order, groups).compactMap { index, group in
                    index >= main || group.city == city || city.contains(group.center.coordinate) ? nil : group.name
                }, dates: formatter.string(from: first.date, to: last.date))
            }
            let isJourney = Set(visits).count > 1
            let most = groups.indices.max { (groups[$0].isDestination ? 1 : 0, groups[$0].photos.count, -$0) < (groups[$1].isDestination ? 1 : 0, groups[$1].photos.count, -$1) }
            details[row.id] = TripDetail(row: row, photos: Array(shots.reversed()), featured: featured(shots), groups: groups, cityRows: cityRows,
                                         destination: isJourney ? nil : most)
            if isJourney {
                details[row.id]!.journey = TripJourney(id: row.id, home: stops[visits[0]].point, places: visits.map { (stops[$0].name, stops[$0].point) },
                                                       fromHome: false, title: row.title, days: row.days, dates: row.dates, year: row.year)
            }
            if let origin = origins[row.id] {
                let went = order.filter { main == 0 || $0 < main }
                let places = went.map { (name: stops[$0].name, point: stops[$0].point) }
                let from = CLLocationCoordinate2D(latitude: origin.latitude, longitude: origin.longitude)
                let town = home.filter { $0.contains(from) }.min { ($0.area, $0.id) < ($1.area, $1.id) } ?? cityAt(from)
                routes[row.id] = TripJourney(id: row.id, home: MKMapPoint(from), homeName: town?.title, places: places, photos: went.map { buckets[$0].count },
                                             title: row.title, days: row.days, dates: row.dates, year: row.year)
            }
        }
        self.init(years: years, visits: Dictionary(familiar.map { ($0.id, Set($0.trips)) }, uniquingKeysWith: { first, _ in first }),
                  details: details, journeys: TripJourney.gather(routes))
    }
}

/// One place on a trip, for the city pane: what's there from that trip and nothing else.
struct TripPage: Identifiable {
    let trip: TripDetail
    let place: Int
    /// Its photos. Until they're in order, only its name and picture.
    var album: Vicinity
    let dates: String
    /// How much of the city you explored on the trip. Nil if there are no streets to go by, or until they're in.
    var coverage: Coverage?
    var isLoadingStreets: Bool
    /// Its big picture is ready to show, without waiting for the map to land.
    var hasPicture = false

    var id: String { "trip \(trip.row.id.start.timeIntervalSinceReferenceDate) \(place)" }
    var group: TripDetail.Group { trip.groups[place] }
    /// A town on a bigger city's map isn't measured by that city.
    var isMeasured: Bool { Self.isMeasured(group) }

    static func isMeasured(_ group: TripDetail.Group) -> Bool {
        guard let city = group.city, city.fileURL != nil else { return false }
        return group.name.map(city.isCalled) ?? true
    }

    /// Brief stops nearer to here than to anywhere else the trip was to, which have no pane of their own.
    var stops: [TripDetail.Group] {
        let places = trip.groups.indices.filter { trip.groups[$0].isDestination || $0 == place }
        return trip.groups.indices.filter { !places.contains($0) }.map { trip.groups[$0] }.filter { stop in
            places.min { trip.groups[$0].center.distance(to: stop.center) < trip.groups[$1].center.distance(to: stop.center) } == place
        }
    }

    static func dates(of group: TripDetail.Group, on trip: TripDetail) -> String {
        guard trip.journey != nil, let first = group.photos.last, let last = group.photos.first else { return trip.row.dates }
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.timeZone = group.city?.calendar.timeZone ?? PhotoZones.zone(at: first.coordinate)
        return formatter.string(from: first.date, to: last.date)
    }
}
#endif
