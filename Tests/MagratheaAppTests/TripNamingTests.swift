import Foundation
import MapKit
import Testing
@testable import MagratheaAppLogic
@testable import MagratheaKit

struct TripNamingTests {
    @Test func connectionsDontNameFrameOrCoverATripButTwoDaysDo() throws {
        let tokyo = try city("Tokyo", place: "Japan", lat: 35.68, lon: 139.75)
        let kyoto = try city("Kyoto", place: "Japan", lat: 35.00, lon: 135.76)
        let airport = try city("Airport", lat: 47.45, lon: -122.30)
        let connection = (0..<4).map { photo("airport-\($0)", 47.45, -122.30, at: date() + Double($0 * 60)) }
        let busy = (0..<100).map { photo("Tokyo-\($0)", 35.68, 139.75, at: date(2024, 1, 2) + Double($0 * 180)) }
        let visit = (0..<4).map { photo("Kyoto-\($0)", 35.00, 135.76, at: date(2024, 1, 3 + $0 / 2) + Double($0 % 2 * 300)) }
        let photos = connection + busy + visit
        let span = DateInterval(start: photos[0].date, end: photos.last!.date)
        let cities = [tokyo, kyoto, airport]
        let row = try #require(TripList.prepare([span], photos: photos, cities: cities, home: [], scores: [connection[0].id: 100]).first?.rows.first)
        #expect(row.title == "Tokyo · Kyoto")
        #expect(row.places.map(\.title) == ["Tokyo", "Kyoto"])
        #expect(!contains(row.region, connection[0].coordinate))
        #expect(!connection.contains(row.cover))
        #expect(row.places[0].longitude == tokyo.region.center.longitude)
        let input = Search.Input(photos: photos, catalog: cities, city: nil, history: nil, familiar: [],
                                 tripRows: [row], now: date(2024, 6))
        let result = try #require(Search.matches("trip", in: input).first)
        #expect(result.title == "Tokyo · Kyoto" && result.symbol == "airplane")
    }

    @Test func aConnectionKeepsItsPhotosButTheLineDoesntGoThere() throws {
        let tokyo = try city("Tokyo", place: "Japan", lat: 35.68, lon: 139.75)
        let airport = try city("Airport", lat: 47.45, lon: -122.30)
        let connection = (0..<4).map { photo("airport-\($0)", 47.45, -122.30, at: date() + Double($0 * 60)) }
        let busy = (0..<100).map { photo("Tokyo-\($0)", 35.68, 139.75, at: date(2024, 1, 2) + Double($0 * 180)) }
        let photos = connection + busy, span = DateInterval(start: photos[0].date, end: photos.last!.date)
        let years = try TripList.prepare([span], photos: photos, cities: [tokyo, airport], home: [], scores: [:])
        let familiar = [tokyo, airport].map {
            CityList.Familiar(city: $0, first: span.start, last: span.end, visit: span.end, isHome: false, trips: [span], photos: 4)
        }
        let trip = Trips.Trip(dates: span, latitude: 38, longitude: -120)
        let snapshot = try TripSnapshot(years, journeys: [trip], photos: photos, familiar: familiar, cities: [tokyo, airport], scores: [:])
        #expect(snapshot.journeys[span]?.places.map(\.name) == ["Tokyo"])
        let detail = try #require(snapshot.details[span])
        #expect(detail.photos.count == photos.count && detail.groups.map(\.name) == ["Airport", "Tokyo"])
        #expect(detail.destination == 1, "It opens on Tokyo, not on a map of both")
        #expect(detail.cityRows[tokyo.id]?.elsewhere == [])
        #expect(detail.cityRows[tokyo.id]?.dates == "Jan 2, 2024", "Days, not times")
        #expect(detail.cityRows[airport.id]?.elsewhere == ["Tokyo"])
    }

    @Test func aTripToTwoCitiesHasAJourneyFromTheFirstThatGoesBack() throws {
        let first = try city("First", lat: 42.4, lon: -71.1), second = try city("Second", lat: 45.5, lon: -73.6)
        let days = [(42.4, -71.1), (42.4, -71.1), (45.5, -73.6), (45.5, -73.6), (45.5, -73.6), (42.4, -71.1), (42.4, -71.1)]
        let photos = days.enumerated().map { photo("day-\($0.offset)", $0.element.0, $0.element.1, at: date(2024, 9, 1 + $0.offset, 18)) }
        let span = DateInterval(start: photos[0].date, end: photos.last!.date), cities = [first, second]
        let years = try TripList.prepare([span], photos: photos, cities: cities, home: [], scores: [:])
        let snapshot = try TripSnapshot(years, journeys: [], photos: photos, familiar: [], cities: cities, scores: [:])
        let journey = try #require(snapshot.details[span]?.journey)
        #expect(!journey.fromHome && journey.places.map(\.name) == ["First", "Second", "First"])
    }

