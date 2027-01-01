import MagratheaKit
import MapKit
import SwiftUI

/// The map, with your photos on it. Each platform draws it its own way, in PhotoMap.swift on the Mac
/// and PhoneMap.swift on iPhone.
@MainActor
struct PhotoMap {
    let photos: [Photo]
    let revision: Int
    let selection: Photo?
    let target: MapTarget?
    let showPhotos: Bool
    let streetLayer: StreetOverlay?
    /// What there is to see from far away.
    let lights: NightLights?
    /// Only photos taken since then.
    let since: Date?
    /// A click, and how far around it to look, in meters. Returns the area to show, if there's something to show for it.
    let onPlace: (MKMapPoint, Double) -> MKMapRect?
    let onGroup: (PhotoGroup) -> Void
    let onLight: (City) -> Void
    /// What's showing, and how much of the map's width isn't under the sidebar.
    let onBounds: (Bounds, Double) -> Void
    let onPick: (Photo, PhotoOrigin?) -> Void
#if os(macOS)
    /// The name of the light under the pointer, and where that light is.
    let onGlance: ((id: String, title: String)?, CGPoint) -> Void
#else
    let onGlance: (City?, CGPoint) -> Void
#endif
    /// The map's about to move on its own, or has stopped.
    var onFlight: (Bool) -> Void = { _ in }
#if os(macOS)
    var onMovement: (Bool, Bool) -> Void = { _, _ in }
    /// A hand has finished moving the map, with this spot under the pointer.
    var onArrival: (CLLocationCoordinate2D) -> Void = { _ in }
    var adventureRoute: AdventureRoute? = nil
    var adventureDay: Adventure.ID? = nil
    var adventureOpening: AdventureTrace.Opening? = nil
    /// Whether streets for what's on the map are still to come, and more clearing with them.
    var streetsComing: () -> Bool = { false }
    /// Slides to its new width before the map is sent anywhere, so that it's fitted to where the sidebar ends up.
    var sidebar: SidebarSplit? = nil
#endif
    /// What's in front of the map besides the sidebar, where thumbnails can't sit. Measured back from the bottom
    /// trailing corner of what the sidebar leaves.
    var covered: [CGRect] = []
    /// How much of the left any panel covers.
    var aside = 0.0
#if os(macOS)
    /// Hands over a way to ask how much of the map is in sight.
    var onMap: (@escaping () -> MapRoom?) -> Void = { _ in }
    var onRemote: (RemotePlace) -> MKMapRect? = { _ in nil }
    var earthMap: OverviewMap?
    /// The clearings to keep while the rest fogs over a little.
    var earthFocus: Set<String>?
    var onTags: ([MapTag]) -> Void = { _ in }
    var onPoint: (OverviewHit?) -> Void = { _ in }
    var onTrip: (DateInterval) -> Void = { _ in }
    var onTrips: ([DateInterval], String) -> Void = { _, _ in }
    /// Several cities under one count.
    var onCities: ([City]) -> Void = { _ in }
    var trip: DateInterval?
    var tripPlace: Int?
    var tripPlaceFrame: MKCoordinateRegion?
    /// The open trip's places as a line, shown while the map is on all of them.
    var journey: TripJourney? = nil
    /// One of them, picked on the map.
    var onStop: (MKMapPoint) -> Void = { _ in }
    /// A hand has zoomed out from one of them to the whole journey.
    var onPulledBack: () -> Void = {}
    /// Those places and their photos.
    var tripStops: [TripPhotos.Stop] = []
#endif

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        private(set) var parent: PhotoMap
        private(set) weak var map: MKMapView?
        var atmosphere: AtmosphereView?
#if os(macOS)
        var adventureView: AdventureRouteView?
        var overviewView: OverviewMapView?
        var overviewHit: String?
        var photoLines: PhotoLines?
        private var shownRoute: AdventureRoute.ID?
        private var routeEnds: [RouteEnd] = []
        private var trace = AdventureTrace()
        private var traceLink: CADisplayLink?
        private var traceWait: Task<Void, Never>?
        /// The trip whose journey has set off. From then on it's there whole.
        private var journeyShown: DateInterval?
        private var journeyWait: Task<Void, Never>?
        /// Zoomed out by hand from one of the trip's places, far enough to see the line again.
        private var isPulledBack = false
        /// How wide the map is at that place, and was when it last held still.
        private var placeWidth = 0.0, restingWidth = 0.0
        /// Whether the map is on a trip's journey, where the line stands in for the photos.
        var showsJourney: Bool { parent.journey != nil && (parent.tripPlace == nil || isPulledBack) }
        /// What a trip's few photos are laid out for. Another place needs others, once you can see it.
        private struct Featured: Equatable {
            let trip: DateInterval, place: Int?, isJourney: Bool
        }
        private var featured: Featured?
        private var featuredWait: (view: Featured, task: Task<Void, Never>)?
        private var featuredLayout: (scale: Double, size: CGSize, aside: Double, covered: [CGRect], clusters: [PhotoClusters.Cluster])?
        /// The dot that's open under the pointer.
        private(set) var dotCard: DotCard?
        private var dotTask: Task<Void, Never>?
        private var neon: CGFloat = 1
        private var neonTask: Task<Void, Never>?
        private var adventureFrameTask: Task<Void, Never>?
        private var libraryClusters: (revision: Int, shots: PhotoClusters.Shots, clusters: [Clustering: [PhotoClusters.Cluster]])?
#endif
        private var indexTask: Task<Void, Never>?
        private var clusterTask: Task<Void, Never>?
        private var grouping: Clustering?
        private var settleTask: Task<Void, Never>?
        private var currentRevision: Int?
        private var shots: PhotoClusters.Shots?
        /// Worked out for the zooms and time ranges seen lately, so going back and forth is immediate.
        private var clustered: [Clustering: [PhotoClusters.Cluster]] = [:]
        private var targetID: UUID?
        private var lastBounds: Bounds?
        /// Where the pointer is, and what's under it. Only the Mac has one.
        var pointer: CGPoint?
        var hover: Photo?
        /// Where the hovered city's light was last reported to be.
        var glancePosition = CGPoint.zero
        private(set) var moving = false
        private var highlightRevision: Int?
        /// The groups that should be on the map now, by cover.
        private var groups: [Photo.ID: PhotoClusters.Cluster] = [:]
        private var selection: PhotoMarker?
        private(set) var highlights: [Photo.ID: PhotoMarker] = [:]
        private var pendingImages: [Photo.ID: Task<Void, Never>] = [:]
        private let thumbnailCache = NSCache<NSString, PlatformImage>()

        init(_ parent: PhotoMap) {
            self.parent = parent
            super.init()
            thumbnailCache.countLimit = 100
        }

