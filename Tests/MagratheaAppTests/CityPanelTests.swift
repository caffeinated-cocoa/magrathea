import AppKit
import Foundation
import MagratheaKit
import MapKit
import SwiftUI
import Testing
@testable import MagratheaAppLogic

/// The city page is independent of what opens next to it.
@MainActor
struct CityPanelTests {
    /// They're in the same place as those of the panel over them, and take their clicks before the window does.
    @Test func aCoveredPanelsButtonsLeaveClicksToTheOneOverIt() throws {
        func button(isCovered: Bool) -> some View { UnderToolbar(isOn: true) {}.frame(width: 34, height: 34).disabled(isCovered) }
        func host(in view: NSView) -> UnderToolbar.Host? { view as? UnderToolbar.Host ?? view.subviews.lazy.compactMap(host).first }
        let hosting = NSHostingView(rootView: button(isCovered: false))
        hosting.frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        hosting.layoutSubtreeIfNeeded()
        let found = try #require(host(in: hosting))
        #expect(found.action != nil)
        hosting.rootView = button(isCovered: true)
        hosting.layoutSubtreeIfNeeded()
        #expect(found.action == nil)
        hosting.rootView = button(isCovered: false)
        hosting.layoutSubtreeIfNeeded()
        #expect(found.action != nil)
    }

    /// A broad city, one inside it, another far off, and one with no photos.
    @MainActor
    private struct Setup {
        let fixture: AtlasFixture
        let atlas: Atlas
        let bay, town, far, empty: City
        var streets: Exploration { atlas.streets }

        func filled() async throws -> Vicinity {
            try await eventually { atlas.streets.cityPage?.photos.isEmpty == false }
            return atlas.streets.cityPage!
        }

        func look(at city: City, span: Double? = nil) {
            let center = city.region.center, half = (span ?? city.region.span.latitudeDelta) / 2
            atlas.moved(to: Bounds(south: center.latitude - half, north: center.latitude + half,
                                   west: center.longitude - half, east: center.longitude + half), share: 0.8)
        }
    }

    private func setup() async throws -> Setup {
        // Ten in the town over three years, six elsewhere in the broad city, and twelve far away.
        let inTown = (0..<10).map { photo("town-\($0)", 38, -120, at: date(2020 + $0 % 3, 1 + $0, 1)) }
        let around = (0..<6).map { photo("around-\($0)", 38.3, -120, at: date(2024, 1 + $0, 2)) }
        let away = (0..<12).map { photo("away-\($0)", 45, -100, at: date(2023, 1 + $0, 3)) }
        let fixture = try AtlasFixture(inTown + around + away)
        let bay = try city("Broad", radius: 0.5), town = try city("Town", radius: 0.05)
        let far = try city("Far", lat: 45, lon: -100), empty = try city("Empty", lat: 10, lon: 10)
        let atlas = try fixture.makeAtlas([bay, town, far, empty])
        atlas.activate()
        try await eventually { atlas.mapPhotos.count == 28 && atlas.progress == nil }
        return Setup(fixture: fixture, atlas: atlas, bay: bay, town: town, far: far, empty: empty)
    }

    @Test func itOpensOnEverywhereYouHaveBeenAndLeavesYouAloneAfterThat() async throws {
        let s = try await setup()
        let list = CityList()
        await list.findFamiliar(s.atlas)
        #expect(list.shown(on: nil).first?.items.first?.isHome == true, "Home leads the list")
        let everywhere = try #require(s.atlas.target), cities = list.visited.map(\.city)
        #expect(!cities.isEmpty && cities.allSatisfy { contains(everywhere.region, $0.region.center) })
        #expect(contains(Opening.region(in: s.fixture.defaults), everywhere.region.center))
        #expect(s.atlas.sidebarCity == nil && s.streets.city == nil && !s.atlas.hasPanel)
        s.atlas.open(s.town)
        let picked = s.atlas.target?.id
        await list.findFamiliar(s.atlas)
        #expect(s.atlas.target?.id == picked && s.atlas.sidebarCity == s.town)
    }

    @Test func aPickedCityGetsTheSidebarButNoSecondPanel() async throws {
        let s = try await setup()
        // By hand and zoomed out, there's no panel.
        let list = CityList()
        s.look(at: s.town)
        #expect(s.streets.city == s.town && s.atlas.sidebarCity == nil)
        s.look(at: s.town, span: 30)
        #expect(s.streets.city == nil && s.atlas.sidebarCity == nil)
        list.openAll(s.atlas)
        #expect(!s.atlas.hasPanel)
        s.atlas.open(s.empty)
        #expect(s.atlas.sidebarCity == s.empty && s.streets.cityPage?.cover == nil && !s.atlas.hasPanel)

        s.atlas.open(s.town)
        #expect(s.atlas.sidebarCity == s.town && !s.atlas.hasPanel, "There right away, before the photos")
        #expect(try await s.filled().photos.count == 10)
    }

