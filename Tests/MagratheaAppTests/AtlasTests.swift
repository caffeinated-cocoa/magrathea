import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

@MainActor
struct AtlasTests {
    @Test func hidingTheOpenPhotoStepsForwardThenBackAndPersists() async throws {
        let photos = [photo("one"), photo("two"), photo("three")]
        let fixture = try AtlasFixture(photos)
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.mapPhotos.count == photos.count }
        atlas.focus(photos[1])
        atlas.view(photos[1], among: photos)
        atlas.exclude(photos[1])
        #expect(atlas.selection == nil)
        #expect(atlas.viewing?.photo == photos[2])
        #expect(atlas.viewing?.photos == [photos[0], photos[2]])
        atlas.exclude(photos[2])
        #expect(atlas.viewing?.photo == photos[0])
        atlas.exclude(photos[0])
        try await eventually { atlas.mapPhotos.isEmpty }
        #expect(atlas.viewing == nil)
        #expect(try await atlas.locations(in: .world) == [])

        let reopened = try fixture.makeAtlas()
        #expect(reopened.excluded == Set(photos.map(\.id)))
        let version = atlas.libraryVersion
        atlas.exclude(photos[0])
        #expect(atlas.libraryVersion == version)
        atlas.restore()
        try await eventually { atlas.mapPhotos.count == photos.count }
        #expect(Set(atlas.mapPhotos) == Set(photos))
        #expect(try fixture.makeAtlas().excluded.isEmpty)
    }

    @Test func refreshReplacesRemovedPhotosAndKeepsExclusions() async throws {
        let old = photo("removed"), hidden = photo("hidden"), added = photo("added", at: date(2024, 2))
        let fixture = try AtlasFixture([old, hidden])
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.mapPhotos.count == 2 }
        atlas.focus(old)
        atlas.exclude(hidden)
        try await eventually { atlas.mapPhotos == [old] }
        atlas.focus(old)
        fixture.library.photos = [hidden, added]
        let version = atlas.libraryVersion
        atlas.refresh()
        try await eventually { atlas.mapPhotos == [added] }
        #expect(atlas.libraryVersion > version)
        #expect(atlas.selection == nil)
        #expect(try await atlas.locations(in: .world) == [added])
    }

    @Test func bestPhotoUsesQualityBeforeRecency() async throws {
        let favorite = photo("favorite"), old = photo("old"), new = photo("new", at: date(2024, 2))
        let fixture = try AtlasFixture([favorite, old, new])
        fixture.library.scores = [favorite.id: 10, old.id: 5, new.id: 5]
        let atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.mapPhotos == [favorite, new, old] }
        #expect(atlas.best(atlas.mapPhotos) == favorite)
        #expect(atlas.best([old, new]) == new)
        #expect(atlas.best([]) == nil)
    }

    @Test func withoutACityToShowItOpensWhereYouTakePhotos() async throws {
        let listed = try city("Weekend")
        let home = (1...12).map { photo("home-\($0)", 45, 12, at: date(2024, 1, $0)) }
        // Enough to be in the list, but not to count.
        let weekend = (0..<8).map { photo("away-\($0)", at: date(2024, 2)) }
        let fixture = try AtlasFixture(home + weekend)
        let atlas = try fixture.makeAtlas([listed])
        atlas.activate()
        try await eventually { atlas.total == home.count + weekend.count }
        let list = CityList()
        await list.findFamiliar(atlas)
        #expect(list.familiar.map(\.id) == [listed.id])
        #expect(list.familiar.allSatisfy { !$0.isHome })
        #expect(contains(Opening.region(in: fixture.defaults), home[0].coordinate))
        #expect(try contains(#require(atlas.target).region, home[0].coordinate))
    }

    @Test func findingHomeDoesNotInterruptAnExplicitDestination() throws {
        let fixture = try AtlasFixture()
        let atlas = try fixture.makeAtlas()
        let away = try city("Away", lon: -100)
        let home = try city("Home", lon: -120)
        atlas.open(away)
        let destination = atlas.target?.id
        atlas.settle(at: home.region)
        #expect(atlas.target?.id == destination)
        #expect(contains(Opening.region(in: fixture.defaults), home.region.center))
    }

    @Test func sliderUsesCalendarMonthsAcrossDaylightSaving() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let destination = try city(zone: zone.identifier)
        let fixture = try AtlasFixture()
        let atlas = try fixture.makeAtlas([destination])
        atlas.open(destination)
        atlas.streets.reference = date(2024, 4, 10, 19, zone: zone)
        atlas.streets.window = .month
        #expect(atlas.streets.cutoff == date(2024, 3, 10, 0, zone: zone))
        atlas.streets.window = .lifetime
        #expect(atlas.streets.cutoff == nil)
    }

    @Test func viewerUsesThePhotosLocalDayAcrossUtcMidnight() async throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let destination = try city(zone: zone.identifier)
        let before = photo("before", at: date(2024, 3, 9, 23, 59, zone: zone))
        let first = photo("start of day", at: date(2024, 3, 10, 0, 0, zone: zone))
        let last = photo("late", at: date(2024, 3, 10, 23, 59, zone: zone))
        let after = photo("after", at: date(2024, 3, 11, 0, 0, zone: zone))
        let fixture = try AtlasFixture([before, first, last, after])
        let atlas = try fixture.makeAtlas([destination])
        atlas.activate()
        try await eventually { atlas.total == 4 }
        atlas.open(destination)
        atlas.view(first)
        try await eventually { atlas.viewing?.photos.count == 2 }
        #expect(atlas.viewing?.photos == [first, last])
        #expect(atlas.dateStyle(for: first).timeZone == zone)
        #expect(!atlas.canStep(-1))
        atlas.step(1)
        #expect(atlas.viewing?.photo == last)
        atlas.step(1)
        #expect(atlas.viewing?.photo == last)
    }

    @Test func viewerNeverStepsOutsideItsGroup() throws {
        let photos = [photo("one"), photo("two"), photo("three")]
        let fixture = try AtlasFixture()
        let atlas = try fixture.makeAtlas()
        atlas.exclude(photos[0])
        atlas.view(photos[0], among: photos)
        #expect(atlas.viewing == nil)
        atlas.view(photos[1], among: photos)
        #expect(atlas.viewing?.position == 0)
        #expect(!atlas.canStep(-1))
        #expect(atlas.neighbor(1) == photos[2])
        atlas.closeViewer()
        #expect(!atlas.canStep(1))
    }
}

@MainActor
@Test func locationsMatchTheIndexAfterChangesAndHiding() async throws {
    let near = photo("near", 38, -120), edge = photo("edge", 39, 179.9), far = photo("far", 10, 10)
    let fixture = try AtlasFixture([near, edge, far])
    let atlas = try fixture.makeAtlas()
    atlas.activate()
    try await eventually { atlas.total == 3 && atlas.mapPhotos.count == 3 && atlas.progress == nil }
    let around = Bounds(south: 37, north: 40, west: 170, east: -110)
    #expect(try await atlas.locations(in: around).map(Set.init) == [near, edge])
    let added = photo("added", 38.5, -119)
    fixture.library.photos.append(added)
    atlas.refresh()
    try await eventually { atlas.mapPhotos.count == 4 && atlas.progress == nil }
    #expect(try await atlas.locations(in: around).map(Set.init) == [near, edge, added])
    atlas.exclude(near)
    #expect(try await atlas.locations(in: around).map(Set.init) == [edge, added])
}
