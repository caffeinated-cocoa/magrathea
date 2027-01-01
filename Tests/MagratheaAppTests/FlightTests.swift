import AppKit
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

/// MapKit's own animations don't run in a window that's never shown, so they arrive at once.
private final class StillMap: MKMapView {
    override func setRegion(_ region: MKCoordinateRegion, animated: Bool) { super.setRegion(region, animated: false) }
    /// What a click does that comes in while the map is being moved.
    var click: (() -> Void)?
    override var visibleMapRect: MKMapRect {
        get { super.visibleMapRect }
        set {
            super.visibleMapRect = newValue
            let click = click
            self.click = nil
            click?()
        }
    }
}

private enum Request: CustomStringConvertible, Equatable {
    case city(Int), dot(Int), allCities, result(Int)
    /// A pinch or a scroll, to a city or out to all of them.
    case hand(Int?)
    case slider(TimeWindow), refresh

    var description: String {
        switch self {
        case .city(let i): "city \(i)"
        case .dot(let i): "dot \(i)"
        case .allCities: "All Cities"
        case .result(let i): "search result in \(i)"
        case .hand(let i): "hand to \(i.map(String.init) ?? "all")"
        case .slider(let window): "slider \(window.span)"
        case .refresh: "refresh"
        }
    }
}

/// The real map coordinator and a real map, wired up as the Mac's window does it, without showing anything.
@MainActor
private final class Screen {
    let fixture: AtlasFixture
    let atlas: Atlas
    let cities: [City]
    let coordinator: PhotoMap.Coordinator
    let map = StillMap(frame: CGRect(x: 0, y: 0, width: 1_000, height: 700))
    private let window: NSWindow
    /// Which city the map should end on, or none.
    private(set) var expected: Int?
    /// Where the last request was headed.
    private var heading: MKCoordinateRegion?
    private var added = 0
    private var drawn = false
    private var handed = false