    /// A big city's map can reach a town a long way from what it shows when it's opened.
    @Test func aTripToATownOnABiggerCitysMapIsFramedAroundTheTown() throws {
        let area = try city("Area", lat: 37.5, lon: -122, radius: 1.5)
        let there = (0..<40).map { photo("town-\($0)", 38.5 + Double($0 % 5) * 0.004, -123 + Double($0 % 7) * 0.004, at: date(2024, 1, 2 + $0 / 20) + Double($0) * 600) }
        let photos = [photo("way", 37.6, -122.1, at: date(2024, 1, 1))] + there
        let span = DateInterval(start: photos[0].date, end: photos.last!.date)
        func place(_ title: String) -> TripList.Place { .init(title: title, latitude: 38.5, longitude: -123, photos: 40) }
        func region(titled title: String, _ photos: [Photo]) throws -> MKCoordinateRegion {
            let row = TripList.Row(trip: span, title: title, days: "", dates: "", year: 2024, cover: photos[0], region: Search.region(showing: photos), places: [place(title)])
            let snapshot = try TripSnapshot([.init(year: 2024, rows: [row])], journeys: [], photos: photos, familiar: [], cities: [area], scores: [:])
            let detail = try #require(snapshot.details[span])
            #expect(detail.groups.map(\.city) == [area])
            return detail.region(at: detail.destination, familiar: photos, room: CGSize(width: 634, height: 810))
        }
        let town = try region(titled: "Town", photos)
        #expect(abs(town.center.latitude - 38.508) < 0.02 && abs(town.center.longitude + 122.988) < 0.02)
        #expect(town.span.latitudeDelta < 0.2, "Not as far out as the one photo from the way there")
        let scattered = [photo("a", 38.5, -123, at: date(2024, 1, 2)), photo("b", 44, -100, at: date(2024, 1, 3)), photo("c", 41, -74, at: date(2024, 1, 4))]
        #expect(try region(titled: "Area", scattered).span.latitudeDelta < 2, "Not half a continent")
        #expect(try region(titled: "Area", there).span.latitudeDelta == area.region(for: there, shape: 634.0 / 810).span.latitudeDelta, "The city itself opens as it does from Cities")
    }

    /// Wherever the last place is from the first, and whatever the window's shape.
    @Test func everyPlaceIsInSightAndClearOfTheTimeSlider() throws {
        let first = try city("First", lat: 34, lon: -118), covered = TimeSlider.covered(.lifetime, padding: 16)
        for (lat, lon) in [(20.6, -105.2), (33.8, -116.5), (45.0, -118.5), (22.0, -158.0), (20.0, 178.0), (34.0, -80.0)] {
            let second = try city("Second", lat: lat, lon: lon)
            let photos = (0..<4).map { photo("a\($0)", 34, -118, at: date(2024, 1, 1 + $0)) } + (0..<4).map { photo("b\($0)", lat, lon, at: date(2024, 1, 5 + $0)) }
            let span = DateInterval(start: photos[0].date, end: photos.last!.date), cities = [first, second]
            let years = try TripList.prepare([span], photos: photos, cities: cities, home: [], scores: [:])
            let familiar = cities.map { CityList.Familiar(city: $0, first: span.start, last: span.end, visit: span.end, isHome: false, trips: [span], photos: 4) }
            let detail = try #require(TripSnapshot(years, journeys: [], photos: photos, familiar: familiar, cities: cities, scores: [:]).details[span])
            #expect(detail.groups.count == 2)
            for room in [CGSize(width: 634, height: 810), CGSize(width: 394, height: 640), CGSize(width: 1_094, height: 1_050)] {
                let region = detail.region(at: nil, familiar: photos, room: room, covered: covered)
                let top = MKMapPoint(.init(latitude: region.center.latitude + region.span.latitudeDelta / 2, longitude: region.center.longitude))
                let bottom = MKMapPoint(.init(latitude: region.center.latitude - region.span.latitudeDelta / 2, longitude: region.center.longitude))
                let scale = (bottom.y - top.y) / room.height
                for group in detail.groups {
                    let x = room.width / 2 + remainder(group.center.x - top.x, MKMapSize.world.width) / scale, y = (group.center.y - top.y) / scale
                    let card = CGRect(x: x - 41, y: y - 41, width: 82, height: 82)
                    #expect(CGRect(origin: .zero, size: room).contains(card), "\(lat), \(lon) in \(room)")
                    #expect(!covered.contains { $0.offsetBy(dx: room.width, dy: room.height).intersects(card) }, "\(lat), \(lon) in \(room)")
                }
            }
        }
    }

    private func row(_ photos: [Photo], _ cities: [City]) throws -> TripList.Row {
        let span = DateInterval(start: photos[0].date, end: photos.last!.date)
        return try #require(TripList.prepare([span], photos: photos, cities: cities, home: [], scores: [:]).first?.rows.first)
    }

