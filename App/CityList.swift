import MagratheaKit
import MapKit
import Observation
import SwiftUI

/// The cities you've been to and what a search turns up, for the Mac's sidebar and the iPhone's sheet.
@MainActor @Observable
final class CityList {
    var query = ""
    /// What Apple Maps found. Only a search sets it, and tests.
    var results: [MKMapItem] = []
    private(set) var familiar: [Familiar] = []
    private(set) var sections: [Regions.Section<Familiar>] = []
    private(set) var journeys: [Trips.Trip] = []
    var trips: [DateInterval] { journeys.map(\.dates) }
    /// The library version the cities were last worked out for.
    private(set) var countedVersion: Int?
#if os(macOS)
    struct TripRequest: Equatable, Sendable {
        let version: Int
        let home: Set<City.ID>
        /// Until the library's been read, a trip's picture is only its last one.
        let scored: Bool
    }

    func tripRequest(_ atlas: Atlas) -> TripRequest? {
        countedVersion.map { TripRequest(version: $0, home: Set(familiar.filter(\.isAroundHome).map(\.id)), scored: !atlas.scores.isEmpty) }
    }
#endif
    /// What was on the map the last time you saw it from far away.
    var inView: Set<City.ID>?
    private(set) var searching = false
    private(set) var message: String?
    @ObservationIgnored private var searched = ""
    @ObservationIgnored private var region: MKCoordinateRegion?

    struct Familiar: Identifiable {
        let city: City
        let first: Date, last: Date
        /// The last time that wasn't in a smaller city inside this one.
        let visit: Date
        let isHome: Bool
        /// Home, or a city that home is in, like the Bay Area.
        let isAroundHome: Bool
        /// The trips that took you there. None if it's near home.
        let trips: [DateInterval]
        /// Not counting those in a smaller city inside this one.
        let photos: Int
        var id: String { city.id }
        var summary: CityProgress.Summary { .init(trips: isHome ? [] : trips, years: isHome ? nil : years) }

        /// As in "Aug 2012 – Nov 2026", "Aug 2012 – Now", or just "Nov 2026".
        let years: String

        init(city: City, first: Date, last: Date, visit: Date, isHome: Bool, isAroundHome: Bool = false, trips: [DateInterval],
             photos: Int, now: Date = .now, locale: Locale = .current) {
            (self.city, self.first, self.last, self.visit, self.isHome, self.trips, self.photos) = (city, first, last, visit, isHome, trips, photos)
            self.isAroundHome = isAroundHome || isHome
            // Ahead of time, because it's too slow for a list that's moving.
            years = Self.years(from: first, to: last, in: city, now: now, locale: locale)
        }

        private static func years(from first: Date, to last: Date, in city: City, now: Date, locale: Locale) -> String {
            if city.calendar.isDate(last, equalTo: now, toGranularity: .month) {
                guard !city.calendar.isDate(first, equalTo: now, toGranularity: .month) else { return "Now" }
                var style = Date.FormatStyle.dateTime.month(.abbreviated).year().locale(locale)
                style.timeZone = city.calendar.timeZone
                return "\(first.formatted(style)) – Now"
            }
            let formatter = DateIntervalFormatter()
            formatter.locale = locale
            formatter.dateTemplate = "MMMy"
            formatter.timeZone = city.calendar.timeZone
            return formatter.string(from: first, to: last)
        }
    }

    /// Searching again when you go somewhere else finds what's there.
    struct SearchRequest: Equatable {
        let text: String
        let city: City.ID?
    }

    struct CoverRequest: Equatable {
        let cities: [City.ID]
        let revision: Int
    }

    func searchRequest(_ atlas: Atlas) -> SearchRequest {
        SearchRequest(text: query.trimmingCharacters(in: .whitespacesAndNewlines), city: atlas.sidebarCity?.id)
    }

    func coverRequest(_ atlas: Atlas) -> CoverRequest {
        CoverRequest(cities: familiar.map(\.id), revision: atlas.mapRevision)
    }

    func findCovers(_ atlas: Atlas) async {
        // The best photos aren't known until the library's been read.
        guard !atlas.scores.isEmpty, !familiar.isEmpty else { return }
        await atlas.covers.find(for: familiar.map(\.city), best: atlas.mapPhotos, waiting: atlas.landing)
        await CityIcon.load(familiar.compactMap { atlas.covers.photos[$0.id] })
    }

    func openAll(_ atlas: Atlas) {
#if os(macOS)
        atlas.openEarth()
#else
        if let everywhere = atlas.overview(of: visited.map(\.city)) {
            atlas.navigate(to: everywhere)
        }
#endif
    }

