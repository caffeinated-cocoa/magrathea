import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

struct ExplorationTests {
    @MainActor @Test func zoomPicksTheSmallerOverlappingCity() throws {
        let broad = try city("Broad", radius: 0.35)
        let local = try city("Local", radius: 0.08)
        let fixture = try AtlasFixture()
        let atlas = try fixture.makeAtlas([broad, local])
        let views = [
            Bounds(south: 37.99, north: 38.01, west: -120.03, east: -119.97),
            Bounds(south: 37.8, north: 38.2, west: -120.4, east: -119.6),
            Bounds(south: 36, north: 40, west: -123, east: -117)
        ]
        for (view, expected) in zip(views, [local, broad, nil]) {
            atlas.moved(to: view, share: 0.8)
            #expect(atlas.streets.city == expected)
        }
        atlas.open(broad)
        #expect(atlas.streets.city == broad)
    }

    @MainActor @Test func crossingTheDateLineFindsTheCityInTheMiddle() throws {
        let island = try city("Island", lat: -18, lon: 179.99)
        let fixture = try AtlasFixture()
        let atlas = try fixture.makeAtlas([island])
        atlas.moved(to: Bounds(south: -18.05, north: -17.95, west: 179.8, east: -179.8), share: 0.8)
        #expect(atlas.streets.city == island)
        #expect(abs(atlas.streets.center.coordinate.longitude) > 179)
    }

    @MainActor @Test func citiesAreReadyOnReturnAndCanBeRebuilt() async throws {
        let evidence = photo("stop", at: date(2024, 1, 20))
        let fixture = try AtlasFixture([evidence])
        let url = fixture.folder.appending(path: "city.streets")
        try pack([street(0), street(1, from: -119.97, to: -119.969, district: "East")]).write(to: url)
        let destination = try city(file: url)
        let atlas = try fixture.makeAtlas([destination])
        atlas.activate()
        try await eventually { atlas.total == 1 }
        let streets = atlas.streets
        streets.reference = date(2024, 4, 5)
        streets.window = .month
        atlas.open(destination)
        await streets.load(atlas)
        await streets.render()
        let first = try #require(streets.history)
        #expect(first.evidence == [evidence])
        #expect(try #require(streets.coverage).city.fraction > 0)
        #expect(streets.window == .sixMonths)
        #expect(fixture.defaults.integer(forKey: "fogRange") == TimeWindow.month.rawValue)

        atlas.moved(to: .world, share: 0.8)
        #expect(streets.history == nil)
        #expect(streets.window == .month)
        atlas.open(destination)
        #expect(streets.history?.id == first.id)
        #expect(streets.coverage != nil)

        atlas.moved(to: destination.bounds, share: 0.8)
        atlas.moved(to: .world, share: 0.8)
        streets.letGo { $0 == destination }
        atlas.open(destination)
        #expect(streets.history == nil)
        await streets.load(atlas)
        let rebuilt = try #require(streets.history)
        #expect(rebuilt.id != first.id)
        #expect(rebuilt.evidence == first.evidence)
        #expect(rebuilt.explored == first.explored)
        streets.forget()
        #expect(streets.history == nil && streets.overlay == nil)
    }

    @MainActor @Test func immediateRoundTripsLeaveTheOriginalLoadAbleToFinish() async throws {
        let fixture = try AtlasFixture([photo("here")])
        let url = fixture.folder.appending(path: "city.streets")
        try pack((0..<1_000).map { street($0) }).write(to: url)
        let destination = try city("Destination", file: url), other = try city("Other", lon: 10)
        let atlas = try fixture.makeAtlas([destination, other])
        atlas.activate()
        try await eventually { atlas.total == 1 }
        atlas.open(destination)
        let load = Task { await atlas.streets.load(atlas) }
        for _ in 0..<20 {
            await Task.yield()
            atlas.open(other)
            atlas.open(destination)
        }
        await load.value
        #expect(atlas.streets.history?.city == destination)
        #expect(atlas.streets.error == nil)
    }

#if os(macOS)
    @MainActor @Test func aCityYouLeftBeforeItWasReadyIsNotStartedOver() async throws {
        let fixture = try AtlasFixture([photo("here"), photo("there", 38, -110)])
        let big = fixture.folder.appending(path: "big.streets"), small = fixture.folder.appending(path: "small.streets")
        // Enough streets that the first is still being matched when you leave.
        try pack((0..<60_000).map { street($0) }).write(to: big)
        try pack([street(0, from: -110, to: -109.999)]).write(to: small)
        let first = try city("First", file: big), second = try city("Second", lon: -110, file: small)
        let atlas = try fixture.makeAtlas([first, second])
        atlas.activate()
        try await eventually { atlas.total == 2 }
        let streets = atlas.streets
        atlas.open(first)
        let leaving = Task { await streets.load(atlas) }
        try await eventually { streets.started == 1 }
        atlas.open(second)
        // The second doesn't wait for the first.
        await streets.load(atlas)
        #expect(streets.history?.city == second)
        atlas.open(first)
        #expect(streets.history == nil, "The first should still be on its way")
        await streets.load(atlas)
        await leaving.value
        #expect(streets.history?.city == first)
        #expect(streets.started == 2)
    }
#endif

