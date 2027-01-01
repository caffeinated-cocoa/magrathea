import Foundation
import MagratheaKit
import MapKit
import Observation
import Photos
import SwiftUI
import os

/// Counts and timings only. Never log photo locations, dates or identifiers.
/// Watch with: log stream --info --predicate 'subsystem == "com.caffeinatedcocoa.Magrathea2"'
let appLog = Logger(subsystem: "com.caffeinatedcocoa.Magrathea2", category: "map")

/// Where the map opens, once your photos have shown where that is: on everywhere you've been, or at home on the iPhone.
enum Opening {
    static var region: MKCoordinateRegion {
        get { region(in: .standard) }
        set { save(newValue, in: .standard) }
    }

    static func region(in defaults: UserDefaults) -> MKCoordinateRegion {
        guard let saved = defaults.array(forKey: "opening") as? [Double], saved.count == 4 else {
            return MKCoordinateRegion(center: .init(latitude: 38, longitude: -97), span: .init(latitudeDelta: 34, longitudeDelta: 62))
        }
        return MKCoordinateRegion(center: .init(latitude: saved[0], longitude: saved[1]), span: .init(latitudeDelta: saved[2], longitudeDelta: saved[3]))
    }

    static func save(_ region: MKCoordinateRegion, in defaults: UserDefaults) {
        defaults.set([region.center.latitude, region.center.longitude, region.span.latitudeDelta, region.span.longitudeDelta],
                     forKey: "opening")
    }
}

struct MapTarget: Identifiable {
    let id = UUID()
    let region: MKCoordinateRegion
#if os(macOS)
    var adventure: MKMapRect? = nil
#endif
}

extension Photo {
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

@MainActor
protocol PhotoSourceLibrary {
    var status: PHAuthorizationStatus { get }
    func requestAccess() async -> PHAuthorizationStatus
    func observeChanges(_ changed: @escaping @MainActor () -> Void)
    func scan(progress: @escaping @MainActor (Int, Int, ArraySlice<Photo>) -> Void) async throws -> ([Photo], [Photo.ID: Float])
}

@MainActor @Observable
final class Atlas {
    init(index: PhotoIndex? = nil, library: (any PhotoSourceLibrary)? = nil,
         catalog: CityCatalog? = nil, defaults: UserDefaults = .standard) {
        self.index = index
        self.library = library ?? PhotoLibrary()
        self.defaults = defaults
        excluded = Set(defaults.stringArray(forKey: "excluded") ?? [])
        access = self.library.status
        streets = Exploration(catalog: catalog, defaults: defaults)
        covers = Covers(defaults: defaults)
        streets.atlas = self
#if os(macOS)
        sidebar.isShown = { [weak self] in self?.sidebarShown ?? true }
        sidebar.draggedShut = { [weak self] shut in
            guard let self, hasAccess, sidebarHidden != shut else { return }
            sidebarHidden = shut
        }
#endif
    }

    private let library: any PhotoSourceLibrary
    private let defaults: UserDefaults
    private var index: PhotoIndex?
    /// Everything in the index, newest first, and the version of the library it was read for.
    private var stored: (version: Int, read: Task<[Photo], any Error>)?
    private var bounds: Bounds?
    /// A city asked for that the map hasn't reported from yet.
    private var chosen: City?
    private var share = 0.78
    private var scanTask: Task<Void, Never>?
    private var queryTask: Task<Void, Never>?
    private var changeTask: Task<Void, Never>?
    private var needsRefresh = false
    private var started = false
    private var indexReady = false
    private var initialSnapshot: [Photo] = []
    private(set) var scores: [Photo.ID: Float] = [:]

    private(set) var access: PHAuthorizationStatus = .notDetermined
    /// What's being done with the library, and how far along it is.
    private(set) var loading: (title: String, count: String?)?
    /// The same on one line, for where there's only room for one.
    var progress: String? { loading.map { [$0.title, $0.count].compactMap(\.self).joined(separator: " · ") } }
    /// The last reading of the library didn't finish, so nothing more is coming.
    private(set) var readFailed = false
    /// Best photos first. Changes only with the library and exclusions.
    private(set) var mapPhotos: [Photo] = []
    private(set) var mapRevision = 0
    private(set) var libraryVersion = 0
    let streets: Exploration
    let flyby = Flyby()
    let covers: Covers
#if os(macOS)
    let adventures = AdventureBrowse()
    private var trips: TripSnapshot?
    @ObservationIgnored private var preparedTrips: CityList.TripRequest?
    /// Where the map was sent to show Earth, and where that left it.
    @ObservationIgnored private var earthTarget: UUID?
    @ObservationIgnored private var earthRest: MKCoordinateRegion?
    /// Whether the panel was opened by a light on All Cities, which is where closing it goes back to.
    @ObservationIgnored private var isOutFromEarth = false
    /// Where the map was when trips were listed from it, to go back to from one of them.
    @ObservationIgnored private var pickedFrom: MKCoordinateRegion?
    @ObservationIgnored private var adventureVersion: Int?
    /// Nil until cities, trips and adventures can all appear together.
    private var earthContent: Bool?
    var earthReady: Bool { earthContent != nil }
    var earthHasPhotos: Bool { earthContent == true }
    var earthIsLoading: Bool { hasAccess && !earthReady && !readFailed }
    private var browse: PanelBrowse? { didSet { showTripPage() } }
    /// The open trip's place in the city pane, also while one of its adventures is open over it.
    private(set) var tripPage: TripPage?
    @ObservationIgnored private var orderingTrip: Task<Void, Never>?
    /// The trip opened from somewhere other than the list, which brings its row into sight. Counted, so the same one can be again.
    private(set) var revealed: (trip: TripList.Row.ID, turn: Int)?
    private(set) var overview: Overview = .cities
    private(set) var preview: OverviewPreview?
    let pointing = OverviewPointing()
    @ObservationIgnored private var clearings: (places: [Clearing], under: UUID?, lights: NightLights)?
    private(set) var tripStreets: StreetOverlay?
    /// Clears the fog where the open trip's photos are.
    var tripLights: NightLights? { tripClearing?.lights }
    /// How the map frames the trip's open place, whether or not it went there itself.
    private(set) var tripPlaceFrame: MKCoordinateRegion?
    private var tripClearing: (trip: DateInterval, photos: Int, lights: NightLights)?
    @ObservationIgnored private var clearing: Task<Void, Never>?
    @ObservationIgnored private var matchingTrip: Task<Void, Never>?
#endif
    private(set) var total = 0
    /// Everything in the library, with a place or not. Nil until it's been read.
    private(set) var librarySize: Int?
    private(set) var excluded: Set<Photo.ID>
    /// The map is flying somewhere, so anything that can wait should.
    @ObservationIgnored var isFlying = false
#if os(macOS)
    @ObservationIgnored var isMapMoving = false
    /// A destination other than Earth or a picked city. The sidebar follows it on landing.
    @ObservationIgnored private var followsTarget = false
    var sidebarHidden = false {
        didSet {
#if os(macOS)
            if sidebarHidden != oldValue { sidebar.confirmSoon() }
#endif
        }
    }
    @ObservationIgnored let sidebar = SidebarSplit()
    var sidebarShown: Bool { hasAccess && !sidebarHidden }
    /// How much of the window's left the sidebar covers, the same for the list and a city's page.
    var sidebarInset: Double { sidebarShown ? SidebarWidth.margin + SidebarWidth.column : 0 }
#endif
    var problem: String?
    var target: MapTarget?
#if os(macOS)
    /// How much of the map is in sight right now. The map provides it.
    @ObservationIgnored var mapRoom: (() -> MapRoom?)?
#endif
    /// Marked on the map.
    var selection: Photo?
    /// Filling the window.
    private(set) var viewing: Viewing?
    var hasAccess: Bool { access == .authorized || access == .limited }

    func connect() async {
        _ = await library.requestAccess()
        activate()
    }

