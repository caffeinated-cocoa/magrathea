import Foundation
import MagratheaKit
import Testing

struct TripBoundariesTests {
    // The epoch is midnight UTC, making home-day transitions explicit in the fixtures.
    private let epoch = Date(timeIntervalSince1970: 1_704_067_200)

    private func photo(_ day: Int, hour: Double, at place: (Double, Double), id: String) -> Photo {
        Photo(id: "\(id)-\(day)", date: epoch.addingTimeInterval(Double(day) * 86_400 + hour * 3_600),
              latitude: place.0, longitude: place.1, kind: .image)
    }

    @Test func nearTheDateLineTheOtherSideIsStillNearHome() {
        let home = (50.0, 179.8)
        let base = (0..<130).filter { !(60...62).contains($0) }.map { photo($0, hour: 7, at: home, id: "home") }
        let seam = (59...63).map { photo($0, hour: 7, at: (50, -179.9), id: "across the line") }
        #expect(Trips.find(in: base + seam).isEmpty)
    }

    @Test func utcMidnightAloneDoesNotMakeAnOvernightTrip() {
        let home = (38.0, -120.0), outing = (39.0, -120.0)
        let base = (0..<150).filter { !(60...61).contains($0) }.map { photo($0, hour: 18, at: home, id: "home") }
        let away = [photo(60, hour: 23, at: outing, id: "begin"),
                    photo(61, hour: 0, at: outing, id: "middle"),
                    photo(61, hour: 1, at: outing, id: "last")]
        #expect(Trips.find(in: base + away).isEmpty)
        let nextDay = photo(61, hour: 9, at: outing, id: "overnight")
        #expect(Trips.find(in: base + away + [nextDay]) == [DateInterval(start: away[0].date, end: nextDay.date)])
    }

    @Test func aHomeOnlyDaySeparatesTripsButTravelDaysStayIncluded() {
        let home = (38.0, -120.0), destination = (45.0, -122.0)
        let base = (0..<150).map { photo($0, hour: 18, at: home, id: "home") }
        func outing(_ day: Int) -> [Photo] {
            (0..<3).map { photo(day, hour: 15 + Double($0), at: destination, id: "away\($0)") }
        }
        let first = outing(60), second = outing(62)
        let trips = Trips.find(in: Array((base + first + second).reversed()))
        #expect(trips == [DateInterval(start: first[0].date, end: first[2].date),
                          DateInterval(start: second[0].date, end: second[2].date)])
    }

    @Test func visitsToBothOldAndNewHomesAreCountedOnTheRightSideOfAMove() {
        let old = (38.0, -120.0), new = (42.0, -71.0)
        let base = stride(from: 0, to: 1_500, by: 3).filter {
            !(260...263).contains($0) && !(1_210...1_213).contains($0)
        }.map { photo($0, hour: 15, at: $0 < 750 ? old : new, id: "home") }
        let advance = (260...263).map { photo($0, hour: 16, at: new, id: "before") }
        let returnVisit = (1_210...1_213).map { photo($0, hour: 16, at: old, id: "after") }
        let trips = Trips.find(in: base + advance + returnVisit)
        #expect(trips.first == DateInterval(start: advance[0].date, end: advance[3].date))
        #expect(trips.last == DateInterval(start: returnVisit[0].date, end: returnVisit[3].date))
        #expect(trips.count == 2)
    }
}
