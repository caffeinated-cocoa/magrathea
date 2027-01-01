import Foundation
import Testing
@testable import MagratheaKit

@Suite struct WalkMatcherTests {
    private let degreesToMeters = 111_195.08

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -8 * 3600)!
        return calendar
    }

    private func photo(_ id: String, x: Double, y: Double = 0, seconds: Double = 0) -> Photo {
        Photo(id: id, date: Date(timeIntervalSinceReferenceDate: seconds),
              latitude: y / degreesToMeters, longitude: x / degreesToMeters, kind: .image)
    }

    private func road(_ a: Int, _ b: Int, _ points: [(Double, Double)], name: String = "") -> StreetSegment {
        let length = zip(points, points.dropFirst()).reduce(0.0) { length, pair in
            length + hypot(pair.0.0 - pair.1.0, pair.0.1 - pair.1.1)
        }
        return StreetSegment(a: a, b: b, name: name, district: "", meters: length,
                             points: points.map { [$0.0 / degreesToMeters, $0.1 / degreesToMeters] })
    }

    private var blocks: [StreetSegment] { straightStreet(blockCount: 5) }

    private func straightStreet(blockCount: Int, name: String = "") -> [StreetSegment] {
        (0..<blockCount).map { index in
            road(index, index + 1, [(Double(index) * 70, 0), (Double(index + 1) * 70, 0)], name: name)
        }
    }

    @Test func matchesPreciseGeometryAndRejectsOutliers() throws {
        let matcher = WalkMatcher(segments: [
            road(90, 91, []),
            road(0, 1, [(0, 0), (0, 60), (60, 60)]),
            road(2, 3, [(0, 80), (60, 80)]),
        ])
        let visits = try matcher.visits(for: [
            photo("insideBoundingBoxOnly", x: 32, y: 27),
            photo("outsideRadius", x: 50, y: 111),
            photo("invalid", x: .nan),
            photo("remote", x: 200_000, y: 100_000),
            photo("nearCurve", x: 37, y: 64, seconds: 10),
            photo("nearOtherRoad", x: 53, y: 108, seconds: 20),
        ], calendar: calendar)
        #expect(visits.map(\.segment) == [1, 2])
        #expect(visits.map(\.photoID) == ["nearCurve", "nearOtherRoad"])
        #expect(visits.allSatisfy { !$0.inferred })
    }

    @Test func bridgesShortestRouteAndDirectEvidenceWins() throws {
        let matcher = WalkMatcher(segments: blocks + [
            road(1, 8, [(70, 0), (70, 20)]),
            road(8, 9, [(70, 20), (140, 20)]),
            road(9, 2, [(140, 20), (140, 0)]),
        ])
        let start = photo("start", x: 50)
        let finish = photo("finish", x: 165, seconds: 100)
        let bridged = try matcher.visits(for: [finish, start], calendar: calendar)
        #expect(bridged.map(\.segment) == [0, 1, 2])
        let inferred = try #require(bridged.first { $0.inferred })
        #expect(inferred.segment == 1)
        #expect(inferred.date == start.date)
        #expect(inferred.photoID == start.id)

        let middle = photo("middle", x: 100, seconds: 800)
        let repeatPhoto = photo("later", x: 110, seconds: 1200)
        let direct = try matcher.visits(for: [repeatPhoto, middle, finish, start], calendar: calendar)
        #expect(direct.count == 3)
        #expect(direct.allSatisfy { !$0.inferred })
        let replacement = try #require(direct.first { $0.segment == 1 })
        #expect(replacement.date == middle.date)
        #expect(replacement.photoID == middle.id)
    }

    @Test func respectsLocalMidnightAndKeepsOneVisitPerDay() throws {
        let matcher = WalkMatcher(segments: blocks)
        let midnight = 8.0 * 3600
        let visits = try matcher.visits(for: [
            photo("tieLaterID", x: 50, seconds: midnight - 60),
            photo("nextDay", x: 165, seconds: midnight + 40),
            photo("firstDay", x: 50, seconds: midnight - 60),
            photo("backOnSameStreet", x: 50, seconds: midnight + 900),
        ], calendar: calendar)
        #expect(visits.map(\.segment) == [0, 2, 0])
        #expect(visits.map(\.photoID) == ["firstDay", "nextDay", "backOnSameStreet"])
        #expect(visits.allSatisfy { !$0.inferred })
    }

    @Test(arguments: [15.0, 20.0])
    func bridgesSparsePhotosAcrossNearlyAKilometerAndAHalf(minutes: Double) throws {
        let matcher = WalkMatcher(segments: straightStreet(blockCount: 24))
        let first = photo("first", x: 25, y: 16)
        let last = photo("last", x: 1_510, y: 18, seconds: minutes * 60)
        let visits = try matcher.visits(for: [last, first], calendar: calendar)
        #expect(visits.map(\.segment) == Array(0...21))
        #expect(visits.filter { !$0.inferred }.map(\.photoID) == ["first", "last"])
        #expect(visits.filter(\.inferred).allSatisfy { $0.photoID == first.id && $0.date == first.date })
    }

    @Test func doesNotBridgeOverDistanceOrTimeCapsEvenAtWalkingSpeed() throws {
        let matcher = WalkMatcher(segments: straightStreet(blockCount: 24))
        for (x, seconds) in [(1_550.0, 1_200.0), (1_510, 1_201)] {
            let visits = try matcher.visits(for: [
                photo("first", x: 25), photo("last", x: x, seconds: seconds),
            ], calendar: calendar)
            #expect(visits.count == 2)
            #expect(visits.allSatisfy { !$0.inferred })
        }
    }

    @Test func addsOneShortNamedContinuationInTheObservedDirection() throws {
        let matcher = WalkMatcher(segments: [
            road(0, 1, [(0, 0), (50, 0)], name: "Pine Street"),
            road(2, 1, [(95, 0), (50, 0)], name: "Pine Street"),
            road(2, 3, [(95, 0), (140, 0)], name: "Pine Street"),
        ])
        let nearJoin = photo("nearJoin", x: 44, seconds: 26)
        let samples = [photo("first", x: 12), nearJoin]
        let visits = try matcher.visits(for: samples, calendar: calendar)
        #expect(visits.map(\.segment) == [0, 1])
        let extensionVisit = try #require(visits.last)
        #expect(extensionVisit.inferred)
        #expect(extensionVisit.photoID == nearJoin.id)
        #expect(extensionVisit.date == nearJoin.date)

        let later = photo("later", x: 70, seconds: 53)
        let confirmed = try matcher.visits(for: samples + [later], calendar: calendar)
        #expect(confirmed.map(\.segment) == [0, 1])
        #expect(confirmed.last?.inferred == false)
        #expect(confirmed.last?.photoID == later.id)
    }

    @Test func continuationRequiresMovementAndAnUnbranchedStraightNamedStreet() throws {
        let start = road(0, 1, [(0, 0), (50, 0)], name: "Pine Street")
        let straight = road(1, 2, [(50, 0), (95, 0)], name: "Pine Street")
        let side = road(1, 3, [(50, 0), (50, 45)], name: "Oak Street")
        let turn = road(1, 3, [(50, 0), (50, 45)], name: "Pine Street")
        let renamed = road(1, 2, [(50, 0), (95, 0)], name: "Oak Street")
        let unnamed = [road(0, 1, [(0, 0), (50, 0)], name: "Path"),
                       road(1, 2, [(50, 0), (95, 0)], name: "Path")]
        let photos = [photo("first", x: 12), photo("nearJoin", x: 44, seconds: 26)]
        for segments in [[start, straight, side], [start, turn], [start, renamed], unnamed] {
            let visits = try WalkMatcher(segments: segments).visits(for: photos, calendar: calendar)
            #expect(visits.map(\.segment) == [0])
            #expect(visits.allSatisfy { !$0.inferred })
        }
        let stationary = try WalkMatcher(segments: [start, straight]).visits(for: [
            photo("first", x: 44), photo("stillThere", x: 45, seconds: 26),
        ], calendar: calendar)
        #expect(stationary.map(\.segment) == [0])
    }

    @Test func ignoresVehicleSequenceButKeepsIsolatedLocations() throws {
        let matcher = WalkMatcher(segments: blocks)
        let visits = try matcher.visits(for: [
            photo("drive1", x: 15),
            photo("drive2", x: 165, seconds: 10),
            photo("drive3", x: 315, seconds: 20),
            photo("isolated", x: 170, seconds: 3600),
        ], calendar: calendar)
        #expect(visits.map(\.photoID) == ["isolated"])
        #expect(visits.map(\.segment) == [2])
    }

    @Test func ignoresFastCloselySpacedShots() throws {
        let matcher = WalkMatcher(segments: blocks)
        let visits = try matcher.visits(for: [
            photo("one", x: 30),
            photo("two", x: 74, seconds: 2),
            photo("three", x: 118, seconds: 4),
        ], calendar: calendar)
        #expect(visits.isEmpty)
    }

    @Test func doesNotTreatOneBadFixAsDriving() throws {
        let matcher = WalkMatcher(segments: blocks)
        let visits = try matcher.visits(for: [
            photo("before", x: 15),
            photo("badFix", x: 165, y: 33, seconds: 10),
            photo("after", x: 16, seconds: 20),
        ], calendar: calendar)
        #expect(visits.map(\.photoID) == ["before"])
    }

    @Test func doesNotBridgeDisconnectedSegmentsOrForcedDetours() throws {
        let disconnected = WalkMatcher(segments: [
            blocks[0], blocks[1], road(20, 21, [(140, 0), (210, 0)]),
        ])
        let detour = WalkMatcher(segments: [
            blocks[0], blocks[2],
            road(1, 8, [(70, 0), (70, 90)]),
            road(8, 9, [(70, 90), (140, 90)]),
            road(9, 2, [(140, 90), (140, 0)]),
        ])
        let photos = [photo("start", x: 50), photo("end", x: 165, seconds: 150)]
        let disconnectedVisits = try disconnected.visits(for: photos, calendar: calendar)
        let detourVisits = try detour.visits(for: photos, calendar: calendar)
        #expect(disconnectedVisits.map(\.segment) == [0, 2])
        #expect(detourVisits.map(\.segment) == [0, 1])
        #expect((disconnectedVisits + detourVisits).allSatisfy { !$0.inferred })
    }

    @Test func doesNotBridgeWeakFixesFastTravelOrLongPauses() throws {
        let matcher = WalkMatcher(segments: blocks)
        for (y, elapsed) in [(25.0, 100.0), (0, 2), (0, 600)] {
            let visits = try matcher.visits(for: [
                photo("start", x: 50, y: y), photo("end", x: 165, seconds: elapsed),
            ], calendar: calendar)
            #expect(visits.map(\.segment) == [0, 2])
            #expect(visits.allSatisfy { !$0.inferred })
        }
    }

    /// A trail crossed by side streets, with photos near its two ends on separate days.
    private func trail(days: Int) throws -> [StreetVisit] {
        let trail = straightStreet(blockCount: 12)
        let crossings = (1..<12).map { road($0, 100 + $0, [(Double($0) * 70, 0), (Double($0) * 70, 60)], name: "Side") }
        let photos = (0..<days).map {
            photo("day\($0)", x: $0.isMultiple(of: 2) ? 170 : 600, seconds: Double($0) * 86_400)
        }
        return try WalkMatcher(segments: trail + crossings).history(for: photos, calendar: calendar).visits
    }

    @Test func habitFillsInTheTrailBetweenPhotos() throws {
        let visits = try trail(days: 20)
        #expect(Set(visits.map(\.segment)) == Set(2...8))
        for segment in 3...7 {
            let here = visits.filter { $0.segment == segment }
            #expect(here.count == 10)
            #expect(here.allSatisfy { $0.inferred })
        }
    }

    @Test func oneVisitAtEachEndIsNotAHabit() throws {
        #expect(Set(try trail(days: 2).map(\.segment)) == [2, 8])
    }

    @Test func separateVisitsToOneTrailAreLinked() throws {
        let photos = [photo("one", x: 100), photo("two", x: 500, seconds: 5 * 86_400), photo("far", x: 1_450, seconds: 9 * 86_400)]
        func filled(_ name: String) throws -> [StreetVisit] {
            try WalkMatcher(segments: straightStreet(blockCount: 24, name: name)).history(for: photos, calendar: calendar).visits
        }
        let trail = try filled("Path")
        #expect(Set(trail.map(\.segment)) == Set(1...7).union([20]))
        #expect(trail.filter { $0.segment == 4 }.map(\.photoID) == ["one", "two"])
        // On a street grid there are other ways to get from one to the other.
        #expect(Set(try filled("Oak Street").map(\.segment)) == [1, 7, 20])
    }

    @Test func linksAWholeDayOfPhotosButNotATransitRide() throws {
        let matcher = WalkMatcher(segments: straightStreet(blockCount: 40))
        // An hour's lunch between two photos six blocks apart.
        let lunch = try matcher.history(for: [photo("one", x: 100), photo("two", x: 520, seconds: 3_600)], calendar: calendar)
        #expect(Set(lunch.visits.map(\.segment)) == Set(1...7))
        #expect(lunch.photos.mapValues { $0.map(\.id) } == [1: ["one"], 7: ["two"]])
        // Two kilometers in five minutes.
        let ride = try matcher.history(for: [photo("one", x: 100), photo("two", x: 2_130, seconds: 300)], calendar: calendar)
        #expect(Set(ride.visits.map(\.segment)) == [1, 30])
    }

    @Test func passingThroughLeadsToPhotosOnTheSameWalk() throws {
        // A walk along five blocks with photos at both ends, and an unrelated photo just off the middle another day.
        let segments = straightStreet(blockCount: 5) + [road(3, 9, [(210, 0), (210, 60)])]
        let day = 86_400.0
        let visits = try WalkMatcher(segments: segments).history(for: [
            photo("start", x: 30, seconds: 40_000), photo("end", x: 330, seconds: 40_300),
            photo("other", x: 210, y: 50, seconds: 40_000 + 5 * day),
        ], calendar: calendar).visits
        let bySegment = Dictionary(grouping: visits, by: \.segment)
        #expect(bySegment[2]?.allSatisfy(\.inferred) == true)
        let links = WalkLinks(segments: segments, walked: segments.indices)
        #expect(links.toPhotos(from: [2], visits: bySegment, calendar: calendar) == [0, 1, 3, 4])
        #expect(links.toPhotos(from: [], visits: bySegment, calendar: calendar).isEmpty)
    }

    @Test func observesCancellation() async {
        let matcher = WalkMatcher(segments: blocks)
        let photos = [photo("one", x: 15)]
        let calendar = calendar
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try matcher.visits(for: photos, calendar: calendar)
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}
