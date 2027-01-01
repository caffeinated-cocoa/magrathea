#if os(macOS)
import MagratheaKit
import MapKit
import SwiftUI

/// What a search finds among your own photos: times, trips, and places you've been. None of it leaves the Mac.
enum Search {
    struct Match: Identifiable, Sendable {
        enum Action: Sendable {
            /// Opens these in the viewer.
            case photos([Photo])
            /// Shows these in the place panel.
            case place(title: String, photos: [Photo], sections: Set<Int>)
            /// A part of town without photos, which is only somewhere to go.
            case district(String)
            /// Opens the same trip as its row in Trips.
            case trip(TripList.Row.ID)
        }
        let id: String
        let title, detail, symbol: String
        let color: Color
        let action: Action
    }

    struct Input: Sendable {
        /// Without the hidden ones.
        var photos: [Photo]
        var catalog: [City]
        /// The city on the map, and its streets if they're ready.
        var city: City?
        var history: StreetHistory?
        var familiar: [CityList.Familiar]
        /// Every trip, whatever the time range. The slider trims Trips, but search finds a trip out of range too.
        var tripRows: [TripList.Row] = []
        /// The states, countries and places each trip went to, from `TripSnapshot.searchPlaces`.
        var tripPlaces: [TripList.Row.ID: [String]] = [:]
        var now = Date.now
        var remote: [RemotePlace] = []
    }

    static func query(_ text: String, familiar: [CityList.Familiar], city: City?, now: Date = .now) -> SearchQuery? {
        SearchQuery.parse(text, now: now, calendar: city?.calendar ?? .current) { !cities(named: $0, in: familiar).isEmpty }
    }

    /// What Apple Maps gets to look for, which never has a date in it. Nil if there's nothing to ask.
    static func mapsText(_ text: String, familiar: [CityList.Familiar], city: City?, now: Date = .now) -> String? {
        guard let query = query(text, familiar: familiar, city: city, now: now) else { return text }
        return query.place.isEmpty || !cities(named: query.place, in: familiar).isEmpty ? nil : query.place
    }

