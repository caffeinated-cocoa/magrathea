import Foundation
import MapKit
import Photos
import Testing
@testable import MagratheaAppLogic
@testable import MagratheaKit

@MainActor
struct EarthListsTests {
    private let reference = date(2025, 6, 20)

    private func library() throws -> (AtlasFixture, Atlas, City, [[Photo]]) {
        let town = try city("Home", lon: -115)
        let home = stride(from: date(2019, 4, 1), through: reference, by: 12 * 86_400).enumerated().map {
            photo("home-\($0.offset)", 38, -115, at: $0.element)
        }
        let starts = [date(2025, 6, 12), date(2025, 2, 10), date(2024, 10, 10), date(2023, 10, 10),
                      date(2022, 10, 10), date(2021, 10, 10), date(2019, 10, 10), date(2025, 6, 23)]
        let outings = starts.enumerated().map { outing(starting: $0.element, longitude: -121 - Double($0.offset) * 2) }
        let fixture = try AtlasFixture(home + outings.flatMap { $0 })
        let atlas = try fixture.makeAtlas([town])
        atlas.streets.reference = reference
        return (fixture, atlas, town, outings)
    }

    private func start(_ atlas: Atlas) async throws {
        atlas.activate()
        try await eventually { atlas.loading == nil && !atlas.mapPhotos.isEmpty }
        atlas.streets.reference = reference
    }

    private func refreshTrips(_ atlas: Atlas) async {
        let cities = CityList()
        await cities.findFamiliar(atlas)
        await atlas.prepareTrips(from: cities)
    }

    @Test func countsMatchRowsAndEarthRevealsOnceWithoutWaitingForTheMap() async throws {
        let (fixture, atlas, town, outings) = try library()
        #expect(atlas.earthCounts.trips == nil && atlas.earthCounts.adventures == nil)
        #expect(atlas.overview == .cities && !atlas.hasPanel)
        atlas.adventureMapMovement(true, byHand: true)
        try await start(atlas)
        atlas.open(town)
        let camera = atlas.target?.id
        try await eventually { atlas.adventures.entries != nil }
        let list = CityList()
        await list.findFamiliar(atlas)
        #expect(atlas.earthIsLoading && !atlas.earthHasPhotos && !list.familiar.isEmpty)
        #expect(atlas.earthCounts.trips == nil && atlas.earthCounts.adventures == nil)
        await atlas.prepareTrips(from: list)
        #expect(atlas.earthReady && !atlas.earthIsLoading && atlas.earthHasPhotos)
        #expect(atlas.sidebarCity == town && atlas.target?.id == camera)
        atlas.adventureMapMovement(false, byHand: false)
        atlas.openEarth()
        #expect(atlas.earthCounts.trips == 7 && atlas.earthCounts.adventures == 7)

        for (index, range) in TimeWindow.allCases.enumerated() {
            atlas.streets.window = range
            let trips = atlas.tripYears.flatMap(\.rows), days = atlas.worldwideYears.flatMap(\.rows)
            #expect(trips.count == index + 1 && days.count == index + 1, "\(range)")
            #expect(atlas.earthCounts.trips == trips.count && atlas.earthCounts.adventures == days.count)
            #expect(trips.map(\.trip.start) == outings.prefix(index + 1).compactMap { $0.first?.date })
            #expect(days.map(\.end) == outings.prefix(index + 1).compactMap { $0.last?.date })
        }
        #expect(atlas.tripYears.map(\.year) == [2025, 2024, 2023, 2022, 2021, 2019])
        #expect(atlas.worldwideYears.map(\.id) == ["2025", "2024", "2023", "2022", "2021", "2019"])
        withExtendedLifetime(fixture) {}
    }

    @Test func tripsGetTheirBestPhotosOnceScoresArriveForAnUnchangedLibrary() async throws {
        let (fixture, atlas, _, outings) = try library()
        try await start(atlas)
        let list = CityList()
        func cover() -> Photo? { atlas.searchTripRows.first { $0.trip.start == outings[0][0].date }?.cover }
        await list.findFamiliar(atlas)
        await atlas.prepareTrips(from: list)
        #expect(cover() == outings[0].last)
        let version = atlas.libraryVersion
        fixture.library.scores = [outings[0][0].id: 1]
        atlas.refresh()
        try await eventually { !atlas.scores.isEmpty }
        #expect(atlas.libraryVersion == version)
        await atlas.prepareTrips(from: list)
        #expect(cover() == outings[0][0])
    }

