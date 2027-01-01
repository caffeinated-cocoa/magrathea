import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

func outing(_ count: Int = 12, starting: Date = date(), longitude: Double = -120) -> [Photo] {
    (0..<count).map { i in
        photo("outing-\(longitude)-\(i)", 38, longitude + Double(i / 2) * 0.007 + Double(i % 2) * 0.0002,
              at: starting.addingTimeInterval(Double(i) * 650))
    }
}

@MainActor
struct AdventureBrowseTests {
    @Test func dateSectionUsesLocalMidnightAndDaylightSaving() throws {
        let town = try city(zone: "America/Los_Angeles")
        let zone = town.calendar.timeZone
        let start = date(2024, 3, 9, 21, zone: zone)
        let entries = try AdventureBrowse.find(outing(starting: start), cities: [town])
        let day = try #require(entries.first?.day)
        #expect(AdventureDate.title(day, reference: date(2024, 3, 9, 23, zone: zone)) == "Today")
        #expect(AdventureDate.title(day, reference: date(2024, 3, 10, 0, zone: zone)) == "Yesterday")
        #expect(AdventureDate.title(day, reference: date(2024, 3, 11, 0, zone: zone)) == "Last Saturday")
    }

    @Test func groupsAcrossYearBoundaryWithoutDuplicates() throws {
        let starts = [date(2025, 1, 3), date(2024, 12, 31), date(2024, 12, 22), date(2024, 11, 30), date(2024, 8, 9)]
        let entries = try starts.flatMap { try AdventureBrowse.find(outing(starting: $0), cities: []) }
        let groups = AdventureDate.groups(entries, reference: date(2025, 1, 4))
        #expect(groups.map(\.title) == ["Past Week", "Past Month", "2024"])
        #expect(groups.map { $0.entries.count } == [2, 1, 2])
    }

    @Test func listsEveryDayWhereverTheMapIsAndKnowsTheirCities() async throws {
        let wide = try city("Metro", radius: 0.3)
        let small = try city("Town", zone: "America/Los_Angeles")
        let fixture = try AtlasFixture(outing() + outing(starting: date(2024, 1, 3), longitude: -122))
        let atlas = try fixture.makeAtlas([wide, small])
        atlas.activate()
        try await eventually { atlas.adventures.entries?.count == 2 }
        atlas.open(small)
        #expect(atlas.adventureList?.count == 2)
        let entry = try #require(atlas.adventureList?.first { $0.cities.contains(small.id) })
        #expect(entry.cities == [wide.id, small.id])
        #expect(entry.label == "Town")
        #expect(entry.day.timeZone == PhotoZones.zone(at: entry.day.photos[0].coordinate))
    }

    @Test func adventuresLeaveTheSameCityPageOpen() async throws {
        let town = try city()
        let fixture = try AtlasFixture(outing() + outing(starting: date(2024, 2, 3), longitude: -122))
        let atlas = try fixture.makeAtlas([town])
        atlas.activate()
        try await eventually { atlas.adventures.entries?.count == 2 }
        atlas.moved(to: .world, share: 1)
        #expect(atlas.sidebarCity == nil)
        atlas.open(town)
        let page = try #require(atlas.streets.cityPage?.id)
        #expect(atlas.sidebarCity == town && !atlas.hasPanel)

        // The page stays where it was, wherever a day takes the map.
        let ids = try #require(atlas.adventureList?.map(\.id))
        for id in ids {
            atlas.chooseAdventure(id)
            #expect(atlas.hasPanel && atlas.streets.cityPage?.id == page)
        }
        atlas.moved(to: .world, share: 1)
        #expect(atlas.sidebarCity == town && atlas.streets.city == nil)
        atlas.closeAdventure()
        #expect(!atlas.hasPanel && atlas.streets.cityPage?.id == page)

        // Going to a city closes the day, from its dot on the map or from search.
        atlas.chooseAdventure(ids[0])
        atlas.open(town)
        #expect(!atlas.hasPanel && atlas.sidebarCity == town)
        atlas.chooseAdventure(ids[0])
        let list = CityList()
        list.query = town.title
        list.submit(atlas)
        #expect(!atlas.hasPanel && atlas.sidebarCity == town)
    }

