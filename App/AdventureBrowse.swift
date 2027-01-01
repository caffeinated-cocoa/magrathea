#if os(macOS)
import Foundation
import MagratheaKit
import MapKit

@MainActor @Observable
final class AdventureBrowse {
    struct Entry: Identifiable, Sendable {
        let day: Adventure
        let cities: Set<City.ID>
        let label: String?
        let isSparseTransfer: Bool
        var id: Adventure.ID { day.id }
    }

    struct Row: Identifiable, Sendable {
        let id: Adventure.ID
        let end: Date
        let title, date: String
        let area: String?
        var cover: Photo?
    }

    struct Year: Identifiable, Sendable {
        let id: String
        var rows: [Row]
    }

    struct Snapshot: Sendable {
        var entries: [Entry]
        var years: [Year]
        let days: [Photo.ID: Adventure.ID]
        let cityByDay: [Adventure.ID: City.ID]

        nonisolated init(_ entries: [Entry], cities: [City], scores: [Photo.ID: Float]) {
            self.entries = entries
            days = Dictionary(entries.flatMap { entry in entry.day.photos.map { ($0.id, entry.id) } },
                              uniquingKeysWith: { first, _ in first })
            let catalog = PlaceNames.Catalog(cities)
            let cities = catalog.cities
            let byID = Dictionary(uniqueKeysWithValues: cities.map { ($0.id, $0) })
            let cityForDay = Dictionary(entries.compactMap { entry in
                Self.city(of: entry, byID: byID, catalog: catalog).map { (entry.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
            cityByDay = cityForDay.mapValues { $0.id == "SanFrancisco" && byID["BayArea"] != nil ? "BayArea" : $0.id }
            years = AdventureDate.groups(entries, reference: .distantPast, byYear: true).map { group in
                Year(id: group.title, rows: group.entries.compactMap { entry in
                    guard let last = entry.day.photos.last else { return nil }
                    let date = AdventureDate.short(entry.day)
                    let area = Self.area(of: entry, city: cityForDay[entry.id], catalog: catalog)
                    return Row(id: entry.id, end: last.date, title: entry.label ?? area ?? date, date: date,
                               area: entry.label == nil ? nil : area,
                               cover: Self.cover(entry.day.photos, scores: scores))
                })
            }
        }

        private nonisolated static func city(of entry: Entry, byID: [City.ID: City], catalog: PlaceNames.Catalog) -> City? {
            var counts: [City.ID: Int] = [:]
            for stop in entry.day.stops.isEmpty ? entry.day.photos : entry.day.stops {
                if let city = catalog.city(inOrBeside: stop.coordinate) {
                    counts[city.id, default: 0] += 1
                }
            }
            return counts.keys.compactMap { byID[$0] }.max { (counts[$0.id]!, -$0.area, $1.id) < (counts[$1.id]!, -$1.area, $0.id) }
                ?? entry.cities.compactMap { byID[$0] }.min { ($0.area, $0.id) < ($1.area, $1.id) }
        }

        /// Which area the stops were mostly in, unless the title already says it.
        private nonisolated static func area(of entry: Entry, city: City?, catalog: PlaceNames.Catalog) -> String? {
            let photos = entry.day.stops.isEmpty ? entry.day.photos : entry.day.stops
            let names = photos.map { catalog.name(at: $0.coordinate) }
            let specific = names.filter { !$0.isBroad }
            let counts = Dictionary(grouping: specific.isEmpty ? names : specific, by: \.self)
            let local = counts.max { ($0.value.count, $1.key.text) < ($1.value.count, $0.key.text) }?.key.text
            guard let name = city?.title ?? local else { return nil }
            let town = name.replacing(#/( \(|,).*/#, with: "")
            if let title = entry.label, CityList.names(title, town, whole: true) { return nil }
            return name
        }

        nonisolated static func cover(_ photos: [Photo], scores: [Photo.ID: Float]) -> Photo? {
            photos.max { (scores[$0.id] ?? 0, $0.date) < (scores[$1.id] ?? 0, $1.date) }
        }

        func visible(since: Date?, until: Date) -> [Year] {
            years.compactMap { year in
                let rows = year.rows.filter { $0.end >= (since ?? .distantPast) && $0.end <= until }
                return rows.isEmpty ? nil : Year(id: year.id, rows: rows)
            }
        }

        /// Keep the worldwide rows in place until the replacement arrives, but put away the hidden cover right away.
        mutating func hide(_ photo: Photo, excluded: Set<Photo.ID>, scores: [Photo.ID: Float]) {
            guard let id = days[photo.id], let entry = entries.first(where: { $0.id == id }),
                  let year = years.firstIndex(where: { $0.rows.contains { $0.id == id } }),
                  let row = years[year].rows.firstIndex(where: { $0.id == id }) else { return }
            let kept = entry.day.photos.filter { !excluded.contains($0.id) }
            if kept.count < Adventures.fewestPhotos {
                entries.removeAll { $0.id == id }
            }
            if years[year].rows[row].cover == photo {
                years[year].rows[row].cover = Self.cover(kept, scores: scores)
            }
        }
    }

    /// A place's panel as it was when a day was opened from it, so Back can return to it.
    struct Place {
        let spot: Vicinity
        let name: String?
        let region: MKCoordinateRegion?
        let revision: Int
        /// How far down it was scrolled, and whether it was listing all of its days.
        let scroll: Double
        let expanded: Bool
    }

    /// What Back is returning to, until the panel has put itself as it was.
    @ObservationIgnored var returning: Place?
    /// Which day each photo is in, for looking up a place's days.
    var days: [Photo.ID: Adventure.ID] { snapshot?.days ?? [:] }
    var snapshot: Snapshot?
    var entries: [Entry]? { snapshot?.entries }
    /// The open day.
    var detail: Entry?
    var day: Adventure.ID? { detail?.id }
    /// What's drawn. While one day is picked straight from another, it's still the last one's.
    var prepared: (day: Adventure.ID, route: AdventureRoute, photos: [Photo], opening: AdventureTrace.Opening)?
    var route: AdventureRoute? { prepared?.route }
    @ObservationIgnored var opening = AdventureTrace.Opening()
    @ObservationIgnored var finding: Task<Void, Never>?
    @ObservationIgnored var routing: Task<Void, Never>?
    @ObservationIgnored var routeRequest: UUID?
    @ObservationIgnored var frameWhenReady = false
    @ObservationIgnored var viewer: UUID?

    /// Being looked for, with nothing to show yet.
    var isFinding: Bool { entries == nil && finding != nil }

    func list(since: Date?, until: Date) -> [Entry]? {
        entries?.filter { entry in
            guard let last = entry.day.photos.last?.date else { return false }
            return last >= (since ?? .distantPast) && last <= until
        }
    }

    nonisolated static func find(_ photos: [Photo], cities: [City], streets: Bool = true) throws -> [Entry] {
        let cities = cities.sorted { ($0.area, $0.id) < ($1.area, $1.id) }
        let lookup = CityLookup(cities)
        func matches(_ photo: Photo) -> [Int] {
            lookup.near(latitude: photo.latitude, longitude: photo.longitude)
                .filter { cities[$0].containsForAdventure(photo.coordinate) }
        }
        // The clock where each photo was taken.
        let days = try Adventures.find(in: photos, cities: matches, fillingGaps: true) { PhotoZones.zone(at: $0.coordinate) }
        let titles = AdventureTitles(cities: cities).titles(for: days, streets: streets)
        return try zip(days, titles).map { day, title in
            try Task.checkCancellation()
            return Entry(day: day, cities: Set(day.stops.flatMap(matches).map { cities[$0].id }),
                         label: title, isSparseTransfer: Adventures.isSparseTransfer(day))
        }
    }
}

#endif
