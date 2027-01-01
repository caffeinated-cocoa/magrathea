#if os(macOS)
import CoreLocation
import Foundation
import MagratheaKit
import os

/// A named place along a day.
struct AdventureStop: Sendable, Equatable {
    let name: String
    /// The city or town it's in.
    let town: String
    /// The part of town, for somewhere with a name of its own.
    var part: String? = nil
    /// About how long you were there.
    let minutes: Int
    let latitude, longitude: Double

    func meters(to other: AdventureStop) -> Double {
        hypot(latitude - other.latitude, remainder(longitude - other.longitude, 360)
            * cos((latitude + other.latitude) * .pi / 360)) * 111_195
    }
}

/// Names the places along a day from what's already on the Mac: landmarks, and the streets, neighborhoods and towns in
/// the city maps. Away from all of those, the names that can be worked out for anywhere.
struct AdventureTitles {
    /// Somewhere with a name of its own, to be at rather than near.
    struct Sight: Sendable {
        let name: String
        let latitude, longitude, meters: Double
    }

    private let cities: [City]
    private let lookup: CityLookup
    private let sights: [Sight]
    /// Each city's name without "(Oregon)" and the like.
    private let towns: [String]

    /// `cities` smallest first.
    init(cities: [City], sights: [Sight] = AdventureTitles.sights) {
        self.cities = cities
        lookup = CityLookup(cities)
        self.sights = sights
        towns = cities.map { $0.title.replacing(#/( \(|,).*/#, with: "") }
    }

    /// One for each burst, without pictures from a moving car or ferry, which don't say where you went.
    private func moments(of day: Adventure) -> [Photo] { Places.stops(Moments.bursts(day.photos).compactMap(\.first)) }

    /// The names along a day, in the order you first got there.
    func stops(for day: Adventure) -> [AdventureStop] { stops(for: day, moments: moments(of: day)) }

    private func stops(for day: Adventure, moments: [Photo]) -> [AdventureStop] {
        // One picture in passing isn't a visit to a landmark, unless it was right there.
        var near: [String: Int] = [:]
        for photo in moments { if let sight = sight(at: photo) { near[sight.name, default: 0] += sight.isThere ? 2 : 1 } }
        func named(_ photo: Photo) -> (name: String, town: String, part: String?)? { name(photo) { near[$0] ?? 0 > 1 } }
        var minutes: [String: Double] = [:]
        for (i, photo) in moments.enumerated() {
            guard let name = named(photo)?.name else { continue }
            // Half of the way to the photos before and after.
            let before = i > 0 ? photo.date.timeIntervalSince(moments[i - 1].date) : 0
            let after = i + 1 < moments.count ? moments[i + 1].date.timeIntervalSince(photo.date) : 0
            minutes[name, default: 0] += (min(before, 1200) + min(after, 1200)) / 120
        }
        var found: [AdventureStop] = []
        let stops = Set(day.stops.map(\.id))
        for photo in moments.isEmpty ? day.stops : moments {
            // A stop, or a landmark you spent a moment at on the way.
            guard stops.contains(photo.id) || sight(at: photo).map({ near[$0.name] ?? 0 > 1 }) == true,
                  let place = named(photo), !found.contains(where: { $0.name == place.name }) else { continue }
            found.append(AdventureStop(name: place.name, town: place.town, part: place.part, minutes: Int(minutes[place.name] ?? 0),
                                       latitude: photo.latitude, longitude: photo.longitude))
        }
        // The city's own name says nothing next to two places in it where you spent a while.
        let within = Dictionary(grouping: found.filter { $0.name != $0.town && $0.minutes >= 10 }, by: \.town)
        return found.filter { $0.name != $0.town || (within[$0.town]?.count ?? 0) < 2 }
    }

    /// Every day's title at once, so that they arrive with the list. `days` are latest first.
    /// Reading the streets takes seconds the first time, so they can be left for later.
    func titles(for days: [Adventure], streets: Bool = true) -> [String?] {
        AreaMap.load(Set(days.flatMap(\.stops).flatMap { lookup.near(latitude: $0.latitude, longitude: $0.longitude) }).map { cities[$0] })
        let moments = days.map(moments)
        /// The map to look for a photo's street on.
        func map(_ photo: Photo) -> Int? {
            let near = lookup.near(latitude: photo.latitude, longitude: photo.longitude).filter { cities[$0].fileURL != nil }
            return near.first { cities[$0].containsForAdventure(photo.coordinate) } ?? near.first
        }
        var spots: [Int: Set<AdventureStreets.Spot>] = [:]
        if streets { for photo in moments.joined() { if let map = map(photo) { spots[map, default: []].insert(.init(photo)) } } }
        let found = AdventureStreets.names(for: spots.map { (cities[$0.key], $0.value) })
        let choices = zip(days, moments).map { day, moments in
            var counts: [String: Int] = [:]
            for photo in moments { if let street = found[.init(photo)] { counts[street, default: 0] += 1 } }
            let along = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
                .map { (name: $0.key, share: Double($0.value) / Double(moments.count), count: $0.value) }
            return choices(for: day, moments: moments, streets: along)
        }
        // Not before the streets are read, or a town would show until a street took its place.
        let last = zip(choices, zip(days, moments)).map { names, day in
            streets && names.isEmpty ? Self.offline(day.0.stops, passing: day.1) : []
        }
        // From the first one on, so that a new day never changes the name of an old one.
        return Self.choose(choices.reversed(), last: last.reversed()).reversed()
    }

    /// For where there's no city map, landmark or street: the town most of the day's places were in, or one to
    /// another, or else the state or country. The day's other names follow, for when that one's taken.
    static func offline(_ stops: [Photo], passing: [Photo],
                        name: (Photo) -> PlaceNames.Name = { PlaceNames.name(at: $0.coordinate) }) -> [String] {
        let places = stops.map { (photo: $0, name: name($0)) }
        let towns = places.filter { !$0.name.isBroad }
        // Mostly out between towns, only something broader is true of the day.
        let most = towns.count * 2 > places.count ? towns : places.filter(\.name.isBroad)
        var seen = Set<String>()
        let went = most.filter { seen.insert($0.name.text).inserted }.map {
            AdventureStop(name: $0.name.text, town: $0.name.text, minutes: 0, latitude: $0.photo.latitude, longitude: $0.photo.longitude)
        }
        var counts: [PlaceNames.Name: Int] = [:]
        for photo in stops + passing { counts[name(photo), default: 0] += 1 }
        let others = counts.sorted {
            ($0.key.isBroad ? 0 : 1, $0.value, $1.key.text) > ($1.key.isBroad ? 0 : 1, $1.value, $0.key.text)
        }.map(\.key.text)
        var titles: [String] = []
        for title in [title(went)].compactMap({ $0 }) + others where !title.isEmpty && !titles.contains(title) { titles.append(title) }
        return titles
    }

    /// What a day could be called, best first. `streets` are the ones it was on, most photographed first.
    private func choices(for day: Adventure, moments: [Photo], streets: [(name: String, share: Double, count: Int)]) -> [String] {
        func on(_ share: Double, _ count: Int = 2) -> [String] { streets.filter { $0.share >= share && $0.count >= count }.prefix(3).map(\.name) }
        // Mostly out where nothing has a name, like the Marin Headlands, one named stop on the way back would mislead.
        let nameless = day.stops.filter { name($0) == nil }
        if nameless.count * 2 > day.stops.count {
            let around = nameless.compactMap { photo in
                lookup.near(latitude: photo.latitude, longitude: photo.longitude).first { cities[$0].containsForAdventure(photo.coordinate) }
            }
            let counts = Dictionary(grouping: around) { $0 }.mapValues(\.count)
            if let most = counts.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key { return on(0.2) + [towns[most]] }
        }
        let stops = stops(for: day, moments: moments), names = Self.titles(stops)
        guard !names.isEmpty else { return on(0.2) }
        let map = day.stops.lazy.compactMap { photo in
            lookup.near(latitude: photo.latitude, longitude: photo.longitude).first { cities[$0].containsForAdventure(photo.coordinate) }
        }.first
        // Across a region, a street says nothing without its town, but a trail does.
        if let map, isRegion(cities[map]) { return names + on(0.25).filter(AdventureStreets.isTrail) }
        if stops.contains(where: { $0.part != nil }) { return names + on(0.3, 4) }
        // In a town that isn't divided into parts, its name is what they all have in common.
        let town = map.map { towns[$0] } ?? stops[0].town
        return names.filter { $0 != town } + on(0.15, 3) + names.filter { $0 == town }
    }

    /// Goes down the list for a day whose best name has been used, unless what's left is much worse. `last` is for
    /// a day with no other names. Those are counted apart, so they never take a name from a day that has one.
    static func choose(_ choices: [[String]], last: [[String]] = []) -> [String?] {
        var uses: [String: Int] = [:], lastUses: [String: Int] = [:]
        return choices.enumerated().map { day, names in
            let isLast = names.isEmpty && day < last.count
            func used(_ name: String) -> Int { uses[name, default: 0] + (isLast ? lastUses[name, default: 0] : 0) }
            let best = (isLast ? last[day] : names).enumerated().min { a, b in
                let used = (used(a.element), used(b.element))
                return (a.offset + used.0, used.0) < (b.offset + used.1, used.1)
            }?.element
            if let best { if isLast { lastUses[best, default: 0] += 1 } else { uses[best, default: 0] += 1 } }
            return best
        }
    }

    /// Where you started to the farthest place from there. Nil if nowhere has a name.
    static func title(_ stops: [AdventureStop]) -> String? { titles(stops).first }

    /// What fits a row.
    private static let longest = 34

    /// That, and then other ways to put it, all true.
    static func titles(_ stops: [AdventureStop]) -> [String] {
        guard let first = stops.first else { return [] }
        var titles: [String] = []
        func add(_ title: String) { if !titles.contains(title) { titles.append(title) } }
        /// Nobody goes from a city to somewhere in it, or from a landmark to its own neighborhood.
        func isWithin(_ a: AdventureStop, _ b: AdventureStop) -> Bool { a.town == b.name || a.part == b.name || a.name == b.name }
        func go(to stop: AdventureStop) {
            if isWithin(first, stop) { return add(first.name) }
            if isWithin(stop, first) { return add(stop.name) }
            let both = "\(first.name) to \(stop.name)"
            if both.count <= longest { add(both) } else { add((stop.minutes > first.minutes ? stop : first).name) }
        }
        go(to: stops.max { first.meters(to: $0) < first.meters(to: $1) }!)
        // Then to where you spent the most time, and that place alone.
        let stays = stops.sorted { ($0.minutes, $1.name) > ($1.minutes, $0.name) }.filter { $0.minutes >= 10 && $0.name != $0.town }
        for stay in stays.prefix(2) { go(to: stay) }
        for stay in stays.prefix(2) { add(stay.name) }
        return titles
    }

    /// The town a photo is in, on a map of a whole metropolitan region. Nil on a city's own map.
    static func town(in city: City, at photo: Photo) -> String? {
        guard ["BayArea", "Boston"].contains(city.id) else { return nil }
        return AreaMap.of(city)?.area(latitude: photo.latitude, longitude: photo.longitude)?.name
    }

    /// Where the parts of the map are towns: a region or an island.
    private func isRegion(_ city: City) -> Bool { city.isWhole || ["BayArea", "Boston"].contains(city.id) }

    /// The landmark a photo was taken at, and whether it was right there.
    private func sight(at photo: Photo) -> (name: String, isThere: Bool)? {
        let location = CLLocation(latitude: photo.latitude, longitude: photo.longitude)
        var best: (name: String, share: Double)?
        for sight in sights where abs(sight.latitude - photo.latitude) < 0.01 && abs(sight.longitude - photo.longitude) < 0.05 {
            // How far out you are, from its middle to its edge. The one you're deepest in wins.
            let share = CLLocation(latitude: sight.latitude, longitude: sight.longitude).distance(from: location) / sight.meters
            if share <= 1, share < best?.share ?? .infinity { best = (sight.name, share) }
        }
        return best.map { ($0.name, $0.share <= 0.6) }
    }


    /// A landmark, a neighborhood, or failing those the town.
    private func name(_ photo: Photo, visited: (String) -> Bool = { _ in true }) -> (name: String, town: String, part: String?)? {
        let near = lookup.near(latitude: photo.latitude, longitude: photo.longitude)
        let inside = near.filter { cities[$0].containsForAdventure(photo.coordinate) }
        var town: String?, part: String?
        // The smallest map that has a street nearby. A city's own map comes before a neighbor's.
        for i in inside + near.filter({ !inside.contains($0) }) {
            let city = cities[i]
            let area = AreaMap.of(city)?.area(latitude: photo.latitude, longitude: photo.longitude)
            // The Strip is outside Las Vegas, in places nobody names.
            if let area, city.id == "LasVegas", ["Paradise", "Winchester"].contains(area.name) {
                town = towns[i]
            } else if let area, area.outside {
                town = area.name
            } else if inside.contains(i) {
                // Across a region or an island, the parts of the map are towns.
                if isRegion(city) {
                    town = area?.name
                } else {
                    town = towns[i]
                    part = area.flatMap { $0.name == towns[i] || $0.name == city.title ? nil : $0.name }
                }
            }
            if town != nil { break }
        }
        let sight = sight(at: photo).flatMap { visited($0.name) ? $0 : nil }
        guard let town = town ?? sight?.name else { return nil }
        if part == "Downtown" { part = "Downtown \(town)" }
        return (sight.map { short($0.name, in: town) } ?? part ?? town, town, part)
    }

    nonisolated(unsafe) private static let casino = #/( Hotel)? (&|and) Casino$| and Cactarium$/#

    /// Without the town it's in, unless there's hardly anything left: "City Hall", but "Santa Monica Pier".
    private func short(_ name: String, in town: String) -> String {
        let plain = name.replacing(Self.casino, with: "")
        if plain.hasPrefix(town + " ") {
            let rest = String(plain.dropFirst(town.count + 1))
            if rest.contains(" ") { return rest }
        }
        // Not "Paris" for Paris Las Vegas.
        if plain.hasSuffix(" " + town) {
            let rest = String(plain.dropLast(town.count + 1))
            if rest.count > 4, !towns.contains(rest), !["of", "de", "the", "at", "in"].contains(rest.split(separator: " ").last) { return rest }
        }
        return plain
    }

    /// What you'd say, or nil for names nobody uses.
    static func plain(_ name: String) -> String? {
        if let said = said[name] { return said.isEmpty ? nil : said }
        let short = StreetNetwork.partName(name).replacing(#/ \(.*\)$/#, with: "")
        guard !short.isEmpty, short.count <= 26,
              !short.contains(#/\d|\/|Municipio|Airport|Aeropuerto|County|Unincorporated|^(North|South)?(east|west)?$|^(North|South|East|West)$/#)
        else { return nil }
        return short
    }

    /// San Francisco's map has the city's statistical districts. These are what people call them, or nothing.
    private static let said = [
        "Bayview Hunters Point": "Bayview", "Castro/Upper Market": "Castro", "Financial District/South Beach": "Embarcadero",
        "Haight Ashbury": "Haight-Ashbury", "Lakeshore": "Lake Merced", "Lone Mountain/USF": "Lone Mountain",
        "Oceanview/Merced/Ingleside": "Ingleside", "Sunset/Parkside": "Sunset", "South of Market": "SoMa",
        "West of Twin Peaks": "",
        // Stockholm's are "of" somewhere.
        "Norra innerstadens stadsdelsområde": "", "Södermalms stadsdelsområde": "Södermalm"
    ]

    /// How close counts as being there, for a building and for somewhere bigger. Landmarks.json says how far people
    /// photograph them from, which is farther: from 450 m, a statue downtown would be all of downtown.
    private static func reach(_ name: String) -> Double {
        name.contains(#/Beach|Playa|Canyon|Park|Garden|Island|Lands End|Point|Falls|Lake|Bridge|Pier|Zoo|University|Fort |Palace|Square|Market|Cemetery/#) ? 450 : 220
    }

    static let sights: [Sight] = {
        func load<T: Decodable>(_ name: String) -> [City.ID: T] {
            Bundle.main.url(forResource: name, withExtension: "json").flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? JSONDecoder().decode([City.ID: T].self, from: $0) } ?? [:]
        }
        return sights(spots: load("Landmarks"), names: load("LandmarkNames"))
    }()

    static func sights(spots: [City.ID: [[Double]]], names: [City.ID: [String]]) -> [Sight] {
        var seen = Set<String>()
        return names.sorted { $0.key < $1.key }.flatMap { city, names in
            zip(names, spots[city] ?? []).compactMap { name, spot in
                // San Francisco's are listed for the Bay Area too.
                guard !name.isEmpty, spot.count == 3, seen.insert("\(name) \(spot[0])").inserted else { return nil }
                return Sight(name: name, latitude: spot[0], longitude: spot[1], meters: min(spot[2], reach(name)))
            }
        }
    }
}

/// The parts of a city map as squares about 150 m across, which is all that naming needs from tens of megabytes.
struct AreaMap: Sendable {
    private static let size = 0.0015
    private var names: [String?] = []
    /// The index into `names` plus one, negative for a neighboring town.
    private var squares: [Int32: Int16] = [:]

    init(data: Data) throws {
        var numbers: [String: Int16] = [:]
        // Sections come one part of town after another, so most repeat the last.
        var last = "", number: Int16 = 0
        try StreetPack.areas(from: data) { longitude, latitude, district, outside in
            guard !district.isEmpty else { return }
            if district != last {
                last = district
                if numbers[district] == nil, names.count < Int(Int16.max) {
                    names.append(AdventureTitles.plain(district))
                    numbers[district] = Int16(names.count)
                }
                number = numbers[district] ?? 0
            }
            guard number > 0 else { return }
            squares[Self.key(Self.square(longitude), Self.square(latitude))] = outside ? -number : number
        }
    }

    /// Nil if there's no street nearby, or its part of town has no name anyone uses.
    func area(latitude: Double, longitude: Double) -> (name: String, outside: Bool)? {
        let x = Self.square(longitude), y = Self.square(latitude)
        // Out in a park or on a beach, the nearest street can be a few squares off.
        for reach in 0...2 {
            var near: [Int16: Int] = [:]
            for dx in -reach...reach {
                for dy in -reach...reach where max(abs(dx), abs(dy)) == reach {
                    if let number = squares[Self.key(x + dx, y + dy)] { near[number, default: 0] += 1 }
                }
            }
            if let number = near.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key {
                return names[Int(abs(number)) - 1].map { ($0, number < 0) }
            }
        }
        return nil
    }

    private static func square(_ degrees: Double) -> Int { Int((degrees / size).rounded(.down)) }
    /// Wraps every 49 degrees, far more than any one map spans.
    private static func key(_ x: Int, _ y: Int) -> Int32 { Int32(truncatingIfNeeded: x &* 131_072 &+ y) }

    /// Each map is read once and its names kept, since adventures are found again after every change to the library.
    static func of(_ city: City) -> AreaMap? {
        guard let url = city.fileURL else { return nil }
        if let known = kept.withLock({ $0[url] }) { return known }
        // Read outside the lock, so that several can be at once. Otherwise the unpacked maps pile up.
        let map = autoreleasepool {
            (try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap { try? AreaMap(data: $0) }
        }
        kept.withLock { $0[url] = map }
        return map
    }
    private static let kept = OSAllocatedUnfairLock(initialState: [URL: AreaMap?]())

    /// Reads maps side by side. One after another, a well traveled library takes seconds.
    static func load(_ cities: [City]) {
        DispatchQueue.concurrentPerform(iterations: cities.count) { _ = of(cities[$0]) }
        // Unpacking them takes far more room than their names. Hand that back.
        malloc_zone_pressure_relief(nil, 0)
    }
}
#endif