    @MainActor @Test func aRefreshedLibraryReplacesTheCityHistory() async throws {
        let older = photo("old")
        let newer = photo("new", 38, -119.97, at: date(2024, 2))
        let fixture = try AtlasFixture([older])
        let url = fixture.folder.appending(path: "city.streets")
        try pack([street(0), street(1, from: -119.97, to: -119.969, district: "East")]).write(to: url)
        let destination = try city(file: url)
        let atlas = try fixture.makeAtlas([destination])
        atlas.activate()
        try await eventually { atlas.total == 1 }
        atlas.open(destination)
        await atlas.streets.load(atlas)
        #expect(atlas.streets.history?.evidence == [older])
        let version = atlas.libraryVersion
        fixture.library.photos = [newer]
        atlas.refresh()
        try await eventually { atlas.libraryVersion > version && atlas.mapPhotos == [newer] }
        await atlas.streets.load(atlas)
        #expect(atlas.streets.history?.evidence == [newer])
        #expect(atlas.streets.history?.lastTrip == date(2024, 2, 1, 0))
    }

    @Test func motionDoesNotBecomeAStopButReturningDoes() {
        let start = date()
        let highway = (0..<4).map { i in
            photo("drive-\(i)", 38, -120 + 0.025 * Double(i), at: start.addingTimeInterval(100 * Double(i)))
        }
        let visits = [photo("arrive", at: date(2024, 1, 2)), photo("stay", at: date(2024, 1, 2, 12, 10)),
                      photo("return", at: date(2024, 1, 9))]
        #expect(Places.stops(highway + visits) == visits)
    }