        func update(_ parent: PhotoMap, map: MKMapView) {
            let visibilityChanged = self.parent.showPhotos != parent.showPhotos
            let firstUpdate = self.map == nil
#if os(macOS)
            if firstUpdate { parent.onMap { [weak map] in map.flatMap(MapRoom.init) } }
#endif
            let previousLayer = self.parent.streetLayer
            var rebuild = currentRevision != parent.revision
#if os(macOS)
            let oldDay = self.parent.adventureDay
            let hadRemoteLights = self.parent.lights?.remote != nil
            let changedDay = oldDay != parent.adventureDay
            let changedTrip = self.parent.trip != parent.trip || self.parent.tripPlace != parent.tripPlace ||
                (parent.trip != nil && self.parent.photos != parent.photos)
            if oldDay == nil, self.parent.trip == nil, changedDay, let shots, let revision = currentRevision {
                libraryClusters = (revision, shots, clustered)
            }
            if parent.adventureDay != nil {
                rebuild = changedDay || self.parent.photos != parent.photos || currentRevision == nil
            } else if changedDay {
                rebuild = true
            }
            rebuild = rebuild || changedTrip
            // Opened again, its photos wait for the fog again.
            if self.parent.trip != parent.trip {
                featured = nil
                featuredWait?.task.cancel()
                featuredWait = nil
            }
            let cancelledAdventure = self.parent.target?.adventure != nil && parent.target == nil
            let startedOverview = self.parent.earthMap == nil && parent.earthMap != nil
#endif
            let coveredChanged = self.parent.covered != parent.covered
#if os(macOS)
            let newTrip = self.parent.trip != parent.trip, newPlace = newTrip || self.parent.tripPlace != parent.tripPlace
            if newTrip {
                journeyShown = nil
                journeyWait?.cancel()
                journeyWait = nil
            }
#endif
            self.parent = parent
            self.map = map
#if os(macOS)
            if newPlace {
                isPulledBack = false
                let frame = parent.tripPlace == nil ? nil : parent.tripPlaceFrame
                let across = frame.map { $0.span.longitudeDelta / 360 * MKMapSize.world.width } ?? 0
                let down = frame.map { $0.span.latitudeDelta / 360 * MKMapSize.world.width / max(0.05, cos($0.center.latitude * .pi / 180)) } ?? 0
                placeWidth = max(across, down * map.bounds.width / max(1, map.bounds.height))
                restingWidth = 0
            }
#endif
#if os(macOS)
            if cancelledAdventure { cancelAdventureFlight(in: map) }
            showAdventure(parent.adventureRoute, in: map)
            atmosphere?.showsRemoteStops = parent.showPhotos && !isAdventure
            atmosphere?.focus = parent.earthFocus
            overviewView?.covered = parent.covered
            overviewView?.aside = parent.aside
            showOverview()
            if startedOverview { clearHighlights(fading: true) }
#endif
            if firstUpdate || previousLayer !== parent.streetLayer {
                replace(previousLayer, with: parent.streetLayer, in: map)
            }
            if firstUpdate || previousLayer !== parent.streetLayer || visibilityChanged {
                // There's fog wherever you go, and it doesn't wait for streets.
#if os(macOS)
                atmosphere?.show(parent.streetLayer?.atmosphere ?? (parent.showPhotos ? .empty : nil))
#else
                // The welcome screen is over fog too.
                atmosphere?.show(parent.streetLayer?.atmosphere ?? .empty)
#endif
            }
            atmosphere?.whole = parent.streetLayer?.whole
            if lights != parent.lights?.id {
                lights = parent.lights?.id
                atmosphere?.lights = parent.lights
#if os(macOS)
                updatePhotographedStops(in: map)
                if parent.lights?.remote != nil || hadRemoteLights { scheduleSettle() }
#endif
            }
            if since != parent.since || coveredChanged {
                since = parent.since
                scheduleSettle()
            }
            if visibilityChanged || firstUpdate || (previousLayer == nil) != (parent.streetLayer == nil) {
                if !parent.showPhotos { clearHighlights() }
                scheduleSettle()
            }
            if rebuild {
                currentRevision = parent.revision
#if os(macOS)
                featuredLayout = nil
#endif
                shots = nil
                clustered = [:]
                clusterTask?.cancel()
                grouping = nil
                indexTask?.cancel()
                cancelImages()
#if os(macOS)
                if changedDay || changedTrip || parent.photos.isEmpty {
                    // Picking a day or leaving one fades the photos that were there. From one day straight to the
                    // next they just go, or they'd sit where the new line hasn't been yet.
                    clearHighlights(fading: changedTrip || changedDay && (oldDay == nil || parent.adventureDay == nil))
                    groups = [:]
                }
                if parent.adventureDay == nil, parent.trip == nil, let saved = libraryClusters, saved.revision == parent.revision {
                    shots = saved.shots
                    clustered = saved.clusters
                }
                if parent.adventureDay == nil { libraryClusters = nil }
#else
                if parent.photos.isEmpty {
                    clearHighlights()
                }
#endif
                if shots == nil {
                    let photos = parent.photos
                    indexTask = Task { [weak self] in
                        self?.refreshHover()
                        let shots = await Task.detached(priority: .userInitiated) { PhotoClusters.Shots(photos) }.value
                        guard !Task.isCancelled, let self, self.map != nil else { return }
                        self.shots = shots
                        if !self.moving && !self.isTraveling {
                            self.refreshHighlights()
                            self.refreshHover()
                        }
                    }
                } else {
                    scheduleSettle()
                }
            }
            if selection?.photo != parent.selection {
                if let selection { map.removeAnnotation(selection) }
                selection = parent.selection.flatMap { photo in
                    guard CLLocationCoordinate2DIsValid(photo.coordinate) else { return nil }
                    return PhotoMarker(photo: photo, image: PhotoMarker.selectionImage)
                }
                if let selection { map.addAnnotation(selection) }
                scheduleSettle()
            }
            if let target = parent.target, targetID != target.id {
                targetID = target.id
                isLeaving = false
#if os(macOS)
                (map as? TrackingMap)?.hasOpened()
                isByHand = false
                arrivalTask?.cancel()
                lastBounds = nil
                if let bounds = target.adventure {
                    prepareAdventureFrame(bounds, request: target.id, in: map)
                    return
                }
                adventureFrameTask?.cancel()
                adventureFrameTask = nil
#endif
                let distance = MKMapPoint(map.centerCoordinate).distance(to: MKMapPoint(target.region.center))
                flight?.invalidate()
                if flight != nil { ended() }
                // A flight that's cut short takes its clouds with it, or they'd stay.
                atmosphere?.climb = nil
                if map.window != nil, curtain == nil, !Platform.reduceMotion, let route = Route(to: target.region, in: map) {
                    fly(route, in: map)
                } else if map.window != nil, distance > 160_934 || curtain != nil {
                    jump(to: target.region, in: map)
                } else if map.window == nil {
#if os(macOS)
                    (map as? TrackingMap)?.open(on: target.region)
#else
                    map.setRegion(target.region, animated: false)
#endif
                    scheduleSettle()
                } else {
                    // MapKit lays out the whole window as soon as it moves, which SwiftUI can't take while it's updating
                    // this view. So it moves right after.
                    isLeaving = true
                    Task { [weak self, weak map] in
                        // Unless you've already chosen somewhere else.
                        guard let self, let map, self.targetID == target.id else { return }
                        if self.isGliding { self.halt(map, at: map.visibleMapRect) }
                        self.isGliding = true
                        map.setRegion(target.region, animated: true)
                        // On a busy Mac, the first step can take a while.
                        try? await Task.sleep(for: .milliseconds(150))
                        guard self.targetID == target.id else { return }
                        self.isLeaving = false
                        self.scheduleSettle()
                    }
                }
            }
            if firstUpdate { scheduleSettle() }
        }

        /// Straight down to a place you can see from far away, or back up from it.
        struct Route {
            let start: MKMapRect, goal: MKMapRect
            let duration: Double

#if os(macOS)
            init(to goal: MKMapRect, from start: MKMapRect) {
                let world = MKMapSize.world.width
                let x = start.midX + remainder(goal.midX - start.midX, world)
                self.start = start
                self.goal = MKMapRect(x: x - goal.width / 2, y: goal.minY, width: goal.width, height: goal.height)
                let octaves = abs(log2(goal.width / start.width))
                duration = min(1.9, 0.58 + octaves * 0.15)
            }
#endif

            @MainActor init?(to region: MKCoordinateRegion, in map: MKMapView) {
                start = map.visibleMapRect
                let center = MKMapPoint(region.center), world = MKMapSize.world.width
                let half = CLLocationCoordinate2D(latitude: min(85, region.center.latitude + region.span.latitudeDelta / 2), longitude: region.center.longitude)
                let width = region.span.longitudeDelta / 360 * world, height = 2 * (center.y - MKMapPoint(half).y)
                // The short way around the world.
                let x = start.midX + remainder(center.x - start.midX, world)
                let scale = max(width / start.width, height / start.height)
                goal = MKMapRect(x: x - start.width * scale / 2, y: center.y - start.height * scale / 2, width: start.width * scale, height: start.height * scale)
                let octaves = abs(log2(scale))
                guard octaves > 3, scale < 1 ? start.contains(MKMapPoint(x: x, y: center.y)) : goal.contains(MKMapPoint(x: start.midX, y: start.midY)) else { return nil }
                duration = min(1.9, 0.5 + octaves * 0.15)
            }

