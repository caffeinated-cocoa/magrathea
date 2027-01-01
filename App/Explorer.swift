import SwiftUI
import MagratheaKit
import MapKit
import Photos

struct Explorer: View {
    @Bindable var atlas: Atlas
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var calm
    /// The city under the pointer from far away, and where its light is.
    @State private var glance: (id: String, title: String, point: CGPoint)?
    /// MapKit can't draw if it starts with no active display, and doesn't recover on its own.
    @State private var startedDark = !Explorer.hasDisplay
    @State private var mapGeneration = 0
    @State private var list = CityList()
    @FocusState private var finding: Bool
    private var streets: Exploration { atlas.streets }
    private var hasPanel: Bool { atlas.hasAccess && atlas.hasPanel }
    private var columns: Binding<NavigationSplitViewVisibility> {
        // What SwiftUI says back is ignored: asked to hide while still sliding open, it says it's open, and that would
        // undo the hiding. The split view says when it's dragged shut.
        Binding { atlas.sidebarShown ? .all : .detailOnly } set: { _ in }
    }

    private var navigation: some View {
        NavigationSplitView(columnVisibility: columns) {
            Sidebar(streets: streets, atlas: atlas, list: list, finding: $finding)
                .equatable()
                .modifier(SidebarColumn(atlas: atlas))
        } detail: {
            map
                .accessibilityHidden(atlas.viewing != nil)
                // Over the map and any panel, beside the sidebar.
                .overlay { ViewerOverlay(atlas: atlas) }
                .toolbar {
                    if let viewing = atlas.viewing {
                        ViewerToolbar(atlas: atlas, viewing: viewing)
                    } else {
                        // Nothing to show, but without a toolbar the sidebar drops below the window buttons.
                        ToolbarSpacer(.flexible)
                    }
                }
        }
        .preferredColorScheme(.dark)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // A photo needs its toolbar in full screen, and SwiftUI only looks at this on the way in, so it always stays.
        .windowToolbarFullScreenVisibility(.visible)
    }

    private var updating: some View {
        navigation
        .task(id: atlas.libraryVersion) {
            await list.findFamiliar(atlas)
            let recent = (list.familiar.filter(\.isHome) + list.familiar.filter { !$0.isHome }).prefix(6).map(\.city)
            async let streetsReady: () = streets.prepare(recent, in: atlas)
            await streets.prepareCityPages(recent, in: atlas)
            await streetsReady
        }
        .task(id: list.tripRequest(atlas)) { await atlas.prepareTrips(from: list) }
        // Before anyone scrolls to them.
        .task(id: atlas.earthReady) {
            await atlas.mapRest()
            await RowPictures.prepare(atlas.tripYears.flatMap(\.rows).map(\.cover) + atlas.worldwideYears.flatMap(\.rows).compactMap(\.cover), in: atlas)
        }
        .task(id: list.coverRequest(atlas)) { await list.findCovers(atlas) }
        .task(id: atlas.sidebarCity.flatMap { atlas.covers.photos[$0.id] }) {
            await atlas.mapRest()
            if !Task.isCancelled { withAnimation(.smooth) { streets.updatePicture() } }
        }
        .task(id: streets.source(for: atlas)) { await streets.load(atlas) }
        .task(id: streets.display) { await streets.render() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            streets.reference = .now
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            reviveMap()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in
            reviveMap()
        }
    }

    private var showingProblem: Binding<Bool> {
        Binding { atlas.problem != nil } set: { if !$0 { atlas.problem = nil } }
    }

