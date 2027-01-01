import Foundation
@testable import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

@MainActor
struct ZoneTests {

    private func place(_ latitude: Double, _ longitude: Double) -> CLLocationCoordinate2D {
        .init(latitude: latitude, longitude: longitude)
    }

    @Test func knownPlaces() {
        for (latitude, longitude, name) in [
            (30.61, 34.80, "Asia/Jerusalem"),               // Mitzpe Ramon
            (27.72, 85.32, "Asia/Kathmandu"),
            (64.15, -21.94, "Africa/Abidjan"),              // Reykjavik, which has always agreed since 1970
            (33.45, -112.07, "America/Phoenix"),
            (36.15, -109.55, "America/Denver"),             // Chinle, Navajo Nation, which changes its clocks
            (35.83, -110.20, "America/Phoenix"),            // Keams Canyon, Hopi land inside it, which doesn't
            (39.77, -86.16, "America/Indiana/Indianapolis"),
            (41.60, -87.35, "America/Chicago"),             // Gary, Indiana
            (-34.93, 138.60, "Australia/Adelaide"),
            (43.80, 87.60, "Asia/Shanghai"),                // Urumqi, on the official clock
        ] {
            #expect(PhotoZones.zone(at: place(latitude, longitude)).identifier == name, "\(latitude), \(longitude)")
        }
    }

    @Test func atSea() {
        // Just off Santa Cruz, and out past what counts as close.
        #expect(PhotoZones.zone(at: place(36.6, -122.3)).identifier == "America/Los_Angeles")
        #expect(PhotoZones.zone(at: place(30, -140)).secondsFromGMT() == -9 * 3_600)
        // Both sides of the date line, far from land and beside Fiji, which lies across it.
        #expect(PhotoZones.zone(at: place(40, 179.9)).secondsFromGMT() == 12 * 3_600)
        #expect(PhotoZones.zone(at: place(40, -179.9)).secondsFromGMT() == -12 * 3_600)
        #expect(PhotoZones.zone(at: place(-16.8, 179.95)).identifier == "Pacific/Fiji")
        #expect(PhotoZones.zone(at: place(-16.8, -179.95)).identifier == "Pacific/Fiji")
        #expect(PhotoZones.zone(at: place(-90, 180)).secondsFromGMT() != 1)
    }

    @Test func summerAndWinter() throws {
        let hours = { (latitude: Double, longitude: Double, month: Int) in
            var utc = Calendar.gregorian(in: .gmt)
            utc.locale = nil
            let date = try #require(utc.date(from: DateComponents(year: 2025, month: month, day: 15)))
            return Double(PhotoZones.zone(at: place(latitude, longitude)).secondsFromGMT(for: date)) / 3_600
        }
        #expect(try hours(30.61, 34.80, 1) == 2 && hours(30.61, 34.80, 7) == 3)
        #expect(try hours(27.72, 85.32, 1) == 5.75 && hours(27.72, 85.32, 7) == 5.75)
        #expect(try hours(33.45, -112.07, 1) == -7 && hours(33.45, -112.07, 7) == -7)
        #expect(try hours(36.15, -109.55, 1) == -7 && hours(36.15, -109.55, 7) == -6)
        #expect(try hours(-34.93, 138.60, 1) == 10.5 && hours(-34.93, 138.60, 7) == 9.5)
    }

    /// Each city map has its own zone, which has to tell the same time as the boundaries do at its center.
    @Test func cityMapsAgree() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../App/Cities.json")
        let cities = try JSONDecoder().decode([City].self, from: Data(contentsOf: file))
        // Twice a month for twenty years.
        let dates = (0..<480).map { Date(timeIntervalSince1970: 1_167_600_000 + Double($0) * 1_314_900) }
        for city in cities {
            let there = PhotoZones.zone(at: city.region.center), own = city.calendar.timeZone
            #expect(dates.allSatisfy { there.secondsFromGMT(for: $0) == own.secondsFromGMT(for: $0) },
                    "\(city.title), \(city.place): \(own.identifier), not \(there.identifier)")
        }
    }

    @Test func daysAndSearchesGoByTheClockThere() {
        // 00:30 on 2 March in Tokyo, which is still 1 March in San Francisco.
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(secondsFromGMT: 9 * 3_600)!
        let taken = tokyo.date(from: DateComponents(year: 2024, month: 3, day: 2, hour: 0, minute: 30))!
        let photo = Photo(id: "night", date: taken, latitude: 35.7, longitude: 139.7, kind: .image)
        let spot = Vicinity(of: [photo], around: MKMapPoint(photo.coordinate), radius: 70, history: nil)
        #expect(spot.calendar.component(.day, from: photo.date) == 2)
        let second = Period(title: "", first: .init(2024, 3, 2), end: .init(2024, 3, 3))
        #expect(Search.photos([photo], during: second) == [photo])
    }
}
