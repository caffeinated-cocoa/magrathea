import Foundation
import MagratheaKit
import Testing

private struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1
        // Scramble the low bits before asking Swift for bounded values.
        var bits = state
        bits ^= bits >> 21
        bits ^= bits << 35
        bits ^= bits >> 4
        return bits
    }
}

private let start = Date(timeIntervalSince1970: 1_704_067_200) // January 1, 2024 UTC

private func shot(_ id: String, _ latitude: Double, _ longitude: Double, seconds: Double = 0) -> Photo {
    Photo(id: id, date: start.addingTimeInterval(seconds), latitude: latitude, longitude: longitude, kind: .image)
}

@Test(arguments: [17, 42, 395])
func indexedViewMatchesABruteForceScan(seed: UInt64) async throws {
    var random = Seeded(state: seed)
    let photos = (0..<350).map { i in
        shot("\(i)", Double.random(in: -80...80, using: &random), Double.random(in: -180...180, using: &random),
             seconds: Double(Int.random(in: -20...30, using: &random)) * 86_400)
    } + [shot("positive seam", 0, 180), shot("negative seam", 0, -180)]
    let index = try PhotoIndex(path: ":memory:")
    #expect(try await index.reconcile(photos))
    let shuffled = photos.shuffled(using: &random)
    #expect(try await !index.reconcile(shuffled))

    for i in 0..<24 {
        let south = Double.random(in: -85...0, using: &random)
        let north = Double.random(in: 0...85, using: &random)
        let west = Double.random(in: -180...180, using: &random)
        let east = Double.random(in: -180...180, using: &random)
        let cutoff = start.addingTimeInterval(Double(i - 12) * 86_400)
        let until = cutoff.addingTimeInterval(12 * 86_400)
        let expected = photos.filter { photo in
            let inLongitude = west <= east ? (west...east).contains(photo.longitude)
                : photo.longitude >= west || photo.longitude <= east
            return inLongitude && (south...north).contains(photo.latitude) &&
                photo.date >= cutoff && photo.date < until
        }.sorted { lhs, rhs in lhs.date == rhs.date ? lhs.id < rhs.id : lhs.date > rhs.date }
        #expect(try await index.photos(in: Bounds(south: south, north: north, west: west, east: east),
                                       during: cutoff..<until) == expected, "Viewport \(i)")
    }
}

@Test func nullIslandIsAValidCoordinateButInvalidDatesAreNotIndexed() async throws {
    let index = try PhotoIndex(path: ":memory:")
    let zero = shot("gulf", 0, 0)
    let historic = shot("scanned", 12, 25, seconds: -4_000_000_000)
    let invalid = shot("bad date", 0, 0, seconds: -.infinity)
    try await index.reconcile([invalid, historic, zero])
    #expect(try await index.photos(in: .world, during: nil) == [zero, historic])
    #expect(try await index.photos(in: Bounds(south: 0, north: 0, west: 0, east: 0), during: nil) == [zero])
}

@Test(arguments: [17, 42, 395])
func matchingAndCoverageStayConsistentWhenPhotosAreShuffled(seed: UInt64) throws {
    var random = Seeded(state: seed)
    let streets = (0..<18).map { i in
        let longitude = -120 + Double(i) * 0.003
        return StreetSegment(a: i * 2, b: i * 2 + 1, name: "Street \(i)", district: i < 9 ? "West" : "East",
                             meters: 80, points: [.init(longitude, 38), .init(longitude + 0.0009, 38)],
                             outside: i == 17, places: Int.random(in: 0...150, using: &random))
    }
    let photos = (0..<120).map { i in
        let street = streets[Int.random(in: streets.indices, using: &random)]
        let longitude = street.points[0].x + Double.random(in: 0.0001...0.0008, using: &random)
        return shot("photo \(i)", 38, longitude, seconds: Double(i) * 43_200)
    }
    let matcher = try WalkMatcher(segments: streets)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let first = try matcher.history(for: photos, calendar: calendar)
    let shuffled = try matcher.history(for: photos.shuffled(using: &random), calendar: calendar)
    #expect(first.photos == shuffled.photos)
    #expect(first.visits.map(\.photoID) == shuffled.visits.map(\.photoID))
    let matched = first.photos.values.flatMap { $0 }
    #expect(matched.count == photos.count)
    #expect(Set(matched) == Set(photos))

    let known = try Familiarity(segments: streets, visits: first.visits)
    let unfiltered = Coverage(segments: streets, nearby: known, since: nil)
    var last = unfiltered.city.fraction
    for day in [0.0, 15, 35, 55, 65] {
        let filtered = Coverage(segments: streets, nearby: known, since: start.addingTimeInterval(day * 86_400))
        #expect((0...1).contains(filtered.city.fraction))
        #expect(filtered.city.fraction <= last)
        #expect(filtered.city.streets <= unfiltered.city.streets)
        for (district, progress) in filtered.districts {
            #expect((0...1).contains(progress.fraction))
            #expect(progress.fraction <= (unfiltered.districts[district]?.fraction ?? 0))
            #expect(progress.totalMeters == unfiltered.districts[district]?.totalMeters)
        }
        last = filtered.city.fraction
    }
    #expect(last == 0)
}

@Test func theRepeatedHourAtFallBackIsStillOneVisit() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let clock = ISO8601DateFormatter()
    let instants = try ["2024-11-03T05:30:00Z", "2024-11-03T06:30:00Z", "2024-11-04T05:05:00Z"].map {
        try #require(clock.date(from: $0))
    }
    let photos = instants.enumerated().map { shot("\($0.offset)", 38, -120, seconds: $0.element.timeIntervalSince(start)) }
    let street = StreetSegment(a: 1, b: 2, name: "Main", district: "Center", meters: 90,
                               points: [[-120.0005, 38], [-119.9995, 38]])
    let history = try WalkMatcher(segments: [street]).history(for: photos, calendar: calendar)
    #expect(history.photos[0]?.count == 3)
    #expect(history.visits.count == 2)
    #expect(Set(history.visits.map { calendar.component(.day, from: $0.date) }) == [3, 4])
}