    /// Only the cities you've been to in the time range, like the map.
    func arrange(_ atlas: Atlas) {
        let since = atlas.streets.cutoff ?? .distantPast
#if os(macOS)
        // Home and the current city may have enough photos to list but too few for a light.
        let current = atlas.sidebarCity ?? atlas.streets.city
        let listed = showsAll ? familiar : familiar.filter { $0.photos > Self.few || $0.isHome || $0.city == current }
#else
        let listed = visited
#endif
        // Where you live comes first, then wherever you've been last.
        let recent = listed.filter { $0.visit >= since }
        suburbs = Set(recent.filter { suburb in
            recent.contains { $0.photos >= suburb.photos * 2 && $0.city.isBigCity(near: suburb.city) && $0.city.reaches(suburb.city) }
        }.map(\.id))
        sections = Regions.sections(recent.filter(\.isHome) + recent.filter { !$0.isHome }) { Regions.path(to: $0.city.place) }
        guard let inView else { return }
        sections = Regions.arrange(sections) { inView.contains($0.id) }
        // It leads whenever it's in view too, however many cities around it aren't.
        if let home = sections.firstIndex(where: { $0.items.contains { $0.isHome && inView.contains($0.id) } }) {
            sections.insert(sections.remove(at: home), at: 0)
        }
    }

    /// A city needs more photos than this to be in the full list, and more than this to count and get a dot on the map.
    nonisolated static let fewest = 5, few = 10
    /// The ones that count.
    var visited: [Familiar] { familiar.filter { $0.photos > Self.few } }

    /// Right beside a much bigger city in the list that you took more photos in, so that one stands for both.
    private var suburbs: Set<City.ID> = []

    /// Whether the sidebar has every city, or leaves out suburbs and the ones with under 20 photos.
    private(set) var showsAll = false

    func showAll(_ all: Bool, _ atlas: Atlas) {
        showsAll = all
        arrange(atlas)
    }

    /// Home and the city on the map are always there.
    private func isMinor(_ item: Familiar, on current: City?) -> Bool {
        (item.photos < 20 || suburbs.contains(item.id)) && !item.isHome && item.city != current
    }

    func hasMinor(_ atlas: Atlas) -> Bool {
        let since = atlas.streets.cutoff ?? .distantPast
        return familiar.contains { $0.visit >= since && isMinor($0, on: atlas.sidebarCity) }
    }

    func shown(on current: City?) -> [Regions.Section<Familiar>] {
        guard !showsAll else { return sections }
        return sections.compactMap { section in
            let items = section.items.filter { !isMinor($0, on: current) }
            return items.isEmpty ? nil : .init(name: section.name, items: items)
        }
    }

    /// Nil unless you're far enough away to see several.
    func citiesInView(_ atlas: Atlas) -> Set<City.ID>? {
        guard atlas.streets.city == nil, let region = atlas.region, region.span.longitudeDelta > 1.5 else { return nil }
        return Set(familiar.filter { atlas.shows($0.city) }.map(\.id))
    }