    init() throws {
        _ = NSApplication.shared
        let places = [(38.0, -120.0), (42.0, -71.0), (30.0, -97.0)]
        fixture = try AtlasFixture(places.enumerated().map { photo("start-\($0)", $1.0, $1.1) })
        var cities: [City] = []
        for (i, (lat, lon)) in places.enumerated() {
            let url = fixture.folder.appending(path: "\(i).streets")
            try pack([street(0, from: lon, to: lon + 0.001, lat: lat)]).write(to: url)
            cities.append(try city("City\(i)", lat: lat, lon: lon, file: url))
        }
        self.cities = cities
        atlas = try fixture.makeAtlas(cities)
        coordinator = PhotoMap.Coordinator(Self.photoMap(atlas))
        window = NSWindow(contentRect: map.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = map
        map.delegate = coordinator
        atlas.activate()
        atlas.streets.visits = cities.map { ($0, [.now]) }
    }

    private static func photoMap(_ atlas: Atlas) -> PhotoMap {
        PhotoMap(photos: atlas.mapPhotos, revision: atlas.mapRevision, selection: atlas.selection, target: atlas.target,
                 showPhotos: false, streetLayer: atlas.streets.overlay, lights: atlas.streets.lights, since: atlas.streets.cutoff,
                 onPlace: { _, _ in nil }, onGroup: { _ in }, onLight: { atlas.open($0) }, onBounds: atlas.moved,
                 onPick: { _, _ in }, onGlance: { _, _ in }, onFlight: { atlas.isFlying = $0 },
                 onArrival: atlas.arrive, onMap: { atlas.mapRoom = $0 })
    }

    func update() { coordinator.update(Self.photoMap(atlas), map: map) }

    private func overview() -> MKCoordinateRegion { atlas.overview(of: cities)! }
    private func around(_ i: Int, meters: Double) -> MKCoordinateRegion {
        MKCoordinateRegion(center: cities[i].region.center, latitudinalMeters: meters, longitudinalMeters: meters)
    }

    func start() async throws {
        try await eventually { atlas.total == 3 }
        map.setRegion(overview(), animated: false)
        update()
        try await rest()
        try #require(atlas.streets.city == nil)
    }

    func make(_ request: Request) async throws {
        switch request {
        case .city(let i):
            handed = false
            atlas.open(cities[i])
            (expected, heading) = (i, atlas.target?.region)
        case .dot(let i):
            handed = false
            coordinator.parent.onLight(cities[i])
            (expected, heading) = (i, atlas.target?.region)
        case .allCities:
            handed = false
            atlas.openEarth()
            (expected, heading) = (nil, atlas.target?.region)
        case .result(let i):
            handed = false
            atlas.navigate(to: around(i, meters: 4_000))
            (expected, heading) = (i, around(i, meters: 4_000))
        case .hand(let i):
            // A fade between far places covers the map and ends where it was going, so the hand comes after it.
            try await eventually { coordinator.flight != nil || !coordinator.isTraveling }
            let region = i.map { around($0, meters: 6_000) } ?? overview()
            let before = map.visibleMapRect
            map.setRegion(region, animated: false)
            // A hand that doesn't move anything changes nothing.
            if abs(map.visibleMapRect.midX - before.midX) + abs(map.visibleMapRect.width - before.width) < before.width * 0.01 { return }
            handed = true
            (expected, heading) = (i, region)
        case .slider(let window):
            atlas.streets.window = window
        case .refresh:
            added += 1
            fixture.library.photos.append(photo("added-\(added)", 38, -120))
            atlas.refresh()
        }
        update()
    }

    /// Lets a flight that's waiting take off, and brings it down.
    func land() async throws {
        try await Task.sleep(for: .milliseconds(130))
        if let link = coordinator.flight {
            coordinator.tookOff = 0
            coordinator.step(link)
            update()
        }
    }

    /// Another request gets in during the last step of the flight that's under way.
    func interrupt(with city: Int) async throws {
        try await Task.sleep(for: .milliseconds(130))
        let link = try #require(coordinator.flight)
        map.click = { [self] in
            atlas.open(cities[city])
            (expected, heading) = (city, atlas.target?.region)
            update()
        }
        coordinator.tookOff = 0
        coordinator.step(link)
        #expect(coordinator.flight != nil && coordinator.flight !== link, "The new flight goes on")
    }

    /// Everything lands, settles and loads. Drawing the streets takes a second or more in a debug build, so only when
    /// that's being checked.
    func rest(draw: Bool = false) async throws {
        try await land()
        try await eventually { !coordinator.isTraveling && atlas.progress == nil }
        try await Task.sleep(for: .milliseconds(160))
        // A direct camera change in an offscreen window has no mouse event.
        if handed, expected != nil { atlas.arrive(at: map.centerCoordinate) }
        update()
        await atlas.streets.load(atlas)
        drawn = draw
        if draw { await atlas.streets.render() }
        update()
    }

    /// The sidebar, its title, the streets and where the map is all tell the same story.
    func check(_ story: String) {
        let city = expected.map { cities[$0] }
        #expect(atlas.streets.city == city, "Title: \(story)")
        #expect(atlas.streets.history?.city == city, "Streets: \(story)")
        // Streets left on the map from a city that's been left are wrong, drawn or not.
        if drawn || city == nil { #expect((atlas.streets.overlay != nil) == (city != nil), "Street layer: \(story)") }
        #expect(atlas.selection == nil, "Selection: \(story)")
        #expect(!atlas.hasPanel, "City travel doesn't open a second panel: \(story)")
        #expect(atlas.sidebarCity == city, "City page: \(story)")
        #expect(coordinator.destination == nil && !atlas.isFlying, "Flight: \(story)")
        if let heading {
            let goal = MKMapPoint(heading.center), now = MKMapPoint(x: map.visibleMapRect.midX, y: map.visibleMapRect.midY)
            #expect(goal.distance(to: now) < max(3_000, heading.span.latitudeDelta * 25_000), "Map: \(story)")
        }
    }
}

private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

@Suite(.serialized, .enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "No flights with Reduce Motion"))
@MainActor
struct FlightTests {
    @Test func adventureCameraOnlyFramesTheLatestRequest() async throws {
        let town = try city()
        let photos = outing()
        let fixture = try AtlasFixture(photos)
        let atlas = try fixture.makeAtlas([town])
        atlas.activate()
        try await eventually { atlas.adventures.entries?.count == 1 }
        atlas.open(town)
        let cityTarget = atlas.target?.id
        let id = try #require(atlas.adventureList?.first?.id)
        atlas.chooseAdventure(id)
        atlas.closeAdventure()
        #expect(atlas.target?.id == cityTarget)
        atlas.chooseAdventure(id)
        atlas.adventureMapMovement(true, byHand: true)
        atlas.adventureMapMovement(false, byHand: false)
        try await eventually { atlas.adventures.route != nil }
        #expect(atlas.target?.id == cityTarget)
        atlas.closeAdventure()
        atlas.chooseAdventure(id)
        try await eventually { atlas.target?.adventure != nil }
        let target = try #require(atlas.target?.adventure)
        for photo in photos { #expect(target.contains(MKMapPoint(photo.coordinate))) }
        atlas.streets.window = .month
        #expect(atlas.adventures.day == id, "The slider leaves an open day alone")
        #expect(atlas.adventureList?.isEmpty == true)
        #expect(atlas.adventures.entries?.count == 1)
        atlas.streets.window = .lifetime
        atlas.chooseAdventure(id)
        atlas.open(town)
        #expect(atlas.target?.adventure == nil)
        #expect(atlas.adventures.route == nil)
        #expect(atlas.adventures.day == nil)
    }

    @Test func adventureFrameMakesRoomForBothPanelsAndSlider() {
        let rect = MKMapRect(x: 6000, y: 6000, width: 510, height: 55)
        let size = CGSize(width: 850, height: 650)
        let fitted = PhotoMap.Coordinator.adventureFrame(rect, size: size, insets: NSEdgeInsets(top: 28, left: 265, bottom: 0, right: 0))
        let scale = size.width / fitted.width
        #expect((rect.minX - fitted.minX) * scale > 265 + PlacePanel.width)
        #expect((fitted.maxX - rect.maxX) * scale > 40)
        #expect((fitted.maxY - rect.maxY) * scale >= TimeSlider.height + 54)
    }

    @Test func routePathCrossesTheDateLineWithoutWrappingTheWalkAroundTheWorld() throws {
        let photos = outing(longitude: 179.982).map {
            Photo(id: $0.id, date: $0.date, latitude: $0.latitude, longitude: remainder($0.longitude, 360), kind: .image)
        }
        let day = try #require(Adventures.find(in: photos).first)
        let route = try AdventureRoute.prepare(day, cities: [])
        #expect(route.ridden.contains(0))
        #expect(route.bounds.width < MKMapSize.world.width / 500)
        #expect(route.framingBounds.width.isFinite)
    }

    @Test func allCitiesBeforeTheMapMovesLeavesNoCityChosen() async throws {
        let screen = try Screen()
        try await screen.start()
        try await screen.make(.city(0))
        #expect(screen.coordinator.destination != nil, "A flight is waiting")
        #expect(screen.atlas.isFlying, "Background work waits")
        var carriedOn = false
        let work = Task { await screen.atlas.landing(); carriedOn = true }
        try await Task.sleep(for: .milliseconds(20))
        #expect(!carriedOn)
        try await screen.make(.allCities)
        #expect(screen.atlas.streets.city == nil, "The choice goes as soon as something else is asked for")
        try await screen.rest(draw: true)
        await work.value
        #expect(carriedOn)
        screen.check("city, All Cities")
    }

    @Test func theLatestRequestWins() async throws {
        let screen = try Screen()
        try await screen.start()
        let stories: [[Request]] = [
            [.city(0), .city(1)], [.dot(2), .allCities], [.city(0), .allCities, .dot(1)], [.city(1), .result(2)],
            [.city(0), .slider(.month), .allCities], [.dot(1), .refresh, .city(2)], [.result(0), .dot(1), .slider(.lifetime)],
            [.city(2), .city(2), .allCities, .allCities]
        ]
        for story in stories {
            // Each begins at All Cities, at rest.
            try await screen.make(.allCities)
            try await screen.rest()
            for request in story { try await screen.make(request) }
            // The last one draws, to see the streets themselves arrive.
            try await screen.rest(draw: story == stories.last)
            screen.check(story.map(\.description).joined(separator: ", "))
        }
    }

    @Test func aClickDuringTheLastStepOfAFlightIsNotLost() async throws {
        let screen = try Screen()
        try await screen.start()
        try await screen.make(.city(0))
        try await screen.rest()
        try await screen.make(.allCities)
        try await screen.interrupt(with: 1)
        try await screen.rest()
        screen.check("city 0, All Cities, and city 1 as it lands")
    }

    @Test func leavingWhileTheMapIsStillZoomingInIsNotAHand() async throws {
        let screen = try Screen()
        try await screen.start()
        try await screen.make(.city(0))
        try await screen.rest()
        // MapKit zooms in on what you clicked, and moves the map once more after you've asked to leave.
        let here = screen.map.visibleMapRect
        let area = MKMapRect(x: here.midX, y: here.midY, width: 100, height: 100)
        screen.coordinator.show(area, clicked: CGPoint(x: 700, y: 300), in: screen.map)
        #expect(screen.coordinator.isGliding)
        try await screen.make(.allCities)
        #expect(screen.coordinator.flight != nil)
        let now = screen.map.visibleMapRect
        screen.map.visibleMapRect = now.offsetBy(dx: now.width * 0.2, dy: 0)
        try await screen.rest()
        screen.check("city 0, a closer look, and All Cities on the way there")
    }

    @Test func aHandOnTheMapWhileWaitingCancelsTheFlight() async throws {
        let screen = try Screen()
        try await screen.start()
        // Both before the flight's first turn and while it's waiting to take off.
        for (hand, wait) in [(Request.hand(2), 20), (.hand(nil), 20), (.hand(2), 0)] {
            try await screen.make(.allCities)
            try await screen.rest()
            try await screen.make(.city(0))
            if wait > 0 { try await Task.sleep(for: .milliseconds(wait)) }
            #expect(screen.coordinator.destination != nil)
            if case .hand(nil) = hand {
                // Out past where the flight began.
                screen.map.setRegion(MKCoordinateRegion(center: .init(latitude: 20, longitude: -60), span: .init(latitudeDelta: 90, longitudeDelta: 120)), animated: false)
                try await screen.rest()
                #expect(screen.atlas.streets.city == nil && screen.coordinator.destination == nil)
            } else {
                try await screen.make(hand)
                try await screen.rest()
                screen.check("city 0, then \(hand) while waiting")
            }
        }
    }

    /// About a minute, so only when asked for, with FLIGHT_SEEDS=1. Worth it after changing how the map gets around.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FLIGHT_SEEDS"] != nil, "Set FLIGHT_SEEDS to run these"),
          arguments: [UInt64(1), 7, 42, 1234, 99_991, 123_456_789])
    func quickRandomRequestsAgreeInTheEnd(_ seed: UInt64) async throws {
        var random = Random(state: seed &* 0x2545F4914F6CDD1D | 1)
        let screen = try Screen()
        try await screen.start()
        var story: [String] = []
        for step in 1...24 {
            let i = Int.random(in: 0..<3, using: &random)
            let request: Request = switch Int.random(in: 0..<9, using: &random) {
            case 0, 1: .city(i)
            case 2: .dot(i)
            case 3: .allCities
            case 4: .result(i)
            case 5: .hand(Bool.random(using: &random) ? i : nil)
            case 6: .slider([.month, .year, .lifetime].randomElement(using: &random)!)
            case 7: .refresh
            default: .allCities
            }
            story.append(request.description)
            try await screen.make(request)
            // Sometimes at once, sometimes while it waits, sometimes after it's taken off, sometimes all the way there.
            switch Int.random(in: 0..<6, using: &random) {
            case 0: break
            case 1: try await Task.sleep(for: .milliseconds(5))
            case 2: try await Task.sleep(for: .milliseconds(40)); story.append("wait")
            case 3: try await Task.sleep(for: .milliseconds(130)); story.append("take off")
            default: try await screen.land(); story.append("land")
            }
            if step % 6 == 0 {
                try await screen.rest(draw: step == 24)
                screen.check("seed \(seed): " + story.suffix(14).joined(separator: ", "))
            }
        }
    }
}