    var body: some View {
        updating
        .onAppear { atlas.activate() }
        .onChange(of: phase) { _, phase in
            if phase == .active { atlas.activate(); reviveMap() }
        }
        .onChange(of: atlas.selection) { _, photo in
            if atlas.flyby.isActive && atlas.flyby.current != photo { atlas.flyby.stop() }
        }
        .onChange(of: streets.cutoff) { atlas.updateOverviewRange() }
        .onChange(of: streets.reference) { atlas.updateOverviewRange() }
        .onDisappear { atlas.flyby.stop() }
        .background {
            Button("Find", action: find).keyboardShortcut("f").opacity(0).accessibilityHidden(true).disabled(!atlas.hasAccess)
        }
        .background {
            FullScreen {
                // Search first, also when you've clicked out of the field and left the words in it.
                if !list.query.isEmpty { list.query = ""; return true }
                return atlas.dismiss()
            }
        }
        .alert("Couldn’t update your map", isPresented: showingProblem) {
            Button("Try Again") { atlas.refresh() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(atlas.problem ?? "") }
    }

    private static var hasDisplay: Bool {
        var count: UInt32 = 0
        return CGGetActiveDisplayList(0, nil, &count) == .success && count > 0
    }

    /// Puts you in the search field, bringing the sidebar back first if it's hidden.
    private func find() {
        guard atlas.sidebarHidden else { return finding = true }
        withAnimation { atlas.sidebarHidden = false }
        Task {
            // The field can't take focus until it's on screen.
            try? await Task.sleep(for: .milliseconds(350))
            finding = true
        }
    }

    private func reviveMap() {
        guard startedDark, Self.hasDisplay else { return }
        startedDark = false
        mapGeneration += 1
        appLog.notice("Display is back; rebuilding the map")
    }

    private var map: some View {
        let day = atlas.adventures.detail
        let trip = atlas.openTrip, earth = atlas.earthMap
        let layer = trip != nil ? atlas.tripStreets : streets.overlay
        return PhotoMap(photos: atlas.photosForMap, revision: atlas.mapRevision,
                 selection: atlas.selection, target: atlas.target, showPhotos: atlas.hasAccess,
                 streetLayer: layer,
                 lights: trip != nil ? atlas.tripLights : earth == nil ? streets.lights : atlas.overviewLights, since: streets.cutoff,
                  onPlace: { point, radius in
            if atlas.openTrip != nil { return atlas.tripArea(around: point, radius: radius) }
            guard atlas.earthMap == nil else { return nil }
            atlas.selection = nil
            streets.select(around: point, radius: radius)
            if streets.vicinity != nil { atlas.clearBrowse() }
            return streets.vicinity?.area
        }, onGroup: { group in
            if atlas.openTrip != nil {
                if let photo = group.cover ?? group.photos.first { atlas.view(photo, among: group.photos) }
                return
            }
            atlas.closePanel()
            atlas.selection = nil
            streets.select(group)
        }, onLight: { city in
            if atlas.overview == .adventures, atlas.sidebarCity == nil, atlas.adventures.day == nil {
                atlas.openAdventureCount(city)
            } else {
                atlas.open(city)
            }
        }, onBounds: atlas.moved, onPick: { photo, origin in
            if atlas.adventures.detail != nil { atlas.viewAdventurePhoto(photo, from: origin) }
            // In the order of the city pane, if it's showing.
            else if let page = atlas.tripPage, page.album.photos.contains(photo) { atlas.view(photo, among: page.album.photos, from: origin) }
            else if let trip = atlas.openTrip { atlas.view(photo, among: trip.photos.filter { !atlas.excluded.contains($0.id) }, from: origin) }
            else { atlas.view(photo, from: origin) }
        }, onGlance: { light, point in
            withAnimation(.smooth(duration: 0.18)) { glance = light.map { ($0.id, $0.title, point) } }
        }, onFlight: { atlas.isFlying = $0 }, onMovement: { moving, hand in
            atlas.adventureMapMovement(moving, byHand: hand)
        }, onArrival: atlas.arrive, adventureRoute: atlas.adventures.route,
           adventureDay: day.map { atlas.adventures.prepared?.day ?? $0.id },
           adventureOpening: atlas.adventures.prepared?.opening,
           streetsComing: { [streets, atlas] in trip == nil ? streets.isComing(after: layer) : atlas.tripLights == nil },
           sidebar: atlas.sidebar,
           covered: atlas.hasAccess && !atlas.flyby.isActive ? TimeSlider.covered(streets.window, padding: 16) : [],
           aside: hasPanel ? MapRoom.panel : 0, onMap: { atlas.mapRoom = $0 }, onRemote: atlas.open, earthMap: earth, earthFocus: atlas.overviewFocus, onTags: { atlas.pointing.tags = $0 }, onPoint: { hit in
            atlas.pointing.trips = Set(hit?.trips.map(\.id) ?? [])
        }, onTrip: atlas.chooseTripOnMap, onTrips: atlas.showTrips, onCities: atlas.openAdventureCounts,
           trip: trip?.row.id, tripPlace: atlas.tripPlace, tripPlaceFrame: atlas.tripPlaceFrame,
           journey: trip?.journey, onStop: atlas.showTripPlace(at:), onPulledBack: atlas.pulledBack, tripStops: atlas.tripStops)
        .id(mapGeneration)
        .ignoresSafeArea()
        .overlay {
            if !atlas.hasAccess { Welcome(atlas: atlas) }
        }
        .overlay {
            if let glance {
                GeometryReader { proxy in
                    // The map runs under the sidebar and the toolbar, but this shouldn't.
                    NameTag(point: CGPoint(x: glance.point.x - proxy.safeAreaInsets.leading, y: glance.point.y - proxy.safeAreaInsets.top)) {
                        Text(glance.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
                            .padding(.horizontal, 12).padding(.vertical, 6).glassEffect(.night, in: .capsule)
                    }
                }
                .allowsHitTesting(false).id(glance.id).transition(.opacity)
            }
        }
        .overlay { MapTags(pointing: atlas.pointing, covered: TimeSlider.covered(streets.window, padding: 16)) }
        .overlay(alignment: .topTrailing) {
            if atlas.flyby.isActive, let photo = atlas.selection {
                PhotoCard(photo: photo).id(photo.id).environment(\.timeZone, atlas.timeZone(for: photo)).padding(.trailing, 16).padding(.top, 4)
                    .transition(calm ? .opacity : .scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity))
            }
        }
        .overlay {
            ZStack(alignment: .topLeading) {
                Color.clear.allowsHitTesting(false)
                if hasPanel {
                    // Clip the slide at the sidebar's edge, so it comes from underneath it.
                    ZStack {
                        if let list = atlas.panelList {
                            panelList(list).modifier(Underneath(isCovered: atlas.adventures.detail != nil || atlas.tripPage != nil))
                        }
                        if let page = atlas.tripPage {
                            CityPage(atlas: atlas, trip: page).id(page.id)
                                .modifier(PlacePanelGlass())
                                .modifier(Underneath(isCovered: atlas.adventures.detail != nil))
                        }
                        if atlas.adventures.detail != nil { AdventurePanel(atlas: atlas) }
                        else if atlas.openTrip == nil, let spot = streets.panel { PlacePanel(atlas: atlas, streets: streets, vicinity: spot) }
                    }
                    // Level with the sidebar, or clear of the window buttons when that's away.
                    // The map moves Apple's logo and the Legal link out from under it.
                    .padding(.top, atlas.sidebarShown ? SidebarWidth.margin : 52)
                    .padding([.leading, .bottom], 8)
                    .transition(calm ? .opacity : .offset(x: -PlacePanel.width - 8))
                }
            }
            .clipped()
            .ignoresSafeArea(edges: .top)
            .animation(.spring(duration: 0.42, bounce: 0.16), value: hasPanel)
        }
        .overlay(alignment: .bottom) {
            if atlas.flyby.isActive {
                FlybyControls(flyby: atlas.flyby)
                    .environment(\.timeZone, atlas.flyby.current.map(atlas.timeZone) ?? .current)
                    .padding(.bottom, 40)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if atlas.hasAccess, !atlas.flyby.isActive {
                TimeSlider(window: Bindable(streets).window).padding([.trailing, .bottom], 16)
            }
        }
        .animation(.smooth(duration: 0.25), value: atlas.selection)
    }

    @ViewBuilder
    private func panelList(_ list: Atlas.BrowseList) -> some View {
        switch list {
        case .city(let city): AllAdventuresPanel(atlas: atlas, city: city).id(city.id)
        case .trips(let city):
            TripsPanel(atlas: atlas, title: "Trips", subtitle: city.title, years: atlas.tripYears(in: city)) { row in
                CityTripRow(atlas: atlas, city: city, row: row) { atlas.chooseTrip(row.id) }
            }
            .id(city.id)
        case .picked(let title, let trips):
            let years = atlas.tripYears(among: trips), count = years.reduce(0) { $0 + $1.rows.count }
            TripsPanel(atlas: atlas, title: title, subtitle: "\(count.formatted()) \(count == 1 ? "trip" : "trips")", years: years) { row in
                OverviewTripRow(atlas: atlas, row: row)
            }
            .id(trips)
        }
    }
}

/// A panel that another has opened over, kept as it was to go back to.
private struct Underneath: ViewModifier {
    let isCovered: Bool

    func body(content: Content) -> some View {
        content.opacity(isCovered ? 0 : 1).allowsHitTesting(!isCovered).disabled(isCovered).accessibilityHidden(isCovered)
    }
}

/// Puts a city's name above its light, or below if there's no room, and always all the way on the map.
private struct NameTag: Layout {
    let point: CGPoint

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews {
            let size = view.sizeThatFits(.unspecified), margin = size.width / 2 + 10
            let above = point.y - 14 - size.height
            view.place(at: CGPoint(x: bounds.minX + max(margin, min(bounds.width - margin, point.x)),
                                   y: bounds.minY + (above > 4 ? above : point.y + 14)), anchor: .top, proposal: .unspecified)
        }
    }
}

/// Names beside what's pointed at on Trips and Adventures. Each goes where it covers nothing, or not at all.
private struct MapTags: View {
    let pointing: OverviewPointing
    /// Measured back from the bottom trailing corner.
    let covered: [CGRect]

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            TagLayout(tags: pointing.tags.map { tag in
                var tag = tag
                tag.point = CGPoint(x: tag.point.x - insets.leading, y: tag.point.y - insets.top)
                tag.lines = tag.lines.map { CGPoint(x: $0.x - insets.leading, y: $0.y - insets.top) }
                return tag
            }, covered: covered.map { $0.offsetBy(dx: proxy.size.width, dy: proxy.size.height) }) {
                ForEach(pointing.tags) { tag in
                    VStack(spacing: 1) {
                        Text(tag.title).font(.system(size: 13, weight: .semibold))
                        if let detail = tag.detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                    }
                    .lineLimit(1).padding(.horizontal, 12).padding(.vertical, 6)
                    .glassEffect(.night, in: .rect(cornerRadius: tag.detail == nil ? 14 : 13)).frame(maxWidth: 320).fixedSize()
                    .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.16), value: pointing.tags.map(\.id))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct TagLayout: Layout {
    let tags: [MapTag]
    let covered: [CGRect]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let room = CGRect(origin: .zero, size: bounds.size).insetBy(dx: 8, dy: 6)
        var taken = covered + tags.map { CGRect(x: $0.point.x - 7, y: $0.point.y - 7, width: 14, height: 14) }
        for (i, view) in subviews.enumerated() {
            // One that's fading out has already left the list.
            guard tags.indices.contains(i) else { continue }
            let size = view.sizeThatFits(.unspecified), tag = tags[i], point = tag.point
            let left = min(max(room.minX, point.x - size.width / 2), room.maxX - size.width)
            let above = CGRect(origin: CGPoint(x: left, y: point.y - 13 - size.height), size: size)
            let below = CGRect(origin: CGPoint(x: left, y: point.y + 13), size: size)
            let beside = [CGRect(origin: CGPoint(x: point.x + 13, y: point.y - size.height / 2), size: size),
                          CGRect(origin: CGPoint(x: point.x - 13 - size.width, y: point.y - size.height / 2), size: size)]
            let spots = (tag.below ? [below] + beside + [above] : [above, below] + beside).filter { spot in
                room.contains(spot) && !taken.contains { $0.intersects(spot) }
            }
            // The first that's off the line, or as far off as it gets.
            let spot = spots.min { a, b in tag.lines.count(where: a.contains) < tag.lines.count(where: b.contains) }
            // No room is no name. The main one comes first.
            let origin = spot?.origin ?? CGPoint(x: -10_000, y: 0)
            if let spot { taken.append(spot.insetBy(dx: -3, dy: -3)) }
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), anchor: .topLeading, proposal: .unspecified)
        }
    }
}