    func activate() {
        let status = library.status
        guard !started || access != status else { return }
        started = true
        access = status
        appLog.notice("Photos access status \(status.rawValue)")
        scanTask?.cancel()
        changeTask?.cancel()
        queryTask?.cancel()
        scanTask = nil
        selection = nil
        viewing = nil
        flyby.stop()
        loading = nil
        readFailed = false
        indexReady = false
        scores = [:]
        streets.forget()
        libraryVersion += 1
        stored = nil
        initialSnapshot = []
        total = 0
        librarySize = nil
        mapPhotos = []
        mapRevision += 1
#if os(macOS)
        adventures.finding?.cancel()
        adventures.finding = nil
        adventures.snapshot = nil
        trips = nil
        preparedTrips = nil
        adventureVersion = nil
        earthContent = nil
        closePanel()
        adventures.viewer = nil
#endif
        guard hasAccess else {
            if let index {
                Task { try? await index.reconcile([]) }
            }
            return
        }
        // Dates need time zones soon. Read them out of the way, so nothing waits for them on the main thread.
        Task.detached(priority: .userInitiated) {
            PhotoZones.load()
#if os(macOS)
            PlaceNames.load()
#endif
        }
        library.observeChanges { [weak self] in self?.scheduleRefresh() }
        refresh(useCache: status == .authorized)
    }

    private func scheduleRefresh() {
        changeTask?.cancel()
        changeTask = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            if library.status != access { activate() } else { refresh() }
        }
    }

    func refresh(useCache: Bool = false) {
        guard hasAccess else { return }
        guard scanTask == nil else { needsRefresh = true; return }
        loading = ("Loading Photos", nil)
        readFailed = false
        scanTask = Task { [self] in
            defer {
                if !Task.isCancelled {
                    loading = nil
                    scanTask = nil
                    if needsRefresh {
                        needsRefresh = false
                        refresh()
                    }
                }
            }
            do {
                if index == nil {
                    let folder = URL.applicationSupportDirectory.appending(path: "Magrathea", directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    index = try PhotoIndex(path: folder.appending(path: "Photos.sqlite").path)
                }
                guard let index else { return }
                if useCache {
                    let populated = try await index.hasPhotos()
                    try Task.checkCancellation()
                    indexReady = populated
                    // Streets can start from the saved index, without waiting for the scan.
                    if populated { libraryVersion += 1 }
                    appLog.notice("Saved index ready: \(populated)")
                    query()
                }
                let (snapshot, scores) = try await library.scan { [weak self] done, count, batch in
                    guard let self, self.hasAccess, !Task.isCancelled else { return }
                    self.loading = ("Loading Photos", "\(done.formatted()) of \(count.formatted())")
                    self.librarySize = count
                    if !self.indexReady {
                        self.initialSnapshot.append(contentsOf: batch)
                        self.query()
                    }
                }
                try Task.checkCancellation()
                loading = ("Updating Map", nil)
                let changed = try await index.reconcile(snapshot)
                try Task.checkCancellation()
                initialSnapshot = []
                // Photos reports plenty of changes that don't move anything on the map.
                if changed || !indexReady { libraryVersion += 1 }
                indexReady = true
                total = snapshot.count
                self.scores = scores
                // Lights ignore future dates. A photo taken since launch isn't in the future anymore.
                let now = Date.now, previous = streets.reference
                if snapshot.contains(where: { $0.date > previous && $0.date <= now }) { streets.reference = now }
                appLog.notice("Library scan finished with \(snapshot.count) photos")
                if let selection { self.selection = snapshot.first { $0.id == selection.id } }
                if changed, viewing != nil || flyby.isActive {
                    let current = Dictionary(snapshot.lazy.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
                    if var viewer = viewing {
                        let position = viewer.position
                        viewer.photos = viewer.photos.compactMap { current[$0.id] }
                        if viewer.photos.isEmpty {
                            viewing = nil
                        } else {
                            viewer.photo = current[viewer.photo.id] ?? viewer.photos[min(position, viewer.photos.count - 1)]
                            viewing = viewer
                        }
                    }
                    flyby.checkSlides(in: current)
                }
                query()
            } catch {
                if !Task.isCancelled {
                    appLog.error("Library: \(error.localizedDescription)")
                    problem = error.localizedDescription
                    readFailed = true
                }
            }
        }
    }

    /// What the map shows.
    var region: MKCoordinateRegion? {
        bounds.map {
            let width = $0.east - $0.west + ($0.east < $0.west ? 360 : 0)
            return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: ($0.south + $0.north) / 2, longitude: remainder($0.west + width / 2, 360)),
                                      span: MKCoordinateSpan(latitudeDelta: $0.north - $0.south, longitudeDelta: width))
        }
    }

    func moved(to bounds: Bounds, share: Double) {
        self.share = share
        let changed = bounds != self.bounds || chosen != nil
#if os(macOS)
        defer { if earthRest == nil, let target, target.id == earthTarget { earthRest = region } }
        guard changed || followsTarget else { return }
#else
        guard changed else { return }
#endif
        self.bounds = bounds
        chosen = nil
        streets.locate(bounds)
#if os(macOS)
        if followsTarget {
            followsTarget = false
            if streets.city != sidebarCity { streets.showCity(streets.city) }
        }
#endif
    }

#if os(macOS)
    /// Settles the sidebar after a hand gesture. The pointer is where MapKit zooms, often off center.
    func arrive(at point: CLLocationCoordinate2D) {
        guard viewing == nil, selection == nil, adventures.day == nil, openTrip == nil,
              overview == .cities || sidebarCity != nil, let bounds else { return arriveOnTrip(at: point) }
        if streets.city == nil, let region, region.span.longitudeDelta > 1.5 {
            if sidebarCity != nil { closeCity() }
            return
        }
        let underPointer = streets.city(at: point, in: bounds)
        let next = sidebarCity != nil && streets.city != sidebarCity ? streets.city ?? underPointer : underPointer ?? streets.city
        guard let next, next != sidebarCity else { return }
        // Stay with a city whose center is still in view, unless you've zoomed into a smaller one inside it.
        if let current = sidebarCity, streets.city == current,
           next.area >= current.area || !current.contains(next.region.center) { return }
        closePanel()
        streets.showCity(next)
        streets.locate(bounds, preferred: next)
    }
#endif

    private func query(updateAdventures: Bool = false) {
        queryTask?.cancel()
        guard hasAccess, let index else { return }
        let scores = scores
        let ignored = excluded
        let current = mapPhotos
        if !indexReady {
            guard !initialSnapshot.isEmpty else { return }
            let snapshot = initialSnapshot
            queryTask = Task {
                let result = await Task.detached {
                    snapshot.filter { !ignored.contains($0.id) }
                        .sorted { $0.date > $1.date }
                }.value
                guard !Task.isCancelled else { return }
                show(result == current ? nil : result, updateAdventures: updateAdventures)
            }
            return
        }
        queryTask = Task {
            do {
                let stored = try await everything(in: index)
                try Task.checkCancellation()
                let result = await Task.detached {
                    var kept = ignored.isEmpty ? stored : stored.filter { !ignored.contains($0.id) }
                    // The map features photos in this order.
                    if !scores.isEmpty {
                        kept = kept.map { ($0, scores[$0.id] ?? 0) }
                            .sorted { ($0.1, $0.0.date) > ($1.1, $1.0.date) }.map(\.0)
                    }
                    return kept == current ? nil : kept
                }.value
                try Task.checkCancellation()
                show(result, updateAdventures: updateAdventures)
            } catch {
                if !Task.isCancelled {
                    readFailed = true
                    problem = error.localizedDescription
                }
            }
        }
    }

    /// Publishes a new set for the map, or keeps the current one if nothing changed.
    private func show(_ result: [Photo]?, updateAdventures: Bool) {
        if let result {
            mapPhotos = result
            mapRevision += 1
            streets.refreshPlace()
#if os(macOS)
            cancelAdventureWork()
#endif
            appLog.notice("Showing \(result.count) photos")
        }
#if os(macOS)
        if indexReady, result != nil || updateAdventures || adventureVersion != libraryVersion {
            findAdventures()
        }
#endif
    }