            /// Zooms at an even pace, while the place glides to the middle of the screen.
            func rect(at time: Double) -> MKMapRect {
                let t = min(1, max(0, time / duration)), eased = t * t * t * (t * (t * 6 - 15) + 10)
                let scale = pow(goal.width / start.width, eased), size = MKMapSize(width: start.width * scale, height: start.height * scale)
                // Whichever end is closer in is the one to keep in sight.
                let zoomingIn = goal.width < start.width, near = zoomingIn ? goal : start, far = zoomingIn ? start : goal
                let left = zoomingIn ? 1 - eased : eased
                let x = near.midX + (far.midX - near.midX) / far.width * left * size.width
                let y = near.midY + (far.midY - near.midY) / far.height * left * size.height
                return MKMapRect(x: x - size.width / 2, y: y - size.height / 2, width: size.width, height: size.height)
            }
        }

        private(set) var flight: CADisplayLink?
        private var route: Route?
        var tookOff = 0.0
        private var lastSeen = MKMapRect.null
        /// The app set off MapKit's own animation, and it may still be moving the map. That's no hand.
        var isGliding = false
        /// Where the flight that's waiting or under way will land.
        var destination: MKMapRect? { flight == nil ? nil : route?.goal }
        /// A flight is waiting or under way, or a fade is.
        var isTraveling: Bool { flight != nil || curtain != nil }