    @Test func zoomingInFromEarthOpensTheCityUnderThePointer() async throws {
        let s = try await setup()
        let town = s.town.region.center, bay = CLLocationCoordinate2D(latitude: 38.3, longitude: -120)
        s.look(at: s.town, span: 30)
        s.atlas.arrive(at: town)
        #expect(s.atlas.sidebarCity == nil, "Not there yet")
        // The broad city first, and then the one inside it, which takes over.
        s.look(at: s.bay, span: 1)
        #expect(s.atlas.sidebarCity == nil, "Waits for the end of the gesture")
        s.atlas.arrive(at: bay)
        #expect(s.atlas.sidebarCity == s.bay && !s.atlas.hasPanel)
        let id = s.streets.cityPage?.id
        s.atlas.arrive(at: bay)
        #expect(s.streets.cityPage?.id == id, "Already open")
        s.look(at: s.town, span: 0.15)
        #expect(s.atlas.sidebarCity == s.bay, "Keeps the page until the next arrival")
        s.atlas.arrive(at: town)
        #expect(s.atlas.sidebarCity == s.town && s.streets.city == s.town)
        let previousTarget = s.atlas.target?.id
        s.look(at: s.town, span: 30)
        #expect(s.atlas.sidebarCity == s.town)
        s.atlas.arrive(at: town)
        #expect(s.atlas.sidebarCity == nil && s.streets.city == nil && !s.atlas.hasPanel)
        #expect(s.atlas.target?.id == previousTarget, "Zooming out by hand leaves the map where you put it")
    }

    @Test func itsPictureIsTheSidebarsEvenFromJustOutside() async throws {
        let s = try await setup()
        let judge: (Covers.Candidate) async -> Double? = { $0.id == "town-3" ? 1 : 0 }
        await s.atlas.covers.find(for: [s.town], best: s.atlas.mapPhotos, judge: judge)
        s.atlas.open(s.town)
        let inside = try await s.filled()
        #expect(inside.cover?.id == "town-3" && inside.album == nil)
        // As if the best one of the far city was from over the line.
        await s.atlas.covers.find(for: [s.far], best: s.atlas.mapPhotos.filter { $0.id.hasPrefix("away") }, judge: { $0.id == "away-5" ? 1 : 0 })
        s.fixture.defaults.set(["Far": "around-2"], forKey: "cityPhotos")
        let atlas = try s.fixture.makeAtlas([s.bay, s.town, s.far, s.empty])
        atlas.activate()
        try await eventually { atlas.mapPhotos.count == 28 && atlas.progress == nil }
        atlas.open(s.far)
        #expect(atlas.streets.cityPage?.cover?.id == "around-2", "There from the start")
        try await eventually { atlas.streets.cityPage?.photos.isEmpty == false }
        let outside = try #require(atlas.streets.cityPage)
        #expect(outside.cover?.id == "around-2" && outside.photos.count == 12)
        #expect(outside.album?.first?.id == "around-2" && outside.album?.count == 13)
    }

    @Test func citiesSwapAndAPlaceDoesNotReplaceThePage() async throws {
        let s = try await setup()
        s.atlas.open(s.town)
        let spot = try await s.filled()
        // With a photo open beside the sidebar, picking a city leaves it.
        s.atlas.view(spot.photos[0], among: spot.photos)
        s.atlas.open(s.far)
        #expect(s.atlas.viewing == nil && s.atlas.sidebarCity == s.far)
        #expect(try await s.filled().city == s.far)
        s.look(at: s.far)
        s.streets.select(around: MKMapPoint(s.far.region.center), radius: 80)
        let page = s.streets.cityPage?.id
        #expect(s.atlas.hasPanel && s.atlas.sidebarCity == s.far)
        let camera = s.atlas.target?.id
        s.atlas.closePanel()
        #expect(!s.atlas.hasPanel && s.streets.cityPage?.id == page && s.atlas.target?.id == camera)

        // Closing the city puts both away, and picking it again brings its photos back already in order.
        s.streets.select(around: MKMapPoint(s.far.region.center), radius: 80)
        let list = CityList()
        await list.findFamiliar(s.atlas)
        // The town only has a few photos, so it isn't counted, but Earth makes room for its light.
        let overview = try #require(s.atlas.earth())
        #expect(contains(overview, s.far.region.center) && contains(overview, s.town.region.center))
        s.atlas.openEarth()
        #expect(s.atlas.sidebarCity == nil && s.streets.city == nil && !s.atlas.hasPanel)
        #expect(s.atlas.target?.region.center.longitude == overview.center.longitude)
        #expect(s.atlas.target?.region.span.longitudeDelta == overview.span.longitudeDelta)
        s.atlas.open(s.far)
        #expect(s.streets.cityPage?.photos.count == 12, "Kept from before")

        list.openAll(s.atlas)
        #expect(s.atlas.sidebarCity == nil, "All Cities puts it away")
        s.atlas.open(s.town)
        s.streets.window = .year
        #expect(s.streets.cityPhotos?.city == s.town, "The slider leaves it open")
        // Closing it before the photos are in order keeps it closed.
        s.streets.window = .lifetime
        s.atlas.open(s.bay)
        s.atlas.openEarth()
        try await Task.sleep(for: .milliseconds(100))
        #expect(s.atlas.sidebarCity == nil)
    }