    @Test func aTripIsNamedForWhereYouStayedAndNotWhatYouPhotographedOnTheWay() throws {
        let city = try city("Destination", lat: 34, lon: -118)
        let view = (0..<200).map { photo("view-\($0)", 36.2, -119.5, at: date(2024, 5, 3, 18) + Double($0 * 20)) }
        let stay = (0..<9).map { photo("stay-\($0)", 34, -118, at: date(2024, 5, 4, 2) + Double($0 * 28_800)) }
        let row = try row(view + stay, [city])
        #expect(row.title == "Destination" && row.places.count == 1, "No state beside a place with a name")
        // The system puts thin spaces around the dash.
        func plain(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        #expect(plain(row.days) == "May3–6" && plain(row.dates) == "May3–6,2024")
    }

    @Test func twoCitiesYouStayedInAreBothNamedButASuburbIsntAnother() throws {
        let first = try city("First", lat: 42.4, lon: -71.1), second = try city("Second", lat: 45.5, lon: -73.6)
        let suburb = try city("Suburb", lat: 45.6, lon: -73.35)
        let days = [(42.4, -71.1), (42.4, -71.1), (42.4, -71.1), (45.5, -73.6), (45.6, -73.35), (45.5, -73.6), (45.5, -73.6)]
        let photos = days.enumerated().map { photo("day-\($0.offset)", $0.element.0, $0.element.1, at: date(2024, 9, 1 + $0.offset, 18)) }
        #expect(try row(photos, [first, second, suburb]).title == "First · Second")
    }

    /// Both have a map of their own, so neither is just a town around the other.
    @Test func aStayInTheSuburbsAndDowntownIsATripToTheCity() throws {
        let big = try city("Big", lat: 45.5, lon: -73.6, radius: 0.25), suburb = try city("Suburb", lat: 45.6, lon: -73.25)
        func stay(_ nights: [Bool], city: Int = 7, suburb: Int = 4) -> [Photo] {
            nights.enumerated().flatMap { n, downtown in
                (0..<(downtown ? city : suburb)).map {
                    photo("\(n)-\($0)", downtown ? 45.5 : 45.6, downtown ? -73.6 : -73.25, at: date(2024, 9, 1 + n, 15) + Double($0 * 3_600))
                }
            }
        }
        for nights in [[false, false, false, false, true, true, true], [true, true, false, false, false]] {
            let photos = stay(nights), row = try row(photos, [big, suburb])
            #expect(row.title == "Big" && row.places.map(\.photos) == [photos.count])
        }
        // A look at the city doesn't make it a trip there. Neither does a night at each end of days at a theme park, or a
        // neighbor no bigger.
        #expect(try row(stay([false, false, false, false, false, true]), [big, suburb]).title == "Suburb")
        #expect(try row(stay([true, false, false, true], city: 2, suburb: 10), [big, suburb]).title == "Suburb")
        let twin = try city("Twin", lat: 45.5, lon: -73.6)
        #expect(try row(stay([false, false, false, false, true, true, true]), [twin, suburb]).title == "Suburb")
        // San Francisco isn't a suburb of the Bay Area.
        let region = try city("Region", lat: 45.5, lon: -73.6, radius: 0.4)
        #expect(try row(stay([false, false, false, false, true, true, true]), [region, suburb]).title == "Suburb")
    }

    @Test func aDayTripIsNamedForWhereYouSpentIt() throws {
        let town = try city("Town", lat: 38.4, lon: -122.7)
        let photos = [photo("bridge", 37.95, -122.5, at: date(2024, 6, 1, 17))]
            + (0..<5).map { photo("town-\($0)", 38.4, -122.7, at: date(2024, 6, 1, 18) + Double($0 * 3_600)) }
        #expect(try row(photos, [town]).title == "Town")
    }

    @Test func aTownDoesntBorrowAFarCityWithItsName() throws {
        let far = try city("Aruba", lat: 45.5, lon: -122.6)
        let photos = (0..<12).map { photo("beach-\($0)", 12.55, -70.056, at: date() + Double($0 * 7_200)) }
        let span = DateInterval(start: photos[0].date, end: photos.last!.date)
        let years = try TripList.prepare([span], photos: photos, cities: [far], home: [], scores: [:])
        let snapshot = try TripSnapshot(years, journeys: [], photos: photos, familiar: [], cities: [far], scores: [:])
        let group = try #require(snapshot.details[span]?.groups.first)
        #expect(group.name == "Aruba" && group.city == nil)
        #expect(snapshot.details[span]?.lights.remote?.dots.items.isEmpty == false)
    }

    @Test func uncataloguedIslandIsNamedOnceAndUsesItsOwnLight() throws {
        let beach = (0..<7).map { photo("beach-\($0)", 12.55, -70.056, at: date() + Double($0 * 240)) }
        let north = (0..<5).map { photo("north-\($0)", 12.573, -70.047, at: date(2024, 1, 2) + Double($0 * 240)) }
        let photos = beach + north
        let span = DateInterval(start: photos[0].date, end: photos.last!.date)
        let row = try #require(TripList.prepare([span], photos: photos, cities: [], home: [], scores: [:]).first?.rows.first)
        let lights = RemotePlace.find(outside: photos, among: photos)
        let biggest = try #require(lights.max { $0.photoCount < $1.photoCount })
        #expect(lights.count == 2 && row.title == "Aruba")
        #expect(row.places == [.init(title: "Aruba", latitude: biggest.center.coordinate.latitude,
                                     longitude: biggest.center.coordinate.longitude, photos: photos.count)])
    }
}
