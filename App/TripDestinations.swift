#if os(macOS)
import MagratheaKit
import MapKit

extension TripList {
    /// Somewhere on a trip, and how much of it you spent there.
    struct Stop {
        let name: PlaceNames.Name
        /// When you first got there, in the order of the photos.
        var first: Int
        var photos: [Photo] = []
        fileprivate var lights: [String: (point: CLLocationCoordinate2D, count: Int)] = [:]
        fileprivate var city: City?
        fileprivate(set) var nights = 0.0
        fileprivate var hours = 0.0

        /// A city's own center, or the light with the most photos.
        var center: CLLocationCoordinate2D {
            city?.region.center ?? lights.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.value.point ?? photos[photos.count / 2].coordinate
        }

        /// A night counts for more than a day of looking around.
        fileprivate var weight: Double { nights * 12 + hours }

        /// Whether this is the big city, `other` is one of its suburbs, and you stayed and looked around here about as much
        /// as there. Days at a theme park out there are still a trip to it.
        fileprivate func isCity(of other: Stop) -> Bool {
            guard let city, let suburb = other.city, nights >= 1, nights * 2 >= other.nights, hours * 3 >= other.hours * 2 else { return false }
            return city.isBigCity(near: suburb)
        }
    }

    /// How far apart two places can be, in km, and still be one destination: a city and its suburbs, or a town and the
    /// countryside around it that has no name but the state's.
    private static let metro = 45.0, countryside = 60.0, park = 20.0

    /// Where a trip was to, most important first: where you stayed, however few photos you took there, and not what you
    /// photographed on the way. `photos` are in order.
    static func destinations(in photos: ArraySlice<Photo>, catalog: PlaceNames.Catalog, remote: [Photo.ID: RemotePlace]) -> [Stop] {
        guard !photos.isEmpty else { return [] }
        let shots = Array(photos)
        var stops: [Stop] = [], named: [PlaceNames.Name: [Int]] = [:]
        var at = shots.enumerated().map { order, photo -> Int in
            let city = catalog.city(at: photo.coordinate), place = city == nil ? remote[photo.id] : nil
            // A map of a whole region says little next to the town you were in.
            let town = city.flatMap { AdventureTitles.town(in: $0, at: photo) }
            let name = town.map { PlaceNames.Name(text: $0, kind: .town) } ?? city.map { .init(text: $0.title, kind: .city) }
                ?? place?.name ?? PlaceNames.name(at: photo.coordinate)
            let i = named[name]?.first { index in
                // Photos at a distant airport shouldn't borrow the evidence from a stay with the same broad name.
                name.kind == .city || stops[index].photos.first.map { gap($0.coordinate, photo.coordinate) < (name.isBroad ? 160 : 60) } != false
            } ?? stops.count
            if i == stops.count {
                stops.append(Stop(name: name, first: order, city: town == nil ? city : nil))
                named[name, default: []].append(i)
            }
            stops[i].photos.append(photo)
            if let place { stops[i].lights[place.id, default: (place.center.coordinate, 0)].count += 1 }
            return i
        }

        // The countryside near somewhere with a name belongs to it.
        let known = stops.indices.filter { !stops[$0].name.isBroad }
        for (order, photo) in shots.enumerated() where stops[at[order]].name.isBroad {
            guard let near = known.map({ ($0, gap(stops[$0].center, photo.coordinate)) }).min(by: { $0.1 < $1.1 }),
                  near.1 < countryside else { continue }
            at[order] = near.0
        }
        measure(&stops, at, shots)

        // A suburb is its city, wherever you slept, and two places next door are the one you spent longer at. Half a
        // stay in the suburbs and half downtown is a trip to the city.
        var into = Array(stops.indices)
        let ranked = stops.indices.filter { !stops[$0].photos.isEmpty }
            .sorted { (rank(stops[$0]), stops[$0].weight, $1) > (rank(stops[$1]), stops[$1].weight, $0) }
        for (order, i) in ranked.enumerated() where !stops[i].name.isBroad {
            let reach = stops[i].name.kind == .feature ? park : metro
            if let host = ranked[..<order].first(where: { into[$0] == $0 && !stops[$0].name.isBroad && gap(stops[$0].center, stops[i].center) < reach }) {
                if stops[i].isCity(of: stops[host]) {
                    for j in into.indices where into[j] == host { into[j] = i }
                } else {
                    into[i] = host
                }
            }
        }
        for order in at.indices { at[order] = into[at[order]] }
        measure(&stops, at, shots)

        var left = stops.filter { !$0.photos.isEmpty }.sorted { ($0.weight, $0.photos.count, $1.first) > ($1.weight, $1.photos.count, $0.first) }
        // A state or a country is only for a trip with nothing better to call it.
        let stayed = left.contains { $0.nights >= 1 }
        if let best = left.first(where: { !$0.name.isBroad && (!stayed || $0.nights >= 1 || $0.weight * 2 >= left[0].weight) }) {
            left.removeAll { $0.name.isBroad || $0.name.text == best.name.text && $0.first != best.first }
        } else if left.contains(where: \.name.isBroad) {
            left.removeAll { !$0.name.isBroad }
        }
        guard let main = left.first else { return [] }
        // An island and the city on it are the same place, called whichever you spent longer in.
        func holds(_ island: Stop, _ town: Stop) -> Bool {
            island.name.kind == .feature && PlaceNames.name(at: town.center).text == island.name.text
        }
        // Others count if you stayed in them too, for about as long.
        return [main] + left.dropFirst().filter { stop in
            guard stop.name.text != main.name.text, !holds(main, stop), !holds(stop, main) else { return false }
            // With no more than a night away, it's the time looking around.
            return main.nights >= 1 ? stop.nights >= 1 && stop.nights * 4 >= main.nights : stop.hours >= 3 && stop.hours * 2 >= main.hours
        }
    }

    /// Cities take in the towns around them, and not the other way around.
    private static func rank(_ stop: Stop) -> Int { stop.name.kind == .city ? 1 : 0 }

    private static func gap(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        hypot(a.latitude - b.latitude, remainder(a.longitude - b.longitude, 360) * cos((a.latitude + b.latitude) * .pi / 360)) * 111.2
    }

    /// Gives each place its photos, and the nights and hours between them. Time between two places is shared.
    private static func measure(_ stops: inout [Stop], _ at: [Int], _ shots: [Photo]) {
        for i in stops.indices { (stops[i].photos, stops[i].nights, stops[i].hours, stops[i].first) = ([], 0, 0, .max) }
        /// Days turn at four in the morning, by the sun. Both ends go by one place's, or crossing the date line would be a night.
        func day(_ photo: Photo, at longitude: Double) -> Double { floor((photo.date.timeIntervalSince1970 + longitude * 240 - 4 * 3_600) / 86_400) }
        for (order, photo) in shots.enumerated() {
            stops[at[order]].photos.append(photo)
            stops[at[order]].first = min(stops[at[order]].first, order)
            guard order + 1 < shots.count else { break }
            let next = shots[order + 1], nights = max(0, day(next, at: next.longitude) - day(photo, at: next.longitude))
            let hours = nights > 0 ? 0 : min(6, max(0, next.date.timeIntervalSince(photo.date) / 3_600))
            if at[order] == at[order + 1] {
                stops[at[order]].nights += nights
                stops[at[order]].hours += hours
            } else {
                for i in [at[order], at[order + 1]] {
                    stops[i].nights += nights / 2
                    stops[i].hours += min(1, hours) / 2
                }
            }
        }
    }
}
#endif