    @Test func thePageHoldsDuringGesturesAndSwapsOnArrival() async throws {
        let s = try await setup()
        s.atlas.open(s.town)
        s.look(at: s.town)
        let id = try await s.filled().id
        s.look(at: s.town, span: 0.03)
        s.atlas.arrive(at: s.town.region.center)
        #expect(s.streets.cityPage?.id == id)
        s.look(at: s.far)
        #expect(s.streets.city == s.far && s.atlas.sidebarCity == s.town)
        s.atlas.arrive(at: s.far.region.center)
        #expect(s.atlas.sidebarCity == s.far)
    }

    @Test func escapeClosesViewerThenPanelThenCity() async throws {
        let s = try await setup()
        s.atlas.open(s.town)
        let album = try await s.filled()
        s.streets.select(around: MKMapPoint(s.town.region.center), radius: 80)
        s.atlas.view(album.photos[0], among: album.photos)
        #expect(s.atlas.dismiss())
        #expect(s.atlas.viewing == nil && s.atlas.hasPanel && s.atlas.sidebarCity == s.town)
        #expect(s.atlas.dismiss())
        #expect(!s.atlas.hasPanel && s.atlas.sidebarCity == s.town)
        #expect(s.atlas.dismiss())
        #expect(s.atlas.sidebarCity == nil && s.streets.city == nil)
        #expect(!s.atlas.dismiss())
    }

    @Test func itHasWhatTheSidebarCounts() async throws {
        let s = try await setup()
        let list = CityList()
        await list.findFamiliar(s.atlas)
        for city in [s.bay, s.town, s.far] {
            s.atlas.open(city)
            let spot = try await s.filled()
            // The whole of it, including any city inside.
            let inside = s.atlas.mapPhotos.filter { city.contains($0.coordinate) }
            #expect(Set(spot.photos) == Set(inside) && spot.photos.count == inside.count)
            #expect(spot.years.map(\.photos.count).reduce(0, +) == inside.count)
            #expect(spot.years.map(\.year) == Set(inside.map { city.calendar.component(.year, from: $0.date) }).sorted(by: >))
            #expect(spot.days == Set(inside.map { city.calendar.startOfDay(for: $0.date) }).count)
            let row = try #require(list.familiar.first { $0.city == city })
            #expect(spot.lastVisit == row.last && spot.photos.map(\.date).min() == row.first)
        }
    }

    @Test func itKeepsUpWithTheLibrary() async throws {
        let s = try await setup()
        s.atlas.open(s.town)
        let id = try await s.filled().id
        s.atlas.exclude(photo("town-0"))
        try await eventually { s.streets.cityPage?.photos.count == 9 }
        #expect(s.streets.cityPage?.id == id, "The same page, where you'd scrolled it")
        for i in 1..<10 { s.atlas.exclude(photo("town-\(i)")) }
        try await eventually { s.streets.cityPage?.photos.isEmpty == true && s.streets.cityPage?.cover == nil }
        #expect(s.atlas.sidebarCity == s.town)
    }

    // MARK: - Fitting beside the panel

    /// Where a place lands, in the map's points, once MapKit has fitted a region between the sidebar and the right edge.
    private func point(_ place: CLLocationCoordinate2D, showing region: MKCoordinateRegion, in room: MapRoom) -> CGPoint {
        let visible = room.visible(besidePanel: false)
        let (middle, width, height) = size(region)
        let scale = max(width / visible.width, height / visible.height), target = MKMapPoint(place)
        return CGPoint(x: visible.midX + remainder(target.x - middle.x, MKMapSize.world.width) / scale,
                       y: visible.midY + (target.y - middle.y) / scale)
    }