    @Test(arguments: [PHAuthorizationStatus.authorized, .limited, .denied, .restricted, .notDetermined])
    func emptyLibraryAndAccessStatesEndLoading(_ access: PHAuthorizationStatus) async throws {
        let fixture = try AtlasFixture()
        fixture.library.status = access
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.loading == nil }
        if atlas.hasAccess {
            await refreshTrips(atlas)
            try await eventually { atlas.earthReady }
            #expect(atlas.earthCounts.trips == 0 && atlas.earthCounts.adventures == 0)
        }
        #expect(!atlas.earthIsLoading && !atlas.earthHasPhotos)
        withExtendedLifetime(fixture) {}
    }

    @Test func failedReadEndsLoadingAndTheSameLibraryCanRetry() async throws {
        struct ReadError: Error {}
        let fixture = try AtlasFixture([photo("one isolated photo")])
        fixture.library.scanError = ReadError()
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.readFailed }
        #expect(!atlas.earthIsLoading && !atlas.earthHasPhotos)
        fixture.library.scanError = nil
        atlas.refresh()
        try await eventually { atlas.loading == nil && !atlas.mapPhotos.isEmpty }
        await refreshTrips(atlas)
        try await eventually { atlas.earthReady }
        #expect(atlas.earthHasPhotos && !atlas.earthIsLoading, "No city, trip or adventure is needed to end loading")
        #expect(atlas.earthCounts.trips == 0 && atlas.earthCounts.adventures == 0)
    }

    @Test func cancelledAndSupersededCountsCannotRevealEarth() async throws {
        let (fixture, atlas, _, outings) = try library()
        try await start(atlas)
        let list = CityList()
        let counting = Task { await list.findFamiliar(atlas) }
        counting.cancel()
        await counting.value
        #expect(list.countedVersion == nil && !atlas.earthReady)
        await list.findFamiliar(atlas)
        let work = Task { await atlas.prepareTrips(from: list) }
        work.cancel()
        await work.value
        #expect(!atlas.earthReady && atlas.earthCounts.trips == nil)
        let version = atlas.libraryVersion
        atlas.exclude(outings[0][3])
        #expect(atlas.libraryVersion != version)
        await atlas.prepareTrips(from: list)
        #expect(!atlas.earthReady, "The city count belongs to the old library")
        await refreshTrips(atlas)
        try await eventually { atlas.earthReady }
        #expect(atlas.earthCounts.trips == 7 && atlas.earthCounts.adventures == 7)
        withExtendedLifetime(fixture) {}
    }

    @Test func refreshKeepsTheEarthCountsUntilTheNewListsAreReady() async throws {
        let (fixture, atlas, _, outings) = try library()
        try await start(atlas)
        await refreshTrips(atlas)
        try await eventually { atlas.earthReady }
        atlas.adventureMapMovement(true, byHand: true)
        for photo in outings[0] { atlas.exclude(photo) }
        try await eventually { !atlas.mapPhotos.contains(outings[0][0]) }
        let list = CityList()
        await list.findFamiliar(atlas)
        let work = Task { await atlas.prepareTrips(from: list) }
        #expect(!atlas.earthIsLoading && atlas.earthHasPhotos)
        #expect(atlas.earthCounts.trips == 7 && atlas.earthCounts.adventures == 7)
        atlas.adventureMapMovement(false, byHand: false)
        await work.value
        try await eventually { atlas.earthCounts.adventures == 6 }
        #expect(atlas.earthCounts.trips == 6 && !atlas.earthIsLoading)
        withExtendedLifetime(fixture) {}
    }

    @Test func aCityTripUsesLocalPhotosAndBackRestoresItsList() async throws {
        let (fixture, _, home, outings) = try library()
        let town = try city("Away", lon: -123, radius: 0.15)
        let atlas = try fixture.makeAtlas([home, town])
        try await start(atlas)
        await refreshTrips(atlas)
        try await eventually { atlas.earthReady }
        atlas.open(town)
        for span in TimeWindow.allCases {
            atlas.streets.window = span
            let trips = atlas.tripYears(in: town).flatMap(\.rows)
            let days = atlas.adventures(in: town)
            let expected = span == .month ? 0 : 1
            #expect(trips.count == expected && days.count == expected)
        }
        #expect(atlas.tripYears(in: home).isEmpty)
        atlas.showAllTrips(in: town)
        let row = try #require(atlas.tripYears(in: town).first?.rows.first)
        #expect(atlas.cityTrip(row, in: town)?.count == outings[1].count)
        #expect(atlas.cityTrip(row, in: town)?.cover == outings[1].last)
        atlas.chooseTrip(row.id)
        #expect(atlas.openTrip?.row.id == row.id && atlas.sidebarCity == town)
        atlas.closeTrip(returning: true)
        #expect(atlas.panelList == .trips(town) && atlas.openTrip == nil)
        atlas.showAllAdventures(in: town)
        let day = try #require(atlas.adventures(in: town).first)
        atlas.chooseListedAdventure(day.id)
        atlas.backToAllAdventures()
        #expect(atlas.panelList == .city(town) && atlas.sidebarCity == town)
        atlas.closePanel()
        #expect(!atlas.hasPanel && atlas.sidebarCity == town)
        atlas.chooseCityTrip(row.id, in: town)
        #expect(atlas.tripBack == nil && atlas.openTrip != nil)
        #expect(atlas.dismiss() && !atlas.hasPanel && atlas.sidebarCity == town)
    }

    @Test func anAdventureCountOpensTheCityAndItsList() async throws {
        let (fixture, _, home, _) = try library()
        let atlas = try fixture.makeAtlas([home])
        try await start(atlas)
        atlas.openAdventureCount(home)
        #expect(atlas.sidebarCity == home && atlas.panelList == .city(home) && atlas.target != nil)
        atlas.closePanel()
        #expect(atlas.sidebarCity == home && !atlas.hasPanel)
        #expect(atlas.dismiss() && atlas.sidebarCity == nil)
    }

    @Test func tripsNameTheMainStopsInVisitOrderAndLeaveHomeOut() throws {
        let home = try city("Home", lon: -122)
        let metro = try city("Metro", lon: -120, radius: 0.4)
        let small = try city("Small", lon: -120)
        let first = try city("First", lon: -119)
        let third = try city("Third", lon: -118)
        let fourth = try city("Fourth", lon: -117)
        let cities = [home, metro, small, first, third, fourth]
        // Two days in each of three places, an hour at a fourth, and home on the way.
        let longitudes = [-119, -119, -119, -122, -122, -120, -120, -120, -118, -118, -118, -117, -117.0]
        let days = [0, 1, 1.9, 2, 2.1, 3, 4, 5, 6, 7, 8, 8.2, 8.24]
        let photos = zip(longitudes, days).enumerated().map { photo("stop-\($0.offset)", 38, $0.element.0, at: date() + $0.element.1 * 86_400) }
        let interval = DateInterval(start: photos[0].date, end: photos[12].date)
        let scores: [Photo.ID: Float] = [photos[3].id: 100, photos[9].id: 80]
        let years = try TripList.prepare([interval], photos: photos.reversed(), cities: cities, home: [home], scores: scores)
        let row = try #require(years.first?.rows.first)
        #expect(row.title == "First · Small · Third")
        #expect(row.cover == photos[9])
        #expect(!contains(row.region, photos[3].coordinate), "The framing need not reach home")
    }

    @Test func remoteTripsKeepTheirDatesAndHaveNamesWithoutCities() throws {
        let town = try city("Town", radius: 0.01)
        let photos = [photo("near", 38.06, -120), photo("far", 39, -120, at: date(2024, 2, 1))]
        let intervals = photos.map { DateInterval(start: $0.date, end: $0.date) }
        let rows = try TripList.prepare(intervals, photos: photos, cities: [town], home: [], scores: [:]).flatMap(\.rows)
        #expect(rows.map(\.id) == intervals.reversed())
        #expect(rows.allSatisfy { $0.title != nil && !$0.dates.isEmpty })
        #expect(rows[1].title == "California")
        let remote = try TripList.prepare(intervals, photos: photos, cities: [], home: [], scores: [:]).flatMap(\.rows)
        #expect(remote.map(\.title) == rows.map(\.title))
    }

    @Test func tripOverTheDateLineUsesTheLocalYearAndBothLocalDates() throws {
        let samoa = photo("samoa", -13.83, -171.76, at: date(2024, 12, 31, 11, 15))
        let fiji = photo("fiji", -18.14, 178.44, at: date(2024, 12, 31, 11, 30))
        let interval = DateInterval(start: samoa.date, end: fiji.date)
        let years = try TripList.prepare([interval], photos: [samoa, fiji], cities: [], home: [], scores: [:])
        let row = try #require(years.first?.rows.first)
        #expect(years.map(\.year) == [2025])
        #expect(row.dates.contains("2024") && row.dates.contains("2025") && row.dates.range(of: "2024")!.lowerBound < row.dates.range(of: "2025")!.lowerBound)
        #expect(row.places.count == 1 && row.region.span.longitudeDelta < 15)
    }

    @Test func worldwideRowsShowTheSmallestRelevantCityOnlyOnce() throws {
        let town = try city("Town", title: "Town (California)")
        let wide = try city("Metro", radius: 0.3)
        let found = try #require(AdventureBrowse.find(outing(), cities: [town, wide]).first)
        func row(named label: String?) throws -> AdventureBrowse.Row {
            let entry = AdventureBrowse.Entry(day: found.day, cities: found.cities, label: label, isSparseTransfer: false)
            let rows = AdventureBrowse.Snapshot([entry], cities: [wide, town], scores: [found.day.photos[0].id: 1]).years
            return try #require(rows.first?.rows.first)
        }
        #expect(try row(named: "Main Street").area == "Town (California)")
        #expect(try row(named: "Around Town").area == nil)
        #expect(try row(named: "Townsend Road").area == "Town (California)")
        #expect(try row(named: nil).cover == found.day.photos[0])
        let remote = AdventureBrowse.Snapshot([found], cities: [], scores: [:]).years.first?.rows.first
        #expect(remote?.area != nil, "The map supplies the area even without cities")
    }

    @Test func switchingSectionsReframesEarthAndClosesTheDetail() async throws {
        let (fixture, atlas, town, _) = try library()
        try await start(atlas)
        await refreshTrips(atlas)
        try await eventually { atlas.adventures.entries != nil }
        atlas.pickOverview(.trips)
        let trip = try #require(atlas.tripYears.first?.rows.first)
        atlas.chooseTrip(trip.id)
        #expect(atlas.overview == .trips && atlas.openTrip?.row.id == trip.id && atlas.sidebarCity == nil)
        #expect(Set(atlas.photosForMap) == Set(atlas.openTrip?.photos ?? []))
        #expect(atlas.overviewJourneys.isEmpty)
        #expect(atlas.target.map { contains($0.region, trip.cover.coordinate) } == true)
        atlas.pickOverview(.trips)
        #expect(!atlas.hasPanel && !atlas.overviewJourneys.isEmpty)
        atlas.pickOverview(.adventures)
        let older = try #require(atlas.worldwideYears.last?.rows.last?.id)
        atlas.chooseAdventure(older)
        #expect(atlas.overview == .adventures && atlas.adventures.detail?.id == older)
        atlas.streets.window = .month
        atlas.closeAdventure()
        #expect(atlas.overview == .adventures && atlas.adventures.detail == nil)
        #expect(atlas.worldwideYears.flatMap(\.rows).count == 1)
        atlas.chooseAdventure(older)
        #expect(atlas.adventures.detail == nil)
        atlas.pickOverview(.trips)
        #expect(!atlas.hasPanel && atlas.overview == .trips)
        atlas.open(town)
        #expect(!atlas.hasPanel && atlas.sidebarCity == town)
        atlas.showAllAdventures(in: town)
        #expect(atlas.panelList == .city(town))
        atlas.pickOverview(.cities)
        #expect(!atlas.hasPanel && atlas.sidebarCity == nil)
        withExtendedLifetime(fixture) {}
    }

    @Test func previewsLeaveTheCameraAloneAndDropWhenBrowsingEnds() async throws {
        let (fixture, atlas, _, _) = try library()
        try await start(atlas)
        await refreshTrips(atlas)
        try await eventually { atlas.earthReady }
        atlas.pickOverview(.trips)
        let opening = atlas.target?.id
        let rows = atlas.tripYears.flatMap(\.rows)
        let first = try #require(rows.first), next = try #require(rows.dropFirst().first)
        atlas.previewOverview(.trip(first.id), active: true)
        #expect(atlas.preview == .trip(first.id) && atlas.target?.id == opening)
        atlas.previewOverview(.trip(next.id), active: true)
        atlas.previewOverview(.trip(first.id), active: false)
        #expect(atlas.preview == .trip(next.id))
        #expect(atlas.target?.id == opening)

        // Scrolling, resigning focus, and leaving the view all use this same cancellation.
        atlas.clearOverviewPreview()
        #expect(atlas.preview == nil)
        atlas.previewOverview(.trip(first.id), active: true)
        atlas.previewOverview(.trip(first.id), active: false)
        #expect(atlas.preview == nil && atlas.target?.id == opening)
        atlas.previewOverview(.trip(first.id), active: true)
        atlas.chooseTrip(first.id)
        #expect(atlas.preview == nil && atlas.target?.id != opening)
        atlas.previewOverview(.trip(next.id), active: true)
        atlas.closeTrip()
        #expect(!atlas.hasPanel && atlas.preview == nil)
        withExtendedLifetime(fixture) {}
    }

    @Test func tripsListedFromTheMapComeBackFromOneOfThemAndCloseWithTheirRangeOrTab() async throws {
        let (fixture, atlas, _, _) = try library()
        try await start(atlas)
        await refreshTrips(atlas)
        try await eventually { atlas.earthReady }
        atlas.pickOverview(.trips)
        let rows = atlas.tripYears.flatMap(\.rows)
        let picked = [rows[1].id, rows[3].id], list = Atlas.BrowseList.picked(title: "Somewhere", trips: picked)
        let camera = atlas.target?.id
        func lit() -> Set<DateInterval>? {
            if case .trips(_, let lit) = atlas.earthMap { lit } else { nil }
        }
        atlas.showTrips(picked, titled: "Somewhere")
        #expect(atlas.panelList == list && atlas.target?.id == camera, "The map stays where it is")
        #expect(atlas.tripYears(among: picked).flatMap(\.rows).map(\.id) == picked)
        #expect(lit() == Set(picked) && atlas.overviewFocus?.isEmpty == false)
        atlas.previewOverview(.trip(picked[1]), active: true)
        #expect(lit() == [picked[1]])
        atlas.previewOverview(.trip(picked[1]), active: false)
        #expect(lit() == Set(picked))

        atlas.chooseTrip(picked[0])
        #expect(atlas.openTrip?.row.id == picked[0] && atlas.tripBack == list && atlas.panelList == list)
        atlas.closeTrip(returning: true)
        #expect(atlas.openTrip == nil && atlas.panelList == list && lit() == Set(picked))
        atlas.chooseTrip(picked[1])
        #expect(atlas.dismiss() && atlas.openTrip == nil && atlas.panelList == list, "Escape goes back to the list")
        #expect(atlas.dismiss() && !atlas.hasPanel && lit() == [], "And then to Trips")

        // A row in the sidebar for a trip that isn't listed has no list to go back to.
        atlas.showTrips(picked, titled: "Somewhere")
        atlas.chooseTrip(rows[0].id)
        #expect(atlas.openTrip?.row.id == rows[0].id && atlas.tripBack == nil)
        atlas.closeTrip()

        atlas.showTrips(picked, titled: "Somewhere")
        atlas.streets.window = .year
        atlas.updateOverviewRange()
        #expect(atlas.panelList == list && atlas.tripYears(among: picked).flatMap(\.rows).map(\.id) == [picked[0]])
        atlas.streets.window = .month
        atlas.updateOverviewRange()
        #expect(!atlas.hasPanel, "None of them are in range")
        atlas.streets.window = .lifetime

        for tab in [Atlas.Overview.cities, .adventures] {
            atlas.pickOverview(.trips)
            atlas.showTrips(picked, titled: "Somewhere")
            atlas.pickOverview(tab)
            #expect(!atlas.hasPanel)
        }
        withExtendedLifetime(fixture) {}
    }

    @Test func aTripWithTwoStopsFiltersPhotosAndOnlyMatchesStreetsForItsOpenPlace() async throws {
        let (fixture, _, home, outings) = try library()
        let file = fixture.folder.appending(path: "made-up.streets")
        try pack([street(0, from: -121, to: -120.95)]).write(to: file)
        let first = try city("First", lon: -121, radius: 0.15, file: file)
        let second = try city("Second", lon: -101, radius: 0.15)
        let more = outing(starting: date(2025, 6, 15), longitude: -101)
        fixture.library.photos += more
        let atlas = try fixture.makeAtlas([home, first, second])
        try await start(atlas)
        await refreshTrips(atlas)
        try await eventually { atlas.earthReady }
        atlas.pickOverview(.trips)
        let route = try #require(atlas.overviewJourneys.first)
        #expect(route.places.map(\.name) == ["First", "Second"])
        atlas.chooseTrip(route.id)
        let both = try #require(atlas.target?.region)
        #expect([first, second].allSatisfy { contains(both, $0.region.center) }, "All the places it was to")
        #expect(atlas.openTrip?.groups.map(\.name) == ["First", "Second"])
        #expect(atlas.tripPlace == nil && atlas.tripPlaceFrame == nil)
        #expect(Set(atlas.photosForMap) == Set(outings[0] + more))
        let surrounding = try city("Surrounding", lon: -121, radius: 0.4)
        #expect(atlas.openTrip?.place(in: surrounding) == 0)
        #expect(atlas.tripPage == nil && !atlas.hasPanel, "A journey is only on the map")
        atlas.showTripPlace(0)
        #expect(atlas.tripPlaceFrame != nil && Set(atlas.photosForMap) == Set(outings[0]))
        #expect(atlas.tripPage?.place == 0 && atlas.tripPage?.album.title == "First" && atlas.hasPanel, "A place on it has the city pane")
        #expect(atlas.tripPage?.isMeasured == true && atlas.tripPage?.isLoadingStreets == true)
        try await eventually { atlas.tripPage?.album.isOrdered == true && atlas.tripPage?.coverage != nil }
        #expect(Set(atlas.tripPage?.album.photos ?? []) == Set(outings[0]) && atlas.tripPage?.isLoadingStreets == false)
        #expect(atlas.tripPage?.stops.isEmpty == true)
        try await eventually { atlas.tripStreets?.atmosphere.city == first }
        #expect(atlas.streets.history == nil, "Trip streets don't enter the city's saved history")
        // One of its adventures opens over it, and Escape comes back to it.
        let day = try #require(atlas.adventures(among: outings[0]).first)
        atlas.chooseTripAdventure(day.id)
        #expect(atlas.adventures.day == day.id && atlas.openTrip == nil && atlas.tripPage?.place == 0 && atlas.hasPanel)
        #expect(atlas.dismiss() && atlas.adventures.day == nil && atlas.tripPlace == 0 && atlas.tripStreets != nil && atlas.hasPanel)
        // Closing it closes the trip.
        atlas.chooseTripAdventure(day.id)
        atlas.closeAdventure()
        #expect(atlas.adventures.day == nil && atlas.openTrip == nil && atlas.tripPage == nil && !atlas.hasPanel)
        // The pane closes to the journey, by hand too, which leaves the map where it is.
        atlas.chooseTrip(route.id)
        atlas.showTripPlace(0)
        #expect(atlas.dismiss() && atlas.tripStreets == nil && atlas.tripPlace == nil && atlas.tripPage == nil && atlas.openTrip != nil && !atlas.hasPanel)
        atlas.showTripPlace(0)
        let near = atlas.target?.id
        atlas.pulledBack()
        #expect(atlas.tripPlace == nil && atlas.tripPage == nil && atlas.openTrip != nil && atlas.target?.id == near)
        atlas.showTripPlace(1)
        #expect(atlas.tripPage?.isMeasured == false && atlas.tripPage?.isLoadingStreets == false, "No streets to measure")
        #expect(atlas.tripStreets == nil && Set(atlas.photosForMap) == Set(more))
        let whole = second.region(for: atlas.mapPhotos), frame = try #require(atlas.target?.region)
        #expect(frame.center.latitude == whole.center.latitude && frame.span.longitudeDelta == whole.span.longitudeDelta, "The city, as when it's opened from the list")
        try await eventually { atlas.tripLights?.remote?.dots.items.isEmpty == false }
        atlas.arrive(at: second.region.center)
        #expect(atlas.sidebarCity == nil && atlas.openTrip != nil)
        // Zoomed in by hand from the whole trip, the place under the pointer opens without moving the map.
        atlas.showWholeTrip()
        let camera = atlas.target?.id
        #expect(atlas.tripPlace == nil)
        atlas.moved(to: Bounds(south: 37.5, north: 38.5, west: -105, east: -95), share: 1)
        atlas.arrive(at: .init(latitude: 38, longitude: -101))
        #expect(atlas.tripPlace == nil, "Not from states away")
        atlas.moved(to: Bounds(south: 37.95, north: 38.05, west: -101.05, east: -100.95), share: 1)
        atlas.arrive(at: .init(latitude: 38, longitude: -101))
        #expect(atlas.tripPlace == 1 && atlas.target?.id == camera && Set(atlas.photosForMap) == Set(more))
        atlas.moved(to: Bounds(south: 37.95, north: 38.05, west: -121.05, east: -120.95), share: 1)
        atlas.arrive(at: .init(latitude: 38, longitude: -121))
        #expect(atlas.tripPlace == 0 && atlas.canShowWholeTrip)
        // A click on its lights goes in to those photos only.
        let click = MKMapPoint(outings[0][0].coordinate), area = try #require(atlas.tripArea(around: click, radius: 500))
        #expect(area.contains(click) && area.width * MKMetersPerMapPointAtLatitude(38) < 1_500)
        #expect(atlas.tripArea(around: MKMapPoint(.init(latitude: 38, longitude: -115)), radius: 500) == nil, "Nothing from another time")
        atlas.chooseTrip(route.id)
        #expect(!atlas.hasPanel && atlas.overviewJourneys.first?.id == route.id)
    }

    @Test func overviewRoutesTakeTheShortLegAcrossTheDateLine() {
        func point(_ longitude: Double) -> MKMapPoint { MKMapPoint(.init(latitude: 40, longitude: longitude)) }
        let id = DateInterval(start: date(), duration: 0)
        let path = TripJourney(id: id, home: point(177), places: [("First", point(-179)), ("Second", point(179))])
        let legs = zip(path.points, path.points.dropFirst()).map { ($1.x - $0.x) / MKMapSize.world.width * 360 }
        #expect(legs.count == 2 && abs(legs[0] - 4) < 0.001 && abs(legs[1] + 2) < 0.001)
    }

    @Test func adventureOverviewReflectsTheTimeRangeAndHighlightsTheCity() async throws {
        let (fixture, _, home, _) = try library()
        let first = try city("First", lon: -121, radius: 0.15)
        let second = try city("Second", lon: -123, radius: 0.15)
        let atlas = try fixture.makeAtlas([home, first, second])
        try await start(atlas)
        await refreshTrips(atlas)
        try await eventually { atlas.earthReady }
        atlas.pickOverview(.adventures)
        let camera = atlas.target?.id
        let day = try #require(atlas.adventures(in: second).first)
        atlas.previewOverview(.adventure(day.id), active: true)
        if case .adventures(let counts, let highlighted) = atlas.earthMap {
            #expect(counts.map(\.entries) == [1, 1] && highlighted == second.id)
        } else { Issue.record("Expected adventure counts") }
        #expect(atlas.target?.id == camera)
        atlas.streets.window = .month
        atlas.updateOverviewRange()
        atlas.pickOverview(.adventures)
        if case .adventures(let counts, let highlighted) = atlas.earthMap {
            #expect(counts.map(\.city.id) == [first.id] && highlighted == nil)
        } else { Issue.record("Expected the remaining city") }
        // However far apart they are, all three show the same part of the map in every time range.
        for window in [TimeWindow.month, .lifetime] {
            atlas.streets.window = window
            atlas.updateOverviewRange()
            atlas.pickOverview(.cities)
            let region = try #require(atlas.target?.region), id = atlas.target?.id
            #expect(atlas.earthMap == nil)
            for tab in [Atlas.Overview.trips, .adventures, .cities] {
                atlas.pickOverview(tab)
                let next = try #require(atlas.target?.region)
                #expect(atlas.target?.id == id && next.center.latitude == region.center.latitude && next.center.longitude == region.center.longitude)
                #expect(next.span.longitudeDelta == region.span.longitudeDelta)
            }
        }
    }

    @Test func closeAndEscapeDismissEachPanelButEscapeDismissesTheViewerFirst() async throws {
        let (fixture, atlas, town, outings) = try library()
        try await start(atlas)
        await refreshTrips(atlas)
        try await eventually { atlas.adventures.entries != nil }
        let id = try #require(atlas.worldwideYears.first?.rows.first?.id)
        let photos = outings[0]
        let actions: [() -> Void] = [
            { atlas.showAllTrips(in: town) },
            {
                atlas.pickOverview(.adventures)
                atlas.chooseAdventure(id)
            },
            { atlas.showAllAdventures(in: town) },
            { atlas.streets.select(photos, titled: "Place", sections: nil) },
            { atlas.chooseAdventure(id) },
            {
                atlas.streets.select(photos, titled: "Place", sections: nil)
                if let spot = atlas.streets.vicinity { atlas.chooseAdventure(id, from: spot) }
            }
        ]
        for show in actions {
            show()
            #expect(atlas.hasPanel)
            atlas.closePanel()
            #expect(!atlas.hasPanel && !atlas.dismiss())
            show()
            atlas.view(photos[0], among: photos)
            #expect(atlas.dismiss() && atlas.viewing == nil && atlas.hasPanel)
            #expect(atlas.dismiss() && !atlas.hasPanel && !atlas.dismiss())
        }
        atlas.pickOverview(.adventures)
        let result = Search.Match(id: "date", title: "Date", detail: "", symbol: "calendar", color: .orange, action: .photos(photos))
        Search.open(result, in: atlas)
        #expect(!atlas.hasPanel && atlas.viewing?.photo == photos[0])
        atlas.pickOverview(.trips)
        #expect(atlas.viewing == nil && atlas.overview == .trips)
        atlas.streets.select(photos, titled: "Picked Place", sections: nil)
        atlas.clearBrowse()
        #expect(atlas.panelList == nil && atlas.streets.vicinity?.title == "Picked Place")
        atlas.pickOverview(.trips)
        Search.show("Found Place", photos, in: atlas)
        #expect(atlas.panelList == nil && atlas.streets.vicinity?.title == "Found Place")
        withExtendedLifetime(fixture) {}
    }

    @Test func hidingACoverAndDeletingSelectedRowsKeepTheListsOpen() async throws {
        let (fixture, atlas, _, outings) = try library()
        fixture.library.scores[outings[0][3].id] = 10
        try await start(atlas)
        await refreshTrips(atlas)
        try await eventually { atlas.adventures.entries != nil }
        atlas.pickOverview(.trips)
        let trip = try #require(atlas.tripYears.first?.rows.first)
        #expect(trip.cover == outings[0][3])
        atlas.chooseTrip(trip.id)
        atlas.exclude(trip.cover)
        await refreshTrips(atlas)
        #expect(atlas.tripYears.first?.rows.first?.cover != trip.cover)
        #expect(atlas.openTrip?.row.id == trip.id)
        let removed = Set(outings[0].map(\.id))
        fixture.library.photos.removeAll { removed.contains($0.id) }
        atlas.refresh()
        try await eventually { atlas.loading == nil }
        atlas.streets.reference = reference
        await refreshTrips(atlas)
        try await eventually { atlas.earthCounts.adventures == 6 }
        #expect(atlas.earthCounts.trips == 6 && atlas.overview == .trips && !atlas.hasPanel)

        atlas.pickOverview(.adventures)
        let day = try #require(atlas.worldwideYears.first?.rows.first)
        atlas.chooseAdventure(day.id)
        atlas.exclude(try #require(day.cover))
        #expect(atlas.worldwideYears.first?.rows.first?.cover != day.cover)
        let gone = Set(outings[1].map(\.id))
        fixture.library.photos.removeAll { gone.contains($0.id) }
        atlas.refresh()
        try await eventually { atlas.loading == nil }
        atlas.streets.reference = reference
        try await eventually { atlas.earthCounts.adventures == 5 }
        #expect(atlas.adventures.detail == nil && atlas.overview == .adventures && !atlas.hasPanel)
    }

    @Test func preparesLargeListsWithoutRevisitingTheLibraryForEachRow() throws {
        let town = try city()
        let first = date(2000)
        let photos = (0..<85_000).map { photo("shot-\($0)", at: first + Double($0) * 60) }
        let intervals = (0..<300).map { i in
            DateInterval(start: photos[i * 280].date, end: photos[(i + 1) * 280 - 1].date)
        }
        let days = (0..<600).reversed().map { i in
            let group = Array(photos[(i * 140)..<((i + 1) * 140)])
            let day = Adventure(id: "\(i)", day: group[0].date, timeZone: utc, photos: group,
                                moments: 5, stops: [group[0]], walked: 1000)
            return AdventureBrowse.Entry(day: day, cities: [town.id], label: "Main Street", isSparseTransfer: false)
        }
        let clock = ContinuousClock()
        let elapsed = try clock.measure {
            let trips = try TripList.prepare(intervals, photos: photos, cities: [town], home: [], scores: [:])
            let adventures = AdventureBrowse.Snapshot(days, cities: [town], scores: [:])
            #expect(trips.flatMap(\.rows).count == 300 && adventures.years.flatMap(\.rows).count == 600)
        }
        #expect(elapsed < .seconds(5), "Preparing both lists in a debug build took \(elapsed)")
    }
}