    /// Every city you have more than a few photos of, latest first. A broader place, like the Bay Area, needs a few
    /// that aren't in a city of its own. Home is wherever you took photos on the most days in the past year,
    /// whether or not it's one of the cities.
    func findFamiliar(_ atlas: Atlas) async {
        let version = atlas.libraryVersion
        guard let photos = try? await atlas.locations(in: .world) else {
            if !atlas.hasAccess {
                familiar = []
                journeys = []
                sections = []
            }
            return
        }
        let cities = atlas.streets.catalog.cities
        let work = Task.detached(priority: .userInitiated) {
            let yearAgo = (photos.map(\.date).max() ?? .now).addingTimeInterval(-365 * 86_400)
            let lookup = CityLookup(cities)
            var latest = [Date](repeating: .distantPast, count: cities.count)
            var earliest = [Date](repeating: .distantFuture, count: cities.count)
            var visit = latest
            var recent = [Set<Int>](repeating: [], count: cities.count)
            /// Photos that aren't in a smaller city inside this one.
            var own = [[Photo]](repeating: [], count: cities.count)
            var inside = [[Photo]](repeating: [], count: cities.count), outside: [Photo] = []
            for photo in photos {
                var closest: Int?
                // By index: a copy of every city for every photo takes half a second for a big library.
                for i in lookup.near(latitude: photo.latitude, longitude: photo.longitude) where cities[i].contains(photo.coordinate) {
                    if closest.map({ cities[i].area < cities[$0].area }) ?? true { closest = i }
                    inside[i].append(photo)
                    latest[i] = max(latest[i], photo.date)
                    earliest[i] = min(earliest[i], photo.date)
                }
                guard let closest else { outside.append(photo); continue }
                own[closest].append(photo)
                visit[closest] = max(visit[closest], photo.date)
                if photo.date > yearAgo { recent[closest].insert(Int(photo.date.timeIntervalSinceReferenceDate / 86_400)) }
            }
            struct Area: Hashable { let x, y: Int }
            var away: [Area: (days: Set<Int>, photos: [Photo])] = [:]
            for photo in outside where photo.date > yearAgo {
                let area = Area(x: Int((photo.longitude / 0.25).rounded(.down)), y: Int((photo.latitude / 0.2).rounded(.down)))
                away[area, default: ([], [])].days.insert(Int(photo.date.timeIntervalSinceReferenceDate / 86_400))
                away[area]!.photos.append(photo)
            }
            var home = cities.indices.max { recent[$0].count < recent[$1].count }
            var region = home.map { cities[$0].region(for: inside[$0] + outside) }
            if let most = away.values.max(by: { $0.days.count < $1.days.count }), most.days.count > (home.map { recent[$0].count } ?? 0) {
                home = nil
                let middle = most.photos.count / 2
                region = MKCoordinateRegion(center: .init(latitude: most.photos.map(\.latitude).sorted()[middle], longitude: most.photos.map(\.longitude).sorted()[middle]),
                                            latitudinalMeters: 13_000, longitudinalMeters: 13_000)
            }
            let known = cities.indices.filter { own[$0].count > Self.fewest }
                .sorted { (latest[$0], cities[$1].area) > (latest[$1], cities[$0].area) }
            let journeys = Trips.all(in: photos), trips = journeys.map(\.dates)
            let familiar = known.map { i in
                let dates = inside[i].map(\.date).sorted()
                // You don't take trips to the area you live in.
                // Home's own center can be outside its outline, so it's asked for by name too.
                let isAroundHome = home.map { $0 == i || cities[i].contains(cities[$0].region.center) } ?? false
                let there = isAroundHome ? [] : trips.filter { trip in
                    // The first photo in the city since the trip began.
                    var low = 0, high = dates.count
                    while low < high { let middle = (low + high) / 2; if dates[middle] < trip.start { low = middle + 1 } else { high = middle } }
                    return low < dates.count && dates[low] <= trip.end
                }
                return Familiar(city: cities[i], first: earliest[i], last: latest[i], visit: visit[i], isHome: i == home && !recent[i].isEmpty,
                                isAroundHome: isAroundHome, trips: there, photos: own[i].count)
            }
            let lit = known.filter { own[$0].count > Self.few }.map { (cities[$0], own[$0].map(\.date)) }
#if os(macOS)
            let remote = Task.isCancelled ? [] : RemotePlace.find(outside: RemotePlace.eligible(outside: outside, own: own, cities: cities),
                                                                 among: photos, catalog: .init(cities))
#else
            let remote = ()
#endif
            return (familiar, photos.isEmpty ? nil : region, journeys, lit, remote)
        }
        let (found, home, journeys, lit, remote) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, version == atlas.libraryVersion else { return }
        familiar = found
        self.journeys = journeys
        countedVersion = version
#if os(macOS)
        atlas.streets.record(lit, remote: remote)
#else
        atlas.streets.visits = lit
#endif
        arrange(atlas)
#if os(macOS)
        // On everywhere you've been, as when you pick Earth.
        if let opening = atlas.earth(fallback: home) { atlas.settle(at: opening) }
#else
        if let home { atlas.settle(at: home) }
#endif
    }

