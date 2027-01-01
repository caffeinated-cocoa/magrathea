import CryptoKit
import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

/// Run on each revision with the same packs, clock and optional copy of a photo index:
/// SWIFT_DETERMINISTIC_HASHING=1 MAGRATHEA_PARITY=/path/to/report swift test -c release --filter MemoryParityTests
/// Set MAGRATHEA_PARITY_INDEX to a disposable index copy for the private-library run.
struct MemoryParityTests {
    @Test func report() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let output = environment["MAGRATHEA_PARITY"] else { return }
        let app = URL(filePath: "App", directoryHint: .isDirectory)
        let cities = try JSONDecoder().decode([City].self, from: Data(contentsOf: app.appending(path: "Cities.json")))
            .map { city in
                var city = city
                city.fileURL = app.appending(path: "Cities/\(city.id).streets")
                return city
            }
            .sorted { ($0.area, $0.id) < ($1.area, $1.id) }
        let photos: [Photo]
        if let path = environment["MAGRATHEA_PARITY_INDEX"] {
            photos = try await PhotoIndex(path: path).photos(in: .world, during: nil)
        } else {
            photos = Self.synthetic()
        }
        let clock = Date(timeIntervalSince1970: 1_798_416_000)
        var report = ["photos \(photos.count)"]
        for (number, city) in cities.enumerated() where photos.contains(where: city.bounds.contains) {
            let row = try autoreleasepool {
                let evidence = photos.filter(city.surroundings.contains)
                let history = try StreetHistory(city: city, network: StreetNetwork(data: Self.pack(city)), photos: evidence)
                var visits = Digest()
                for visit in history.visits.sorted(by: {
                    ($0.segment, $0.date, $0.photoID) < ($1.segment, $1.date, $1.photoID)
                }) {
                    visits.add(visit.segment)
                    visits.add(visit.date.timeIntervalSinceReferenceDate)
                    visits.add(visit.inferred ? 1 : 0)
                    visits.add(visit.photoID)
                }
                var districts = Digest()
                for name in history.districts.keys.sorted() {
                    districts.add(name)
                    let rect = history.districts[name]!
                    for value in [rect.minX, rect.minY, rect.width, rect.height] { districts.add(value) }
                    districts.add(history.neighborhoods.contains(name) ? 1 : 0)
                }
                var ranges = Digest()
                var lit = Digest()
                for window in TimeWindow.allCases {
                    let cutoff = window.start(ending: clock, calendar: city.calendar)
                    let coverage = Coverage(segments: history.segments, nearby: history.nearby, since: cutoff)
                    ranges.add(coverage.city)
                    for name in coverage.districts.keys.sorted() {
                        ranges.add(name)
                        ranges.add(coverage.districts[name]!)
                    }
                    let visible = Set(history.visits.lazy.filter {
                        $0.date >= (cutoff ?? .distantPast) && $0.date <= clock
                    }.map(\.segment))
                    lit.add(visible.count)
                    for section in visible.sorted() { lit.add(section) }
                }
                return "city \(number) \(history.segments.count) \(history.visits.count) \(visits.result) \(districts.result) \(ranges.result) \(lit.result)"
            }
            report.append(row)
        }

        let entries = try AdventureBrowse.find(photos, cities: cities)
        let groups = Dictionary(grouping: entries.indices) { id in
            cities.indices.filter { i in entries[id].day.photos.contains(where: cities[i].bounds.contains) }
        }
        var routes = [String](repeating: "", count: entries.count)
        for (candidates, group) in groups {
            try autoreleasepool {
                let packs = try candidates.map { try StreetPack.segments(from: Self.pack(cities[$0])) }
                for id in group {
                    let entry = entries[id]
                    let route = AdventureRoute(try entry.day.route(in: packs), photos: entry.day.photos)
                    var digest = Digest()
                    digest.add(entry.label ?? "")
                    for name in entry.cities.sorted() { digest.add(name) }
                    for photo in entry.day.photos { digest.add(photo.id) }
                    digest.add(route.levels)
                    digest.add(route.origin.x)
                    digest.add(route.origin.y)
                    for place in route.places {
                        digest.add(Double(place.at.x))
                        digest.add(Double(place.at.y))
                        digest.add(Double(place.along))
                        digest.add(Double(place.shown))
                    }
                    for rode in route.ridden { digest.add(Double(rode)) }
                    routes[id] = "route \(id) \(route.places.count) \(digest.result)"
                }
            }
        }
        report.append(contentsOf: routes)
        try (report.joined(separator: "\n") + "\n").write(toFile: output, atomically: true, encoding: .utf8)
    }

    private static func pack(_ city: City) throws -> Data {
        try Data(contentsOf: city.fileURL!, options: .mappedIfSafe)
    }

    private static func synthetic() -> [Photo] {
        let starts = [(37.776, -122.425), (37.806, -122.270), (40.735, -73.990),
                      (19.420, -99.165), (48.860, 2.345), (35.680, 139.740)]
        return starts.enumerated().flatMap { city, start in
            (0..<60).flatMap { day in
                (0..<20).map { shot in
                    let walk = Double(day % 15) / 1000, step = Double(shot) / 1000
                    return Photo(id: "parity-\(city)-\(day)-\(shot)",
                                 date: Date(timeIntervalSince1970: 1_711_972_800 + Double((city * 60 + day) * 86_400 + shot * 360)),
                                 latitude: start.0 + walk + step * 0.5, longitude: start.1 - walk + step,
                                 kind: .image)
                }
            }
        }
    }

    /// The report only contains counts and equality fingerprints, never photo metadata.
    private struct Digest {
        private var hash = SHA256()

        mutating func add(_ value: Int) { add(UInt64(bitPattern: Int64(value))) }
        mutating func add(_ value: Double) { add(value.bitPattern) }
        mutating func add(_ value: String) {
            add(value.utf8.count)
            hash.update(data: Data(value.utf8))
        }
        mutating func add(_ progress: StreetProgress) {
            add(progress.fraction)
            add(progress.streets)
            add(progress.totalMeters)
            add(progress.familiarMeters)
        }
        private mutating func add(_ value: UInt64) {
            withUnsafeBytes(of: value.littleEndian) { hash.update(bufferPointer: $0) }
        }

        var result: String { hash.finalize().description }
    }
}