/// Search and suggestions, after the sidebar in Apple Maps.
private struct Sidebar: View, Equatable {
    let streets: Exploration
    let atlas: Atlas
    @Bindable var list: CityList
    let finding: FocusState<Bool>.Binding
    @Environment(\.accessibilityReduceMotion) private var calm
    /// What a search turns up among your photos, and what it was worked out for.
    @State private var found: (request: FoundRequest?, matches: [Search.Match]) = (nil, [])
    @State private var taken: [MKMapItem: [Photo]] = [:]
    /// The names of the sections you've closed, one per line.
    @AppStorage("collapsedSections") private var collapsed = ""
    /// The result Up and Down are on, and Return opens. Nil until the first Down, and it's cleared when the results change.
    @State private var highlight: String?
    @State private var kept = Kept()

    /// It's always handed the same things, and notices for itself when something in them changes. Without this, every
    /// step of a flight to a trip laid out all the lists again.
    nonisolated static func == (a: Self, b: Self) -> Bool { a.streets === b.streets && a.atlas === b.atlas && a.list === b.list }

    /// What the Trips and Adventures lists last showed. Out of sight they keep it, so a change of time range only lays
    /// out the list you're looking at.
    private final class Kept {
        var trips: [TripList.Year]?
        var adventures: [AdventureBrowse.Year]?
    }

