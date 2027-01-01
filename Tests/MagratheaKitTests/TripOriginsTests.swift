import Foundation
import MagratheaKit
import Testing

struct TripOriginsTests {
    private let old = (38.0, -120.0), new = (42.0, -71.0), away = (48.8, 2.3)
    private let start = Date(timeIntervalSince1970: 1_704_067_200)

    private func shots(_ days: Range<Int>, at place: (Double, Double), count: Int = 1) -> [Photo] {
        days.flatMap { day in
            (0..<count).map { i in
                Photo(id: "\(place.0) \(place.1) \(day) \(i)", date: start + Double(day * 86_400 + 15 * 3_600 + i * 90),
                      latitude: place.0, longitude: place.1, kind: .image)
            }
        }
    }

    @Test func aMoveDoesNotWaitForTheNextMonthAndATripAfterItStartsThere() throws {
        let trip = shots(79..<83, at: away)
        let photos = shots(0..<77, at: old) + shots(77..<79, at: new) + trip + shots(83..<145, at: new)
        let journeys = Trips.all(in: photos)
        try #require(journeys.count == 1)
        #expect(journeys[0].dates.start == trip[0].date)
        #expect(journeys[0].longitude == new.1)
        #expect(Trips.all(in: photos.shuffled()) == journeys)
        #expect(Trips.find(in: photos) == journeys.map(\.dates))
    }

    @Test func threeWeeksIsATripAndFiveWeeksIsAPlaceToLive() throws {
        let before = shots(0..<70, at: old), after = shots(110..<175, at: old)
        let vacation = shots(70..<91, at: new)
        let short = Trips.all(in: before + vacation + after)
        try #require(short.count == 1)
        #expect(short[0].dates.start == vacation[0].date && short[0].longitude == old.1)
        let outing = shots(94..<97, at: away)
        let long = Trips.all(in: before + shots(70..<94, at: new) + outing + shots(97..<106, at: new) + after)
        try #require(long.count == 1)
        #expect(long[0].dates.start == outing[0].date && long[0].longitude == new.1)
    }

    @Test func twoWeeksAtAnOldHomeCanBeLivingThereAgain() throws {
        let outing = shots(228..<231, at: away)
        let photos = shots(0..<80, at: old) + shots(80..<220, at: new) + shots(220..<228, at: old)
            + outing + shots(231..<237, at: old) + shots(237..<300, at: new)
        let trips = Trips.all(in: photos)
        try #require(trips.count == 1)
        #expect(trips[0].dates.start == outing[0].date && trips[0].longitude == old.1)
    }

    @Test func theLastPhotoMayBeAtADifferentHomeFromTheFirstDayOfTheTrip() throws {
        // The move itself is unseen. The first pictures afterwards are already on a trip.
        let outing = shots(81..<85, at: away)
        let photos = shots(0..<80, at: old) + outing + shots(85..<170, at: new)
        let trips = Trips.all(in: photos)
        try #require(trips.count == 1)
        #expect(trips[0].dates.start == outing[0].date && trips[0].longitude == old.1)
    }

    @Test func theTripAfterAVacationStillStartsAtHome() {
        let first = shots(60..<81, at: new), next = shots(86..<90, at: away)
        let trips = Trips.all(in: shots(0..<60, at: old) + first + shots(81..<86, at: old) + next + shots(90..<145, at: old))
        #expect(trips.map(\.dates.start) == [first[0].date, next[0].date])
        #expect(trips.allSatisfy { $0.longitude == old.1 })
    }

    @Test func sparseLibrariesAndDateLineHaveStableOrigins() throws {
        let seam = (50.0, 179.9)
        let sparse = shots(0..<3, at: seam) + shots(4..<5, at: (50, -179.9)) + shots(20..<21, at: away, count: 3)
        let trips = Trips.all(in: sparse)
        try #require(trips.count == 1)
        #expect(abs(abs(trips[0].longitude) - 180) < 0.2)
        #expect(Trips.all(in: sparse.reversed()) == trips)
    }

    @Test func aLargeLibraryStaysFast() {
        let photos = shots(0..<350, at: old, count: 80) + shots(350..<750, at: new, count: 90)
            + shots(750..<1_000, at: new, count: 84)
        let elapsed = ContinuousClock().measure { #expect(Trips.all(in: photos).isEmpty) }
        #expect(elapsed < .seconds(2), "85,000 photos took \(elapsed)")
    }
}