    private func size(_ region: MKCoordinateRegion) -> (MKMapPoint, Double, Double) {
        let c = region.center, half = region.span.latitudeDelta / 2
        let north = MKMapPoint(CLLocationCoordinate2D(latitude: c.latitude + half, longitude: c.longitude)).y
        let south = MKMapPoint(CLLocationCoordinate2D(latitude: c.latitude - half, longitude: c.longitude)).y
        return (MKMapPoint(c), region.span.longitudeDelta / 360 * MKMapSize.world.width, south - north)
    }

    @Test func aRegionFillsWhatIsBesideThePanel() {
        // The smallest window, a usual one and full screen, with the sidebar as usual, hidden and as wide as it goes.
        let windows = [CGSize(width: 1000, height: 640), CGSize(width: 1240, height: 810), CGSize(width: 1470, height: 956)]
        let regions = [City.sanFrancisco, City.bayArea,
                       MKCoordinateRegion(center: .init(latitude: -17, longitude: 179.98), span: .init(latitudeDelta: 0.2, longitudeDelta: 0.4)),
                       MKCoordinateRegion(center: .init(latitude: 20, longitude: -110), span: .init(latitudeDelta: 0.3, longitudeDelta: 0.02))]
        for window in windows {
            for sidebar in [240.0, 0, 300] {
                let room = MapRoom(size: window, insets: .init(top: 52, left: sidebar, bottom: 0, right: 0))
                let clear = room.visible(besidePanel: true)
                #expect(clear.minX == sidebar + MapRoom.panel && clear.maxX == window.width)
                #expect(room.visible(besidePanel: false).width == window.width - CGFloat(sidebar))
                for region in regions {
                    let framed = room.framing(region), c = region.center, span = region.span
                    let corners = [(-0.5, -0.5), (0.5, 0.5)].map { (y: Double, x: Double) in
                        point(.init(latitude: c.latitude + y * span.latitudeDelta, longitude: remainder(c.longitude + x * span.longitudeDelta, 360)),
                              showing: framed, in: room)
                    }
                    let shown = CGRect(x: min(corners[0].x, corners[1].x), y: min(corners[0].y, corners[1].y),
                                       width: abs(corners[1].x - corners[0].x), height: abs(corners[1].y - corners[0].y))
                    #expect(clear.insetBy(dx: -1, dy: -1).contains(shown), "\(window), sidebar \(sidebar): \(shown) in \(clear)")
                    // In the middle of it, and as close as fits.
                    #expect(abs(shown.midX - clear.midX) < 1 && abs(shown.midY - clear.midY) < 2)
                    #expect(shown.width > clear.width - 2 || shown.height > clear.height - 2, "\(shown) in \(clear)")
                }
            }
        }
    }

    @Test func pickingACityFramesItForTheSidebarAlone() async throws {
        let s = try await setup()
        let room = MapRoom(size: .init(width: 1240, height: 810), insets: .init(top: 52, left: 258, bottom: 0, right: 0))
        s.atlas.mapRoom = { room }
        let cityRoom = room.leading(SidebarWidth.margin + SidebarWidth.column)
        let plain = s.town.region(for: s.atlas.mapPhotos, shape: cityRoom.shape(besidePanel: false))
        s.atlas.open(s.town)
        let target = try #require(s.atlas.target)
        #expect(target.region.center.longitude == plain.center.longitude)
        #expect(target.region.span.longitudeDelta == plain.span.longitudeDelta)
        #expect(target.region.span.longitudeDelta < room.framing(plain).span.longitudeDelta)
        _ = try await s.filled()
        #expect(s.atlas.target?.id == target.id, "The photos arriving don't move the map")
        // A city without a photo also uses all of the map.
        s.atlas.open(s.empty)
        #expect(s.atlas.target?.region.center.longitude == s.empty.region.center.longitude)
    }

    @Test func theListAndACitysPageAreTheSameWidth() async throws {
        let s = try await setup()
        #expect(SidebarWidth.column == 295 && s.atlas.sidebarInset == 303)
        let room = MapRoom(size: .init(width: 1_000, height: 640), insets: .init(top: 52, left: 303, bottom: 0, right: 0))
        s.atlas.mapRoom = { room }
        s.streets.visits = [(s.bay, [.now]), (s.far, [.now])]
        s.atlas.open(s.town)
        #expect(s.atlas.sidebarInset == 303, "Nothing for the map to move for")
        #expect(room.leading(s.atlas.sidebarInset).visible(besidePanel: true).minX == 614)
        s.atlas.openEarth()
        #expect(s.atlas.sidebarInset == 303)
        let share = room.visible(besidePanel: false).width / room.size.width
        let expected = try #require(City.overview(of: [s.bay, s.far], share: share))
        #expect(s.atlas.target?.region.span.longitudeDelta == expected.span.longitudeDelta)
        s.atlas.sidebarHidden = true
        s.atlas.open(s.town)
        #expect(s.atlas.sidebarInset == 0)
        s.atlas.sidebarHidden = false
        #expect(s.atlas.sidebarInset == 303)
    }