    func locations(in bounds: Bounds) async throws -> [Photo]? {
        guard hasAccess, indexReady, let index else { return nil }
        let version = libraryVersion
        let all: [Photo]
        do {
            all = try await everything(in: index)
        } catch {
#if os(macOS)
            if version == libraryVersion, !Task.isCancelled {
                readFailed = true
                problem = error.localizedDescription
            }
#endif
            throw error
        }
        guard version == libraryVersion else { return nil }
        if bounds == .world, excluded.isEmpty { return all }
        return all.filter { bounds.contains($0) && !excluded.contains($0.id) }
    }

    /// Read once for each version of the library, and shared. The map, the city list and each city's streets all want
    /// it, and every copy read from the database has its own identifiers in memory.
    private func everything(in index: PhotoIndex) async throws -> [Photo] {
        let version = libraryVersion
        let read = stored.flatMap { $0.version == version ? $0.read : nil }
            ?? Task { try await index.photos(in: .world, during: nil) }
        stored = (version, read)
        do {
            return try await read.value
        } catch {
            if stored?.read == read { stored = nil }
            throw error
        }
    }

    /// Opens here from now on. Goes there right away if it's somewhere else and you haven't moved the map yet.
    func settle(at home: MKCoordinateRegion) {
        let opened = Opening.region(in: defaults)
        Opening.save(home, in: defaults)
#if os(macOS)
        guard !hasPanel, sidebarCity == nil else { return }
#endif
        // A few new photos hardly change the view, and aren't worth moving the map for.
        let off = max(abs(opened.center.latitude - home.center.latitude) / home.span.latitudeDelta,
                      abs(remainder(opened.center.longitude - home.center.longitude, 360)) / home.span.longitudeDelta)
        let zoom = max(opened.span.longitudeDelta / home.span.longitudeDelta, home.span.longitudeDelta / opened.span.longitudeDelta)
        let moves = off > 0.15 || zoom > 1.2
        guard target == nil, selection == nil, viewing == nil, streets.vicinity == nil, moves else { return }
        // A small library can be ready before the map is.
        if let bounds {
            // The map shows more than was asked for one way or the other, so go by whichever fits closer.
            let zoomed = min((bounds.north - bounds.south) / opened.span.latitudeDelta,
                             (bounds.east - bounds.west + (bounds.east < bounds.west ? 360 : 0)) / opened.span.longitudeDelta)
            guard bounds.contains(latitude: opened.center.latitude, longitude: opened.center.longitude), zoomed > 0.5, zoomed < 1.8 else { return }
        }
        navigate(to: home)
    }

    /// The sidebar can stay on a city while the map frames a place or an outing.
    var sidebarCity: City? {
#if os(macOS)
        streets.cityPage?.city
#else
        return streets.city
#endif
    }

    var sidebarCoverage: Coverage? {
#if os(macOS)
        return sidebarCity.flatMap(streets.coverage(for:))
#else
        return streets.coverage
#endif
    }

    var sidebarDistrict: String? {
        return streets.localDistrict
    }