    @Test func aCityListsTheDaysThatStoppedThere() async throws {
        let town = try city("Town", radius: 0.1)
        let there = (1...3).map { outing(starting: date(2024, $0, 3)) }
        let fixture = try AtlasFixture(there.flatMap { $0 } + outing(starting: date(2024, 6, 3), longitude: -122))
        let atlas = try fixture.makeAtlas([town])
        #expect(!atlas.adventures.isFinding)
        atlas.activate()
        try await eventually { !atlas.mapPhotos.isEmpty && atlas.adventures.entries != nil }
        #expect(!atlas.adventures.isFinding)
        atlas.open(town)
        let days = atlas.adventures(in: town)
        #expect(!days.isEmpty && days.allSatisfy { $0.cities.contains(town.id) })
        #expect(days.map(\.id) == days.map(\.id).sorted(by: >))
        #expect(atlas.adventureList!.count > days.count)
    }

    @Test func onlyTheThreeLatestSupportedDaysAreFeaturedAndBackReturnsToAll() async throws {
        let town = try city()
        let fixture = try AtlasFixture(outing())
        let atlas = try fixture.makeAtlas([town])
        let dates = (1...5).reversed().map { outing(starting: date(2024, $0, 3)) }
        let entries = try dates.enumerated().map { index, photos in
            let day = try #require(Adventures.find(in: photos).first)
            return AdventureBrowse.Entry(day: day, cities: [town.id], label: nil, isSparseTransfer: index == 0)
        }
        atlas.adventures.snapshot = .init(entries, cities: [town], scores: [:])
        atlas.open(town)
        let featured = Atlas.recentAdventures(atlas.adventures(in: town))
        #expect(featured.map(\.id) == Array(entries[1...3]).map(\.id))
        atlas.showAllAdventures(in: town)
        #expect(atlas.adventures(in: town).count == 5 && atlas.panelList == .city(town) && atlas.hasPanel)
        atlas.chooseListedAdventure(entries[0].id)
        #expect(atlas.adventures.day == entries[0].id && atlas.panelList == .city(town))
        atlas.backToAllAdventures()
        #expect(atlas.adventures.day == nil && atlas.panelList == .city(town) && atlas.hasPanel)
        atlas.chooseListedAdventure(entries[0].id)
        atlas.closeAdventure()
        #expect(!atlas.hasPanel && atlas.sidebarCity == town)
        atlas.showAllAdventures(in: town)
        atlas.chooseListedAdventure(entries[0].id)
        #expect(atlas.dismiss() && !atlas.hasPanel && atlas.sidebarCity == town)
        atlas.openEarth()
        #expect(!atlas.hasPanel && atlas.sidebarCity == nil)
    }

    @Test func aPlaceListsItsDaysAndBackReturnsToIt() async throws {
        // Days out in different places, so that none of them is an everyday one. A place's photos are whatever it's given.
        let outings = (1...4).map { outing(starting: date(2024, $0, 3), longitude: -120 + Double($0) * 2) }
        let away = outing(starting: date(2024, 6, 3), longitude: -122)
        let still = photo("still", 10, 10, at: date(2023, 1, 1))
        let fixture = try AtlasFixture(outings.flatMap { $0 } + away + [still])
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.adventures.entries?.count == 5 }
        func spot(_ photos: [Photo]) -> Vicinity {
            Vicinity(of: photos, around: MKMapPoint(photos[0].coordinate), radius: 80, history: nil, scores: [:])
        }
        #expect(atlas.adventures(at: spot([still])).isEmpty)
        #expect(atlas.adventures(at: spot([away[0], still])).map(\.id) == ["2024-06-03"])
        #expect(atlas.adventures(at: spot([outings[0][0], away[0], outings[2][3]])).map(\.id) == ["2024-06-03", "2024-03-03", "2024-01-03"])
        let place = spot(outings.map { $0[0] })
        #expect(atlas.adventures(at: place).map(\.id) == ["2024-04-03", "2024-03-03", "2024-02-03", "2024-01-03"])