    var body: some View {
        let showingCity = atlas.sidebarCity != nil
        // Results take the place of the list or the city's page, which stay underneath as they were.
        let searching = !list.query.isEmpty
        // One copy of the three, over whichever list is showing, which runs underneath them.
        let header = Group {
            if atlas.earthReady { overviewRows }
            else { CityProgress(atlas: atlas, streets: streets, visits: [], trips: [], city: nil) }
        }
        ZStack {
            ZStack {
                CityOverviewList(content: {
                    if atlas.earthHasPhotos { cities }
                    else if atlas.earthReady { Text("No Photos").foregroundStyle(.secondary) }
                }, selection: current, header: header, credit: credit)
                    .modifier(OverviewVisibility(shown: atlas.overview == .cities))
                ScrollViewReader { scroll in
                    CityOverviewList(content: { if atlas.earthReady { tripRows } }, selection: nil, header: header, credit: credit)
                        // A trip opened from the map or a search can be anywhere in the list.
                        .onChange(of: atlas.revealed?.turn) { if let trip = atlas.revealed?.trip { scroll.scrollTo(trip, anchor: .center) } }
                }
                .onScrollPhaseChange { _, phase in if atlas.overview == .trips, phase.isScrolling { atlas.clearOverviewPreview() } }
                .modifier(OverviewVisibility(shown: atlas.overview == .trips))
                CityOverviewList(content: { if atlas.earthReady { worldwideRows } }, selection: nil, header: header, credit: credit)
                    .onScrollPhaseChange { _, phase in if atlas.overview == .adventures, phase.isScrolling { atlas.clearOverviewPreview() } }
                    .modifier(OverviewVisibility(shown: atlas.overview == .adventures))
            }
            // Gone before the city's page shows, and back once it has left, so one is never read through the other.
            .opacity(showingCity || searching ? 0 : 1)
            .animation(showingCity ? .easeOut(duration: 0.1) : .easeOut(duration: 0.2).delay(0.12), value: showingCity)
            .allowsHitTesting(!showingCity && !searching)
            .accessibilityHidden(showingCity || searching)
            .onChange(of: citiesInView) { _, next in
                guard let next else { return }
                list.inView = next
                withAnimation(.smooth(duration: 0.3)) {
                    list.arrange(atlas)
                }
            }
            if searching { results }
        }
        // Over the list, which stays as it was underneath, without having a say in the column's width.
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if let city = atlas.sidebarCity {
                    // Only the card rises and leaves. From city to city, what's in it changes in place.
                    ZStack {
                        // Given what it shows, which it keeps while it leaves.
                        CityPage(atlas: atlas, city: city, summary: list.familiar.first { $0.city == city },
                                 album: streets.cityPhotos, coverage: atlas.sidebarCoverage, isCovered: searching)
                            .id(city.id)
                            .transition(.identity)
                    }
                    .transition(card)
                }
            }
            .frame(width: SidebarWidth.column)
            // The photo runs up under the window buttons and the search field.
            .ignoresSafeArea(edges: .top)
            .opacity(searching ? 0 : 1)
            .allowsHitTesting(!searching)
            .accessibilityHidden(searching)
        }
        .searchable(text: $list.query, placement: .sidebar, prompt: "Search")
        .searchFocused(finding)
        .background { SearchFocus(move: move, submit: submit) }
        .onSubmit(of: .search) { submit() }
        .onChange(of: list.query) { highlight = nil }
        .onChange(of: entries.map(\.id)) { highlight = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in atlas.clearOverviewPreview() }
        .task(id: list.searchRequest(atlas)) { await list.search(atlas) }
        .task(id: foundRequest) {
            let request = foundRequest, input = input
            guard !request.text.isEmpty else { return found = (request, []) }
            // Not for every letter of a word typed quickly.
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            let matches = await Task.detached(priority: .userInitiated) { Search.matches(request.text, in: input) }.value
            if !Task.isCancelled { found = (request, matches) }
        }
        .onChange(of: list.results) { taken = list.photos(at: list.results, atlas) }
        .onChange(of: atlas.mapRevision) { taken = list.photos(at: list.results, atlas) }
        .onChange(of: streets.cutoff) { withAnimation(.smooth(duration: 0.35)) { list.arrange(atlas) } }
    }

    private var credit: some View {
        Link("Streets © OpenStreetMap", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            // Tall enough for rows to have faded before they reach it.
            .padding(.horizontal, 18).padding(.top, 22).padding(.bottom, 10)
    }

    /// A list of its own, so it starts at the top and the other keeps its place.
    private var results: some View {
        ScrollViewReader { scroll in
            List { matches }
                .listStyle(.sidebar)
                .contentMargins(.top, 0, for: .scrollContent)
                .safeAreaBar(edge: .bottom, spacing: 0) { credit }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .onChange(of: list.query) { showFirst(scroll) }
                .onChange(of: found.matches.first?.id) { showFirst(scroll) }
                .onChange(of: highlight) { _, id in if let id { withAnimation(.smooth(duration: 0.2)) { scroll.scrollTo(id) } } }
        }
    }

    /// Everything the results list shows, in order: cities, what search matched, then places from Apple Maps.
    private enum Entry: Identifiable {
        case city(City)
        case match(Search.Match)
        case place(Int, MKMapItem)

        var id: String {
            switch self {
            case .city(let city): "city \(city.id)"
            case .match(let match): "match \(match.id)"
            case .place(let index, _): "place \(index)"
            }
        }
    }

    private var entries: [Entry] {
        list.cities(atlas).map(Entry.city) + found.matches.map(Entry.match)
            + list.places(atlas).enumerated().map { Entry.place($0.offset, $0.element) }
    }

    /// Up and Down from the field. Nothing is highlighted, then the first, then each one down, stopping at the last;
    /// Up from the first goes back to nothing. False when there are no results, so the field keeps the key.
    private func move(_ step: Int) -> Bool {
        let ids = entries.map(\.id)
        guard !ids.isEmpty else { return false }
        let index = highlight.flatMap { ids.firstIndex(of: $0) }
        switch (index, step) {
        case (nil, 1): highlight = ids[0]
        case (nil, _): break
        case (0, -1): highlight = nil
        case (let index?, _): highlight = ids[min(max(index + step, 0), ids.count - 1)]
        }
        return true
    }

    private struct FoundRequest: Equatable {
        let text: String
        let city: City.ID?
        let streets: UUID?
        let photos, cities: Int
        let trips: [DateInterval]
    }

    private var foundRequest: FoundRequest {
        FoundRequest(text: list.query.trimmingCharacters(in: .whitespacesAndNewlines), city: atlas.sidebarCity?.id,
                     streets: streets.history?.id,
                     photos: atlas.mapRevision, cities: list.familiar.count, trips: atlas.searchTripRows.map(\.id))
    }

    private var input: Search.Input {
        Search.Input(photos: atlas.mapPhotos, catalog: streets.catalog.cities, city: streets.city, history: streets.history,
                     familiar: list.familiar, tripRows: atlas.searchTripRows, tripPlaces: atlas.searchTripPlaces,
                     remote: streets.remotePlaces)
    }

    private func showFirst(_ scroll: ScrollViewProxy) {
        if let first = entries.first { scroll.scrollTo(first.id, anchor: .bottom) }
    }

    /// Out of search, to what was picked.
    private func pick(_ action: () -> Void) {
        list.query = ""
        finding.wrappedValue = false
        action()
    }

    private func run(_ entry: Entry) {
        switch entry {
        case .city(let city): pick { atlas.open(city) }
        case .match(let match): pick { Search.open(match, in: atlas) }
        case .place(_, let item): pick { list.go(item, atlas) }
        }
    }

    /// The highlighted result if there is one, otherwise the first row.
    private func submit() {
        if let highlight, let entry = entries.first(where: { $0.id == highlight }) { return run(entry) }
        if let city = list.cities(atlas).first { return pick { atlas.open(city) } }
        func open(_ matches: [Search.Match]) {
            if let match = matches.first { pick { Search.open(match, in: atlas) } }
            else if let result = list.places(atlas).first { pick { list.go(result, atlas) } }
        }
        let request = foundRequest
        if found.request == request { return open(found.matches) }
        // Return can come before the matches do. Reading local names shouldn't hold up the field.
        let input = input
        Task {
            let matches = await Task.detached(priority: .userInitiated) { Search.matches(request.text, in: input) }.value
            if request == foundRequest { open(matches) }
        }
    }

    @ViewBuilder
    private var matches: some View {
        ForEach(entries) { entryRow($0) }
        if list.searching { LoadingRing(size: 22).frame(maxWidth: .infinity).padding(.vertical, 6) }
        if let message = list.message, list.cities(atlas).isEmpty, found.matches.isEmpty { Text(message).foregroundStyle(.secondary) }
        // A date or a trip is only looked for here, so there's nothing more to wait for.
        if found.request == foundRequest, found.matches.isEmpty, list.results.isEmpty,
           Search.mapsText(foundRequest.text, familiar: list.familiar, city: streets.city) == nil {
            Text("No photos found.").foregroundStyle(.secondary)
        }
    }

    /// A result is a button. The highlighted one looks selected, as a row does in the sidebar.
    private func entryRow(_ entry: Entry) -> some View {
        Button { run(entry) } label: {
            switch entry {
            case .city(let city):
                label(city.title, detail: city.place) { CityIcon(photo: atlas.covers.photos[city.id], isHome: false) }
            case .match(let match):
                resultLabel(match.title, detail: match.detail, symbol: match.symbol, color: match.color)
            case .place(_, let item):
                let count = taken[item]?.count ?? 0
                let detail = [count == 0 ? nil : "\(count.formatted()) \(count == 1 ? "photo" : "photos")", item.address?.fullAddress]
                resultLabel(item.name ?? "Place", detail: detail.compactMap { $0 }.joined(separator: " · "), symbol: "mappin", color: .red)
            }
        }
        .buttonStyle(BrowseButtonStyle(radius: 8, selected: highlight == entry.id))
        .id(entry.id)
    }

    private func resultLabel(_ title: String, detail: String, symbol: String, color: Color) -> some View {
        label(title, detail: detail) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(color.gradient, in: .circle)
        }
    }

    @ViewBuilder
    private var overviewRows: some View {
        let counts = atlas.earthCounts
        VStack(alignment: .leading, spacing: 0) {
            if streets.cutoff != nil {
                Text("Past \(streets.window.span)").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 6).padding(.bottom, 7)
            }
            let count = CityProgress.counts(visits: list.visited.map(\.visit), trips: [], since: streets.cutoff).cities
            overviewRow(.cities, title: "Cities", symbol: "globe.americas.fill", count: count)
            overviewRow(.trips, title: "Trips", symbol: "airplane", count: counts.trips ?? 0)
            overviewRow(.adventures, title: "Adventures", symbol: "figure.hiking", count: counts.adventures ?? 0)
        }
        // As with the credit, rows need this much room to have faded before they reach the words.
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 22)
    }

    private func overviewRow(_ mode: Atlas.Overview, title: String, symbol: String, count: Int) -> some View {
        let selected = atlas.overview == mode
        return Button { atlas.pickOverview(mode) } label: {
            HStack(spacing: 11) {
                Image(systemName: symbol).foregroundStyle(.white).frame(width: 24).accessibilityHidden(true)
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                Text(count, format: .number).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).frame(minHeight: 32)
        }
        .buttonStyle(BrowseButtonStyle(radius: 8, selected: selected))
        .accessibilityLabel(title).accessibilityValue(count.formatted())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var tripRows: some View {
        let years = atlas.overview == .trips ? atlas.tripYears : kept.trips ?? atlas.tripYears
        let _ = kept.trips = years
        if years.isEmpty { Text("No trips in this time range.").foregroundStyle(.secondary) }
        ForEach(years) { year in
            Section(String(year.year)) {
                ForEach(year.rows) { OverviewTripRow(atlas: atlas, row: $0) }
            }
        }
    }

    @ViewBuilder
    private var worldwideRows: some View {
        let years = atlas.overview == .adventures ? atlas.worldwideYears : kept.adventures ?? atlas.worldwideYears
        let _ = kept.adventures = years
        if years.isEmpty { Text("No adventures in this time range.").foregroundStyle(.secondary) }
        ForEach(years) { year in
            Section(year.id) {
                ForEach(year.rows) { row in
                    let detail = [row.title == row.date ? nil : row.date, row.area].compactMap { $0 }.joined(separator: " · ")
                    TripBrowseRow(atlas: atlas, title: row.title, detail: detail.isEmpty ? nil : detail,
                                  photo: row.cover, selected: atlas.adventures.day == row.id) { atlas.chooseOverviewAdventure(row.id) }
                        .equatable()
                        .modifier(OverviewHover(atlas: atlas, item: .adventure(row.id)))
                }
            }
        }
    }

    @ViewBuilder
    private var cities: some View {
        ForEach(list.shown(on: nil), id: \.name) { section in
            // With only a few, the one heading would just repeat the row above.
            if section.name == "Cities" {
                Section { rows(section.items) }
            } else {
                Section(section.name, isExpanded: isExpanded(section.name)) { rows(section.items) }
            }
        }
        if list.hasMinor(atlas) {
            Button(list.showsAll ? "View Less" : "View All") {
                withAnimation(.smooth(duration: 0.3)) { list.showAll(!list.showsAll, atlas) }
            }
            .buttonStyle(.link)
            .padding(.vertical, 6)
            .selectionDisabled()
        }
    }

    private func rows(_ items: [CityList.Familiar]) -> some View {
        ForEach(items) { cityRow($0.city, detail: $0.years, isHome: $0.isHome) }
    }

    private var card: AnyTransition {
        let rise: AnyTransition = calm ? .opacity : .offset(y: 36).combined(with: .opacity)
        return .asymmetric(insertion: rise.animation(.smooth(duration: 0.28).delay(0.09)),
                           removal: rise.animation(.easeIn(duration: 0.12)))
    }

    /// The row for what's open. Rows are buttons, so you can click the same one again to go back to all of it.
    /// Only the arrow keys set this.
    private var current: Binding<String?> {
        Binding { atlas.sidebarCity?.id } set: { id in
            if let city = streets.catalog.cities.first(where: { $0.id == id }) { atlas.open(city) }
        }
    }

    /// Nil while the sidebar is holding still.
    private var citiesInView: Set<City.ID>? { atlas.sidebarCity == nil ? list.citiesInView(atlas) : nil }

    private func isExpanded(_ section: String) -> Binding<Bool> {
        Binding { !collapsed.split(separator: "\n").contains(Substring(section)) } set: { expanded in
            let others = collapsed.split(separator: "\n").filter { $0 != section }
            collapsed = (expanded ? others : others + [Substring(section)]).joined(separator: "\n")
        }
    }

    private func cityRow(_ city: City, detail: String? = nil, isHome: Bool = false) -> some View {
        Button {
            atlas.open(city)
        } label: {
            label(city.title, detail: detail ?? city.place) { CityIcon(photo: atlas.covers.photos[city.id], isHome: isHome) }
        }
        .buttonStyle(.plain)
        .tag(city.id)
    }

    private func label(_ title: String, detail: String, weight: Font.Weight = .medium, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 11) {
            icon().frame(width: 40)
            VStack(alignment: .leading, spacing: 1) {
                // Without a color of its own, a title fades to less than its detail while another window's in front.
                Text(title).font(.body.weight(weight)).foregroundStyle(Color.primary)
                if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(.rect)
    }
}

/// Keep each sidebar list mounted to preserve its own scroll position, but off to the side while another's showing.
/// Stacked where the shown one is, it would share the system's edge under the search field and take clicks on the
/// three rows, whatever its opacity or hit testing say.
private struct OverviewVisibility: ViewModifier {
    let shown: Bool

    func body(content: Content) -> some View {
        content.opacity(shown ? 1 : 0).disabled(!shown).allowsHitTesting(shown).accessibilityHidden(!shown)
            .offset(x: shown ? 0 : -2 * SidebarWidth.column)
    }
}

/// Runs under the search field and the rows above it, and under the credit, fading with the system's soft edge.
private struct CityOverviewList<Rows: View, Header: View, Credit: View>: View {
    @ViewBuilder let content: () -> Rows
    let selection: Binding<String?>?
    let header: Header
    let credit: Credit

    var body: some View {
        Group {
            if let selection { List(selection: selection, content: content) }
            else { List(content: content) }
        }
        .listStyle(.sidebar)
        .contentMargins(.top, 0, for: .scrollContent)
        // The header's own room for rows to fade in is enough above the first of them.
        .safeAreaBar(edge: .top, spacing: -14) { header }
        .safeAreaBar(edge: .bottom, spacing: 0) { credit }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }
}

/// A trip on Trips, which lights its line when pointed at.
private struct OverviewTripRow: View {
    let atlas: Atlas
    let row: TripList.Row

    var body: some View {
        TripBrowseRow(atlas: atlas, title: row.title ?? row.days, detail: row.title == nil ? nil : row.days,
                      photo: row.cover, selected: atlas.openTrip?.row.id == row.id) { atlas.chooseTrip(row.id) }
            .equatable()
            .modifier(PointedRow(pointing: atlas.pointing, trip: row.id))
            .modifier(OverviewHover(atlas: atlas, item: .trip(row.id)))
    }
}

/// Lights up with its line on the map. Only the rows follow the pointer, not the whole list.
private struct PointedRow: ViewModifier {
    let pointing: OverviewPointing
    let trip: TripList.Row.ID

    func body(content: Content) -> some View {
        content.background(.primary.opacity(pointing.trips.contains(trip) ? 0.1 : 0), in: .rect(cornerRadius: 9))
    }
}

private struct OverviewHover: ViewModifier {
    let atlas: Atlas
    let item: Atlas.OverviewPreview
    @FocusState private var focused: Bool
    @State private var hovering = false
    @Environment(\.appearsActive) private var active

    func body(content: Content) -> some View {
        content.focused($focused)
            .onHover { hovering = $0; if !$0 { atlas.previewOverview(item, active: false) } }
            // Only once the pointer rests there. Rows passing under it while the list scrolls would each redraw the map.
            .task(id: hovering) {
                guard hovering else { return }
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                atlas.previewOverview(item, active: active)
            }
            .onChange(of: focused) { atlas.previewOverview(item, active: focused && active) }
            .onDisappear { atlas.previewOverview(item, active: false) }
    }
}
