import Foundation
import Testing
import MagratheaKit

private func photo(_ day: Double, _ latitude: Double, _ longitude: Double) -> Photo {
    Photo(id: UUID().uuidString, date: Date(timeIntervalSince1970: 1_500_000_000 + day * 86_400), latitude: latitude, longitude: longitude, kind: .image)
}
private let sf = (37.77, -122.42), oakland = (37.80, -122.27), monterey = (36.60, -121.89), la = (34.05, -118.25), berlin = (52.52, 13.40)
private func photos(_ count: Int, day: Double, at place: (Double, Double)) -> [Photo] { (0..<count).map { photo(day + Double($0) / 1_000, place.0, place.1) } }

@Test func tripsStartAwayFromHome() {
    var home: [Photo] = []
    for day in 0..<200 where !(50..<56).contains(day) && day != 100 { home += photos(2, day: Double(day), at: day % 3 == 0 ? oakland : sf) }
    let week = (50..<56).flatMap { photos(5, day: Double($0), at: berlin) }
    #expect(Trips.find(in: home).isEmpty, "Across the bay isn't a trip")
    #expect(Trips.find(in: home + week).count == 1)
    #expect(Trips.find(in: home + week + photos(9, day: 100, at: la)).count == 2)
    #expect(Trips.find(in: home + photos(2, day: 100, at: la)).isEmpty, "Passing through doesn't count")
    #expect(Trips.find(in: home + photos(9, day: 100, at: monterey)).isEmpty, "Nor does a day out")
    #expect(Trips.find(in: home + photos(9, day: 100, at: monterey) + photos(9, day: 101, at: monterey)).count == 1, "But a night away does")
    // Leaving and coming back the same days you took photos at home, and a photo from home in the middle.
    let mixed = home + week + photos(4, day: 49.5, at: berlin) + photos(1, day: 53, at: sf)
    #expect(Trips.find(in: mixed).count == 1)
    #expect(Trips.find(in: []).isEmpty)
}

@Test func aVacationIsNeverHome() {
    // Hardly any photos for a year, then a busy week away.
    let quiet = stride(from: 0, to: 900, by: 60).flatMap { photos(1, day: Double($0), at: sf) }
    let week = (400..<407).flatMap { photos(9, day: Double($0), at: berlin) }
    #expect(Trips.find(in: quiet + week).count <= 1)
}

@Test func tripsFollowAMove() {
    // Two years in San Francisco, then two in Berlin, with a visit back.
    var all: [Photo] = []
    for day in stride(from: 0, to: 1_460, by: 4) where !(1_200..<1_210).contains(day) { all += photos(2, day: Double(day), at: day < 730 ? sf : berlin) }
    for day in 1_200..<1_210 { all += photos(3, day: Double(day), at: sf) }
    let trips = Trips.find(in: all)
    #expect(trips.count == 1)
    #expect(trips.first.map { Int($0.duration / 86_400) } == 9)
}