    @Test func theSplitViewGoesWhereItIsTold() {
        _ = NSApplication.shared
        final class Plain: NSViewController { override func loadView() { view = NSView() } }
        let controller = NSSplitViewController()
        let column = NSSplitViewItem(sidebarWithViewController: Plain())
        controller.addSplitViewItem(column)
        controller.addSplitViewItem(NSSplitViewItem(viewController: Plain()))
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.styleMask = [.titled, .resizable, .fullSizeContentView]
        window.setContentSize(CGSize(width: 1_240, height: 810))
        column.minimumThickness = 235
        column.maximumThickness = 290
        let split = controller.splitView
        func pane() -> Double { window.layoutIfNeeded(); return split.arrangedSubviews[0].frame.width }
        // As restored from a version that let the list's width be chosen.
        split.setPosition(258, ofDividerAt: 0)
        #expect(pane() == 258)

        let sidebar = SidebarSplit()
        var shown = true
        sidebar.isShown = { shown }
        sidebar.attach(split)
        sidebar.settle()
        #expect(pane() == 303 && !sidebar.needsMove)
        split.setPosition(250, ofDividerAt: 0)
        #expect(pane() == 303, "It can't be dragged narrower")
        split.setPosition(400, ofDividerAt: 0)
        #expect(pane() == 303, "Or wider")

        column.isCollapsed = true
        shown = false
        sidebar.settle()
        #expect(column.isCollapsed && !sidebar.needsMove, "Hidden, it stays hidden")
        column.isCollapsed = false
        shown = true
        sidebar.settle()
        #expect(pane() == 303)
        withExtendedLifetime(window) {}
    }

    @Test func aCitysPageComesInAllAtOnce() async throws {
        let s = try await setup()
        s.atlas.open(s.town)
        // Only its name, until the photos are in order.
        #expect(CityPage.firstThumbnails(s.streets.cityPhotos) == nil)
        #expect(!CityPage.isReady(nil, has: { _ in true }, streetsDone: true))
        #expect(CityPage.keepsRoomForPhoto(nil) && CityPage.keepsRoomForPhoto(s.streets.cityPhotos))
        try await eventually { s.streets.cityPage?.isOrdered == true }
        let first = try #require(CityPage.firstThumbnails(s.streets.cityPhotos))
        let all = try #require(s.streets.cityPhotos).photos.map(\.id)
        #expect(first == Array(all.prefix(6)) && !first.isEmpty)
        #expect(CityPage.keepsRoomForPhoto(s.streets.cityPhotos), "For its photo")
        let empty = Vicinity(city: s.town, photos: [])
        #expect(CityPage.keepsRoomForPhoto(empty), "Not known to be empty yet")
        #expect(!CityPage.isReady(first, has: { $0 != first.last }, streetsDone: true))
        #expect(!CityPage.isReady(first, has: { _ in true }, streetsDone: false))
        #expect(CityPage.isReady(first, has: first.contains, streetsDone: true))
        #expect(CityPage.isReady([], has: { _ in false }, streetsDone: true), "Nothing to wait for without photos")
        // Readied once, it's all there as soon as it's opened again.
        s.atlas.openEarth()
        s.atlas.open(s.town)
        #expect(s.streets.cityPage?.isOrdered == true && CityPage.firstThumbnails(s.streets.cityPhotos) == first)
        s.atlas.open(s.empty)
        try await eventually { s.streets.cityPage?.city == s.empty && s.streets.cityPage?.isOrdered == true }
        #expect(!CityPage.keepsRoomForPhoto(s.streets.cityPhotos), "All in, and there's none")
    }

    @Test func homeAndTheCityAroundItHaveNoTrips() async throws {
        let s = try await setup()
        let list = CityList()
        await list.findFamiliar(s.atlas)
        let around = Dictionary(uniqueKeysWithValues: list.familiar.map { ($0.id, $0.isAroundHome) })
        #expect(around == ["Town": true, "Broad": true, "Far": false], "\(list.familiar.map { ($0.id, $0.isHome) })")
    }

}
