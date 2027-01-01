import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

@MainActor
struct CityListTests {
    private func photos(_ count: Int, in city: City, first: Date, every: Double = 60) -> [Photo] {
        let center = city.region.center
        return (0..<count).map { photo("\(city.id)-\(first.timeIntervalSinceReferenceDate)-\($0)", center.latitude, center.longitude,
                                      at: first.addingTimeInterval(every * Double($0))) }
    }

    @Test func thresholdsAndViewAll() async throws {
        let counts = [CityList.fewest, CityList.fewest + 1, CityList.few, CityList.few + 1, 19, 20, 21]
        let cities = try counts.indices.map { try city("C\($0)", lon: -120 + Double($0)) }
        let records = zip(counts, cities).enumerated().flatMap { i, entry in
            photos(entry.0, in: entry.1, first: date(2024, 1, i + 1), every: i == 4 ? 86_400 : 60)
        }
        let fixture = try AtlasFixture(records)
        let atlas = try fixture.makeAtlas(cities)
        atlas.activate()
        try await eventually { atlas.total == records.count }
        let list = CityList()
        await list.findFamiliar(atlas)

        #expect(Set(list.familiar.map(\.id)) == Set(cities.dropFirst().map(\.id)))
        #expect(Set(list.visited.map(\.id)) == Set(cities.dropFirst(3).map(\.id)))
        #expect(Set(list.shown(on: nil).flatMap(\.items).map(\.id)) == ["C4", "C5", "C6"])
        #expect(list.familiar.first { $0.isHome }?.id == "C4")
        #expect(list.hasMinor(atlas))
        #expect(list.shown(on: cities[3]).flatMap(\.items).contains { $0.city == cities[3] })

        list.showAll(true, atlas)
        #expect(Set(list.shown(on: nil).flatMap(\.items).map(\.id)) == Set(list.familiar.map(\.id)))
        list.showAll(false, atlas)
        #expect(!list.shown(on: nil).flatMap(\.items).contains { $0.city == cities[3] })
    }

    @Test func homeAndCurrentAlsoShowBelowTheCountThreshold() async throws {
        let home = try city("Home")
        let current = try city("Current", lon: -110)
        let records = photos(CityList.few, in: home, first: date(), every: 86_400)
            + photos(CityList.few, in: current, first: date(2024, 2))
        let fixture = try AtlasFixture(records)
        let atlas = try fixture.makeAtlas([home, current])
        atlas.open(current)
        atlas.activate()
        try await eventually { atlas.total == records.count }
        let list = CityList()
        await list.findFamiliar(atlas)
        #expect(list.visited.isEmpty)
        #expect(Set(list.shown(on: current).flatMap(\.items).map(\.id)) == [home.id, current.id])
    }

    @Test func latestFirstAndVisibleSectionsMoveUp() async throws {
        let states = Array(repeating: "California", count: 5) + Array(repeating: "Oregon", count: 4)
        let cities = try states.enumerated().map { i, state in try city("C\(i)", place: state, lon: -125 + Double(i)) }
        let records = cities.enumerated().flatMap { i, city in
            photos(20, in: city, first: date(2024, 1, i < 5 ? 30 - i : i))
        }
        let fixture = try AtlasFixture(records)
        let atlas = try fixture.makeAtlas(cities)
        atlas.activate()
        try await eventually { atlas.total == records.count }
        let list = CityList()
        await list.findFamiliar(atlas)

        #expect(list.shown(on: nil).map(\.name) == ["California", "Oregon"])
        #expect(list.shown(on: nil).first?.items.map(\.id) == ["C0", "C1", "C2", "C3", "C4"])
        atlas.moved(to: Bounds(south: 37, north: 39, west: -120.5, east: -116.5), share: 0.8)
        list.inView = list.citiesInView(atlas)
        list.arrange(atlas)
        #expect(list.inView == ["C5", "C6", "C7", "C8"])
        #expect(list.shown(on: nil).map(\.name) == ["Oregon", "California"])
        #expect(list.shown(on: nil).first?.items.map(\.id) == ["C8", "C7", "C6", "C5"])
        atlas.open(cities[0])
        #expect(list.citiesInView(atlas) == nil)
    }