    @Test func spotsCountLocalDaysAndDistinguishWaterFromShore() throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let destination = try city(zone: zone.identifier)
        let first = date(2024, 3, 9, 23, 50, zone: zone)
        let second = date(2024, 3, 10, 0, 10, zone: zone)
        let third = date(2024, 3, 10, 3, 10, zone: zone)
        let shore = [photo("a", at: first), photo("b", at: second), photo("c", at: third)]
        let water = photo("water", 38.04, -119.96, at: date(2024, 3, 12))
        let places = Places(shore + [water], in: destination, streets: StreetIndex([street(0)]))
        let spot = try #require(places.spots.first { !$0.adrift })
        #expect(spot.photos == 3)
        #expect(Set(spot.days) == [first, third])
        #expect(spot.stay == third.timeIntervalSince(second))
        #expect(places.spots.count { $0.adrift } == 1)
    }

    @Test func busyBlockIsOneHubAndABurstElsewhereIsNot() throws {
        let destination = try city()
        let busy = (0..<100).map { photo("park-\($0)", 38, -120 + Double($0 % 3) * 0.0001) }
        let burst = (0..<4).map { photo("other-\($0)", 38.01, -119.98) }
        let places = Places(busy + burst, in: destination, streets: StreetIndex([street(0)]))
        let hub = try #require(places.hubs.first)
        #expect(places.hubs.count == 1)
        #expect(hub.dates.count == busy.count)
        #expect(hub.center.distance(to: MKMapPoint(busy[0].coordinate)) < 50)
    }

    @Test func surroundingTownsLightButDoNotCountAsNeighborhoods() throws {
        let destination = try city()
        let local = street(0, places: 1)
        let outer = street(1, from: -119.85, to: -119.849, district: "Next Town", outside: true, places: 100)
        let lone = try StreetHistory(city: destination, network: StreetNetwork(data: pack([local, outer])), photos: [])
        #expect(lone.neighborhoods.isEmpty)
        let center = street(2, from: -119.99, to: -119.989, district: "Old Town", places: 100)
        let history = try StreetHistory(city: destination, network: StreetNetwork(data: pack([local, outer, center])),
                                        photos: [photo("here"), photo("there", 38, -119.85, at: date(2024, 1, 2))])
        #expect(history.neighborhoods == ["Center", "Old Town"])
        #expect(history.visits.contains { $0.segment == 1 })
        let coverage = Coverage(segments: history.segments, nearby: history.nearby, since: nil)
        #expect(coverage.districts["Next Town"]?.fraction == 1)
        #expect(coverage.city.fraction < coverage.city.streets)
        #expect(abs(coverage.city.totalMeters - (local.meters + center.meters)) < 0.2)
    }

    @Test func lastVisitCanBeNewerThanThePicturesInThePanel() throws {
        let destination = try city()
        let older = photo("first", 38, -120)
        let later = photo("farther along", 38, -119.9992, at: date(2024, 1, 2))
        let history = try StreetHistory(city: destination, network: StreetNetwork(data: pack([street(0)])),
                                        photos: [older, later])
        let spot = try #require(Vicinity(around: MKMapPoint(older.coordinate), radius: 35,
                                         in: [older, later], history: history))
        #expect(spot.photos == [older])
        #expect(spot.street == "Main Street")
        #expect(spot.days == 2 && spot.inferred)
        #expect(spot.lastVisit == later.date)
    }

    @Test func oneCommonStreetCanNameASpotButAGenericPathCannot() throws {
        let destination = try city(title: "Center")
        let segments = [street(0), street(1, from: -119.999, to: -119.998, name: "Path")]
        let photos = [photo("main", 38, -119.9997), photo("path", 38, -119.9983)]
        let history = try StreetHistory(city: destination, network: StreetNetwork(data: pack(segments)), photos: photos)
        let center = MKMapPoint(photos[0].coordinate)
        #expect(Vicinity(of: photos, around: center, radius: 200, history: history).street == "Main Street")
        let path = Vicinity(of: [photos[1]], around: center, radius: 200, history: history)
        #expect(path.street.isEmpty)
        #expect(path.district.isEmpty)
    }

    @Test func airportBeatsItsTerminalAndNameIsShortened() {
        let photos = [photo("terminal"), photo("gate")]
        let spot = Vicinity(of: photos, around: MKMapPoint(photos[0].coordinate), radius: 500, history: nil)
        let circle = CLCircularRegion(center: photos[0].coordinate, radius: 200, identifier: "terminal")
        let airport = Landmark(areas: ["Terminal 2", "Example International Airport", "Example"],
                               circle: circle, broad: ["Example"], around: spot)
        #expect(airport?.name == "Example Airport")
        #expect(airport?.isCompact == true)
    }

    @Test func landmarkMustFitMostOfThePhotos() {
        let near = photo("stadium")
        let far = photo("somewhere else", 38, -119.98)
        let circle = CLCircularRegion(center: near.coordinate, radius: 150, identifier: "stadium")
        let group = Vicinity(of: [near, far], around: MKMapPoint(near.coordinate), radius: 2_000, history: nil)
        #expect(Landmark(areas: ["Stadium"], circle: circle, broad: [], around: group) == nil)
        let here = Vicinity(of: [near], around: MKMapPoint(near.coordinate), radius: 70, history: nil)
        #expect(Landmark(areas: ["Example", "Church & Market/14th", "Maui"],
                         circle: nil, broad: ["Example"], around: here) == nil)
        #expect(Landmark(areas: ["Stadium"], circle: circle, broad: [], around: here)?.isCompact == true)
        let park = CLCircularRegion(center: near.coordinate, radius: 800, identifier: "park")
        #expect(Landmark(areas: ["Big Park"], circle: park, broad: [], around: here)?.isCompact == false)
    }

    @Test func aBallparkBeatsTheStreetButABigParkDoesNot() throws {
        let destination = try city(title: "Example")
        let picture = photo("here")
        let history = try StreetHistory(city: destination,
                                        network: StreetNetwork(data: pack([street(0, name: "Old Bridge East Sidewalk")])),
                                        photos: [picture])
        let spot = Vicinity(of: [picture], around: MKMapPoint(picture.coordinate), radius: 100, history: history)
        func landmark(_ name: String, radius: Double) -> Landmark? {
            let circle = CLCircularRegion(center: picture.coordinate, radius: radius, identifier: name)
            return Landmark(areas: [name], circle: circle, broad: [destination.title], around: spot)
        }
        #expect(spot.name(landmark: landmark("Ballpark", radius: 200), subLocality: nil, locality: nil,
                          city: destination.title) == "Ballpark")
        #expect(spot.name(landmark: landmark("Big Park", radius: 800), subLocality: nil, locality: nil,
                          city: destination.title) == "Old Bridge")
    }

    @Test func lastTripStopsAtAGapAndDoesNotReachBackIndefinitely() throws {
        let calendar = try city().calendar
        let days = [30, 26, 22, 18, 14, 10, 6, 1].map { date(2024, 1, $0) }
        #expect(startOfLastTrip(in: days, calendar: calendar) == date(2024, 1, 10, 0))
        let gap = [date(2024, 1, 15), date(2024, 1, 1), date(2024, 1, 8)]
        #expect(startOfLastTrip(in: gap, calendar: calendar) == date(2024, 1, 15, 0))
        #expect(startOfLastTrip(in: [], calendar: calendar) == nil)
    }

    /// What Apple Maps says at a spot, and a photo there. The circle is its outline, or 70 m around just the point.
    private func landmark(_ areas: [String], radius: Double = 70, town: String? = nil, neighborhood: String? = nil,
                          broad: [String] = []) -> Landmark? {
        let here = photo("here")
        let spot = Vicinity(of: [here], around: MKMapPoint(here.coordinate), radius: 70, history: nil)
        return Landmark(areas: areas, circle: CLCircularRegion(center: here.coordinate, radius: radius, identifier: ""),
                        broad: broad + [town], town: town, neighborhood: neighborhood, around: spot)
    }

    @Test(arguments: [
        (["Benito Juárez International Airport"], "Mexico City", "Benito Juárez Airport"),
        (["Licenciado Gustavo Díaz Ordaz International Airport"], "Puerto Vallarta", "Puerto Vallarta Airport"),
        (["Ronald Reagan Washington National Airport"], "Arlington", "Ronald Reagan Washington National Airport"),
        (["Airport of Roma Fiumicino"], "Fiumicino", "Roma Fiumicino Airport"),
        (["Aéroport Charles de Gaulle 2 TGV", "Paris Charles de Gaulle Airport"], "Paris", "Paris Charles de Gaulle Airport"),
        (["Caesars Palace - A Caesars Rewards Destination"], "Las Vegas", "Caesars Palace"),
        (["Fashion Show Las Vegas"], "Las Vegas", "Fashion Show"),
        (["Example Resort & Club, Curio Collection by Hilton"], "Springfield", "Example Resort & Club"),
        (["Example Bay Golf & Spa Resort"], "Springfield", "Example Bay"),
        (["Example Hotel & Casino"], "Springfield", "Example"),
        (["Mount Example State Park And Wilderness - Headquarters"], "Springfield", "Mount Example State Park"),
        (["Example Inc. - River Campus"], "Springfield", "Example River Campus"),
        (["Museo Nacional de Ejemplo - Castillo del Ejemplo"], "Springfield", "Castillo del Ejemplo"),
        (["Naval Base San Diego"], "San Diego", "Naval Base San Diego"),
        (["The Art Institute of Chicago"], "Chicago", "The Art Institute of Chicago"),
        (["Zuckerberg San Francisco General Hospital and Trauma Center"], "San Francisco", "Zuckerberg San Francisco General Hospital"),
        (["University of California, Berkeley"], "Berkeley", "UC Berkeley"),
        (["Estación de Madrid - Puerta de Atocha - Almudena Grandes"], "Madrid", "Estación de Madrid - Puerta de Atocha")
    ])
    func landmarksAreCalledWhatYouWouldSay(areas: [String], town: String, expected: String) {
        #expect(landmark(areas, town: town)?.name == expected)
    }

    @Test func aMuseumWithoutAnOutlineStillBeatsItsStreetButABigParkDoesNot() {
        #expect(landmark(["The British Museum"])?.isCompact == true)
        #expect(landmark(["Lambeau Field"], radius: 461)?.isCompact == true)
        #expect(landmark(["Getty Center"], radius: 1_027)?.isCompact == true)
        #expect(landmark(["Central Park"], radius: 2_414)?.isCompact == false)
        #expect(landmark(["Massachusetts Institute of Technology"], neighborhood: "MIT")?.name == "MIT")
    }

    @Test func territoriesAndCountriesDoNotNameASpot() {
        #expect(landmark(["Puerto Rico"]) == nil)
        #expect(landmark(["Italy"], broad: ["Italy"]) == nil)
        #expect(landmark(["King of Prussia"], town: "King Of Prussia") == nil)
    }

    @Test func aCornerIsAStopAndNotAPlace() {
        #expect(landmark(["9th & Main"]) == nil)
        #expect(landmark(["Main & 22nd"]) == nil)
    }

    @Test func clumsyNeighborhoodsGiveWayToTheTown() {
        let here = photo("here")
        let spot = Vicinity(of: [here], around: MKMapPoint(here.coordinate), radius: 70, history: nil)
        for clumsy in ["1st Arr.", "I Municipio", "Airport", "Aeropuerto Internacional", "Northeast", "West", ""] {
            #expect(spot.name(landmark: nil, neighborhood: clumsy, locality: "Town", city: nil) == "Town")
        }
        #expect(spot.name(landmark: nil, neighborhood: "Centro (Área 6)", locality: "Town", city: nil) == "Centro")
        #expect(spot.name(landmark: nil, neighborhood: "Downtown", locality: "Town", city: nil) == "Downtown Town")
        #expect(spot.name(landmark: nil, neighborhood: "Downtown", locality: "Town", city: "Town") == "Downtown")
    }

    @Test func theNameUnderItNeverRepeatsIt() {
        #expect(Vicinity.setting(under: "Salt Lake City Airport", district: "Westpointe", city: "Salt Lake City") == "")
        #expect(Vicinity.setting(under: "Byron Airport", district: "", city: "Bay Area") == "Bay Area")
        #expect(Vicinity.setting(under: "Mission Dolores Park", district: "Mission", city: "San Francisco") == "San Francisco")
        #expect(Vicinity.setting(under: "Valencia Street", district: "Mission", city: "San Francisco") == "Mission")
        #expect(Vicinity.setting(under: "Boonville", district: "", city: "Boonville") == "")
    }

    @Test func partsOfTownHaveNamesPeopleSay() {
        let kept = ["Mission": "Mission", "Gradski kotar Lapad": "Lapad", "Randwick City Council": "Randwick", "Waverley Council": "Waverley",
                    "Lyon 2e Arrondissement": "2e Arrondissement", "8th Arrondissement of Paris": "8th Arrondissement", "Praha 8": "Praha 8",
                    "Kaʻū": "Kaʻū", "10th & Page": "10th & Page"]
        for (mapped, said) in kept { #expect(StreetNetwork.partName(mapped) == said) }
        for code in ["Ward 3", "11th district", "3rd District of Athens", "Municipio Roma IX", "רמת החייל"] {
            #expect(StreetNetwork.partName(code).isEmpty, "\(code)")
        }
    }

    @Test func theCitysOwnNameIsNotOneOfItsNeighborhoods() throws {
        let portland = try city(title: "Portland (Oregon)")
        #expect(try city(title: "Washington, DC").isCalled("Washington, DC"))
        #expect(portland.isCalled("Portland") && portland.isCalled("City of Portland") && !portland.isCalled("South Portland"))
        let segments = [street(0, district: "Portland"), street(1, from: -119.99, to: -119.989, district: "Pearl District")]
        let history = try StreetHistory(city: portland, network: StreetNetwork(data: pack(segments)), photos: [])
        #expect(history.neighborhoods == ["Pearl District"])
    }
}


@MainActor
@Test func daysAreTheSameAsAskingForEachDate() {
    // Where clocks change, including at midnight itself.
    for zone in ["UTC", "America/Los_Angeles", "America/Santiago", "Asia/Beirut", "America/Havana", "Australia/Lord_Howe"] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        // Every half hour or so for three years, in no order.
        let dates = (0..<50_000).map { Date(timeIntervalSince1970: 1_600_000_000 + Double(($0 * 7_919) % 50_000) * 1_907) }
        #expect(Vicinity.days(dates, calendar: calendar) == Set(dates.map { calendar.startOfDay(for: $0) }), "\(zone)")
    }
}