    /// Returns once the map has landed. Not forever: a flight can't finish in a window that isn't showing.
    func landing() async {
        for _ in 0..<100 where isFlying {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
    }

    /// Whether a city is on the map, and not under the sidebar.
    func shows(_ city: City) -> Bool {
        let center = city.region.center
        return bounds?.contains(latitude: center.latitude, longitude: center.longitude) ?? false
    }

    /// As many of these cities as fit.
    func overview(of cities: [City]) -> MKCoordinateRegion? {
        City.overview(of: cities, share: overviewShare)
    }

    private var overviewShare: Double {
#if os(macOS)
        if let room = mapRoom?(), room.size.width > 0 {
            let earth = room.leading(sidebarInset)
            return earth.visible(besidePanel: false).width / room.size.width
        }
#endif
        return share
    }

    /// Opens on the part of the city you know, if you've been.
    func open(_ city: City) {
        leave(choosing: city)
#if os(macOS)
        streets.showCity(city)
        let room = mapRoom?()?.leading(sidebarInset)
        target = MapTarget(region: city.region(for: mapPhotos, shape: room?.shape(besidePanel: false) ?? 0.92))
#else
        target = MapTarget(region: city.region(for: mapPhotos))
#endif
    }

    /// Sends the map somewhere. Name a city to have it on the sidebar and its streets on the way from now.
    func navigate(to region: MKCoordinateRegion, choosing city: City? = nil) {
        leave(choosing: city)
#if os(macOS)
        if let city { streets.showCity(city) }
        else { followsTarget = true }
#endif
        target = MapTarget(region: region)
    }

#if os(macOS)
    /// Puts away the city's page and its panel, leaving the map where it is.
    func closeCity() {
        leave(choosing: nil)
        streets.showCity(nil)
    }

    /// Closer to cities too near each other to tell apart, until they come apart.
    func zoom(to cities: [City]) {
        let points = cities.map { MKMapPoint($0.region.center) }
        guard let first = points.first else { return }
        let world = MKMapSize.world.width
        let xs = points.map { first.x + remainder($0.x - first.x, world) }, ys = points.map(\.y)
        let west = xs.min()!, east = xs.max()!, north = ys.min()!, south = ys.max()!
        let side = max(east - west, south - north, world / 40_000 * 25)
        var region = MKCoordinateRegion(MKMapRect(x: 0, y: (north + south) / 2 - side * 0.8, width: side * 1.6, height: side * 1.6))
        region.center.longitude = MKMapPoint(x: wrappedX((west + east) / 2), y: (north + south) / 2).coordinate.longitude
        target = MapTarget(region: region)
    }

    func openEarth() {
        closeCity()
        streets.locate(.world)
        let opening = Opening.region(in: defaults)
        // The same for Cities, Trips and Adventures, so the map holds still from one to another.
        let region = earth(fallback: opening) ?? opening
        if let target, target.id == earthTarget, target.region.isSame(as: region), earthRest == nil || self.region?.isSame(as: earthRest!) == true { return }
        let next = MapTarget(region: region)
        (earthTarget, earthRest) = (next.id, nil)
        target = next
    }

    enum Overview: CaseIterable {
        case cities, trips, adventures
    }

    enum OverviewPreview: Equatable {
        case trip(TripList.Row.ID)
        case adventure(Adventure.ID)
    }

    func pickOverview(_ mode: Overview) {
        overview = mode
        openEarth()
    }

    func previewOverview(_ item: OverviewPreview, active: Bool) {
        let allowed = switch item {
        case .trip: overview == .trips
        case .adventure: overview == .adventures
        }
        if active, allowed, sidebarCity == nil, openTrip == nil, !hasPanel || pickedTrips != nil, !isMapMoving, !isFlying { preview = item }
        else if !active, preview == item { preview = nil }
    }

    func clearOverviewPreview() { preview = nil }

    func earth(fallback: MKCoordinateRegion? = nil) -> MKCoordinateRegion? {
        let cities = streets.visits.map(\.city), usual = overview(of: cities) ?? fallback
        // Keep the usual view when it already shows the stops. If it doesn't, give each broad area a vote.
        guard streets.remotePlaces.contains(where: { place in
            guard let usual else { return true }
            let coordinate = place.center.coordinate
            return abs(coordinate.latitude - usual.center.latitude) >= usual.span.latitudeDelta / 2 ||
                abs(remainder(coordinate.longitude - usual.center.longitude, 360)) >= usual.span.longitudeDelta / 2
        }) else { return usual }
        return City.overview(of: cities, share: overviewShare, including: RemotePlace.overview(streets.remotePlaces)) ?? usual
    }
#endif

    /// Puts away what belongs to where the map has been.
    private func leave(choosing city: City?) {
#if os(macOS)
        closePanel()
        followsTarget = false
        isOutFromEarth = false
#endif
        // Going somewhere leaves the photo.
        closeViewer()
        flyby.stop()
        choose(city)
        streets.select(nil)
        selection = nil
    }

    /// The best photo, by the same scores the map uses.
    func best(_ photos: [Photo]) -> Photo? {
        photos.max { (scores[$0.id] ?? 0, $0.date) < (scores[$1.id] ?? 0, $1.date) }
    }

    /// The latest request wins. A city asked for earlier, that the map never got to, goes with its request.
    private func choose(_ city: City?) {
        if let city {
            chosen = city
            streets.locate(city.bounds, preferred: city)
        } else if chosen != nil {
            chosen = nil
            if let bounds { streets.locate(bounds) }
        }
    }

    func focus(_ photo: Photo) {
#if os(macOS)
        closePanel()
        followsTarget = true
#endif
        choose(nil)
        streets.select(nil)
        selection = photo
        target = MapTarget(region: MKCoordinateRegion(center: photo.coordinate,
                                                    latitudinalMeters: 450, longitudinalMeters: 450))
    }

    /// The time where it was taken.
    func timeZone(for photo: Photo) -> TimeZone {
        PhotoZones.zone(at: photo.coordinate)
    }

    /// Everything you took that day, by the clock at `place` or else in the city on the map, newest first.
    private func photos(on date: Date, at place: CLLocationCoordinate2D?) async throws -> [Photo] {
        let calendar = place.map { Calendar.gregorian(in: PhotoZones.zone(at: $0)) }
            ?? streets.city?.calendar ?? .current
        guard let index, indexReady, let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        return try await index.photos(in: .world, during: day.start..<day.end).filter { !excluded.contains($0.id) }
    }

    /// Opens a photo from where you clicked. Without a set to step through, that's the rest of its day.
    func view(_ photo: Photo, among photos: [Photo]? = nil, from origin: PhotoOrigin? = nil) {
        guard !excluded.contains(photo.id) else { return }
        flyby.stop()
        selection = nil
        let session = UUID()
        let available = photos?.filter { !excluded.contains($0.id) } ?? [photo]
        viewing = Viewing(session: session, photo: photo,
                          photos: available.contains(photo) ? available : [photo],
                          origin: origin, opened: photo.id)
        guard photos == nil else { return }
        let version = libraryVersion
        Task {
            guard let day = try? await self.photos(on: photo.date, at: photo.coordinate), viewing?.session == session,
                  version == libraryVersion, day.contains(photo) else { return }
            viewing?.photos = day.reversed()
        }
    }

    func neighbor(_ offset: Int) -> Photo? {
        viewing?.neighbor(offset)
    }

    func canStep(_ offset: Int) -> Bool { neighbor(offset) != nil }

    func step(_ offset: Int) {
        if let next = neighbor(offset) { viewing?.photo = next }
    }

    func closeViewer() {
        viewing = nil
    }

    func playDay(_ date: Date, at place: CLLocationCoordinate2D? = nil) async {
        let version = libraryVersion
        do {
            let slides = try await photos(on: date, at: place)
            guard version == libraryVersion, hasAccess, viewing == nil, !slides.isEmpty else { return }
            flyby.start(photos: slides, atlas: self)
        } catch {
            problem = error.localizedDescription
        }
    }

    func exclude(_ photo: Photo) {
        guard excluded.insert(photo.id).inserted else { return }
        if var current = viewing, current.photos.contains(where: { $0.id == photo.id }) {
            if current.photo.id == photo.id, let next = current.neighbor(1) ?? current.neighbor(-1) { current.photo = next }
            current.photos.removeAll { $0.id == photo.id }
            viewing = current.photos.isEmpty ? nil : current
        }
        libraryVersion += 1
        defaults.set(Array(excluded), forKey: "excluded")
        selection = nil
#if os(macOS)
        adventures.finding?.cancel()
        adventures.finding = nil
        if adventures.detail?.day.photos.contains(where: { $0.id == photo.id }) == true
            || adventures.prepared?.photos.contains(where: { $0.id == photo.id }) == true {
            cancelAdventureWork()
            adventures.prepared = nil
        }
        adventures.snapshot?.hide(photo, excluded: excluded, scores: scores)
        orderTripPage()
        if let opened = adventures.detail, adventurePhotos(opened).count < Adventures.fewestPhotos { discardAdventure() }
#endif
        query(updateAdventures: true)
    }

    func restore() {
        excluded.removeAll()
        libraryVersion += 1
        defaults.removeObject(forKey: "excluded")
        query(updateAdventures: true)
    }

#if os(macOS)
    func findAdventures() {
        guard hasAccess, indexReady else { return }
        adventures.finding?.cancel()
        let revision = mapRevision, version = libraryVersion
        let first = !earthReady
        let catalog = streets.catalog
        let generation = catalog.generation
        let photos = mapPhotos
        let cities = catalog.cities
        let scores = scores
        adventures.finding = Task { [weak self] in
            defer {
                if !Task.isCancelled, let self {
                    adventures.finding = nil
                    // The catalog can change without issuing a new library read.
                    if generation != catalog.generation, version == libraryVersion { findAdventures() }
                }
            }
            do {
                if !first {
                    try await Task.sleep(for: .milliseconds(180))
                    await self?.browseRest()
                }
                try Task.checkCancellation()
                if first {
                    // How many there are shouldn't wait for the streets that some are named for.
                    let work = Task.detached(priority: .userInitiated) {
                        let entries = try AdventureBrowse.find(photos, cities: cities, streets: false)
                        return AdventureBrowse.Snapshot(entries, cities: cities, scores: scores)
                    }
                    let snapshot = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    guard let self, !Task.isCancelled, version == libraryVersion, mapRevision == revision,
                          catalog.generation == generation, hasAccess else { return }
                    adventures.snapshot = snapshot
                    adventureVersion = version
                    revealEarth()
                }
                let work = Task.detached(priority: .utility) {
                    let entries = try AdventureBrowse.find(photos, cities: cities)
                    return AdventureBrowse.Snapshot(entries, cities: cities, scores: scores)
                }
                let snapshot = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                let entries = snapshot.entries
                await self?.browseRest()
                guard let self, !Task.isCancelled, version == libraryVersion, mapRevision == revision, catalog.generation == generation,
                      hasAccess else { return }
                if let day = adventures.detail?.day, !entries.contains(where: { $0.id == day.id }) {
                    // An outing can fall off the short list when a stronger one arrives. Keep the
                    // open day unless its own evidence has changed.
                    let missing = await Task.detached(priority: .utility) {
                        var missing = Set(day.photos)
                        for photo in photos {
                            missing.remove(photo)
                            if missing.isEmpty { break }
                        }
                        return missing
                    }.value
                    guard !Task.isCancelled, version == libraryVersion, mapRevision == revision, catalog.generation == generation,
                          hasAccess else { return }
                    if adventures.detail?.id == day.id {
                        adventures.frameWhenReady = false
                        if !missing.isEmpty {
                            updateAdventureViewer(with: day.photos.filter { !missing.contains($0) })
                            discardAdventure()
                        }
                    }
                }
                adventures.snapshot = snapshot
                adventureVersion = version
                revealEarth()
                if let previous = adventures.detail {
                    let next = entries.first { $0.id == previous.id } ?? previous
                    adventures.detail = next
                    updateAdventureViewer(with: next.day.photos)
                    // Against what's drawn, not the last list: a redraw may have been cut short.
                    if adventures.prepared?.day != next.id || adventures.prepared?.photos != next.day.photos || adventures.frameWhenReady {
                        prepareAdventure(next.day)
                    }
                }
            } catch {
                guard let self, !Task.isCancelled, version == libraryVersion, mapRevision == revision,
                      catalog.generation == generation, hasAccess else { return }
                if adventures.snapshot == nil { adventures.snapshot = .init([], cities: [], scores: [:]) }
                adventureVersion = version
                revealEarth()
            }
        }
    }

    enum BrowseList: Equatable {
        case city(City)
        case trips(City)
        /// The trips under one dot or line on Trips.
        case picked(title: String, trips: [TripList.Row.ID])
    }

    enum AdventureBack {
        case list(BrowseList)
        case place(AdventureBrowse.Place)
        case trip(TripDetail, back: BrowseList?, place: Int?)
    }

    private enum PanelBrowse {
        case list(BrowseList)
        case adventure(back: AdventureBack?)
        case trip(TripDetail, back: BrowseList?, place: Int?)
    }

    /// A day keeps its source list in the panel so it can come back exactly where it was.
    var panelList: BrowseList? {
        switch browse {
        case .list(let list), .adventure(back: .list(let list)): list
        case .trip(_, let list?, _): list
        default: nil
        }
    }

    /// The trips listed from the map, whose lines stay lit.
    private var pickedTrips: [TripList.Row.ID]? {
        if case .list(.picked(_, let trips)) = browse { return trips }
        return nil
    }

    var adventureBack: AdventureBack? {
        if case .adventure(let back) = browse { return back }
        return nil
    }

    /// Whether there's anything beside the sidebar. A journey has nothing but the map, or the list it was picked from.
    var hasPanel: Bool {
        if case .trip(_, let back, let place) = browse { return back != nil || place != nil }
        return browse != nil || streets.vicinity != nil
    }

    /// Closes the day without changing the city or moving the map.
    func closeAdventure() {
        guard adventures.day != nil else { return }
        if case .trip = adventureBack {
            reopenTrip()
            return closeTrip()
        }
        let returningToOverview = adventureBack == nil && sidebarCity == nil && overview == .adventures
        browse = nil
        clearAdventureRoute()
        if returningToOverview { openEarth() }
    }

    func closePanel() {
        clearBrowse()
        streets.select(nil)
    }

    /// Opens the photos at a light outside your cities, and says where to look.
    func open(_ place: RemotePlace) -> MKMapRect? {
        selection = nil
        guard let area = streets.select(place) else { return nil }
        clearBrowse()
        if sidebarCity == nil {
            isOutFromEarth = true
            // The map's about to leave, even if it's asked back before it has got anywhere.
            earthTarget = nil
        }
        return area
    }

    /// Closes the panel, and goes back out if a light on All Cities is what brought you here.
    func closePlace() {
        let returning = isOutFromEarth && sidebarCity == nil
        closePanel()
        if returning { openEarth() }
    }

    /// Keeps the place just picked on the map, if there was one.
    func clearBrowse() {
        clearOverviewPreview()
        if adventures.day != nil { clearAdventureRoute() }
        matchingTrip?.cancel()
        matchingTrip = nil
        tripStreets = nil
        clearing?.cancel()
        tripClearing = nil
        browse = nil
    }

    private func discardAdventure() {
        switch adventureBack {
        case .list: backToAllAdventures()
        case .trip: backToTrip()
        default: closeAdventure()
        }
    }

    /// Escape works one layer at a time.
    func dismiss() -> Bool {
        if viewing != nil { closeViewer() }
        else if flyby.isActive { flyby.stop() }
        else if selection != nil { selection = nil }
        else if openTrip != nil { leaveTrip() }
        else if adventures.day != nil {
            if case .trip = adventureBack { backToTrip() } else { closeAdventure() }
        }
        else if hasPanel { closePlace() }
        else if sidebarCity != nil { openEarth() }
        else { return false }
        return true
    }

    /// The days with a photo among a place's, newest first.
    func adventures(at spot: Vicinity) -> [AdventureBrowse.Entry] {
        if let city = spot.city { return adventures(in: city) }
        return adventures(among: spot.photos)
    }

    func adventures(among photos: [Photo]) -> [AdventureBrowse.Entry] {
        guard let list = adventureList else { return [] }
        let ids = Set(photos.compactMap { adventures.days[$0.id] })
        return ids.isEmpty ? [] : list.filter { ids.contains($0.id) }.sorted { $0.day.day > $1.day.day }
    }

    func adventures(in city: City) -> [AdventureBrowse.Entry] {
        adventureList?.filter { $0.cities.contains(city.id) }.sorted { $0.day.day > $1.day.day } ?? []
    }

    static func recentAdventures(_ entries: [AdventureBrowse.Entry]) -> [AdventureBrowse.Entry] {
        // Better-supported walks first; the full list keeps every day in date order.
        Array(entries.lazy.filter { !$0.isSparseTransfer }.prefix(3))
    }

    func showAllAdventures(in city: City) {
        showList(.city(city))
    }

    /// Opens the same city page and list as View All, in one trip from a count.
    func openAdventureCount(_ city: City) {
        open(city)
        showAllAdventures(in: city)
    }

    func openAdventureCounts(_ cities: [City]) {
        guard case .adventures(let counts, _) = earthMap else { return zoom(to: cities) }
        let ids = Set(cities.map(\.id))
        if let city = CountGroup.destination(counts.filter { ids.contains($0.city.id) }) {
            openAdventureCount(city)
        } else {
            zoom(to: cities)
        }
    }

    func showAllTrips(in city: City) { showList(.trips(city)) }

    /// Several trips under a click on Trips, listed beside the map, which stays where it is.
    func showTrips(_ trips: [TripList.Row.ID], titled title: String) {
        guard overview == .trips, sidebarCity == nil, openTrip == nil else { return }
        let list = BrowseList.picked(title: title, trips: trips)
        guard panelList != list else { return }
        showList(list)
        // The panel may have come up under the pointer, and what it was on is no longer pointed at.
        pointing.trips = []
        pickedFrom = region.map(Self.asking)
    }

    private func showList(_ list: BrowseList) {
        closePanel()
        closeViewer()
        flyby.stop()
        selection = nil
        followsTarget = false
        browse = .list(list)
    }

    /// What to ask the map for to come back to what it shows. MapKit centers on the middle of the view, which from far
    /// out isn't the middle of the latitudes, and a little less tall lets the width decide how far out.
    private static func asking(_ seen: MKCoordinateRegion) -> MKCoordinateRegion {
        func y(_ latitude: Double) -> Double { MKMapPoint(CLLocationCoordinate2D(latitude: max(-85, min(85, latitude)), longitude: 0)).y }
        let half = seen.span.latitudeDelta / 2
        var region = seen
        region.center.latitude = MKMapPoint(x: 0, y: (y(seen.center.latitude + half) + y(seen.center.latitude - half)) / 2).coordinate.latitude
        region.span.latitudeDelta *= 0.9
        return region
    }

    func backToAllAdventures() {
        guard case .list(let list) = adventureBack else { return }
        browse = .list(list)
        clearAdventureRoute()
    }

    /// Opens a day from a place's panel.
    func chooseAdventure(_ id: Adventure.ID, from spot: Vicinity, scroll: Double = 0, expanded: Bool = false) {
        let place = AdventureBrowse.Place(spot: spot, name: streets.place, region: region, revision: mapRevision,
                                          scroll: scroll, expanded: expanded)
        openAdventure(id, back: .place(place))
    }

    /// Back from a day to the place it was opened from.
    func backToPlace() {
        guard case .place(let place) = adventureBack else { return }
        adventures.returning = place
        // The panel first, so it doesn't slide away and back.
        streets.restore(place.spot, named: place.name)
        closeAdventure()
        if let region = place.region { target = MapTarget(region: region) }
        // Photos may have been hidden or added in the meantime.
        if place.revision != mapRevision { streets.refreshPlace() }
    }

    func chooseAdventure(_ id: Adventure.ID) {
        openAdventure(id, back: nil)
    }

    /// Opens a day from a trip's place.
    func chooseTripAdventure(_ id: Adventure.ID) {
        switch browse {
        case .trip(let detail, let back, let place): openAdventure(id, back: .trip(detail, back: back, place: place))
        case .adventure(let back): openAdventure(id, back: back)
        default: break
        }
    }

    /// Back from a day to the trip it was opened from.
    func backToTrip() {
        guard case .trip = adventureBack else { return }
        reopenTrip()
        if let detail = openTrip { frameTrip(detail, place: tripPlace) }
        // The time range may have moved on in the meantime.
        updateOverviewRange()
    }

    private func reopenTrip() {
        guard case .trip(let detail, let back, let place) = adventureBack else { return }
        browse = .trip(detail, back: back, place: place)
        clearAdventureRoute()
    }

    func chooseOverviewAdventure(_ id: Adventure.ID) {
        if adventures.day == id { closeAdventure() }
        else { chooseAdventure(id) }
    }

    func updateOverviewRange() {
        clearOverviewPreview()
        if let trip = openTrip, trip.row.trip.end < (streets.cutoff ?? .distantPast) || trip.row.trip.end > streets.reference {
            closeTrip(returning: tripBack != nil)
        }
        if let pickedTrips, tripYears(among: pickedTrips).isEmpty { closePanel() }
        if overview == .adventures, sidebarCity == nil, let id = adventures.day,
           adventureList?.contains(where: { $0.id == id }) == false {
            closeAdventure()
        }
    }

    func chooseListedAdventure(_ id: Adventure.ID) {
        guard case .city(let city) = panelList, adventures(in: city).contains(where: { $0.id == id }) else { return }
        openAdventure(id, back: .list(.city(city)))
    }

    private func openAdventure(_ id: Adventure.ID, back: AdventureBack?) {
        guard let entry = adventureList?.first(where: { $0.id == id }) else { return }
        if openTrip != nil {
            // A trip's streets are kept for when it comes back.
            if case .trip = back {} else { clearBrowse() }
        }
        clearOverviewPreview()
        browse = .adventure(back: back)
        followsTarget = false
        flyby.stop()
        closeViewer()
        streets.select(nil)
        selection = nil
        // The last day stays on the map until this one's ready.
        cancelAdventureWork()
        if target?.adventure != nil { target = nil }
        if adventures.day != id { adventures.opening = AdventureTrace.Opening() }
        adventures.detail = entry
        adventures.frameWhenReady = true
        if adventures.finding == nil, adventurePhotos(entry).count == entry.day.photos.count { prepareAdventure(entry.day) }
    }

    func adventureMapMovement(_ moving: Bool, byHand: Bool) {
        isMapMoving = moving
        if moving { clearOverviewPreview() }
        if byHand {
            earthTarget = nil
            // Keep the requested day; only the automatic camera request is superseded.
            adventures.frameWhenReady = false
            followsTarget = false
        }
    }

    func mapRest() async {
        for _ in 0..<100 where isMapMoving || isFlying {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
    }

    private func browseRest() async {
        while isMapMoving || isFlying {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
    }

    func prepareTrips(from list: CityList) async {
        guard let request = list.tripRequest(self), request.version == libraryVersion, preparedTrips != request,
              hasAccess, indexReady, let index else { return }
        let first = !earthReady
        if !first { await browseRest() }
        let journeys = list.journeys, cities = streets.catalog.cities, familiar = list.familiar
        let scores = scores, excluded = excluded
        do {
            let photos = try await everything(in: index)
            if !first { await browseRest() }
            guard !Task.isCancelled, request.version == libraryVersion, list.tripRequest(self) == request, preparedTrips != request else { return }
            let work = Task.detached(priority: .utility) {
                let photos = excluded.isEmpty ? photos : photos.filter { !excluded.contains($0.id) }
                let home = familiar.filter(\.isAroundHome).map(\.city)
                let years = try TripList.prepare(journeys.map(\.dates), photos: photos, cities: cities, home: home, scores: scores)
                return try TripSnapshot(years, journeys: journeys, photos: photos, familiar: familiar, cities: cities, scores: scores)
            }
            let snapshot = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            if !first { await browseRest() }
            guard !Task.isCancelled, request.version == libraryVersion, list.tripRequest(self) == request else { return }
            trips = snapshot
            if let current = openTrip {
                if let detail = snapshot.details[current.row.id], !detail.photos.isEmpty {
                    let focus = tripPlace.flatMap { detail.groups.indices.contains($0) ? $0 : nil } ?? detail.destination
                    let back = tripBack
                    browse = .trip(detail, back: back, place: focus)
                    prepareTripStreets(detail, place: focus)
                } else {
                    closeTrip()
                }
            }
        } catch {
            guard !Task.isCancelled, request.version == libraryVersion else { return }
            if trips == nil { trips = .empty }
        }
        preparedTrips = request
        revealEarth()
    }

    private func revealEarth() {
        guard preparedTrips?.version == libraryVersion, adventureVersion == libraryVersion else { return }
        earthContent = !mapPhotos.isEmpty
    }

    var tripYears: [TripList.Year] { tripYears(in: nil) }
    var searchTripRows: [TripList.Row] { trips?.years.flatMap(\.rows) ?? [] }
    var searchTripPlaces: [TripList.Row.ID: [String]] { trips?.searchPlaces ?? [:] }

    func tripYears(in city: City?) -> [TripList.Year] {
        guard let trips else { return [] }
        let years = TripList.visible(trips.years, since: streets.cutoff, until: streets.reference)
        guard let city, let visits = trips.visits[city.id] else { return city == nil ? years : [] }
        return years.compactMap { year in
            let rows = year.rows.filter { visits.contains($0.id) }
            return rows.isEmpty ? nil : TripList.Year(year: year.year, rows: rows)
        }
    }

    var worldwideYears: [AdventureBrowse.Year] {
        adventures.snapshot?.visible(since: streets.cutoff, until: streets.reference) ?? []
    }

    var earthCounts: (trips: Int?, adventures: Int?) {
        guard earthReady else { return (nil, nil) }
        return (tripYears.reduce(0) { $0 + $1.rows.count }, worldwideYears.reduce(0) { $0 + $1.rows.count })
    }

    func tripYears(among ids: [TripList.Row.ID]) -> [TripList.Year] {
        let ids = Set(ids)
        return tripYears.compactMap { year in
            let rows = year.rows.filter { ids.contains($0.id) }
            return rows.isEmpty ? nil : TripList.Year(year: year.year, rows: rows)
        }
    }

    func chooseTrip(_ id: TripList.Row.ID) {
        chooseTrip(id, in: sidebarCity, back: listBehindTrip(id))
    }

    /// Opens a trip found by search as its row in Trips would. A trip outside the time range has no row to open from, and
    /// only All Time always includes it, so the range goes back to All Time.
    func openSearchedTrip(_ id: TripList.Row.ID) {
        guard let trips, trips.details[id] != nil else { return }
        if id.end < (streets.cutoff ?? .distantPast) || id.end > streets.reference {
            streets.window = .lifetime
        }
        pickOverview(.trips)
        chooseTrip(id, in: nil, back: nil)
        reveal(id)
    }

    /// Opens a trip from its line or dot on the map.
    func chooseTripOnMap(_ id: TripList.Row.ID) {
        chooseTrip(id)
        reveal(id)
    }

    private func reveal(_ id: TripList.Row.ID) {
        if openTrip?.row.id == id { revealed = (id, (revealed?.turn ?? 0) + 1) }
    }

    func chooseCityTrip(_ id: TripList.Row.ID, in city: City) {
        chooseTrip(id, in: city, back: nil)
    }

    private func chooseTrip(_ id: TripList.Row.ID, in city: City?, back: BrowseList?) {
        guard let trips, let detail = trips.details[id], id.end >= (streets.cutoff ?? .distantPast), id.end <= streets.reference,
              city.map({ trips.visits[$0.id]?.contains(id) == true }) ?? (overview == .trips) else { return }
        if openTrip?.row.id == id { return closeTrip(returning: back != nil) }
        clearBrowse()
        closeViewer()
        flyby.stop()
        selection = nil
        choose(nil)
        followsTarget = false
        streets.select(nil)
        let place = city.flatMap(detail.place(in:)) ?? detail.destination
        browse = .trip(detail, back: back, place: place)
        frameTrip(detail, place: place)
        prepareTripStreets(detail, place: place)
    }

    /// The list of trips that Back returns to. A row in the sidebar can be a trip that isn't on a list from the map.
    private func listBehindTrip(_ id: TripList.Row.ID) -> BrowseList? {
        switch tripBack ?? panelList {
        case .trips(let city): .trips(city)
        case .picked(let title, let trips) where trips.contains(id): .picked(title: title, trips: trips)
        default: nil
        }
    }

    var openTrip: TripDetail? {
        if case .trip(let detail, _, _) = browse { return detail }
        return nil
    }

    var tripBack: BrowseList? {
        if case .trip(_, let back, _) = browse { return back }
        return nil
    }

    var tripPlace: Int? {
        if case .trip(_, _, let place) = browse { return place }
        return nil
    }

    func showTripPlace(_ index: Int) {
        guard let detail = openTrip, detail.groups.indices.contains(index) else { return }
        goToTripPlace(detail, index)
    }

    /// One of the open trip's places, picked on the map.
    func showTripPlace(at point: MKMapPoint) {
        guard let detail = openTrip else { return }
        let near = detail.groups.indices.filter { detail.groups[$0].isDestination }
            .min { detail.groups[$0].center.distance(to: point) < detail.groups[$1].center.distance(to: point) }
        if let index = near ?? detail.groups.indices.first { goToTripPlace(detail, index) }
    }

    /// Zoomed in by hand on one of the open trip's places, it opens right there, and the map stays where it is.
    private func arriveOnTrip(at point: CLLocationCoordinate2D) {
        guard viewing == nil, let detail = openTrip, detail.journey != nil, let bounds, let region else { return }
        let here = MKMapPoint(point)
        let near = detail.groups.indices.compactMap { i in
            detail.groups[i].photos.lazy.filter(bounds.contains).map { MKMapPoint($0.coordinate).distance(to: here) }.min().map { (i, $0) }
        }.min { $0.1 < $1.1 }
        guard let (index, _) = near, index != tripPlace else { return }
        let frame = tripFrame(detail, place: index)
        // Near enough that its streets show, a little before the line would come back.
        guard region.span.longitudeDelta < frame.span.longitudeDelta * 2.4 else { return }
        browse = .trip(detail, back: tripBack, place: index)
        tripPlaceFrame = frame
        prepareTripStreets(detail, place: index)
    }

    /// Zoomed out by hand from one of them, back to where the whole journey shows, its pane closes and the map stays where it is.
    func pulledBack() {
        guard let detail = openTrip, canShowWholeTrip else { return }
        browse = .trip(detail, back: tripBack, place: nil)
        tripPlaceFrame = nil
        prepareTripStreets(detail, place: nil)
    }

    /// Whether you're at one of the places of a trip with a journey to go back out to. From a city's page, you go back to that.
    var canShowWholeTrip: Bool { tripPlace != nil && openTrip?.journey != nil && sidebarCity == nil }

    func showWholeTrip() {
        if let detail = openTrip { goToTripPlace(detail, nil) }
    }

    /// Closes one layer of the open trip: from a place to its journey, and from there to wherever it was opened.
    func leaveTrip() {
        if canShowWholeTrip { showWholeTrip() } else { closeTrip(returning: tripBack != nil) }
    }

    /// Keeps the city pane on the place that's open.
    private func showTripPage() {
        let open: (trip: TripDetail, place: Int)? = switch browse {
        case .trip(let detail, _, let place?), .adventure(back: .trip(let detail, _, let place?)): (detail, place)
        default: nil
        }
        guard let open else {
            orderingTrip?.cancel()
            if tripPage != nil { tripPage = nil }
            return
        }
        let current = tripPage.flatMap { $0.trip.row.id == open.trip.row.id && $0.place == open.place ? $0 : nil }
        guard current == nil || current?.trip.photos != open.trip.photos else { return }
        let group = open.trip.groups[open.place]
        tripPage = TripPage(trip: open.trip, place: open.place, album: current?.album ?? Vicinity(place: group, on: open.trip, photos: nil),
                            dates: TripPage.dates(of: group, on: open.trip), coverage: current?.coverage,
                            isLoadingStreets: current?.isLoadingStreets ?? TripPage.isMeasured(group))
        orderTripPage()
    }

    private func orderTripPage() {
        guard let page = tripPage else { return }
        let trip = page.trip, group = page.group, scores = scores, excluded = excluded
        orderingTrip?.cancel()
        orderingTrip = Task { [weak self] in
            let album = await Task.detached(priority: .userInitiated) {
                Vicinity(place: group, on: trip, photos: excluded.isEmpty ? group.photos : group.photos.filter { !excluded.contains($0.id) }, scores: scores)
            }.value
            guard !Task.isCancelled, let self, tripPage?.id == page.id else { return }
            tripPage?.album = album
            guard let cover = album.cover, await PhotoLibrary.image(for: cover.id, pixels: 680, network: false) != nil,
                  !Task.isCancelled, tripPage?.id == page.id else { return }
            tripPage?.hasPicture = true
        }
    }

    private func goToTripPlace(_ detail: TripDetail, _ place: Int?) {
        closeViewer()
        browse = .trip(detail, back: tripBack, place: place)
        frameTrip(detail, place: place)
        prepareTripStreets(detail, place: place)
    }

    func closeTrip(returning: Bool = false) {
        guard openTrip != nil else { return }
        let back = tripBack
        closePanel()
        if returning, let back { browse = .list(back) }
        if returning, case .picked = back {
            // Back to where the map was, with the list still up.
            streets.locate(.world)
            if let pickedFrom { target = MapTarget(region: pickedFrom) }
        } else if let city = sidebarCity {
            let room = mapRoom?()?.leading(sidebarInset)
            let region = city.region(for: mapPhotos, shape: room?.shape(besidePanel: false) ?? 0.92)
            target = MapTarget(region: returning ? room?.framing(region) ?? region : region)
        } else {
            openEarth()
        }
    }

    private func frameTrip(_ detail: TripDetail, place: Int?) {
        let frame = tripFrame(detail, place: place)
        tripPlaceFrame = place == nil ? nil : frame
        target = MapTarget(region: frame)
    }

    private func tripFrame(_ detail: TripDetail, place: Int?) -> MKCoordinateRegion {
        let room = mapRoom?()?.leading(sidebarInset), besidePanel = place != nil || tripBack != nil
        let region = detail.region(at: place, familiar: mapPhotos, room: room.map { $0.visible(besidePanel: besidePanel).size }.flatMap { $0.width > 100 && $0.height > 100 ? $0 : nil } ?? CGSize(width: 745, height: 810),
                                   covered: TimeSlider.covered(streets.window, padding: 16))
        var frame = room?.framing(region, besidePanel: besidePanel) ?? region
        // MapKit can only show half the world across, including the extra room for the panel.
        frame.span.longitudeDelta = min(180, frame.span.longitudeDelta)
        frame.span.latitudeDelta = min(180, frame.span.latitudeDelta)
        return frame
    }

    /// A click on the open trip's streets or lights goes in to the photos around there.
    func tripArea(around center: MKMapPoint, radius: Double) -> MKMapRect? {
        let points = photosForMap.map { MKMapPoint($0.coordinate) }.filter { $0.distance(to: center) <= radius }
        guard let first = points.first else { return nil }
        let area = points.dropFirst().reduce(MKMapRect(origin: first, size: .init())) { $0.union(MKMapRect(origin: $1, size: .init())) }
        let edge = 80 * MKMapPointsPerMeterAtLatitude(center.coordinate.latitude)
        return area.insetBy(dx: -edge, dy: -edge)
    }

    private func prepareTripStreets(_ detail: TripDetail, place: Int?) {
        matchingTrip?.cancel()
        tripStreets = nil
        clearing?.cancel()
        if tripClearing?.trip != detail.row.id || tripClearing?.photos != detail.photos.count {
            tripClearing = nil
            let work = Task.detached(priority: .userInitiated) { detail.lights }
            clearing = Task { [weak self] in
                let lights = await work.value
                guard let self, !Task.isCancelled, openTrip?.row.id == detail.row.id else { return }
                tripClearing = (detail.row.id, detail.photos.count, lights)
            }
        }
        guard let group = place.map({ detail.groups[$0] }) ?? (detail.groups.count == 1 ? detail.groups.first : nil),
              let city = group.city, let url = city.fileURL else { return }
        let work = Task.detached(priority: .userInitiated) {
            let network = try StreetNetwork(data: Data(contentsOf: url, options: .mappedIfSafe))
            let history = try StreetHistory(city: city, network: network, photos: group.photos)
            try Task.checkCancellation()
            let coverage = Coverage(segments: history.segments, nearby: history.nearby, since: nil)
            return (StreetOverlay(segments: history.segments, visits: history.visits, cutoff: nil,
                                  referenceDate: detail.row.trip.end, selected: [], geometry: history.geometry, places: history.places,
                                  explored: history.explored, whole: city.whole, city: city), coverage)
        }
        matchingTrip = Task { [weak self] in
            let found = try? await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled else { return }
            tripStreets = found?.0
            if tripPage?.trip.row.id == detail.row.id, tripPage?.place == place {
                if tripPage?.isMeasured == true { tripPage?.coverage = found?.1 }
                tripPage?.isLoadingStreets = false
            }
            matchingTrip = nil
        }
    }

    func cityTrip(_ row: TripList.Row, in city: City) -> TripDetail.CityRow? { trips?.details[row.id]?.cityRows[city.id] }

    var overviewJourneys: [TripJourney] {
        guard overview == .trips, sidebarCity == nil, openTrip == nil, let trips else { return [] }
        return tripYears.flatMap(\.rows).compactMap { trips.journeys[$0.id] }
    }

    var earthMap: OverviewMap? {
        guard sidebarCity == nil, adventures.detail == nil, openTrip == nil, earthReady else { return nil }
        switch overview {
        case .cities:
            return nil
        case .trips:
            return .trips(overviewJourneys, highlighted: highlightedTrips)
        case .adventures:
            let cityByDay = adventures.snapshot?.cityByDay ?? [:]
            var totals: [City.ID: Int] = [:]
            for year in worldwideYears {
                for row in year.rows {
                    if let city = cityByDay[row.id] { totals[city, default: 0] += 1 }
                }
            }
            let counts = streets.catalog.cities.compactMap { city in totals[city.id].map { OverviewMap.Count(city: city, entries: $0) } }
            let highlighted = if case .adventure(let id) = preview { cityByDay[id] } else { nil as City.ID? }
            return .adventures(counts, highlighted: highlighted)
        }
    }

    private struct Clearing: Equatable {
        let id: String
        let point: MKMapPoint
        let days: Int
        static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.days == b.days && a.point.x == b.point.x && a.point.y == b.point.y }
    }

    /// Where the fog opens on Trips and Adventures: where they went. As on Cities, but the lights stay dark.
    var overviewLights: NightLights? {
        guard let map = earthMap else { return nil }
        var places: [Clearing] = []
        switch map {
        case .trips(let journeys, _):
            var days: [String: (point: MKMapPoint, days: Double)] = [:]
            for journey in journeys {
                days["home \(journey.home.x) \(journey.home.y)"] = (journey.home, 12)
                for (_, point) in journey.places {
                    days[overviewID(point), default: (point, 0)].days += max(1, journey.id.duration / 86_400) / Double(journey.places.count)
                }
            }
            places = days.map { Clearing(id: $0.key, point: $0.value.point, days: Int($0.value.days.rounded(.up))) }.sorted { $0.id < $1.id }
        case .adventures(let counts, _):
            places = counts.map { Clearing(id: $0.city.id, point: MKMapPoint($0.city.mapCenter), days: $0.entries) }
        }
        let under = streets.lights?.id
        if let clearings, clearings.places == places, clearings.under == under { return clearings.lights }
        let lights = NightLights(NightLights(places.map { ($0.id, $0.point, $0.days) }), remote: streets.lights?.remote)
        clearings = (places, under, lights)
        return lights
    }

    /// The one pointed at, or else the ones listed from the map.
    private var highlightedTrips: Set<TripList.Row.ID> {
        if case .trip(let id) = preview { return [id] }
        return Set(pickedTrips ?? [])
    }

    /// The places to keep clear while the rest fogs over a little.
    var overviewFocus: Set<String>? {
        if case .adventure(let id) = preview { return adventures.snapshot?.cityByDay[id].map { [$0] } }
        let places = highlightedTrips.flatMap { trips?.journeys[$0]?.places ?? [] }
        return places.isEmpty ? nil : Set(places.map { overviewID($0.point) })
    }

    /// A city keeps the clearing it has on Cities.
    private func overviewID(_ point: MKMapPoint) -> String {
        streets.lights?.cities.first { city in
            let center = MKMapPoint(city.mapCenter)
            return abs(center.x - point.x) < 1 && abs(center.y - point.y) < 1
        }?.id ?? "\(Int(point.x)) \(Int(point.y))"
    }

    private func cancelAdventureWork() {
        adventures.routing?.cancel()
        adventures.routing = nil
        adventures.routeRequest = nil
    }

    private func clearAdventureRoute() {
        cancelAdventureWork()
        adventures.frameWhenReady = false
        adventures.prepared = nil
        adventures.detail = nil
        if target?.adventure != nil { target = nil }
    }

    private func prepareAdventure(_ day: Adventure) {
        cancelAdventureWork()
        let request = UUID(), revision = mapRevision
        let catalog = streets.catalog
        let generation = catalog.generation, cities = catalog.cities
        adventures.routeRequest = request
        adventures.routing = Task { [weak self] in
            do {
                await self?.mapRest()
                try Task.checkCancellation()
                let work = Task.detached(priority: .userInitiated) { try AdventureRoute.prepare(day, cities: cities) }
                let route = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                await self?.mapRest()
                guard let self, !Task.isCancelled, adventures.routeRequest == request,
                      mapRevision == revision, catalog.generation == generation,
                      adventures.day == day.id else { return }
                adventures.routing = nil
                adventures.prepared = (day.id, route, day.photos, adventures.opening)
                if adventures.frameWhenReady {
                    adventures.frameWhenReady = false
                    choose(nil)
                    streets.select(nil)
                    target = MapTarget(region: MKCoordinateRegion(route.framingBounds), adventure: route.framingBounds)
                }
            } catch {}
        }
    }

    var adventureList: [AdventureBrowse.Entry]? {
        adventures.list(since: streets.cutoff, until: streets.reference)
    }

    func adventurePhotos(_ entry: AdventureBrowse.Entry) -> [Photo] {
        entry.day.photos.filter { !excluded.contains($0.id) }
    }

    var photosForMap: [Photo] {
        if let trip = openTrip { return (tripPlace.map { trip.groups[$0].featured } ?? trip.featured).filter { !excluded.contains($0.id) } }
        guard adventures.detail != nil else { return mapPhotos }
        guard let photos = adventures.prepared?.photos else { return [] }
        return photos.filter { !excluded.contains($0.id) }.sorted {
            (scores[$0.id] ?? 0, $0.date, $0.id) > (scores[$1.id] ?? 0, $1.date, $1.id)
        }
    }

    /// Where the open trip was to, for a photo or a few at each.
    var tripStops: [TripPhotos.Stop] {
        guard let trip = openTrip, trip.journey != nil else { return [] }
        return trip.groups.filter(\.isDestination).map { group in
            .init(point: group.center, photos: excluded.isEmpty ? group.featured : group.featured.filter { !excluded.contains($0.id) })
        }
    }

    func viewAdventurePhoto(_ photo: Photo, from origin: PhotoOrigin? = nil) {
        guard let entry = adventures.detail else { return }
        let photos = adventurePhotos(entry)
        guard photos.contains(photo) else { return }
        view(photo, among: photos, from: origin)
        adventures.viewer = viewing?.session
    }

    private func updateAdventureViewer(with photos: [Photo]) {
        guard var viewer = viewing, viewer.session == adventures.viewer else { return }
        let position = viewer.position
        viewer.photos = photos
        if let photo = photos.first(where: { $0.id == viewer.photo.id }) {
            viewer.photo = photo
        } else if !photos.isEmpty {
            viewer.photo = photos[min(position, photos.count - 1)]
        } else {
            closeViewer()
            return
        }
        viewing = viewer
    }
#endif
}

#if os(macOS)
/// What's under the pointer on Trips and Adventures. Only the names on the map and the highlighted rows follow it, so
/// pointing never draws the whole window again.
@MainActor @Observable
final class OverviewPointing {
    var tags: [MapTag] = []
    var trips: Set<TripList.Row.ID> = []
}

private extension MKCoordinateRegion {
    func isSame(as other: Self) -> Bool {
        center.latitude == other.center.latitude && center.longitude == other.center.longitude &&
            span.latitudeDelta == other.span.latitudeDelta && span.longitudeDelta == other.span.longitudeDelta
    }
}
#endif