        // The slider limits them as it does the list.
        atlas.streets.reference = date(2024, 6, 10)
        atlas.streets.window = .month
        #expect(atlas.adventures(at: place).isEmpty)
        #expect(atlas.adventures(at: spot([away[0]])).count == 1)
        atlas.streets.window = .lifetime

        atlas.streets.restore(place, named: "Somewhere")
        atlas.chooseAdventure("2024-02-03", from: place, scroll: 120, expanded: true)
        #expect(atlas.streets.vicinity == nil && atlas.adventureBack != nil)
        atlas.backToPlace()
        #expect(atlas.adventures.day == nil)
        #expect(atlas.streets.vicinity?.id == place.id && atlas.streets.place == "Somewhere")
        #expect(atlas.adventures.returning?.scroll == 120 && atlas.adventures.returning?.expanded == true)

        // Close and Esc leave the place too, and a day that wasn't picked in one has no way back.
        atlas.chooseAdventure("2024-02-03", from: place)
        #expect(atlas.dismiss())
        #expect(atlas.adventureBack == nil)
        atlas.chooseAdventure("2024-02-03", from: place)
        atlas.chooseAdventure("2024-03-03")
        #expect(atlas.adventureBack == nil)

        // A day that goes away leaves the place's list too.
        atlas.closeAdventure()
        for photo in outings[3].prefix(8) { atlas.exclude(photo) }
        try await eventually { atlas.adventures.entries?.count == 4 }
        #expect(atlas.adventures(at: place).map(\.id) == ["2024-03-03", "2024-02-03", "2024-01-03"])
        atlas.chooseAdventure("2024-04-03", from: place)
        #expect(atlas.adventures.day == nil && atlas.adventureBack == nil)
    }

    @Test func arrivalsKeepDayAndViewerAndHideBelowMinimum() async throws {
        let photos = outing()
        let fixture = try AtlasFixture(Array(photos[4..<8]))
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.adventures.entries?.isEmpty == true }
        fixture.library.photos = Array(photos[1...]).filter { $0 != photos[5] }
        atlas.refresh()
        try await eventually { atlas.adventures.entries?.count == 1 }
        let day = try #require(atlas.adventureList?.first)
        atlas.chooseAdventure(day.id)
        try await eventually { atlas.adventures.route != nil }
        let firstRoute = atlas.adventures.route?.id
        let target = atlas.target?.id
        atlas.viewAdventurePhoto(photos[4])
        let viewer = atlas.viewing?.session
        fixture.library.photos.append(photos[0])
        fixture.library.scores[photos[0].id] = 10
        atlas.refresh()
        try await eventually {
            atlas.adventures.route?.id != firstRoute && atlas.adventures.detail?.day.photos.first == photos[0]
        }
        #expect(atlas.best(atlas.adventures.detail?.day.photos ?? []) == photos[0])
        let nextRoute = atlas.adventures.route?.id
        fixture.library.photos = photos
        atlas.refresh()
        try await eventually { atlas.adventures.detail?.day.photos == photos && atlas.adventures.route?.id != nextRoute }
        #expect(atlas.adventures.day == day.id)
        #expect(atlas.target?.id == target)
        #expect(atlas.viewing?.session == viewer)
        #expect(atlas.viewing?.photo == photos[4])
        #expect(atlas.viewing?.photos == photos)
        for photo in photos.prefix(8) { atlas.exclude(photo) }
        try await eventually { atlas.adventures.entries?.isEmpty == true }
        #expect(atlas.adventures.day == nil)
        atlas.restore()
        try await eventually { atlas.adventures.entries?.count == 1 }
    }

    @Test func aRedrawThatWasCutShortIsFinishedByTheNextArrival() async throws {
        let fixture = try AtlasFixture(outing())
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.adventures.entries?.count == 1 }
        atlas.chooseAdventure(try #require(atlas.adventureList?.first?.id))
        try await eventually { atlas.adventures.route != nil }
        // As if the day had grown and its new line was never finished.
        let route = try #require(atlas.adventures.route)
        atlas.adventures.prepared = (try #require(atlas.adventures.day), route, Array(outing().dropLast()), atlas.adventures.opening)
        fixture.library.photos.append(photo("elsewhere", 10, 10, at: date(2020, 1, 1)))
        atlas.refresh()
        try await eventually { atlas.adventures.prepared?.photos == outing() }
    }

    @Test func theSidebarHoldsWhileADayIsOpenAndUntilTheNextArrival() async throws {
        let town = try city()
        let fixture = try AtlasFixture(outing())
        let atlas = try fixture.makeAtlas([town])
        atlas.activate()
        try await eventually { atlas.adventures.entries?.count == 1 }
        atlas.open(town)
        let id = try #require(atlas.adventureList?.first?.id)
        atlas.chooseAdventure(id)
        atlas.moved(to: .world, share: 1)
        #expect(atlas.streets.city == nil)
        #expect(atlas.sidebarCity == town)
        #expect(atlas.dismiss())
        #expect(!atlas.hasPanel)
        #expect(atlas.sidebarCity == town)
        let late = Bounds(south: 30, north: 45, west: -140, east: -100)
        atlas.moved(to: late, share: 1)
        #expect(atlas.sidebarCity == town)
        atlas.adventureMapMovement(true, byHand: true)
        #expect(atlas.sidebarCity == town)
        atlas.arrive(at: town.region.center)
        #expect(atlas.sidebarCity == nil)

        // Even after a hand gesture with the day open, closing it leaves the city in place.
        atlas.open(town)
        atlas.chooseAdventure(id)
        atlas.adventureMapMovement(true, byHand: true)
        atlas.moved(to: .world, share: 1)
        atlas.arrive(at: town.region.center)
        #expect(atlas.sidebarCity == town)
        atlas.closeAdventure()
        #expect(atlas.sidebarCity == town)

        // Going somewhere else closes the day.
        atlas.chooseAdventure(id)
        atlas.open(town)
        #expect(atlas.adventures.day == nil && atlas.sidebarCity == town)
    }

    @Test func pickingAnotherDayKeepsTheLastOneOnTheMapUntilItIsReady() async throws {
        let first = outing()
        let second = outing(starting: date(2024, 2, 3), longitude: -122)
        let fixture = try AtlasFixture(first + second)
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.adventures.entries?.count == 2 }
        let ids = try #require(atlas.adventureList?.map(\.id))
        atlas.chooseAdventure(ids[0])
        try await eventually { atlas.adventures.route != nil }
        let route = atlas.adventures.route?.id
        atlas.chooseAdventure(ids[1])
        #expect(atlas.adventures.detail?.id == ids[1])
        #expect(atlas.adventures.route?.id == route)
        #expect(Set(atlas.photosForMap) == Set(second))
        try await eventually { atlas.adventures.prepared?.day == ids[1] }
        #expect(Set(atlas.photosForMap) == Set(first))
    }

    @Test func onlyTheSelectedDaysVisiblePhotosFeedTheMap() async throws {
        let first = outing()
        let second = outing(starting: date(2024, 2, 3), longitude: -122)
        let fixture = try AtlasFixture(first + second)
        fixture.library.scores[first[0].id] = 10
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.adventures.entries?.count == 2 }
        let ids = try #require(atlas.adventureList?.map(\.id))
        atlas.chooseAdventure(ids[0])
        try await eventually { Set(atlas.photosForMap) == Set(second) }
        atlas.chooseAdventure(ids[1])
        try await eventually { Set(atlas.photosForMap) == Set(first) }
        #expect(atlas.photosForMap.first == first[0])
        atlas.viewAdventurePhoto(first[0])
        atlas.exclude(first[0])
        #expect(!atlas.photosForMap.contains(first[0]))
        #expect(atlas.viewing?.photo != first[0])
        try await eventually { atlas.photosForMap.count == first.count - 1 }
        atlas.closeAdventure()
        #expect(atlas.photosForMap == atlas.mapPhotos)
    }

    @Test func aStrongerArrivalCanReplaceTheOpenDayInTheListWithoutClosingIt() async throws {
        let sparse = (0..<10).flatMap { day in
            (0..<10).map { shot in
                let meters = Double(day * 100_000 + shot * 120)
                return photo("sparse-\(day)-\(shot)", 0, meters / 111_195,
                             at: date(2024, 1, day + 1).addingTimeInterval(Double(shot * 600)))
            }
        }
        let stronger = outing(starting: date(2024, 1, 21))
        let revised = try Adventures.find(in: sparse + stronger).map(\.id)
        let fixture = try AtlasFixture(sparse)
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.adventures.entries?.count == 10 }
        let removed = try #require(atlas.adventureList?.first { !revised.contains($0.id) })
        atlas.chooseAdventure(removed.id)
        try await eventually { atlas.adventures.route != nil }
        let target = atlas.target?.id
        let route = atlas.adventures.route?.id
        atlas.viewAdventurePhoto(removed.day.photos[0])
        let viewer = atlas.viewing?.session
        fixture.library.photos += stronger
        atlas.refresh()
        try await eventually { atlas.adventureList?.map(\.id) == revised }
        #expect(atlas.adventures.detail?.id == removed.id)
        #expect(atlas.adventures.route?.id == route)
        #expect(atlas.target?.id == target)
        #expect(atlas.viewing?.session == viewer)
        #expect(atlas.viewing?.photo == removed.day.photos[0])
        atlas.closeViewer()
        atlas.closeAdventure()
        #expect(atlas.adventureList?.map(\.id) == revised)
    }

    @Test func aCityWithFiftyPhotosKeepsItsDaysBeforeFilteringByTime() async throws {
        let town = try city(lat: 0, lon: 0, radius: 0.5)
        func trip(_ prefix: String, on start: Date, from meters: Int, count: Int, step: Int) -> [Photo] {
            (0..<count).map { shot in
                photo("\(prefix)-\(shot)", 0, Double(meters + shot * step) / 111_195,
                      at: start.addingTimeInterval(Double(shot * 600)))
            }
        }
        // The library can already reach ten without these two slower days.
        let elsewhere = (0..<10).flatMap { i in
            trip("strict-\(i)", on: date(2024, 1, i + 1), from: (i + 1) * 100_000, count: 16, step: 240)
        }
        let older = trip("older", on: date(2024, 5, 5), from: 0, count: 10, step: 120)
        let later = trip("later", on: date(2024, 7, 5), from: 5_000, count: 10, step: 120)
        let quiet = (0..<30).map { i in
            photo("quiet-\(i)", 0, 25_000 / 111_195, at: date(2024, 6, 20).addingTimeInterval(Double(i * 60)))
        }
        #expect(try Adventures.find(in: elsewhere + older + later + quiet).count == 10)
        let fixture = try AtlasFixture(elsewhere + older + later + quiet)
        let atlas = try fixture.makeAtlas([town])
        atlas.streets.reference = date(2024, 8, 1)
        atlas.activate()
        // The streets that days are named for come in a second pass.
        try await eventually { atlas.adventures.entries?.count == 12 && atlas.adventures.finding == nil }
        let listed = { atlas.adventureList?.filter { $0.cities.contains(town.id) }.map(\.id) }
        let ids = try #require(listed())
        #expect(ids == ["2024-07-05", "2024-05-05"])
        let revision = atlas.mapRevision
        atlas.streets.window = .month
        #expect(listed() == ["2024-07-05"])
        #expect(atlas.adventures.entries?.count == 12 && atlas.adventures.finding == nil && atlas.mapRevision == revision)
        atlas.streets.window = .lifetime
        #expect(listed() == ids)
    }
}