    static func matches(_ text: String, in input: Input) -> [Match] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        if let query = query(text, familiar: input.familiar, city: input.city, now: input.now) { return dated(query, input) }
        return local(text, input)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// Cities you've been to that go by this name, or are in a state or country that does.
    private static func cities(named name: String, in familiar: [CityList.Familiar]) -> [CityList.Familiar] {
        let titled = familiar.filter {
            $0.city.isCalled(name) || name.count > 2 && $0.city.names.contains { $0.range(of: name, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
        }
        return titled.isEmpty ? familiar.filter { Regions.path(to: $0.city.place).contains { same($0, name) } } : titled
    }

    private static func count(_ photos: [Photo]) -> String {
        "\(photos.count.formatted()) \(photos.count == 1 ? "photo" : "photos")"
    }

    // MARK: - Times and trips

    /// The photos from those days by the clock where each was taken, oldest first.
    static func photos(_ photos: [Photo], during period: Period) -> [Photo] {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let days = period.interval(in: utc)
        /// No clock is further than this from that one.
        let most = 14.0 * 3_600
        return photos.filter { photo in
            guard photo.date >= days.start - most, photo.date < days.end + most else { return false }
            if photo.date >= days.start + most, photo.date < days.end - most { return true }
            // Near either end it matters which clock.
            let there = period.interval(in: .gregorian(in: PhotoZones.zone(at: photo.coordinate)))
            return photo.date >= there.start && photo.date < there.end
        }.sorted { $0.date < $1.date }
    }

    private static func dated(_ query: SearchQuery, _ input: Input) -> [Match] {
        let named = query.place.isEmpty ? [] : cities(named: query.place, in: input.familiar)
        // Somewhere else: Apple Maps finds it, and its photos from then.
        guard query.place.isEmpty || !named.isEmpty else { return [] }
        let span = query.period?.interval(in: input.city?.calendar ?? .current)
        var trips = query.place.isEmpty ? input.tripRows.map(\.id) : Array(Set(named.flatMap(\.trips)))
        if let span { trips = trips.filter { $0.start < span.end && $0.end >= span.start } }
        /// The city on the map first, then the latest.
        let here = Set(input.familiar.first { $0.city == input.city }?.trips ?? [])
        trips.sort { (here.contains($0) ? 1 : 0, $0.start) > (here.contains($1) ? 1 : 0, $1.start) }

        var matches: [Match] = []
        if let period = query.period, !query.isTrip {
            func row(_ id: String, _ place: String?, _ found: [Photo]) {
                guard !found.isEmpty else { return }
                matches.append(Match(id: id, title: period.title, detail: [place, count(found)].compactMap { $0 }.joined(separator: " · "),
                                     symbol: "calendar", color: .orange, action: .photos(found)))
            }
            let all = photos(input.photos, during: period)
            if !named.isEmpty {
                let title = named.count == 1 ? named[0].city.title : query.place.capitalized
                row("time there", title, all.filter { photo in named.contains { $0.city.contains(photo.coordinate) } })
            } else {
                let local = input.city.map { city in all.filter { city.contains($0.coordinate) } } ?? []
                if !local.isEmpty, local.count < all.count {
                    row("time here", input.city?.title, local)
                    row("time", "Everywhere", all)
                } else {
                    row("time", PlaceNames.Catalog(input.catalog).name(in: all)?.text, all)
                }
            }
        }
        let rows = trips.compactMap { id in input.tripRows.first { $0.id == id } }
        matches += orderedTrips(rows, matching: query.place, limit: query.isTrip ? 4 : 3)
        return matches
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "-", with: " ")
    }

    private static func wordsMatch(_ needle: String, in text: String) -> Bool {
        let query = normalized(needle).split(whereSeparator: \.isWhitespace).map(String.init)
        let words = normalized(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return !query.isEmpty && query.allSatisfy { part in
            words.contains { $0.hasPrefix(part) }
        }
    }

    private static func matches(_ text: String, _ row: TripList.Row, _ input: Input) -> Bool {
        wordsMatch(text, in: row.title ?? "") || (input.tripPlaces[row.id] ?? []).contains { wordsMatch(text, in: $0) }
    }

    private static func matchingTrips(_ text: String, _ input: Input) -> [Match] {
        orderedTrips(input.tripRows.filter { matches(text, $0, input) }.sorted { $0.trip.start > $1.trip.start },
                     matching: text, limit: 3)
    }

    private static func orderedTrips(_ rows: [TripList.Row], matching text: String, limit: Int) -> [Match] {
        let exact = rows.filter { words(normalized(text)) == words(normalized($0.title ?? "")) }
        let exactIDs = Set(exact.map(\.id))
        let remaining = rows.filter { !exactIDs.contains($0.id) }
        return (exact + remaining).prefix(limit).map { row in
            Match(id: "trip \(row.trip.start.timeIntervalSinceReferenceDate)", title: row.title ?? row.dates,
                  detail: row.dates, symbol: "airplane", color: .teal, action: .trip(row.id))
        }
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    // MARK: - Parts of town and streets

    private static func local(_ text: String, _ input: Input) -> [Match] {
        let tripMatches = matchingTrips(text, input)
        guard let history = input.history, history.city == input.city else { return tripMatches }
        let known = Set(input.photos.map(\.id))
        var districts: [String: [Photo]] = [:], streets: [String: [Photo]] = [:]
        /// The start of any word.
        func starts(_ name: String) -> Bool {
            func plain(_ s: String) -> String {
                " " + s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).replacingOccurrences(of: "-", with: " ")
            }
            return plain(name).contains(plain(text))
        }
        for (section, there) in history.photos {
            let segment = history.segments[section]
            let street = text.count > 2 && !["", "Path", "Road", "Steps"].contains(segment.name) && starts(segment.name)
            let district = history.neighborhoods.contains(segment.district) && segment.district.localizedCaseInsensitiveContains(text)
            guard street || district else { continue }
            let here = there.filter { known.contains($0.id) }
            if street { streets[segment.name, default: []] += here }
            if district { districts[segment.district, default: []] += here }
        }
        func sections(where matching: (StreetSection) -> Bool) -> Set<Int> {
            Set(history.bySection.keys.filter { matching(history.segments[$0]) })
        }
        func row(_ title: String, _ photos: [Photo], symbol: String, color: Color, sections: Set<Int>) -> Match {
            Match(id: "\(symbol) \(title)", title: title, detail: "\(history.city.title) · \(count(photos))", symbol: symbol, color: color,
                  action: .place(title: title, photos: photos, sections: sections))
        }
        let parts = history.neighborhoods.filter { $0.localizedCaseInsensitiveContains(text) }
            .sorted { (districts[$1]?.count ?? 0, $0) < (districts[$0]?.count ?? 0, $1) }.prefix(3)
        var matches = parts.map { name in
            if let photos = districts[name], !photos.isEmpty {
                return row(name, photos, symbol: "map.fill", color: .purple, sections: sections { $0.district == name })
            }
            return Match(id: "map.fill \(name)", title: name, detail: history.city.title, symbol: "map.fill", color: .purple, action: .district(name))
        }
        matches += streets.filter { !$0.value.isEmpty && !parts.contains($0.key) }
            .sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.prefix(3)
            .map { name, photos in row(name, photos, symbol: "road.lanes", color: .gray, sections: sections { $0.name == name }) }
        let wholeTitle = tripMatches.first { words(normalized(text)) == words(normalized($0.title)) }
        return (wholeTitle.map { [$0] } ?? []) + matches + tripMatches.filter { $0.id != wholeTitle?.id }
    }

    // MARK: - Places from Apple Maps

    /// How far from a result its photos can be, in meters. Nil for a town or anything bigger, which is only somewhere to go.
    static func reach(of item: MKMapItem) -> Double? {
        // Deprecated, but its replacements don't say how big a place is or whether it has a street address.
        let place = item.placemark
        if item.pointOfInterestCategory != nil {
            return min(800, max(150, (place.region as? CLCircularRegion)?.radius ?? 200))
        }
        return place.thoroughfare == nil ? nil : 100
    }

    static func photos(near center: CLLocationCoordinate2D, within meters: Double, of photos: [Photo]) -> [Photo] {
        let middle = MKMapPoint(center), reach = meters / MKMetersPerMapPointAtLatitude(center.latitude)
        return photos.filter {
            // Most are nowhere near.
            guard abs($0.latitude - center.latitude) < 0.02 else { return false }
            let point = MKMapPoint($0.coordinate)
            return hypot(remainder(point.x - middle.x, MKMapSize.world.width), point.y - middle.y) <= reach
        }.sorted { $0.date < $1.date }
    }

    /// All of these on the map, clear of the panel at its leading side.
    static func region(showing photos: [Photo], in room: MapRoom? = nil) -> MKCoordinateRegion {
        let first = photos[0]
        let latitudes = photos.map(\.latitude)
        // Around the first, so the date line is no different.
        let offsets = photos.map { remainder($0.longitude - first.longitude, 360) }
        let south = latitudes.min()!, north = latitudes.max()!, west = offsets.min()!, east = offsets.max()!
        let meter = 1 / 111_000.0
        let height = max(600 * meter, (north - south) * 1.3)
        let width = max(600 * meter / max(0.2, cos(first.latitude * .pi / 180)), (east - west) * 1.3)
        let center = CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: remainder(first.longitude + (west + east) / 2, 360))
        let region = MKCoordinateRegion(center: center, span: .init(latitudeDelta: height, longitudeDelta: width))
        return room?.framing(region) ?? region
    }

    @MainActor
    static func open(_ match: Match, in atlas: Atlas) {
        atlas.closePanel()
        switch match.action {
        case .photos(let photos): atlas.view(photos[0], among: photos)
        case .place(let title, let photos, let sections): show(title, photos, sections: sections, in: atlas)
        case .district(let name): atlas.streets.focus(district: name, in: atlas)
        case .trip(let id): atlas.openSearchedTrip(id)
        }
    }

    @MainActor
    static func show(_ title: String, _ photos: [Photo], sections: Set<Int>? = nil, in atlas: Atlas) {
        atlas.navigate(to: region(showing: photos, in: atlas.mapRoom?()))
        atlas.streets.select(photos, titled: title, sections: sections)
    }
}
#endif