        private func fly(_ route: Route, in map: MKMapView) {
            self.route = route
            lastSeen = map.visibleMapRect
            let wasGliding = isGliding
            parent.onFlight(true)
            let link = map.displayLink(target: self, selector: #selector(step))
            flight = link
            let climb: AtmosphereView.Climb = route.goal.width < route.start.width ? .down : .up
            atmosphere?.climb = climb
            Task { [weak self, weak map] in
                guard let self, let map, self.flight === link else { return }
                // A hand may have got there first.
                if !wasGliding, self.isTaken(map) { return self.cancel(link) }
                // Stops any move still under way, which would look like a hand on the map.
                self.halt(map, at: route.start)
                self.lastSeen = map.visibleMapRect
                // Leaving a city, everything else can get ready for where you're going.
                if climb == .up { self.report(route.goal, in: map) }
                // The sidebar changes too, and every step lays the window out. Let it finish while the map is still.
                try? await Task.sleep(for: .milliseconds(100))
                guard self.flight === link else { return }
                map.window?.layoutIfNeeded()
                // A pinch or a scroll while waiting means you'd rather look around.
                if self.isTaken(map) { return self.cancel(link) }
                self.tookOff = CACurrentMediaTime()
                link.add(to: .main, forMode: .common)
            }
        }

        @objc func step(_ link: CADisplayLink) {
            guard let map, let route, link === flight else { return link.invalidate() }
            if isTaken(map) { return cancel(link) }
            let time = CACurrentMediaTime() - tookOff
            map.visibleMapRect = route.rect(at: time)
            lastSeen = map.visibleMapRect
            // Moving the map can let a click through that sets off another flight, and this one mustn't end it.
            guard link === flight else { return }
            // It hardly moves at the end, so the clouds can part by then.
            if time >= route.duration * 0.8 { atmosphere?.climb = nil }
            if time >= route.duration {
                link.invalidate()
                ended()
                scheduleSettle()
            }
        }

        /// MapKit ignores being told to go where the map already is, and finishes the move it was making. So it goes just beside it first.
        private func halt(_ map: MKMapView, at rect: MKMapRect) {
            if isGliding { map.visibleMapRect = rect.insetBy(dx: rect.width * 0.002, dy: rect.height * 0.002) }
            isGliding = false
            map.visibleMapRect = rect
        }

        /// If the map isn't where it was left, someone's moving it.
        private func isTaken(_ map: MKMapView) -> Bool {
            let now = map.visibleMapRect
            return abs(now.midX - lastSeen.midX) + abs(now.midY - lastSeen.midY) + abs(now.width - lastSeen.width) > lastSeen.width * 0.01
        }

        private func cancel(_ link: CADisplayLink) {
            link.invalidate()
            atmosphere?.climb = nil
            // Whatever's there now is news, even if it's where the flight began.
            lastBounds = nil
            ended()
            scheduleSettle()
        }

        private func ended() {
            flight = nil
            parent.onFlight(false)
        }

#if os(macOS)
        /// Uses the full map bounds, including the portion under the sidebar.
        static func adventureFrame(_ rect: MKMapRect, size: CGSize, insets: NSEdgeInsets) -> MKMapRect {
            let left = insets.left + PlacePanel.width + 8
            let right = insets.right
            let clear = max(1, size.width - left - right)
            // Room for thumbnails on every side.
            let margin = min(120, clear * 0.24)
            // Keep the route above the slider instead of giving up its width down the whole map.
            let top = insets.top + 76, bottom = insets.bottom + TimeSlider.height + 54
            let scale = max(rect.width / max(1, clear - 2 * margin),
                            rect.height / max(1, size.height - top - bottom))
            let width = size.width * scale, height = size.height * scale
            return MKMapRect(x: rect.midX - (width + (left - right) * scale) / 2,
                             y: rect.midY - (height + (top - bottom) * scale) / 2,
                             width: width, height: height)
        }

        private func frameAdventure(_ bounds: MKMapRect, in map: MKMapView) {
            cancelAdventureFlight(in: map)
            let insets = map.safeAreaInsets, size = map.bounds.size
            let full = Self.adventureFrame(bounds, size: size, insets: insets)
            // MapKit sets the visible rectangle, which excludes the sidebar and toolbar.
            let scale = full.width / max(1, size.width)
            let goal = MKMapRect(x: full.minX + insets.left * scale, y: full.minY + insets.top * scale,
                                 width: full.width - (insets.left + insets.right) * scale,
                                 height: full.height - (insets.top + insets.bottom) * scale)
            let start = map.visibleMapRect
            let distance = MKMapPoint(x: wrappedX(start.midX), y: start.midY)
                .distance(to: MKMapPoint(x: wrappedX(goal.midX), y: goal.midY))
            if map.window == nil || Platform.reduceMotion || start.isNull || start.width <= 0 {
                map.setVisibleMapRect(goal, animated: false)
                scheduleSettle()
            } else if distance > 160_934 && start.width < distance / MKMetersPerMapPointAtLatitude(map.centerCoordinate.latitude) {
                jump(to: MKCoordinateRegion(goal), in: map, fitting: goal)
            } else {
                fly(Route(to: goal, from: start), in: map)
            }
        }

        private func prepareAdventureFrame(_ bounds: MKMapRect, request: UUID, in map: MKMapView) {
            cancelAdventureFlight(in: map)
            let level = PhotoClusters.level(scale: Self.adventureFrame(bounds, size: map.bounds.size, insets: map.safeAreaInsets).width
                                            / max(1, map.bounds.width))
            let index = indexTask, route = parent.adventureRoute
            adventureFrameTask = Task { [weak self, weak map] in
                await index?.value
                guard let self, let map, !Task.isCancelled, parent.target?.id == request else { return }
                if let shots {
                    let prepared = await Task.detached(priority: .userInitiated) {
                        (level - 1...level + 1).map { (Clustering(level: $0, since: nil), AdventurePhotos.make(shots, level: $0, route: route)) }
                    }.value
                    guard !Task.isCancelled, parent.target?.id == request else { return }
                    for (key, value) in prepared { clustered[key] = value }
                }
                adventureFrameTask = nil
                frameAdventure(bounds, in: map)
            }
        }

        private func cancelAdventureFlight(in map: MKMapView) {
            adventureFrameTask?.cancel()
            adventureFrameTask = nil
            if let flight { cancel(flight) }
            if let curtain {
                jumpTask?.cancel()
                isLeaving = false
                curtain.removeFromSuperview()
                self.curtain = nil
                scheduleSettle()
            }
        }
#endif

        private var curtain: PlatformView?
        private var jumpTask: Task<Void, Never>?
        private var rendered = false
        /// Whether the map has been sent somewhere and is still where it was: fading out before a jump, or about to move.
        private var isLeaving = false
#if os(macOS)
        /// Whether a hand made the latest move, and what waits to see if that was the last of it.
        private var isByHand = false
        private var arrivalTask: Task<Void, Never>?
#endif

        /// Panning hundreds of miles only shows blank tiles, so fade through the night instead.
        private func jump(to region: MKCoordinateRegion, in map: MKMapView, fitting rect: MKMapRect? = nil) {
            jumpTask?.cancel()
            isLeaving = true
            let curtain = curtain ?? Self.curtain(over: map, color: CGColor(srgbRed: 0.055, green: 0.065, blue: 0.11, alpha: 1))
            self.curtain = curtain
            func fade(to alpha: CGFloat, _ seconds: Double) async throws {
                Self.fade(curtain, to: alpha, seconds)
                try await Task.sleep(for: .seconds(seconds))
            }
            jumpTask = Task { [weak self, weak map] in
                do {
                    try await fade(to: 1, 0.22)
                    guard let self, let map else { return }
                    self.rendered = false
                    self.atmosphere?.veiled = true
                    if let rect { map.setVisibleMapRect(rect, animated: false) }
                    else { map.setRegion(region, animated: false) }
                    self.isLeaving = false
                    self.settle()
                    // Give the tiles and streets a moment, but don't keep anyone waiting.
                    try await Task.sleep(for: .milliseconds(120))
                    for _ in 0..<40 where !self.rendered { try await Task.sleep(for: .milliseconds(25)) }
                    try await fade(to: 0, 0.45)
                    curtain.removeFromSuperview()
                    self.curtain = nil
                    self.atmosphere?.veiled = false
#if os(macOS)
                    self.scheduleSettle()
#endif
                } catch {}
            }
        }

        private var lights: UUID?
        private var since: Date?
        private var fading: StreetOverlay?
        private var fadeTask: Task<Void, Never>?
        private var currentStreetOpacity: CGFloat = 1
        private var outgoingStreetOpacity: CGFloat = 1

        private var neonOpacity: CGFloat {
#if os(macOS)
            neon
#else
            1
#endif
        }

        private func updateStreetOpacity(in map: MKMapView) {
            if let current = parent.streetLayer { map.renderer(for: current)?.alpha = neonOpacity * currentStreetOpacity * streetAlpha }
            if let fading { map.renderer(for: fading)?.alpha = neonOpacity * outgoingStreetOpacity }
        }

#if os(macOS)
        private func showAdventure(_ route: AdventureRoute?, in map: MKMapView) {
            guard shownRoute != route?.id else { return }
            if adventureView == nil, let view = AdventureRouteView(map: map) {
                map.addSubview(view, positioned: .above, relativeTo: atmosphere)
                adventureView = view
                keepGlowBelowPhotos(in: map)
            }
            makePhotoLines(in: map)
            let wasShown = shownRoute != nil
            shownRoute = route?.id
            traceLink?.invalidate()
            traceLink = nil
            traceWait?.cancel()
            traceWait = nil
            trace.prepare(route?.id, animate: adventureView != nil && route?.ridden.isEmpty == false
                          && parent.adventureOpening?.pending == true && !Platform.reduceMotion)
            if route != nil, trace.head == nil { parent.adventureOpening?.began() }
            if route != nil {
                adventureView?.spark = trace.spark
                adventureView?.tracedThrough = trace.head
            }
            photoLines?.revealStops(through: trace.head)
            adventureView?.show(route)
            map.removeAnnotations(routeEnds)
            routeEnds = route?.ends.map { [RouteEnd($0.start, isStart: true), RouteEnd($0.end, isStart: false)] } ?? []
            map.addAnnotations(trace.head == nil ? routeEnds : Array(routeEnds.prefix(1)))
            scheduleSettle()
            guard wasShown != (route != nil) else { return }
            atmosphere?.adventureFocus = route != nil
            neonTask?.cancel()
            let start = neon, goal: CGFloat = route == nil ? 1 : 0.12
            neonTask = Task { [weak self, weak map] in
                for i in 1...12 {
                    do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
                    guard let self, let map else { return }
                    let t = CGFloat(i) / 12
                    neon = start + (goal - start) * t * t * (3 - 2 * t)
                    updateStreetOpacity(in: map)
                }
            }
        }

        /// Over the routes and the lights, and under the thumbnails.
        private func makePhotoLines(in map: MKMapView) {
            guard photoLines == nil else { return }
            let lines = PhotoLines(map: map)
            map.addSubview(lines, positioned: .above, relativeTo: overviewView ?? adventureView ?? atmosphere)
            photoLines = lines
            keepGlowBelowPhotos(in: map)
        }

        private func startAdventureTrace(in map: MKMapView) {
            guard traceWait == nil, adventureFrameTask == nil, !isTraveling, let route = parent.adventureRoute,
                  trace.isWaiting(route.id) else { return }
            traceWait = whenFogClears { [weak self, weak map] in
                guard let self, let map else { return }
                traceWait = nil
                guard trace.start(route.id, at: CACurrentMediaTime()) else { return }
                parent.adventureOpening?.began()
                let link = map.displayLink(target: self, selector: #selector(traceFrame))
                traceLink = link
                link.add(to: .main, forMode: .common)
            }
        }

        /// Trips or Adventures, or the open trip's journey. That waits to set off until you can see it.
        private func showOverview(cleared: Bool = false) {
            var overview = parent.earthMap
            let journey = showsJourney ? parent.journey : nil
            if let journey, cleared || journeyShown == journey.id {
                overview = .trips([journey], highlighted: [])
            }
            // A journey grows once. The lines on Trips always do, and draw back when their trips leave the time range.
            overviewView?.show(overview, growing: journey == nil || journeyShown != journey?.id)
            atmosphere?.isHushed = parent.earthMap != nil || journey != nil
            atmosphere?.isOverview = parent.earthMap != nil || journey != nil
            if let journey, overview != nil { journeyShown = journey.id }
            if journey == nil || overview != nil {
                journeyWait?.cancel()
                journeyWait = nil
            } else if journeyWait == nil {
                journeyWait = whenFogClears { [weak self] in
                    self?.journeyWait = nil
                    self?.showOverview(cleared: true)
                }
            }
        }

        /// Whether a hand has zoomed well out from the trip's place you were at, or back in.
        private func noticePullingBack(in map: MKMapView) {
            let width = map.drawnMapRect.width, wider = width > restingWidth * 1.01 && restingWidth > 0
            restingWidth = width
            guard parent.journey != nil, parent.tripPlace != nil, placeWidth > 0 else { return }
            let pulled = isPulledBack ? width > placeWidth * 2.5 : wider && width > placeWidth * 3
            guard pulled != isPulledBack else { return }
            isPulledBack = pulled
            showOverview()
            if pulled { parent.onPulledBack() }
        }

        /// Runs once the map has arrived and you can see what's there. Right away if there's no fog to wait for.
        private func whenFogClears(and isReady: @escaping @MainActor () -> Bool = { true }, _ action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
            Task { [weak self] in
                // A very large city's streets take a while to read, and they might never come. Past this, don't wait.
                let limit = ContinuousClock.now + .seconds(8)
                while let self, isTraveling || isLeaving || moving || (ContinuousClock.now < limit && (parent.streetsComing() || atmosphere?.isClearing == true || !isReady())) {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                if !Task.isCancelled { action() }
            }
        }

        @objc private func traceFrame(_ link: CADisplayLink) {
            guard link === traceLink, let route = parent.adventureRoute, let map else { return link.invalidate() }
            let previous = trace.head
            let active = trace.advance(route.id, at: link.targetTimestamp, times: route.traceTimes)
            adventureView?.spark = trace.spark
            adventureView?.tracedThrough = trace.head
            if !active {
                link.invalidate()
                traceLink = nil
                if let end = routeEnds.last { map.addAnnotation(end) }
            }
            let newDots = photoLines?.revealStops(through: trace.head) ?? false
            if !active || highlights.values.contains(where: {
                hasReached($0) && !AdventureTrace.reached($0.routePlace, through: previous)
            }) {
                thin(in: map)
                refreshHover()
            } else if newDots {
                refreshHover()
            }
        }
#endif

        /// How much of the open city's streets to show, the rest having turned into its light.
        private var streetAlpha: CGFloat { CGFloat(atmosphere?.streets ?? 1) }

        /// Fades the streets with their glow, and looks again at what's under the pointer.
        func handOver() {
            guard let map else { return }
            updateStreetOpacity(in: map)
            refreshHover()
        }

        /// Dissolves between street layers.
        private func replace(_ old: StreetOverlay?, with new: StreetOverlay?, in map: MKMapView) {
            fadeTask?.cancel()
            if let fading { map.removeOverlay(fading) }
            fading = nil
            fading = old
            outgoingStreetOpacity = currentStreetOpacity * streetAlpha
            currentStreetOpacity = old == nil ? 1 : 0
            if let new { map.addOverlay(new, level: .aboveRoads) }
            guard let old else { return }
            fadeTask = Task { [weak self, weak map] in
                // Taking streets off the map holds it up for half a second. On the way out, nobody can see them anyway.
                while new == nil, self?.flight != nil { do { try await Task.sleep(for: .milliseconds(50)) } catch { return } }
                let start = self?.outgoingStreetOpacity ?? 1
                for step in 0...18 {
                    do { try await Task.sleep(for: .milliseconds(step == 0 ? 90 : 18)) } catch { return }
                    guard let self, let map else { return }
                    let t = CGFloat(step) / 18, eased = t * t * (3 - 2 * t)
                    currentStreetOpacity = eased
                    // The old layer leaves last, so the map never flashes through.
                    outgoingStreetOpacity = start * min(1, (new == nil ? 1 : 2) * (1 - eased))
                    updateStreetOpacity(in: map)
                }
                map?.removeOverlay(old)
                self?.fading = nil
            }
        }

        func stop() {
#if os(macOS)
            neonTask?.cancel()
            adventureFrameTask?.cancel()
            arrivalTask?.cancel()
            traceWait?.cancel()
            journeyWait?.cancel()
            featuredWait?.task.cancel()
            traceLink?.invalidate()
            traceLink = nil
            openDot(nil)
#endif
            fadeTask?.cancel()
            jumpTask?.cancel()
            indexTask?.cancel()
            clusterTask?.cancel()
            settleTask?.cancel()
            flight?.invalidate()
            if flight != nil { ended() }
            clearHighlights()
            map = nil
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            if let overlay = overlay as? StreetOverlay {
                let renderer = overlay.makeRenderer()
                renderer.alpha = neonOpacity * (overlay === fading ? outgoingStreetOpacity : currentStreetOpacity * streetAlpha)
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
#if os(macOS)
            if let end = annotation as? RouteEnd { return end.view() }
#endif
            guard let marker = annotation as? PhotoMarker else { return nil }
            let view = PhotoView(annotation: marker, reuseIdentifier: nil)
#if os(macOS)
            if !hasReached(marker) { view.waitForRoute() }
#endif
            view.image = marker.image
            view.badge(marker.group.count)
            view.isEnabled = false
            view.collisionMode = .none
            view.zPriority = marker === selection ? .max : MKAnnotationViewZPriority(rawValue: 500 - Float(min(marker.rank, 400)))
            return view
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            keepGlowBelowPhotos(in: mapView)
            thin(in: mapView)
        }

        func mapViewDidFinishRenderingMap(_ mapView: MKMapView, fullyRendered: Bool) {
            rendered = true
            appLog.notice("Base map rendered, complete: \(fullyRendered)")
        }

        func mapViewDidFailLoadingMap(_ mapView: MKMapView, withError error: any Error) {
            appLog.error("Base map failed: \(error.localizedDescription, privacy: .public)")
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
#if os(macOS)
            if let view = adventureView, view.route != nil { view.needsDisplay = true }
            overviewView?.mapMoved()
#endif
            if !moving {
                moving = true
#if os(macOS)
                let event = NSApp.currentEvent?.type
                let hand = NSEvent.pressedMouseButtons != 0 || event == .scrollWheel || event == .magnify
                if hand, adventureFrameTask != nil {
                    adventureFrameTask?.cancel()
                    adventureFrameTask = nil
                }
                isByHand = !isTraveling && hand
                arrivalTask?.cancel()
                parent.onMovement(true, isByHand)
#endif
                Task { [weak self] in self?.refreshHover() }
            }
            if !highlights.isEmpty { thin(in: mapView) }
#if os(macOS)
            photoLines?.place()
#endif
            scheduleSettle()
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            isGliding = false
            scheduleSettle()
        }

        func scheduleSettle() {
            settleTask?.cancel()
            settleTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
                self?.settle()
            }
        }

        private func settle() {
            // On the way somewhere, what's below doesn't matter yet. Saying the map's still in the last city would
            // sound like leaving the one that was just picked.
            guard let map, map.window != nil, !map.bounds.isEmpty, flight == nil, !isLeaving else { return }
            let rect = map.visibleMapRect
            guard !rect.isEmpty, !rect.isNull else { return }
            moving = false
#if os(macOS)
            // Behind the welcome screen there's no sidebar yet, and the map has to make room for it when it comes.
            let waits = !parent.showPhotos || parent.sidebar?.isShown() == true && map.safeAreaInsets.left == 0
            if isByHand || !waits { (map as? TrackingMap)?.hasOpened() }
            parent.onMovement(false, false)
#endif
            report(rect, in: map)
#if os(macOS)
            noticePullingBack(in: map)
            overviewView?.mapSettled()
            if isByHand { arrive(in: map) }
#endif
            refreshHighlights()
#if os(macOS)
            startAdventureTrace(in: map)
#endif
            refreshHover()
        }

#if os(macOS)
        /// The map zooms in on whatever's under the pointer, which is often far from the middle.
        private func arrive(in map: MKMapView) {
            isByHand = false
            arrivalTask = Task { [weak self, weak map] in
                // Not between two pinches, or the panel could open right under them.
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                guard let self, let map, !self.isTraveling, !self.moving, let room = MapRoom(map) else { return }
                let sight = room.visible(besidePanel: false)
                let point = self.pointer.flatMap { sight.contains($0) ? $0 : nil } ?? CGPoint(x: sight.midX, y: sight.midY)
                self.parent.onArrival(map.convert(point, toCoordinateFrom: map))
            }
        }
#endif

        private func report(_ rect: MKMapRect, in map: MKMapView) {
            let width = MKMapSize.world.width
            let height = MKMapSize.world.height
            let world = rect.width >= width
            let bounds = Bounds(
                south: rect.maxY >= height ? -90 : MKMapPoint(x: 0, y: rect.maxY).coordinate.latitude,
                north: rect.minY <= 0 ? 90 : MKMapPoint(x: 0, y: rect.minY).coordinate.latitude,
                west: world ? -180 : wrappedX(rect.minX) / width * 360 - 180,
                east: world ? 180 : wrappedX(rect.maxX) / width * 360 - 180
            )
            if bounds != lastBounds {
                lastBounds = bounds
                parent.onBounds(bounds, 1 - (map.safeAreaInsets.left + map.safeAreaInsets.right) / map.bounds.width)
            }
        }

        /// A click or a tap.
        func pick(at point: CGPoint) {
            guard let map else { return }
#if os(macOS)
            if parent.earthMap != nil || showsJourney {
                // A trip's photos are over its line, and go to their cities, as the dots do.
                guard let photo = hit(at: point, in: map) else { return pickOverview(at: point, in: map) }
                if let place = journeyPlace(of: photo) { return parent.onStop(place) }
            }
#endif
            if let photo = hit(at: point, in: map) {
                if isAdventure { return parent.onPick(photo, origin(of: photo)) }
                if let marker = highlights[photo.id], marker.group.count > 1 {
                    parent.onGroup(PhotoGroup(photos: marker.group, center: MKMapPoint(marker.coordinate), radius: marker.spread,
                                              cover: marker.photo))
#if os(macOS)
                    if parent.trip != nil { return }
#endif
                    return uncover(map.convert(marker.coordinate, toPointTo: map), in: map)
                }
                parent.onPick(photo, origin(of: photo))
            } else {
                let location = MKMapPoint(map.convert(point, toCoordinateFrom: map))
                let scale = map.bounds.width / map.drawnMapRect.width
#if os(macOS)
                if let light = light(at: location, scale: scale) {
                    if let area = pick(light) { show(area, clicked: point, in: map) }
                    return
                }
#else
                if !isAdventure, let light = parent.lights?.city(at: location, scale: scale, leeway: atmosphere?.leeway ?? 0,
                                                   without: atmosphere?.hidden(at: scale) ?? []) { return parent.onLight(light.city) }
#endif
                // A thumbnail's reach on the screen, but at least the block you clicked.
                let radius = 56 * map.drawnMapRect.width / max(1, map.bounds.width) * MKMetersPerMapPointAtLatitude(location.coordinate.latitude)
                // From any farther away, there's no telling what you meant.
                guard radius < 5_000 else { return }
                if let area = parent.onPlace(location, max(80, radius)) { show(area, clicked: point, in: map) }
            }
        }

#if os(macOS)
        struct Light {
            enum Destination {
                case city(City)
                case remote(RemotePlace)
            }
            let destination: Destination
            let place: MKMapPoint
            var city: City? {
                if case .city(let city) = destination { return city }
                return nil
            }
            var id: String {
                switch destination {
                case .city(let city): city.id
                case .remote(let place): place.id
                }
            }
            var title: String {
                switch destination {
                case .city(let city): city.title
                case .remote(let place): place.name.text
                }
            }
        }

        func light(at point: MKMapPoint, scale: Double) -> Light? {
            guard !isAdventure, parent.earthMap == nil, parent.trip == nil, scale > 0, scale.isFinite, let lights = parent.lights else { return nil }
            let city = lights.city(at: point, scale: scale, leeway: atmosphere?.leeway ?? 0,
                                   without: atmosphere?.hidden(at: scale) ?? [])
                .map { Light(destination: .city($0.city), place: $0.place) }
            guard parent.showPhotos, let remote = lights.remote?.place(at: point, scale: scale,
                    without: (atmosphere?.hiddenStops ?? []).union(atmosphere?.photographedStops ?? [])) else { return city }
            func gap(_ place: MKMapPoint) -> Double { hypot(place.x - point.x, place.y - point.y) }
            if let city, gap(city.place) <= gap(remote.place) { return city }
            return Light(destination: .remote(remote.stop), place: remote.place)
        }

        func pick(_ light: Light) -> MKMapRect? {
            switch light.destination {
            case .city(let city):
                parent.onLight(city)
                return nil
            case .remote(let place):
                return parent.onRemote(place)
            }
        }
#endif

        func hit(at point: CGPoint, in map: MKMapView) -> Photo? {
            guard parent.showPhotos, map.bounds.contains(point) else { return nil }
#if os(macOS)
            // It's over everything else.
            let open = dotCard.flatMap { photoLines?.dot(of: $0.photo) == nil ? nil : $0 }
            if let open, open.covers(open.convert(point, from: map)) { return open.photo }
#endif
            var markerHit: (Photo, CGFloat)?
            var markers = highlightRevision == currentRevision ? Array(highlights.values) : []
            if let selection { markers.append(selection) }
            for marker in markers {
#if os(macOS)
                if !hasReached(marker) { continue }
#endif
                guard let view = map.view(for: marker), !view.isHidden, view.alphaValue > 0.4 else { continue }
                let center = map.convert(marker.coordinate, toPointTo: map)
                let dx = point.x - center.x
                let dy = point.y - center.y
                guard abs(dx) <= marker.reach.width, abs(dy) <= marker.reach.height else { continue }
                if marker === selection { return marker.photo }
                let distance = dx * dx + dy * dy
                if distance < markerHit?.1 ?? .infinity { markerHit = (marker.photo, distance) }
            }
#if os(macOS)
            if markerHit == nil, isAdventure {
                return photoLines?.photo(at: point) ?? open.flatMap { $0.leads($0.convert(point, from: map)) ? $0.photo : nil }
            }
#endif
            return markerHit?.0
        }

        private func cancelImages() {
            for task in pendingImages.values { task.cancel() }
            pendingImages.removeAll()
        }

#if os(iOS)
        @objc func forgetMapCaches() {
            thumbnailCache.removeAllObjects()
            clustered.removeAll()
        }
#endif

        private func clearHighlights(fading: Bool = false) {
            cancelImages()
            if let map, fading { for marker in highlights.values { retire(marker, from: map) } }
            else if let map { map.removeAnnotations(Array(highlights.values)) }
            highlights.removeAll()
            highlightRevision = nil
#if os(macOS)
            closeDot()
            atmosphere?.photographedStops = []
            if fading { photoLines?.showStops([]) } else { photoLines?.clear() }
#endif
            if let map { showLines(in: map) }
        }

        private struct Clustering: Hashable {
            let level: Int
            let since: Date?
        }

        var isAdventure: Bool {
#if os(macOS)
            parent.adventureDay != nil
#else
            false
#endif
        }

        private func refreshHighlights() {
            guard !moving, parent.showPhotos, let map, let shots, !map.bounds.isEmpty else { return }
#if os(macOS)
            if parent.earthMap != nil { return clearHighlights(fading: true) }
            if adventureFrameTask != nil { return }
            if isFeaturing { return showFeatured(in: map) }
            featuredLayout = nil
#endif
            // From far away the streets tell the story. Photos appear within a neighborhood or two.
            guard isAdventure || map.region.span.latitudeDelta < Self.photoSpan else {
                groups = [:]
                return clearHighlights(fading: true)
            }
#if os(macOS)
            let since = parent.trip != nil ? nil : parent.since
#else
            let since = parent.since
#endif
            let key = Clustering(level: PhotoClusters.level(scale: map.drawnMapRect.width / map.bounds.width), since: isAdventure ? nil : since)
            if let clusters = clustered[key] { return show(clusters, in: map) }
            // Every photo takes a moment, so not on the main thread.
            guard grouping != key else { return }
            clusterTask?.cancel()
            grouping = key
            let revision = currentRevision, reach = PhotoClusters.reach(level: key.level, points: Self.reach)
#if os(macOS)
            let route = parent.adventureRoute, isAdventure = isAdventure
#endif
            clusterTask = Task { [weak self] in
                let work = Task.detached(priority: .userInitiated) {
#if os(macOS)
                    if isAdventure { return AdventurePhotos.make(shots, level: key.level, route: route) }
#endif
                    return PhotoClusters.make(shots, reach: reach, since: key.since)
                }
                let clusters = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, let self, self.currentRevision == revision else { return }
                self.grouping = nil
                if self.clustered.count > 7 { self.clustered = [:] }
                self.clustered[key] = clusters
                // If the map has moved on, settling will ask again.
                if !self.moving {
                    self.refreshHighlights()
                    self.refreshHover()
                }
            }
        }

#if os(macOS)
        /// On a trip, but too far out for all its photos. A few stand for the rest, beside its streets or its line.
        private var isFeaturing: Bool {
            guard parent.trip != nil, !isAdventure, let map else { return false }
            return showsJourney || map.region.span.latitudeDelta >= Self.photoSpan
        }

        private func showFeatured(in map: MKMapView) {
            guard let trip = parent.trip else { return }
            let view = Featured(trip: trip, place: showsJourney ? nil : parent.tripPlace, isJourney: showsJourney)
            guard featured == view else {
                clearHighlights(fading: true)
                (featured, featuredLayout) = (nil, nil)
                guard featuredWait?.view != view else { return }
                featuredWait?.task.cancel()
                // The neon first. On a journey, its names and line have to be there to keep clear of.
                featuredWait = (view, whenFogClears(and: { [weak self] in !view.isJourney || self?.overviewView?.surroundings != nil }) { [weak self] in
                    self?.featuredWait = nil
                    self?.featured = view
                    self?.refreshHighlights()
                    self?.refreshHover()
                })
                return
            }
            makePhotoLines(in: map)
            guard let room = MapRoom(map) else { return }
            let rect = map.drawnMapRect, scale = map.bounds.width / rect.width, sight = room.visible(besidePanel: parent.aside > 0)
            guard sight.width > 150, sight.height > 150, scale.isFinite else { return clearHighlights(fading: true) }
            func scene(names: [CGRect] = [], line: [CGPoint] = []) -> TripPhotos.Scene {
                let corner = CGPoint(x: map.bounds.width - room.insets.right, y: map.bounds.height - room.insets.bottom)
                // Apple's logo and the Legal link are in the bottom left corner.
                let blocked = parent.covered.map { $0.offsetBy(dx: corner.x, dy: corner.y) } + [CGRect(x: sight.minX, y: sight.maxY - 30, width: 120, height: 30)] + names
                return TripPhotos.Scene(rect: rect, scale: scale, sight: sight, blocked: blocked, line: line, atmosphere: view.isJourney ? nil : parent.streetLayer?.atmosphere)
            }
            // They hold still while you look around, until you've zoomed or left most of them behind.
            if let last = featuredLayout, abs(log2(scale / last.scale)) < 0.3, last.size == map.bounds.size, last.aside == parent.aside, last.covered == parent.covered {
                let here = scene(), shown = last.clusters.count { $0.spots.first.map(here.shows) ?? false }
                if shown * 2 >= last.clusters.count, !last.clusters.isEmpty { return show(last.clusters, in: map) }
            }
            let around = view.isJourney ? overviewView?.surroundings : nil
            // The names are on their way. It settles again after them.
            if view.isJourney, around == nil {
                featured = nil
                return showFeatured(in: map)
            }
            let here = scene(names: around?.names ?? [], line: around?.line ?? [])
            let photos = parent.photos, stops = parent.tripStops, revision = currentRevision, aside = parent.aside, covered = parent.covered, size = map.bounds.size
            clusterTask?.cancel()
            grouping = nil
            clusterTask = Task { [weak self] in
                let clusters = await Task.detached(priority: .userInitiated) {
                    view.isJourney ? TripPhotos.make(stops, in: here) : TripPhotos.make(photos, in: here)
                }.value
                guard !Task.isCancelled, let self, let map = self.map, self.currentRevision == revision, self.featured == view, self.isFeaturing, !self.moving else { return }
                self.featuredLayout = (scale, size, aside, covered, clusters)
                self.show(clusters, in: map)
                self.refreshHover()
            }
        }
#endif

        private func show(_ clusters: [PhotoClusters.Cluster], in map: MKMapView) {
            let rect = map.visibleMapRect
            let scale = map.drawnMapRect.width / map.bounds.width
            // A day's thumbnails belong to its route, so they hold still while you pan and only go where you can't see.
#if os(macOS)
            let hasLines = isAdventure || isFeaturing
#else
            let hasLines = false
#endif
            let inset = hasLines ? rect.insetBy(dx: -rect.width, dy: -rect.height) : rect.insetBy(dx: 50 * scale, dy: 50 * scale)
            var wanted: [Photo.ID: PhotoClusters.Cluster] = [:]
            var covers: [Photo.ID: Photo] = [:]
#if os(macOS)
            var stops: [PhotoClusters.Cluster] = []
#endif
            for cluster in clusters {
                var point = cluster.center
                // From the left edge of what counts, or one just past the view's would be a whole world off.
                point.x = inset.minX + wrappedX(point.x - inset.minX)
                guard inset.contains(point), hasLines || !isCovered(point, in: map) else { continue }
#if os(macOS)
                if cluster.isRouteDot {
                    stops.append(cluster)
                    continue
                }
#endif
                // The marked photo already has a dot of its own.
                guard let cover = cluster.cover.id == selection?.photo.id ? cluster.second : cluster.cover else { continue }
                wanted[cover.id] = cluster
                covers[cover.id] = cover
            }
            groups = wanted
#if os(macOS)
            photoLines?.showStops(stops)
#endif

            for id in pendingImages.keys.filter({ wanted[$0] == nil }) {
                pendingImages.removeValue(forKey: id)?.cancel()
            }
            // A thumbnail stays only if it's the same photo in the same place. Otherwise one leaves and one arrives,
            // and nothing slides.
            for (id, marker) in highlights {
                if let cluster = wanted[id], covers[id] == marker.photo, marker.isAt(cluster.center) {
                    (marker.group, marker.spread, marker.spots) = (cluster.photos, cluster.radius, cluster.spots)
#if os(macOS)
                    marker.routePlace = cluster.routePlace
                    marker.finest = cluster.finest
#endif
                    (map.view(for: marker) as? PhotoView)?.badge(marker.group.count)
                } else {
                    highlights[id] = nil
                    retire(marker, from: map)
                }
            }
            thin(in: map)
            highlightRevision = currentRevision
            for (id, cluster) in wanted.sorted(by: { $0.value.rank < $1.value.rank }) where highlights[id] == nil && pendingImages[id] == nil {
                guard let photo = covers[id] else { continue }
                let card = hasLines ? smallCard : Self.card, key = (hasLines ? id + " small" : id) as NSString
                if let cached = thumbnailCache.object(forKey: key) {
                    addHighlight(photo, of: cluster, image: cached, to: map)
                    continue
                }
                pendingImages[id] = Task { [weak self] in
                    guard !Task.isCancelled else { return }
                    let source = await PhotoLibrary.image(for: photo.id, pixels: 320, network: true)
                    guard !Task.isCancelled, let self else { return }
                    self.pendingImages[photo.id] = nil
                    guard let source, let image = PhotoMarker.thumbnail(source, card: card), let map = self.map else { return }
                    self.thumbnailCache.setObject(image, forKey: key)
                    // The group may have changed while the picture was on its way.
                    guard self.shots != nil, self.isAdventure || !self.moving, let cluster = self.groups[photo.id] else { return }
                    self.addHighlight(photo, of: cluster, image: image, to: map)
                    self.refreshHover()
                }
            }
        }

        private func addHighlight(_ photo: Photo, of cluster: PhotoClusters.Cluster, image: PlatformImage, to map: MKMapView) {
            let marker = PhotoMarker(photo: photo, image: image, rank: cluster.rank, at: cluster.center.coordinate)
            (marker.group, marker.spread, marker.spots) = (cluster.photos, cluster.radius, cluster.spots)
#if os(macOS)
            marker.routePlace = cluster.routePlace
            marker.finest = cluster.finest
#endif
            highlights[photo.id] = marker
            map.addAnnotation(marker)
            showLines(in: map)
        }

        /// Keeps a day's thumbnails tied to its route.
        private func showLines(in map: MKMapView) {
#if os(macOS)
            photoLines?.show(highlights.values.filter { !$0.spots.isEmpty }) {
                // One past the edge of the view has no view of its own, but its line still reaches in.
                hasReached($0) && ((map.view(for: $0) as? PhotoView)?.isShown ?? true)
            }
#endif
        }

#if os(macOS)
        /// Opens a dot into its photo, or closes the one that's open.
        func openDot(_ photo: Photo?) {
            dotTask?.cancel()
            dotTask = nil
            dotCard?.shrink()
            dotCard = nil
            guard let photo, isAdventure, highlights[photo.id] == nil, photoLines?.dot(of: photo) != nil else { return }
            dotTask = Task { [weak self] in
                // Not for every dot the pointer passes on its way somewhere.
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let image = await self?.thumbnail(of: photo), !Task.isCancelled, let self, self.hover == photo, !self.moving,
                      let map = self.map, let lines = self.photoLines, let room = MapRoom(map), let (spot, stop) = lines.dot(of: photo) else { return }
                let rect = map.drawnMapRect, scale = map.bounds.width / rect.width, half = AdventurePhotos.card / 2
                let photos = self.highlights.values.map { marker in
                    let middle = rect.point(of: MKMapPoint(marker.coordinate), scale: scale)
                    return CGRect(x: middle.x - half, y: middle.y - half, width: half * 2, height: half * 2)
                }
                let corner = CGPoint(x: map.bounds.width - room.insets.right, y: map.bounds.height - room.insets.bottom)
                let place = DotCard.place(at: spot, in: room.visible(besidePanel: true),
                                          avoiding: self.parent.covered.map { $0.offsetBy(dx: corner.x, dy: corner.y) },
                                          route: self.parent.adventureRoute?.line(scale: 1 / scale).map { rect.point(of: $0, scale: scale) } ?? [],
                                          photos: photos, dots: lines.dots)
                let card = DotCard(stop, image: image, dot: spot, card: place, on: map)
                map.addSubview(card)
                card.grow()
                self.dotCard = card
            }
        }

        /// The map or its photos changed under it. If the pointer's still on a dot once that's over, it opens again.
        func closeDot() {
            guard dotTask != nil || dotCard != nil else { return }
            openDot(nil)
            hover = nil
        }

        private func thumbnail(of photo: Photo) async -> PlatformImage? {
            let key = photo.id + " small" as NSString
            if let image = thumbnailCache.object(forKey: key) { return image }
            guard let source = await PhotoLibrary.image(for: photo.id, pixels: 320, network: true),
                  let image = PhotoMarker.thumbnail(source, card: AdventurePhotos.card) else { return nil }
            thumbnailCache.setObject(image, forKey: key)
            return image
        }

        private func hasReached(_ marker: PhotoMarker) -> Bool {
            if marker === selection { return true }
            if isAdventure { return AdventureTrace.reached(marker.routePlace, through: trace.head) }
            guard showsJourney, let place = marker.spots.first else { return true }
            return overviewView?.hasReached(place) ?? true
        }

        /// Which of a journey's places a photo on the map stands for, while you're far enough out to see the journey.
        func journeyPlace(of photo: Photo) -> MKMapPoint? { showsJourney ? highlights[photo.id]?.spots.first : nil }

        /// The line got to another of the journey's places, whose photos were waiting for it.
        func reachedPlace() {
            guard let map, isFeaturing, !highlights.isEmpty else { return }
            thin(in: map)
            refreshHover()
        }
#endif

        /// Whether a thumbnail there would be partly behind something. It's decided once the map is still, so none of
        /// them ever moves to get out of the way.
        private func isCovered(_ point: MKMapPoint, in map: MKMapView) -> Bool {
            guard !parent.covered.isEmpty else { return false }
            var spot = map.convert(point.coordinate, toPointTo: map)
#if os(macOS)
            if !map.isFlipped { spot.y = map.bounds.height - spot.y }
#endif
            let card = CGRect(x: spot.x, y: spot.y, width: 0, height: 0).insetBy(dx: -Self.card / 2, dy: -Self.card / 2)
            let corner = CGPoint(x: map.bounds.width - map.safeAreaInsets.right, y: map.bounds.height - map.safeAreaInsets.bottom)
            return parent.covered.contains { $0.offsetBy(dx: corner.x, dy: corner.y).intersects(card) }
        }

        /// Photos stay the same size while the map shrinks under them. The lesser ones leave as they close in on
        /// better ones, so they never bunch up, and they're all gone by the time the streets take over.
        /// Each is either there or not. If how faint it is depended on the zoom, it could stay half there.
        private func thin(in map: MKMapView) {
            let scale = map.drawnMapRect.width / max(1, map.bounds.width)
            let close = isAdventure || map.region.span.latitudeDelta < Self.photoSpan
            let views = highlights.values.sorted(by: { $0.rank < $1.rank }).compactMap { marker -> (view: PhotoView, point: MKMapPoint, isFar: Bool)? in
                guard let view = map.view(for: marker) as? PhotoView else { return nil }
#if os(macOS)
                if !hasReached(marker) {
                    view.waitForRoute()
                    return nil
                }
#endif
                // One with a line can be seen from anywhere.
                return (view, MKMapPoint(marker.coordinate), !marker.spots.isEmpty)
            }
            let space = views.map { ($0.point, $0.view.isShown) }
            let fits = Self.fitting(space, scale: scale, spacing: spacing)
            for (entry, fit) in zip(views, fits) { entry.view.show((close || entry.isFar) && fit) }
#if os(macOS)
            updatePhotographedStops(in: map)
#endif
            showLines(in: map)
        }

#if os(macOS)
        /// A stop's own thumbnail must be ready and in sight before the light leaves.
        private func updatePhotographedStops(in map: MKMapView) {
            guard let atmosphere else { return }
            guard !isAdventure, map.region.span.latitudeDelta < Self.photoSpan, let stops = parent.lights?.remote?.byPhoto, !stops.isEmpty else {
                atmosphere.photographedStops = []
                return
            }
            let visible = map.visibleMapRect
            var photographed: Set<String> = []
            for marker in highlights.values where visible.shows(MKMapPoint(marker.coordinate)) {
                guard let view = map.view(for: marker) as? PhotoView, view.isShown, !view.isHidden else { continue }
                for photo in marker.group {
                    if let id = stops[photo.id] { photographed.insert(id) }
                }
            }
            atmosphere.photographedStops = photographed
        }
#endif

        /// Which thumbnails have room, taking the best first.
        nonisolated static func fitting(_ places: [(point: MKMapPoint, shown: Bool)], scale: Double, spacing: Double = spacing) -> [Bool] {
            var kept: [MKMapPoint] = []
            return places.map { place in
                // One that's gone needs a little more room to come back, so it can't flicker.
                let room = spacing - (place.shown ? 8 : 2)
                let fits = kept.allSatisfy {
                    max(abs(remainder($0.x - place.point.x, MKMapSize.world.width)), abs($0.y - place.point.y)) / scale > room
                }
                if fits { kept.append(place.point) }
                return fits
            }
        }
        /// The ones with lines are smaller and closer together, to leave room around a day's route or a trip's streets.
        private var smallCard: Double {
#if os(macOS)
            AdventurePhotos.card
#else
            Self.card
#endif
        }
        private var spacing: Double {
#if os(macOS)
            if isAdventure || highlights.values.contains(where: { !$0.spots.isEmpty }) { return AdventurePhotos.card + AdventurePhotos.gap }
#endif
            return Self.spacing
        }
        /// Degrees of latitude in view when the last photos go.
        private static let photoSpan = 0.027

        private func retire(_ marker: PhotoMarker, from map: MKMapView) {
            guard let view = map.view(for: marker) as? PhotoView else { return map.removeAnnotation(marker) }
            view.leave { [weak map] in map?.removeAnnotation(marker) }
        }
    }
}

final class PhotoMarker: NSObject, MKAnnotation {
    let photo: Photo
    let image: PlatformImage
    let coordinate: CLLocationCoordinate2D

    /// Position in the featured order, or nil for the selected spot.
    let rank: Int
    /// Half the size of the clickable part.
    let reach: CGSize
    /// All the photos it stands for, including its own.
    var group: [Photo] = []
    /// How far they reach, in meters.
    var spread = 0.0
    /// Where it is on an adventure's route, once for each drawing of the line.
    var spots: [MKMapPoint] = []
#if os(macOS)
    var finest = RouteShape.closest
    var routePlace: Double?
#endif

    init(photo: Photo, image: PlatformImage, rank: Int? = nil, at place: CLLocationCoordinate2D? = nil) {
        coordinate = place ?? photo.coordinate
        self.photo = photo
        self.image = image
        self.rank = rank ?? 0
        reach = rank == nil ? CGSize(width: 9, height: 9)
            : CGSize(width: image.size.width / 2 - 12, height: image.size.height / 2 - 12)
    }

    func isAt(_ point: MKMapPoint) -> Bool {
        let place = point.coordinate
        return abs(coordinate.latitude - place.latitude) < 1e-7 && abs(coordinate.longitude - place.longitude) < 1e-7
    }

    static let selectionImage = PlatformImage.drawn(size: CGSize(width: 16, height: 16)) { _ in
        let rect = CGRect(x: 0, y: 0, width: 16, height: 16)
        PlatformColor(srgbRed: 0.35, green: 0.05, blue: 0.3, alpha: 1).setFill()
        PlatformBezierPath.oval(rect).fill()
        PlatformColor.white.setFill()
        PlatformBezierPath.oval(rect.insetBy(dx: 1.25, dy: 1.25)).fill()
        PlatformColor(srgbRed: 1, green: 0.18, blue: 0.70, alpha: 1).setFill()
        PlatformBezierPath.oval(rect.insetBy(dx: 3.1, dy: 3.1)).fill()
    }

    /// A rounded photo with a thin white border, like the ones in Photos and Maps.
    static func thumbnail(_ image: PlatformImage, card side: Double = PhotoMap.Coordinator.card) -> PlatformImage? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let card = CGSize(width: side, height: side)
        let canvas = CGSize(width: card.width + 2 * margin, height: card.height + 2 * margin)
        return PlatformImage.drawn(size: canvas) { context in
            context.interpolationQuality = .high
            let frame = CGRect(x: margin, y: margin, width: card.width, height: card.height)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -2 * upward), blur: 7, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
            PlatformColor.white.setFill()
            PlatformBezierPath.rounded(frame, radius: 15).fill()
            context.restoreGState()
            let window = frame.insetBy(dx: 2.5, dy: 2.5)
            PlatformBezierPath.rounded(window, radius: 12.5).addClip()
            let scale = max(window.width / image.size.width, window.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: window.midX - size.width / 2, y: window.midY - size.height / 2,
                                  width: size.width, height: size.height))
        }
    }
    nonisolated static let margin = 12.0
}
