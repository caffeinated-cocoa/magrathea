import Foundation
import Testing
@testable import MagratheaKit

struct MomentsTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func photo(_ id: String, _ seconds: Double, meters: Double = 0, kind: Photo.Kind = .image) -> Photo {
        Photo(id: id, date: start + seconds, latitude: 38 + meters / 111_195, longitude: -122, kind: kind)
    }

    private func ids(_ photos: [Photo]) -> [String] { photos.map(\.id) }

    @Test func burstsAreCloseInTimeAndPlace() {
        let photos = [photo("a", 0), photo("b", 4), photo("video", 5, kind: .video), photo("c", 12, kind: .live),
                      photo("later", 30), photo("away", 33, meters: 100)]
        #expect(Moments.bursts(photos.shuffled()).map(ids) == [["a", "b", "c"], ["video"], ["later"], ["away"]])
    }

    @Test func shootingAsYouGoIsNotOneLongBurst() {
        let steady = (0..<20).map { photo("\($0 + 10)", Double($0) * 9) }
        #expect(Moments.bursts(steady).map(\.count) == [7, 7, 6])
    }

    @Test func theCoverIsTheBestScoreThenWhatYouKeptShooting() {
        let photos = [photo("one", 0), photo("b1", 100), photo("b2", 101), photo("b3", 102), photo("new", 200)]
        #expect(Moments.cover(photos, scores: ["one": 0.9])?.id == "one")
        #expect(Moments.cover(photos, scores: [:])?.id == "b3")
        #expect(Moments.cover(photos, scores: ["b2": 0.5])?.id == "b2")
        #expect(Moments.cover([photo("still", 0), photo("film", 100, kind: .video)], scores: [:])?.id == "still")
        #expect(Moments.cover([], scores: [:]) == nil)
    }

    @Test func aDayStartsWithItsBestAndBurstsWaitTheirTurn() {
        let day = 86_400.0
        let photos = [photo("old", -day), photo("b1", 0), photo("b2", 2), photo("b3", 4), photo("good", 600), photo("last", 900)]
        let ordered = Moments.ordered(photos, scores: ["good": 0.8, "b2": 0.3], calendar: utc)
        #expect(ids(ordered) == ["good", "last", "b2", "b3", "b1", "old"])
        #expect(Set(ids(ordered)) == Set(ids(photos)))
    }
}
