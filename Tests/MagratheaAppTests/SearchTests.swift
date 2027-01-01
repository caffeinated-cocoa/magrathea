import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

@MainActor
struct SearchTests {
    private let trip = DateInterval(start: date(2016, 7, 3), end: date(2016, 7, 12))

    private func familiar(_ city: City, trips: [DateInterval] = []) -> CityList.Familiar {
        CityList.Familiar(city: city, first: date(2015), last: date(2016, 7, 12), visit: date(2016, 7, 12),
                          isHome: trips.isEmpty, trips: trips, photos: 20)
    }

    private func input() throws -> Search.Input {
        let home = try city("Home", place: "California")
        let tokyo = try city("Tokyo", place: "Japan", lat: 35.68, lon: 139.7)
        let photos = [photo("old", at: date(2015, 10, 2)),
                      photo("home", at: date(2016, 10, 5)),
                      photo("there1", 35.68, 139.7, at: date(2016, 7, 3)),
                      photo("there2", 35.681, 139.701, at: date(2016, 7, 12)),
                      photo("abroad", 35.682, 139.702, at: date(2016, 10, 9))]
        let row = TripList.Row(trip: trip, title: "Tokyo · Café del Mar", days: "Jul 3–12", dates: "July 3–12, 2016",
                               year: 2016, cover: photos[2], region: Search.region(showing: [photos[2], photos[3]]),
                               places: [TripList.Place(title: "Tokyo", latitude: 35.68, longitude: 139.7, photos: 2)])
        return Search.Input(photos: photos, catalog: [home, tokyo], city: home, history: nil,
                            familiar: [familiar(home), familiar(tokyo, trips: [trip])],
                            tripRows: [row], tripPlaces: [trip: ["Tokyo", "Japan", "Café del Mar"]],
                            now: date(2026, 12, 27))
    }

    private func ids(_ match: Search.Match) -> [Photo.ID] {
        guard case .photos(let photos) = match.action else { return [] }
        return photos.map(\.id)
    }

    @Test func aDateOffersTheCityOnTheMapBeforeEverywhere() throws {
        let matches = Search.matches("October 2016", in: try input())
        #expect(matches.map(\.detail) == ["Home · 1 photo", "Everywhere · 2 photos"])
        #expect(matches.map(ids) == [["home"], ["home", "abroad"]])
        #expect(Search.matches("March 2016", in: try input()).isEmpty)
    }

    @Test func tripsByDateAndByPlace() throws {
        let input = try input()
        for text in ["tokyo trip", "trip to Japan", "trips", "2016 trips"] {
            let matches = Search.matches(text, in: input)
            #expect(matches.map(\.title) == ["Tokyo · Café del Mar"], "\(text)")
            #expect(matches.map(\.detail) == ["July 3–12, 2016"], "\(text)")
            #expect(matches.first?.symbol == "airplane", "\(text)")
            guard case .trip(let id)? = matches.first?.action else {
                Issue.record("Expected a trip result for \(text)")
                continue
            }
            #expect(id == trip)
        }
        #expect(Search.matches("2015 trips", in: input).isEmpty)
        #expect(Search.matches("summer 2016", in: input).map(\.title) == ["Summer 2016", "Tokyo · Café del Mar"])
        #expect(Search.matches("Tokyo 2016", in: input).map(\.detail).first == "Tokyo · 3 photos")
    }

    @Test func tripTitlesPlacesCountriesAndAccentsFindTheSameRows() throws {
        let input = try input()
        for text in ["café", "cafe", "del", "Tokyo", "Japan"] {
            #expect(Search.matches(text, in: input).contains { $0.title == "Tokyo · Café del Mar" }, "\(text)")
        }
        #expect(Search.matches("cafe del mar", in: input).first?.title == "Tokyo · Café del Mar")
    }

    @Test func placesWithoutCityMapsCanMatchTheirNamesAndRegions() throws {
        var input = try input()
        let row = input.tripRows[0]
        input.tripRows = [TripList.Row(trip: row.trip, title: "Two Stops", days: row.days, dates: row.dates,
                                       year: row.year, cover: row.cover, region: row.region, places: row.places)]
        input.familiar = []
        input.tripPlaces = [row.id: ["Town Without Map", "Example Province", "Example Country"]]
        for name in ["Town", "Province", "Country"] {
            #expect(Search.matches(name, in: input).map(\.title) == ["Two Stops"], "\(name)")
        }
    }