    /// Cities that what you've typed names, from the start or from a later word, and then any that Apple Maps meant.
    /// Those whose names start with it lead, then those you've been to.
    func cities(_ atlas: Atlas) -> [City] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let been = Set(familiar.map(\.id))
        var leading: [City] = [], later: [City] = []
        for city in atlas.streets.catalog.cities {
            if city.names.contains(where: { $0.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }) { leading.append(city) }
            else if city.names.contains(where: { Self.names($0, text) }) { later.append(city) }
        }
        let named = Array([leading, later].flatMap { found in found.filter { been.contains($0.id) } + found.filter { !been.contains($0.id) } }.prefix(3))
        var meant: [City] = []
        for city in results.compactMap({ self.city(meant: $0, atlas) }) where !named.contains(city) && !meant.contains(city) { meant.append(city) }
        return Array(named.prefix(max(0, 3 - meant.count))) + meant.prefix(3)
    }

    /// The results to show as places. One that's really one of the cities shows among them instead.
    func places(_ atlas: Atlas) -> [MKMapItem] { results.filter { city(meant: $0, atlas) == nil } }

    /// Words too small to find a city by, past the start of its name.
    private nonisolated static let joining: Set<String> = ["a", "al", "am", "an", "and", "d", "da", "das", "de", "del", "der", "di", "do",
                                                           "dos", "du", "el", "en", "la", "las", "le", "les", "los", "of", "on", "s",
                                                           "the", "upon", "y"]

    /// Whether a later word of a title starts this, as "Boston" does in "Greater Boston". With `whole`, it has to be
    /// whole words, from any word, as a name Apple Maps gives is.
    nonisolated static func names(_ title: String, _ text: String, whole: Bool = false) -> Bool {
        guard !joining.contains(text.lowercased()) else { return false }
        var inWord = false
        for i in title.indices {
            let starts = !inWord && (title[i].isLetter || title[i].isNumber)
            inWord = title[i].isLetter || title[i].isNumber
            guard starts, whole || i != title.startIndex,
                  let found = title.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .anchored], range: i..<title.endIndex)
            else { continue }
            if !whole || found.upperBound == title.endIndex || !title[found.upperBound].isLetter { return true }
        }
        return false
    }

    /// The city a result is, if it's a town or bigger rather than somewhere with an address or a kind, goes by one of
    /// our cities' names, and is inside that city.
    private func city(meant item: MKMapItem, _ atlas: Atlas) -> City? {
#if os(macOS)
        guard Search.reach(of: item) == nil, let name = item.name else { return nil }
        let found = atlas.streets.catalog.cities.filter {
            // Where it is first: comparing names is slow, and this runs as you type.
            $0.contains(item.location.coordinate) && ($0.isCalled(name) || $0.names.contains { Self.names($0, name, whole: true) })
        }
        // The one called just that, or else the closest fit.
        return found.min { ($0.isCalled(name) ? 0 : 1, $0.area) < ($1.isCalled(name) ? 0 : 1, $1.area) }
#else
        return nil
#endif
    }

    /// Neighborhoods of the city on the map.
    func districts(_ atlas: Atlas) -> [String] {
        guard !query.isEmpty, let areas = atlas.streets.history?.neighborhoods else { return [] }
        return Array(areas.filter { $0.localizedCaseInsensitiveContains(query) }.sorted().prefix(3))
    }

    /// Goes to the best match.
    func submit(_ atlas: Atlas) {
        if let first = cities(atlas).first { atlas.open(first) }
        else if let first = districts(atlas).first { atlas.streets.focus(district: first, in: atlas) }
        else if let first = places(atlas).first { go(first, atlas) }
    }

#if os(macOS)
    /// Your photos at each of the results, from the time asked for, if any.
    func photos(at results: [MKMapItem], _ atlas: Atlas) -> [MKMapItem: [Photo]] {
        let period = Search.query(query, familiar: familiar, city: atlas.streets.city)?.period
        let pool = period.map { Search.photos(atlas.mapPhotos, during: $0) } ?? atlas.mapPhotos
        var found: [MKMapItem: [Photo]] = [:]
        for item in results {
            if let reach = Search.reach(of: item) { found[item] = Search.photos(near: item.location.coordinate, within: reach, of: pool) }
        }
        return found
    }
#endif

    func go(_ item: MKMapItem, _ atlas: Atlas) {
        if let city = city(meant: item, atlas) { return atlas.open(city) }
#if os(macOS)
        // Somewhere with photos opens on them.
        if let photos = photos(at: [item], atlas)[item], !photos.isEmpty {
            return Search.show(item.name ?? "Place", photos, in: atlas)
        }
#endif
        if results.count == 1, let region, region.span.latitudeDelta > 0.002 {
            atlas.navigate(to: region)
        } else {
            let meters = item.pointOfInterestCategory == nil ? 4_000.0 : 700.0
            atlas.navigate(to: MKCoordinateRegion(center: item.location.coordinate,
                                        latitudinalMeters: meters, longitudinalMeters: meters))
        }
    }

    func search(_ atlas: Atlas) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // The same words in another city. Keep the old results until there are new ones.
        if text != searched { results = [] }
        searched = text
        message = nil
        searching = false
        guard !text.isEmpty else { return }
#if os(macOS)
        // Dates and trips are worked out here and never sent.
        guard let asked = Search.mapsText(text, familiar: familiar, city: atlas.streets.city) else { return }
#else
        let asked = text
#endif
        do {
            try await Task.sleep(for: .milliseconds(375))
            searching = true
            let request = MKLocalSearch.Request(naturalLanguageQuery: asked)
            // Start with the city you're looking at. Anywhere else still turns up if that's what you asked for.
            if let region = atlas.streets.city?.region ?? atlas.region { request.region = region }
            let response = try await MKLocalSearch(request: request).start()
            try Task.checkCancellation()
            region = response.boundingRegion
            results = Array(response.mapItems.prefix(6))
            if results.isEmpty { message = "No places found." }
        } catch {
            guard !Task.isCancelled else { return }
            message = error.localizedDescription
        }
        searching = false
    }
}
