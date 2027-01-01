import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

struct RemotePlaceTests {
    private func island(_ count: Int = 12, longitude: Double = -81.35) -> [Photo] {
        (0..<count).map { photo("island-\($0)", 19.3, longitude + Double($0) * 0.00012) }
    }

    private func view(around point: MKMapPoint, meters: Double) -> (rect: MKMapRect, scale: Double) {
        let size = meters / MKMetersPerMapPointAtLatitude(point.coordinate.latitude)
        return (MKMapRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size), 800 / size)
    }

    @Test func anIslandShinesFromEarthUntilItsThumbnailArrives() throws {
        let photos = island(), places = RemotePlace.find(outside: photos, among: photos)
        let place = try #require(places.first)
        #expect(places.count == 1)
        let lights = RemoteLights(places, since: nil, until: date(2025))
        var field = RemoteLights.Field()
        for step in 0...200 {
            let meters = 3_000 * pow(20_000_000 / 3_000.0, Double(step) / 200)
            let (rect, scale) = view(around: place.center, meters: meters)
            let state = field.draw(lights, in: rect, sight: rect, scale: scale, by: 1)
            #expect(state.dots.count == 1)
            #expect(state.dots.first?.light ?? 0 > 0.15 && state.dots.first?.clearing ?? 0 > 0)
            #expect(lights.place(at: place.center, scale: scale, without: field.hidden)?.stop.id == place.id)
        }
        let (rect, scale) = view(around: place.center, meters: 900)
        #expect(field.draw(lights, in: rect, sight: rect, scale: scale, by: 1).dots.count == 1, "Still there while the photo loads")
        for _ in 0..<3 {
            _ = field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, photographed: [place.id])
        }
        #expect(lights.place(at: place.center, scale: scale, without: field.hidden) == nil)
        #expect(field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, photographed: [place.id]).dots.isEmpty)
        #expect(field.draw(lights, in: rect, sight: rect, scale: scale, by: 1).dots.count == 1, "Back if the thumbnail leaves")
    }

    @Test func sparseStopsAreFaintAndGrowWhenAlone() throws {
        let photos = island(2), places = RemotePlace.find(outside: photos, among: photos)
        let center = try #require(places.first?.center), lights = RemoteLights(places, since: nil, until: date(2025))
        let (rect, scale) = view(around: center, meters: 200_000)
        var field = RemoteLights.Field()
        let busy = try #require(field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, cityDensity: 5).dots.first)
        let alone = try #require(field.draw(lights, in: rect, sight: rect, scale: scale, by: 1).dots.first)
        #expect(busy.light < 0.25 && alone.grow > busy.grow && alone.light > busy.light)
    }

    @Test func twoStopsShareTheLightUntilTheresRoomAndTheSliderCanRevealEither() throws {
        let photos = island() + [photo("other", 19.3, -81.30, at: date(2024, 2))]
        let places = RemotePlace.find(outside: photos, among: photos)
        try #require(places.count == 2)
        let lights = RemoteLights(places, since: nil, until: date(2025))
        let earth = view(around: places[0].center, meters: 20_000_000)
        let island = view(around: places[0].center, meters: 20_000)
        #expect(lights.indices(in: earth.rect, scale: earth.scale).count == 1)
        #expect(lights.indices(in: island.rect, scale: island.scale).count == 2)
        let recent = RemoteLights(places, since: date(2024, 2), until: date(2025))
        #expect(recent.indices(in: earth.rect, scale: earth.scale).count == 1)
        #expect(recent.dots.items.first?.id == places[1].id)
    }

    /// From far away there's a light only where nothing else is within a few dozen points.
    @Test func aStopNearACityWaitsUntilThereIsRoomBesideItsLight() throws {
        let near = (0..<30).map { photo("near-\($0)", 38.0, -118.8, at: date() + Double($0) * 86_400) }, remote = island()
        let places = RemotePlace.find(outside: near + remote, among: near + remote)
        try #require(places.count == 2)
        let cities = NightLights([(try city("Big"), [date()])], since: nil, until: date(2025)).dots, city = cities.items[0].place
        let lights = RemoteLights(places, beside: cities, since: nil, until: date(2025))
        func shown(points gap: Double) -> Set<String> {
            let scale = gap / abs(places[0].center.x - city.x)
            return Set(lights.indices(in: .world, scale: scale).map { lights.dots.items[$0].id })
        }
        try #require(places[0].photoCount == 30)
        #expect(shown(points: 4) == [places[1].id] && shown(points: 34) == [places[1].id])
        #expect(shown(points: 73) == Set(places.map(\.id)))
        for gap in stride(from: 4.0, through: 200, by: 1) { #expect(shown(points: gap).isSuperset(of: shown(points: gap - 1)), "None leaves as you get closer") }
    }

    /// One without room for its light still has its fog cleared.
    @Test func stopsThatShareALightAreAllClear() throws {
        let photos = island() + [photo("other", 19.3, -81.30, at: date(2024, 2))]
        let places = RemotePlace.find(outside: photos, among: photos), lights = RemoteLights(places, since: nil, until: date(2025))
        let (rect, scale) = view(around: places[0].center, meters: 140_000)
        try #require(lights.indices(in: rect, scale: scale).count == 1)
        var field = RemoteLights.Field()
        let ground = field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, height: 140_000).ground
        let other = rect.point(of: places[1].center, scale: scale)
        #expect(ground.contains { abs(Double($0.x) - other.x) < 1 && $0.clear > 0.5 })
    }

    @Test func hidingACentersPhotoMovesTheLightWithoutLosingItsID() throws {
        let photos = island()
        let first = try #require(RemotePlace.find(outside: photos, among: photos).first)
        let remaining = photos.filter { RemotePlace.mapPoint($0).x != first.center.x }
        let second = try #require(RemotePlace.find(outside: remaining, among: remaining).first)
        #expect(first.id == second.id && first.center.x != second.center.x)
        var field = RemoteLights.Field()
        let (rect, scale) = view(around: first.center, meters: 3_000)
        let before = field.draw(RemoteLights([first], since: nil, until: date(2025)), in: rect, sight: rect, scale: scale, by: 1)
        let after = field.draw(RemoteLights([second], since: nil, until: date(2025)), in: rect, sight: rect, scale: scale, by: 1)
        #expect(before.dots.first?.x != after.dots.first?.x)
        #expect(after.dots.first?.x == Float(rect.point(of: second.center, scale: scale).x))
    }

    @Test func ferriesPlanesAndCarsLeaveNoTrailBetweenStops() {
        let start = date()
        for step in [0.014, 0.06, 0.26] {
            let origin = [photo("start-1", 19, -81, at: start.addingTimeInterval(-120)), photo("start-2", 19, -81)]
            let underway = (1...8).map { i in
                photo("crossing-\(i)", 19, -81 + step * Double(i), at: start.addingTimeInterval(Double(i * 120)))
            }
            let destination = (9...10).map { i in
                photo("end-\(i)", 19, -81 + 9 * step, at: start.addingTimeInterval(Double(i * 120)))
            }
            let photos = origin + underway + destination
            let places = RemotePlace.find(outside: underway + destination, among: photos)
            #expect(places.count == 1 && places.first?.photos == destination)
        }
    }

    @Test func dateLineAndPolesDontSplitAPlaceAndOrderDoesntMatter() throws {
        let photos = [photo("west", 19, 179.998), photo("east", 19, -179.998),
                      photo("northwest", 89.998, 90), photo("northeast", 89.998, -90)]
        let original = RemotePlace.find(outside: photos, among: photos)
        let reversed = RemotePlace.find(outside: photos.reversed(), among: photos.reversed())
        #expect(original.map(\.id) == reversed.map(\.id))
        #expect(original.map(\.photos) == reversed.map(\.photos))
        #expect(original.map(\.photoCount).sorted() == [2, 2])
        let seam = try #require(original.first { $0.photos.contains(photos[0]) })
        let polar = try #require(original.first { $0.photos.contains(photos[2]) })
        #expect(abs(seam.center.coordinate.longitude) > 179.99)
        #expect(polar.center.y.isFinite)
        let lights = RemoteLights(original, since: nil, until: date(2025))
        let across = MKMapPoint(x: seam.center.x + MKMapSize.world.width, y: seam.center.y)
        #expect(lights.place(at: across, scale: 1 / 50, without: [])?.place.x == across.x)
    }

    @Test func aLoadedCityStopReplacesTheLightOnlyOnceItShows() throws {
        let town = try city(radius: 0.01), photos = island().enumerated().map { i, item in
            photo(item.id, 38, -119.98 + 0.0001 * Double(i))
        }
        let places = RemotePlace.find(outside: photos, among: photos), place = try #require(places.first)
        let lights = RemoteLights(places, since: nil, until: date(2025))
        let (rect, scale) = view(around: place.center, meters: 12_000)
        let segments = [street(0)], index = StreetIndex(segments)
        let cityStops = StreetOverlay(segments: segments, visits: [], cutoff: nil, referenceDate: date(2025),
                                      selected: [], geometry: index, places: Places(photos, in: town, streets: index)).atmosphere.dots
        var city = NeonDots.Field(), field = RemoteLights.Field()
        #expect(field.draw(lights, in: rect, sight: rect, scale: scale, by: 1).dots.count == 1)
        _ = city.ease(toward: cityStops, hovering: nil, scale: scale, by: 1)
        let close = city.visible(in: rect, scale: scale, strength: 1, clearing: 18...30)
        try #require(!close.isEmpty)
        #expect(field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, cityStops: close).dots.isEmpty)
        #expect(lights.place(at: place.center, scale: scale, without: field.hidden) == nil)
        #expect(field.draw(lights, in: rect, sight: rect, scale: scale, by: 1).dots.count == 1)
    }

    @MainActor @Test func catalogOnlyLibrariesKeepTheirLightsAndFraming() async throws {
        let town = try city("Known", radius: 0.3), within = try city("Within")
        let all = (0..<15).map { photo("known \($0)", 38.2) } + (0..<8).map { photo("within \($0)", at: date(2024, 2)) }
        let fixture = try AtlasFixture(all), atlas = try fixture.makeAtlas([town, within])
        atlas.activate()
        try await eventually { atlas.total == all.count }
        let list = CityList()
        await list.findFamiliar(atlas)
        #expect(atlas.streets.remotePlaces.isEmpty && atlas.streets.lights?.remote == nil)
        #expect(atlas.streets.lights?.dots.items.map(\.id) == ["Known"])
        #expect(list.visited.map(\.id) == ["Known"])
        let previous = try #require(atlas.overview(of: [town])), earth = try #require(atlas.earth())
        #expect(previous.center.latitude == earth.center.latitude && previous.center.longitude == earth.center.longitude)
        #expect(previous.span.latitudeDelta == earth.span.latitudeDelta && previous.span.longitudeDelta == earth.span.longitudeDelta)
    }

    @MainActor @Test func aCityWithAFewPhotosHasAFaintLightButIsNotCounted() async throws {
        let town = try city("Known"), minor = try city("Minor", lon: -110)
        let few = (0..<8).map { photo("minor \($0)", 38, -110, at: date(2024, 2)) }
        let fixture = try AtlasFixture((0..<15).map { photo("known \($0)") } + few), atlas = try fixture.makeAtlas([town, minor])
        atlas.activate()
        try await eventually { atlas.total == 23 }
        let list = CityList()
        await list.findFamiliar(atlas)
        #expect(Set(atlas.streets.remotePlaces.flatMap(\.photos)) == Set(few))
        #expect(atlas.streets.lights?.dots.items.map(\.id) == ["Known"] && list.visited.map(\.id) == ["Known"])
    }

    @MainActor @Test func theOldLightsStayUntilNewOnesAreReady() async throws {
        let photos = island(), fixture = try AtlasFixture(photos), atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.total == photos.count }
        let list = CityList()
        await list.findFamiliar(atlas)
        try await eventually { atlas.streets.lights?.remote?.byPhoto.count == photos.count }
        atlas.exclude(photos[0])
        await list.findFamiliar(atlas)
        #expect(atlas.streets.lights?.remote != nil)
        try await eventually { atlas.streets.lights?.remote?.byPhoto.count == photos.count - 1 }
    }

    @MainActor @Test func earthMakesRoomForRemoteStopsOutsideTheCityView() async throws {
        let town = try city("Port", lat: 19.3, lon: -65)
        let remote = island(), local = (0..<15).map { photo("town-\($0)", 19.3, -65, at: date(2024, 2)) }
        let fixture = try AtlasFixture(local + remote), atlas = try fixture.makeAtlas([town])
        atlas.activate()
        try await eventually { atlas.total == local.count + remote.count }
        await CityList().findFamiliar(atlas)
        let original = try #require(atlas.overview(of: [town])), earth = try #require(atlas.earth())
        #expect(!contains(original, remote[0].coordinate))
        #expect(contains(earth, remote[0].coordinate) && contains(earth, local[0].coordinate))
        atlas.openEarth()
        #expect(atlas.target.map { contains($0.region, remote[0].coordinate) } == true)
    }

    @MainActor @Test func theSliderHideRestoreAndLibraryChangesReachTheLights() async throws {
        let now = date(2024, 7), old = photo("old", 19, -81), recent = photo("recent", 18, -65, at: now)
        let fixture = try AtlasFixture([old, recent]), atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.total == 2 }
        atlas.streets.reference = now
        let list = CityList()
        await list.findFamiliar(atlas)
        try await eventually { atlas.streets.lights?.remote?.dots.items.count == 2 }
        let earth = try #require(atlas.earth())
        #expect(contains(earth, old.coordinate) && contains(earth, recent.coordinate))
        atlas.streets.window = .month
        try await eventually { atlas.streets.lights?.remote?.byPhoto.keys.sorted() == ["recent"] }
        atlas.exclude(recent)
        await list.findFamiliar(atlas)
        try await eventually { atlas.streets.lights?.remote?.dots.items.isEmpty == true }
        #expect(atlas.streets.remotePlaces.flatMap(\.photos) == [old])
        atlas.restore()
        await list.findFamiliar(atlas)
        try await eventually { atlas.streets.lights?.remote?.byPhoto.keys.sorted() == ["recent"] }
        fixture.library.photos = [old]
        atlas.refresh()
        try await eventually { atlas.total == 1 && atlas.mapPhotos == [old] }
        await list.findFamiliar(atlas)
        try await eventually { atlas.streets.lights?.remote?.dots.items.isEmpty == true }
    }

    @MainActor @Test func pickingTheLightOpensJustItsPhotos() async throws {
        let photos = island(), other = photo("other harbor", 19.3, -81.25, at: date(2024, 2))
        let fixture = try AtlasFixture(photos + [other]), atlas = try fixture.makeAtlas()
        atlas.activate()
        try await eventually { atlas.total == photos.count + 1 && atlas.mapPhotos.count == atlas.total }
        await CityList().findFamiliar(atlas)
        try await eventually { atlas.streets.lights?.remote?.byPhoto.count == photos.count + 1 }
        let island = try #require(atlas.streets.remotePlaces.first { $0.photoCount == photos.count })
        let map = PhotoMap(photos: atlas.mapPhotos, revision: atlas.mapRevision, selection: nil, target: nil,
                           showPhotos: true, streetLayer: nil, lights: atlas.streets.lights, since: nil,
                           onPlace: { _, _ in nil }, onGroup: { _ in }, onLight: { _ in Issue.record("Opened a city") },
                           onBounds: { _, _ in }, onPick: { _, _ in }, onGlance: { _, _ in },
                           onRemote: atlas.open)
        let coordinator = map.makeCoordinator()
        let picked = try #require(coordinator.light(at: island.center, scale: 1 / 900.0))
        // Cancel the optional place name request before yielding the main actor.
        defer { atlas.streets.select(nil) }
        #expect(picked.city == nil)
        #expect(coordinator.pick(picked)?.shows(island.center) == true)
        #expect(Set(atlas.streets.panel?.photos ?? []) == Set(photos))
        #expect(atlas.streets.vicinity?.city == nil && atlas.sidebarCity == nil)
        atlas.closePlace()

        // Closing the panel goes back out to where the light was, even before the map has got anywhere.
        atlas.openEarth()
        let earth = try #require(atlas.target)
        let ways: [() -> Void] = [{ atlas.closePlace() }, { _ = atlas.dismiss() }]
        for close in ways {
            let before = atlas.target?.id
            #expect(coordinator.pick(picked) != nil && atlas.hasPanel && atlas.target?.id == before)
            close()
            #expect(!atlas.hasPanel && atlas.target?.id != before)
            #expect(atlas.target?.region.center.latitude == earth.region.center.latitude && atlas.target?.region.span.longitudeDelta == earth.region.span.longitudeDelta)
        }
        // From there on, too, with a thumbnail picked in between.
        let group = PhotoGroup(photos: Array(photos.prefix(3)), center: island.center, radius: 100, cover: photos[0])
        var before = atlas.target?.id
        _ = coordinator.pick(picked)
        atlas.closePanel()
        atlas.streets.select(group)
        atlas.closePlace()
        #expect(!atlas.hasPanel && atlas.target?.id != before)
        // One that didn't start from a light leaves the map alone.
        before = atlas.target?.id
        atlas.streets.select(group)
        atlas.closePlace()
        #expect(!atlas.hasPanel && atlas.target?.id == before)
    }

    @Test func largeLibraryBuildsGroupsAndLayoutInSeconds() {
        let taken = date()
        let photos = (0..<85_000).map { i in
            photo("\(i)", -80 + Double(i / 500) * 0.94, -179.8 + Double(i % 500) * 0.72, at: taken)
        }
        let start = ContinuousClock.now
        let places = RemotePlace.find(outside: photos, among: photos)
        let lights = RemoteLights(places, since: nil, until: taken)
        let elapsed = start.duration(to: .now)
        // About 8 on its own. This is for something that would take minutes, not for a busy or slower Mac.
        #expect(elapsed < .seconds(45), "Grouping and laying out 85,000 photos took \(elapsed)")
        #expect(lights.byPhoto.count == photos.count)
        let shown = lights.indices(in: .world, scale: 800 / MKMapSize.world.width)
        #expect(!shown.isEmpty && shown.count < 1_500)
    }
}