    @Test func sliderFiltersListsDotsAndCounts() async throws {
        let home = try city("Home")
        let old = try city("Old", lon: -110)
        let recent = try city("Recent", lon: -100)
        let records = (1...5).flatMap { photos(5, in: home, first: date(2024, $0)) }
            + photos(21, in: old, first: date(2024, 3, 15))
            + photos(21, in: recent, first: date(2024, 5, 20))
        let fixture = try AtlasFixture(records)
        let atlas = try fixture.makeAtlas([home, old, recent])
        atlas.activate()
        try await eventually { atlas.total == records.count }
        atlas.streets.reference = date(2024, 5, 28)
        let list = CityList()
        await list.findFamiliar(atlas)
        let all = CityProgress.counts(visits: list.visited.map(\.visit), trips: list.trips, since: nil)
        #expect(all == (3, 2))

        atlas.streets.window = .month
        list.arrange(atlas)
        let filtered = CityProgress.counts(visits: list.visited.map(\.visit), trips: list.trips, since: atlas.streets.cutoff)
        #expect(filtered == (2, 1))
        #expect(Set(list.shown(on: nil).flatMap(\.items).map(\.id)) == [home.id, recent.id])
        #expect(Set(atlas.streets.lights?.dots.items.filter { $0.power != nil }.map(\.id) ?? []) == [home.id, recent.id])
        list.showAll(true, atlas)
        #expect(!list.shown(on: nil).flatMap(\.items).contains { $0.city == old })
    }

    @Test func aSuburbIsInTheListOnlyWithViewAllOrWithoutItsCity() async throws {
        let big = try city("Big", lat: 45.5, lon: -73.6, radius: 0.15), suburb = try city("Suburb", lat: 45.5, lon: -73.36, radius: 0.05)
        // As small and nearly as close, but there's country in between.
        let town = try city("Town", lat: 45.5, lon: -73.9, radius: 0.05)
        let records = photos(60, in: big, first: date(2024, 1, 5), every: 7_200) + [suburb, town].flatMap { photos(25, in: $0, first: date(2024, 5, 20)) }
        let fixture = try AtlasFixture(records), atlas = try fixture.makeAtlas([big, suburb, town])
        atlas.activate()
        try await eventually { atlas.total == records.count }
        atlas.streets.reference = date(2024, 6, 1)
        let list = CityList()
        await list.findFamiliar(atlas)
        func shown(on current: City? = nil) -> Set<String> { Set(list.shown(on: current).flatMap(\.items).map(\.id)) }
        #expect(list.visited.count == 3 && list.hasMinor(atlas))
        #expect(shown() == ["Big", "Town"])
        #expect(shown(on: suburb) == ["Big", "Suburb", "Town"])
        list.showAll(true, atlas)
        #expect(shown() == ["Big", "Suburb", "Town"])
        list.showAll(false, atlas)
        // With the city out of the time range, the suburb is all there is.
        atlas.streets.window = .month
        list.arrange(atlas)
        #expect(shown() == ["Suburb", "Town"])
    }

    @Test func datesUseTheCitysMonthAndHomeHasNoDates() throws {
        let west = try city(zone: "America/Los_Angeles")
        let locale = Locale(identifier: "en_US")
        let now = date(2025, 1, 1, 8)
        let first = date(2024, 8, 1, 3)  // Jul 31 in California.
        func item(_ start: Date, _ end: Date, home: Bool = false) -> CityList.Familiar {
            .init(city: west, first: start, last: end, visit: end, isHome: home, trips: [], photos: 20,
                  now: now, locale: locale)
        }
        #expect(item(first, now).years == "Jul 2024 – Now")
        #expect(item(now, now).years == "Now")
        #expect(item(first, first).years == "Jul 2024")
        let past = item(first, date(2025, 1, 1, 7, 59)).years
        #expect(past.contains("Jul") && past.contains("Dec") && !past.contains("Now"))
        #expect(item(first, now, home: true).summary.years == nil)
    }

