import Foundation
import Testing
import MagratheaKit

@Test func familiarityUsesDistanceLengthAndNewestVisit() throws {
    let segments = [0.0, 0.0017, 0.0034, 0.0054].enumerated().map { id, latitude in
        StreetSegment(a: 2 * id, b: 2 * id + 1, name: "Street \(id)", district: id < 2 ? "A" : "B",
                      meters: id == 3 ? 100 : 50, points: [[0, latitude], [0.00045, latitude]])
    }
    let recent = Date(timeIntervalSince1970: 10_000)
    let old = Date(timeIntervalSince1970: 1_000)
    let visits = [
        StreetVisit(segment: 0, date: old, inferred: false, photoID: "a"),
        StreetVisit(segment: 2, date: recent, inferred: true, photoID: "b")
    ]
    let nearby = try Familiarity(segments: segments, visits: visits)
    let all = Coverage(segments: segments, nearby: nearby, since: nil)
    #expect(all.city.fraction == 0.6)
    #expect(all.districts["A"]?.fraction == 1)
    #expect(all.districts["B"]?.familiarMeters == 50)
    let filtered = Coverage(segments: segments, nearby: nearby, since: recent)
    #expect(filtered.city.fraction == 0.4)
    #expect(filtered.districts["A"]?.familiarMeters == 50)
    #expect(Coverage(segments: segments, nearby: nearby, since: recent.addingTimeInterval(1)).city.fraction == 0)
    let empty = try Familiarity(segments: segments, visits: [])
    #expect(Coverage(segments: segments, nearby: empty, since: nil).city.fraction == 0)
}

@Test func neighboringTownsDoNotCountTowardTheCity() throws {
    let segments = [0.0, 0.02, 0.04].enumerated().map { id, latitude in
        StreetSegment(a: 2 * id, b: 2 * id + 1, name: "Street \(id)", district: id == 2 ? "Next Door" : "Here",
                      meters: 50, points: [[0, latitude], [0.00045, latitude]], outside: id == 2)
    }
    let visits = [0, 2].map { StreetVisit(segment: $0, date: .now, inferred: false, photoID: "\($0)") }
    let coverage = Coverage(segments: segments, nearby: try Familiarity(segments: segments, visits: visits), since: nil)
    #expect(coverage.city.fraction == 0.5)
    #expect(coverage.city.totalMeters == 100)
    #expect(coverage.districts["Next Door"]?.fraction == 1)
}

@Test func livelyStreetsCountForMore() throws {
    let segments = [100, 0].enumerated().map { id, places in
        StreetSegment(a: 2 * id, b: 2 * id + 1, name: "Street \(id)", district: "Here", meters: 50,
                      points: [[0, 0.02 * Double(id)], [0.00045, 0.02 * Double(id)]], places: places)
    }
    func coverage(_ visited: [Int]) throws -> StreetProgress {
        let visits = visited.map { StreetVisit(segment: $0, date: .now, inferred: false, photoID: "\($0)") }
        return Coverage(segments: segments, nearby: try Familiarity(segments: segments, visits: visits), since: nil).city
    }
    let lively = try coverage([0]), quiet = try coverage([1])
    #expect(lively.fraction > 0.98 && lively.fraction < 1)
    // It counts for something, however quiet it is.
    #expect(quiet.fraction > 0 && quiet.fraction < 0.02)
    #expect(lively.streets == 0.5 && quiet.streets == 0.5)
    #expect(try coverage([0, 1]).fraction == 1)
}