    @Test func aWholeTripTitleWithoutSeparatorsRanksAboveLocalPlaces() throws {
        let home = try city("Home")
        let segment = street(0, name: "Valencia Street", district: "Mission")
        let photo = photo("there", 38, -119.9995, at: trip.start)
        let history = try StreetHistory(city: home, network: StreetNetwork(data: pack([segment])), photos: [photo])
        let row = TripList.Row(trip: trip, title: "Valencia Street · Mission", days: "Jul 3–12", dates: "July 3–12, 2016",
                               year: 2016, cover: photo, region: Search.region(showing: [photo]), places: [])
        let input = Search.Input(photos: [photo], catalog: [home], city: home, history: history, familiar: [],
                                 tripRows: [row], tripPlaces: [trip: ["Valencia Street", "Mission"]])
        let found = Search.matches("Valencia Street Mission", in: input)
        #expect(found.first?.title == row.title)
        #expect(found.first?.symbol == "airplane")
    }

    @Test func datesNeverGoToAppleMaps() throws {
        let input = try input()
        func asked(_ text: String) -> String? {
            Search.mapsText(text, familiar: input.familiar, city: input.city, now: input.now)
        }
        for text in ["2016", "October 2016", "last summer", "trips", "Tokyo 2016", "tokyo trip", "oct 201"] {
            #expect(asked(text) == nil, "\(text)")
        }
        #expect(asked("Yosemite 2016") == "yosemite")
        #expect(asked("May") == "May")
        #expect(asked("Ferry Building") == "Ferry Building")
        // Its photos from then only count.
        #expect(Search.matches("Yosemite 2016", in: input).isEmpty)
    }

    @Test func daysGoByTheClockWherePhotosWereTaken() throws {
        let zone = TimeZone(identifier: "Asia/Tokyo")!
        let photos = [photo("first", 35.68, 139.7, at: date(2016, 10, 1, 0, 30, zone: zone)),
                      photo("before", 35.68, 139.7, at: date(2016, 9, 30, 23, 30, zone: zone)),
                      // Out of town, by the sun.
                      photo("west", 0, -150, at: date(2016, 10, 31, 23, zone: TimeZone(secondsFromGMT: -36_000)!))]
        let period = SearchQuery.parse("October 2016", now: date(2026), calendar: Calendar(identifier: .gregorian))!.period!
        #expect(Search.photos(photos, during: period).map(\.id) == ["first", "west"])
    }

    @Test func neighborhoodsAndStreetsLeadToTheirPhotos() throws {
        let home = try city("Home")
        let segments = [street(0, name: "Valencia Street", district: "Mission"),
                        street(1, from: -119.99, to: -119.989, name: "Castro Street", district: "Noe Valley"),
                        street(2, from: -119.98, to: -119.979, name: "Home Way", district: "Home")]
        let photos = [photo("a", 38, -119.9995, at: date()), photo("b", 38, -119.9895, at: date(2024, 2))]
        let history = try StreetHistory(city: home, network: StreetNetwork(data: pack(segments)), photos: photos)
        let input = Search.Input(photos: photos, catalog: [home], city: home, history: history, familiar: [familiar(home)])

        let valencia = Search.matches("valen", in: input)
        #expect(valencia.map(\.title) == ["Valencia Street"])
        #expect(valencia.first?.detail == "Home · 1 photo")
        #expect(Search.matches("mission", in: input).map(\.title) == ["Mission"])
        // The city's own name isn't a part of it.
        #expect(!Search.matches("home", in: input).contains { $0.title == "Home" })
        // Only the start of a word, and not two letters.
        #expect(Search.matches("lencia", in: input).isEmpty)
        #expect(Search.matches("va", in: input).allSatisfy { $0.symbol != "road.lanes" })

        guard case .place(let title, let found, let sections) = valencia[0].action else {
            Issue.record("Expected a place result")
            return
        }
        let exploration = Exploration(catalog: CityCatalog(bundled: [home], directory: FileManager.default.temporaryDirectory))
        exploration.select(found, titled: title, sections: sections)
        #expect(exploration.place == "Valencia Street")
        #expect(exploration.vicinity?.photos.map(\.id) == ["a"])
    }

    @Test func theMapShowsThemAllBesideThePanel() {
        let photos = [photo("a", 0, 179.999), photo("b", 0.001, -179.999)]
        let region = Search.region(showing: photos)
        #expect(region.span.longitudeDelta < 0.02)
        for p in photos { #expect(contains(region, p.coordinate)) }
    }
}