    @Test func searchMatchesCityNamesIgnoringAccents() throws {
        let named = try city("A", title: "Álamo")
        let other = try city("B", title: "Villa Alamo")
        let fixture = try AtlasFixture()
        let atlas = try fixture.makeAtlas([named, other])
        let list = CityList()
        list.query = "  ala \n"
        #expect(list.cities(atlas) == [named, other])
        atlas.open(named)
        #expect(list.searchRequest(atlas) == .init(text: "ala", city: named.id))
    }

    @Test func cityAliasesWorkForSearchAndMapNames() throws {
        let boston = try city("Boston", title: "Boston")
        let fixture = try AtlasFixture()
        let atlas = try fixture.makeAtlas([boston])
        let list = CityList()
        for text in ["Boston", "Greater Boston", "greater bos"] {
            list.query = text
            #expect(list.cities(atlas) == [boston])
        }
        #expect(boston.isCalled("Greater Boston"))
        #expect(boston.isCalled("boston"))
    }

    @Test func aCityIsFoundByALaterWordOfItsName() async throws {
        let cities = try [("Greater Boston", -120.0), ("Boston Bar", -110), ("New Boston", -100), ("Rio de Janeiro", -90), ("Denver", -80),
                          ("San Francisco Bay Area", -70)].map { try city($0.0, lon: $0.1) }
        let records = photos(20, in: cities[2], first: date(2024, 1))
        let fixture = try AtlasFixture(records)
        let atlas = try fixture.makeAtlas(cities)
        atlas.activate()
        try await eventually { atlas.total == records.count }
        let list = CityList()
        await list.findFamiliar(atlas)
        func found(_ text: String) -> [String] {
            list.query = text
            return list.cities(atlas).map(\.id)
        }
        // Names that start with it, then where you've been, then the rest.
        #expect(found("boston") == ["Boston Bar", "New Boston", "Greater Boston"])
        #expect(found("Bay Area") == ["San Francisco Bay Area"])
        #expect(found("janeiro") == ["Rio de Janeiro"])
        #expect(found("de") == ["Denver"], "Not by a small word in the middle")
        #expect(found("oston").isEmpty)
    }

    /// A search result, as Apple Maps gives a town: a name and a spot, with no address or kind.
    private func result(_ name: String, at city: City) -> MKMapItem {
        let center = city.region.center
        let item = MKMapItem(location: CLLocation(latitude: center.latitude, longitude: center.longitude), address: nil)
        item.name = name
        return item
    }

    @Test func aTownFromAppleMapsThatIsOneOfTheCitiesOpensItsPage() async throws {
        let york = try city("New York City"), other = try city("Other", lon: -100), mission = try city("Mission Viejo", lon: -90)
        let records = photos(20, in: york, first: date(2024, 1)) + photos(20, in: other, first: date(2024, 2))
        let fixture = try AtlasFixture(records)
        let atlas = try fixture.makeAtlas([york, other, mission])
        atlas.activate()
        try await eventually { atlas.total == records.count }
        let list = CityList()
        await list.findFamiliar(atlas)
        list.query = "NYC"
        let town = result("New York", at: york)
        list.results = [town]
        #expect(list.cities(atlas) == [york] && list.places(atlas).isEmpty)
        // A town that isn't one of ours, and a neighborhood, stay places. So does a name of ours from somewhere else.
        list.results = [result("Cambridge", at: york), result("Mission", at: york), result("Other", at: york)]
        #expect(list.cities(atlas).isEmpty && list.places(atlas).count == 3)

        // Picking it opens the city, also from another city's page with a place open beside it.
        atlas.open(other)
        try await eventually { atlas.streets.cityPage?.photos.isEmpty == false }
        atlas.streets.select(around: MKMapPoint(other.region.center), radius: 80)
        #expect(atlas.hasPanel && atlas.sidebarCity == other)
        let before = atlas.target?.id
        list.results = [town]
        list.submit(atlas)
        #expect(atlas.sidebarCity == york && !atlas.hasPanel && atlas.target?.id != before)
        #expect(contains(try #require(atlas.target).region, york.region.center))

        // The same from a place's panel alone.
        atlas.openEarth()
        atlas.streets.select(around: MKMapPoint(other.region.center), radius: 80)
        #expect(atlas.hasPanel && atlas.sidebarCity == nil)
        list.go(town, atlas)
        #expect(atlas.sidebarCity == york && !atlas.hasPanel)
    }
}
