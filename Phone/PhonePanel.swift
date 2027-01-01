import MagratheaKit
import MapKit
import PhotosUI
import SwiftUI

/// The sheet's state, outside the sheet so the map and its controls can follow it.
@MainActor @Observable
final class PanelState {
    enum Level { case collapsed, medium, large }

    var level = Level.collapsed
    /// How tall the sheet's contents are. Follows it as it's dragged, so only small views should read this.
    var height: CGFloat = 0
    /// Where the sheet's top edge is on screen.
    var top: CGFloat = .infinity
    /// In landscape the sheet is a card at the side, with no room for the big ring.
    var card = false
    /// Set when the search button asks for the keyboard.
    var wantsSearch = false
    /// Where the sheet was before a place opened in it, to go back to.
    @ObservationIgnored private var before: Level?

    func showPlace() {
        if before == nil { before = level }
        if level == .collapsed { level = .medium }
    }

    func placeClosed() {
        if let before { level = before }
        before = nil
    }

    /// Going somewhere, so the sheet gets out of the way of the map.
    func toMap() {
        before = nil
        level = .collapsed
    }
}

extension Color {
    /// The dark glass of the sheet, the same as Glass.night.
    static let night = Color(red: 0.12, green: 0.13, blue: 0.18)
}

/// The Mac's sidebar, as a sheet: one short row at rest, and the rest of it as you pull up.
struct PhonePanel: View {
    let atlas: Atlas
    let list: CityList
    let state: PanelState
    /// The short row's text grows this far. Larger text has the whole sheet to go to.
    static let largest = DynamicTypeSize.accessibility2
    /// What's in the collapsed sheet. iOS draws one that short at about 86% of its size, so it's a size up.
    static func row(_ size: DynamicTypeSize) -> Double {
        guard size > .xxLarge else { return 80 }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(min(size, largest)))
        func line(_ style: UIFont.TextStyle) -> Double { UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).lineHeight }
        return max(80, (line(.title2) + line(.callout) + 25).rounded(.up))
    }
    /// How tall that sheet is. A taller row takes a little of its own margin, or it'd sit high in the sheet.
    static func rest(_ size: DynamicTypeSize) -> Double { row(size) > 80 ? row(size) - 10 : 80 }
    /// How much of the bottom of the screen it covers then.
    static func cover(_ size: DynamicTypeSize) -> Double { rest(size) + 17 }
    /// And halfway up a screen this tall.
    static func half(_ screen: CGFloat) -> CGFloat { screen / 2 + 30 }

    var body: some View {
        let spot = atlas.streets.vicinity
        ZStack(alignment: .top) {
            Group {
                if let spot { PlaceRow(atlas: atlas, spot: spot, state: state) }
                else { PanelRow(atlas: atlas, list: list, state: state) }
            }
            .dynamicTypeSize(...Self.largest)
            .modifier(Reveal(state: state, whenOpen: false))
            // It stays as you left it under an open place.
            PanelList(atlas: atlas, list: list, state: state)
                .opacity(spot == nil ? 1 : 0)
                .allowsHitTesting(spot == nil)
                .accessibilityHidden(true, isEnabled: spot != nil)
                .modifier(Reveal(state: state, whenOpen: true))
            if let spot {
                PlacePanel(atlas: atlas, streets: atlas.streets, vicinity: spot)
                    .modifier(Reveal(state: state, whenOpen: true))
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: spot == nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Darker than the sheet comes, like the time control, with a little of the map still glowing through.
        .background { Color.night.opacity(0.78).ignoresSafeArea() }
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { state.height = $0 }
        // Where its top is on screen, which isn't where its height would put it: a short sheet floats, a bit smaller.
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { state.top = $0 }
    }
}

/// Fades between the short row and the rest as the sheet is dragged. Only this reads the changing height, and it
/// never affects layout: that would move the sheet under your finger again.
private struct Reveal: ViewModifier {
    let state: PanelState
    let whenOpen: Bool
    @Environment(\.dynamicTypeSize) private var type

    func body(content: Content) -> some View {
        // The card at the side isn't dragged, and with the keyboard up it can be barely taller than the row.
        let open = state.card ? state.level == .collapsed ? 0 : 1 : min(max((state.height - PhonePanel.row(type) - 16) / 90, 0), 1)
        content
            .opacity(whenOpen ? open : 1 - open)
            .allowsHitTesting(whenOpen ? open > 0.5 : open <= 0.5)
            // Only ever hides. Saying "not hidden" would show what's hidden inside.
            .accessibilityHidden(true, isEnabled: whenOpen ? open == 0 : open > 0)
    }
}

/// The city on the map, or the counts of everywhere, with a button to search.
private struct PanelRow: View {
    let atlas: Atlas
    let list: CityList
    let state: PanelState
    private var streets: Exploration { atlas.streets }
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .title) private var number = 38.0
    @ScaledMetric(relativeTo: .subheadline) private var name = 15.0
    @ScaledMetric(relativeTo: .subheadline) private var badge = 13.0

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let error = streets.error {
                    message(error)
                } else if let city = streets.city {
                    cityButton(city)
                } else if !list.familiar.isEmpty || !list.trips.isEmpty {
                    totals
                } else if let nothing = Nothing(atlas) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(nothing.title).font(.headline)
                        // With large text there isn't room for why. Pull up for that.
                        if !type.isAccessibilitySize {
                            Text(nothing.detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.leading, 6)
                    .accessibilityElement(children: .combine)
                } else if let progress = atlas.progress {
                    HStack(spacing: 12) {
                        ProgressView().frame(width: 52, height: 52)
                        Text(progress).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                } else {
                    message("Choose a city")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                state.wantsSearch = true
                state.level = .large
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 21, weight: .semibold))
                    .frame(width: 52, height: 52)
                    .background(.fill.tertiary, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search")
        }
        .padding(.horizontal, 15)
        .frame(height: PhonePanel.row(type))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("Panel row")
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 6)
    }

    /// Tap to back out to the whole city.
    private func cityButton(_ city: City) -> some View {
        Button { atlas.open(city) } label: {
            HStack(spacing: 12) {
                // Large text has no room for the ring, and says it in words.
                if !type.isAccessibilitySize { SmallRing(coverage: streets.coverage).id(city.id) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(city.title).font(.title2.weight(.semibold))
                    // Close up, where you are. Farther out, your trips there, and at home just the name.
                    if streets.coverage == nil, let progress = atlas.progress {
                        Text(progress).monospacedDigit()
                    } else if type.isAccessibilitySize, let fraction = streets.coverage?.city.fraction {
                        Text("\(explored(fraction)) Explored").foregroundStyle(.secondary)
                    } else if let area = neighborhood(streets) {
                        area
                    } else if list.familiar.first(where: { $0.city == city })?.isHome != true,
                              let details = details(of: city, atlas, list) {
                        Text(details).foregroundStyle(.secondary).contentTransition(.numericText())
                    }
                }
                .font(.callout)
                .foregroundStyle(.primary, .secondary)
                .lineLimit(1)
                .minimumScaleFactor(type.isAccessibilitySize ? 0.6 : 0.8)
                Spacer(minLength: 0)
            }
            .padding(.leading, type.isAccessibilitySize ? 6 : 0)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the whole city")
    }

    /// Everywhere you've been, when the map's too far out for one city. Tap to see it all.
    private var totals: some View {
        let since = streets.cutoff ?? .distantPast
        let cities = list.visited.count { $0.visit >= since }, trips = list.trips.count { $0.end >= since }
        return Button { atlas.openAll(list.visited.map(\.city)) } label: {
            HStack(spacing: 26) {
                count(cities, cities == 1 ? "City" : "Cities", "building.2.fill", [Color(red: 0.20, green: 0.84, blue: 1), Color(red: 0.30, green: 0.50, blue: 1)])
                count(trips, trips == 1 ? "Trip" : "Trips", "airplane", [Color(red: 0.68, green: 0.42, blue: 1), Color(red: 1, green: 0.32, blue: 0.80)])
                Spacer(minLength: 0)
            }
            .padding(.leading, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func count(_ value: Int, _ word: String, _ symbol: String, _ colors: [Color]) -> some View {
        HStack(spacing: 8) {
            Text(value, format: .number)
                .font(.system(size: number, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText(value: Double(value)))
            VStack(alignment: .leading, spacing: 1) {
                Image(systemName: symbol).font(.system(size: badge, weight: .semibold))
                Text(word).font(.system(size: name, weight: .semibold))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .foregroundStyle(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
        .animation(.smooth, value: value)
        .accessibilityElement(children: .combine)
    }
}

/// Why there's nothing on the map, when your whole library has been read and there's still nothing.
@MainActor
private struct Nothing {
    let title, detail: String

    init?(_ atlas: Atlas) {
        guard atlas.hasAccess, atlas.progress == nil, atlas.total == 0, let library = atlas.librarySize else { return nil }
        title = library == 0 ? "No Photos" : "No Locations"
        detail = library == 0 ? "Photos you take will light up the map." : "None of your photos say where they were taken."
    }

    /// Where the rings would be.
    var card: some View {
        VStack(spacing: 3) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 76)
        .accessibilityElement(children: .combine)
    }
}

/// As in "8 trips • Jul 2012 – Aug 2017", or "2 trips • Past Year". Home has no trips, and no dates, as on the Mac.
@MainActor
private func details(of city: City, _ atlas: Atlas, _ list: CityList) -> String? {
    let streets = atlas.streets, summary = list.familiar.first { $0.city == city }?.summary
    let since = streets.cutoff ?? .distantPast, count = summary?.trips.count { $0.end >= since } ?? 0
    let parts = [count > 0 ? "\(count) \(count == 1 ? "trip" : "trips")" : nil,
                 streets.cutoff == nil ? summary?.years : "Past \(streets.window.span)"]
    return parts.contains { $0 != nil } ? parts.compactMap(\.self).joined(separator: " • ") : nil
}

/// The neighborhood in the middle of the map and how much of it you've explored, once you're close.
@MainActor
private func neighborhood(_ streets: Exploration) -> Text? {
    guard let coverage = streets.coverage, coverage.districts.count > 1, let name = streets.localDistrict,
          let area = coverage.districts[name] else { return nil }
    return Text("\(name) \(Text(explored(area.fraction)).foregroundStyle(.secondary))")
}

/// A small Explored ring, with the neon turning while a city loads.
private struct SmallRing: View {
    let coverage: Coverage?
    var size = 54.0
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var shown = 0.0

    var body: some View {
        let fraction = coverage?.city.fraction, width = size * 0.1
        ZStack {
            if fraction == nil {
                TimelineView(.animation(paused: calm)) { context in
                    ProgressRing(fraction: 0.3, width: width)
                        .rotationEffect(.degrees(calm ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) * 300))
                }
                .accessibilityElement()
                .accessibilityLabel("Loading")
            } else {
                ProgressRing(fraction: shown, width: width)
                Text(explored(fraction ?? 0))
                    .font(.system(size: size * 0.28, weight: .semibold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText(value: fraction ?? 0))
                    .accessibilityLabel("\(explored(fraction ?? 0)) Explored")
            }
        }
        .frame(width: size, height: size)
        .onChange(of: fraction, initial: true) { withAnimation(.smooth(duration: 0.8)) { shown = fraction ?? 0 } }
    }
}

/// The open place, as the collapsed sheet shows it.
private struct PlaceRow: View {
    let atlas: Atlas
    let spot: Vicinity
    let state: PanelState
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let streets = atlas.streets, title = streets.place ?? " "
        let subtitle = streets.setting
        HStack(spacing: 10) {
            Button { state.level = .medium } label: {
                HStack(spacing: 12) {
                    if let best = atlas.best(spot.photos) {
                        Picture(photo: best, pixels: 220).frame(width: 54, height: 54).clipShape(.rect(cornerRadius: 13)).id(best.id)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.title3.weight(.semibold))
                        if !subtitle.isEmpty { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button { streets.select(nil) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 52, height: 52)
                    .background(.fill.tertiary, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 15)
        .frame(height: PhonePanel.row(type))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("Panel row")
    }
}

/// The Mac's ring card, shorter, for a sheet halfway up: the ring beside the name, or two low cards for everywhere.
private struct CompactProgress: View {
    let atlas: Atlas
    let list: CityList
    let state: PanelState
    private var streets: Exploration { atlas.streets }
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .title) private var number = 34.0
    @ScaledMetric(relativeTo: .footnote) private var name = 13.0
    @ScaledMetric(relativeTo: .footnote) private var badge = 11.0

    var body: some View {
        if let error = streets.error {
            message(error)
        } else if let city = streets.city {
            Button {
                state.toMap()
                atlas.open(city)
            } label: {
                HStack(spacing: 16) {
                    if !type.isAccessibilitySize { SmallRing(coverage: streets.coverage, size: 68).id(city.id) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(city.title).font(.title2.weight(.semibold))
                        Group {
                            if streets.coverage == nil, let progress = atlas.progress {
                                Text(progress).monospacedDigit()
                            } else {
                                if type.isAccessibilitySize, let fraction = streets.coverage?.city.fraction { Text("\(explored(fraction)) Explored") }
                                if let details = details(of: city, atlas, list) { Text(details).contentTransition(.numericText()) }
                                if let area = neighborhood(streets) { area.foregroundStyle(.primary) }
                            }
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the whole city")
        } else if !list.familiar.isEmpty || !list.trips.isEmpty {
            let since = streets.cutoff ?? .distantPast
            let cities = list.visited.count { $0.visit >= since }, trips = list.trips.count { $0.end >= since }
            HStack(spacing: 8) {
                card(cities, cities == 1 ? "City" : "Cities", "building.2.fill", [Color(red: 0.20, green: 0.84, blue: 1), Color(red: 0.30, green: 0.50, blue: 1)])
                card(trips, trips == 1 ? "Trip" : "Trips", "airplane", [Color(red: 0.68, green: 0.42, blue: 1), Color(red: 1, green: 0.32, blue: 0.80)])
            }
        } else if let nothing = Nothing(atlas) {
            nothing.card
        } else {
            message(atlas.progress ?? "Choose a city")
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
    }

    private func card(_ value: Int, _ word: String, _ symbol: String, _ colors: [Color]) -> some View {
        HStack(spacing: 10) {
            Text(value, format: .number)
                .font(.system(size: number, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText(value: Double(value)))
            VStack(alignment: .leading, spacing: 1) {
                Image(systemName: symbol).font(.system(size: badge, weight: .semibold))
                Text(word).font(.system(size: name, weight: .semibold))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .foregroundStyle(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
        .animation(.smooth, value: value)
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(.fill.tertiary, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

/// Search, the full ring or the two cards, and your cities by region.
private struct PanelList: View {
    let atlas: Atlas
    @Bindable var list: CityList
    let state: PanelState
    private var streets: Exploration { atlas.streets }
    @Environment(\.dynamicTypeSize) private var type
    @FocusState private var finding: Bool
    @State private var about = false
    private static let top = "top"

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 4)
            ScrollViewReader { scroll in
                List {
                    if list.query.isEmpty { suggestions } else { matches }
                }
                .listStyle(.insetGrouped)
                .listSectionSpacing(10)
                .contentMargins(.top, 0, for: .scrollContent)
                // The card at the side gets none of its own.
                .contentMargins(.horizontal, state.card ? 16 : nil, for: .scrollContent)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.immediately)
                .onChange(of: streets.city?.id) {
                    // The ring is at the top, and it's what changes.
                    if state.level != .large { withAnimation { scroll.scrollTo(Self.top, anchor: .top) } }
                }
            }
        }
        .task(id: list.searchRequest(atlas)) { await list.search(atlas) }
        .sheet(isPresented: $about) {
            AboutMagrathea()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: list.citiesInView(atlas)) { _, next in
            // Up close, leave the list alone.
            guard let next else { return }
            list.inView = next
            withAnimation(.smooth(duration: 0.3)) { list.arrange(atlas) }
        }
        .onChange(of: finding) { if finding { state.level = .large } }
        .onChange(of: state.level) { if state.level != .large { finding = false } }
        .task(id: state.wantsSearch) {
            guard state.wantsSearch else { return }
            // The keyboard comes up once the sheet has.
            try? await Task.sleep(for: .milliseconds(350))
            finding = true
            state.wantsSearch = false
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search", text: $list.query)
                    .focused($finding)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit {
                        list.submit(atlas)
                        putAway()
                    }
                if !list.query.isEmpty {
                    Button { list.query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width: 30, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                }
            }
            .padding(.leading, 14).padding(.trailing, list.query.isEmpty ? 14 : 6)
            .frame(minHeight: 44)
            // Behind them, so the clear button keeps its own place for taps and VoiceOver.
            .background { Capsule().fill(.fill.tertiary).onTapGesture { finding = true } }
            if finding || !list.query.isEmpty {
                Button {
                    list.query = ""
                    finding = false
                } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold))
                        .frame(width: 44, height: 44).background(.fill.tertiary, in: .circle).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
            }
        }
        .animation(.snappy(duration: 0.25), value: finding)
    }

    /// Picking somewhere to go shows the map.
    private func putAway() {
        finding = false
        state.toMap()
    }

    @ViewBuilder
    private var suggestions: some View {
        Section {
            // The big ring is for the sheet all the way up.
            Group {
                if state.level == .large, !state.card, let nothing = Nothing(atlas) {
                    nothing.card
                } else if state.level == .large, !state.card {
                    CityProgress(atlas: atlas, streets: streets, visits: list.visited.map(\.visit), trips: list.trips,
                                 city: list.familiar.first { $0.city == streets.city }?.summary)
                        .dynamicTypeSize(...PhonePanel.largest)
                        // It leaves room below for the sidebar's blur, which a list doesn't need.
                        .padding(.bottom, -22)
                } else {
                    CompactProgress(atlas: atlas, list: list, state: state).padding(.horizontal, 4).padding(.top, 2)
                        .dynamicTypeSize(...PhonePanel.largest)
                }
            }
            .transition(.opacity)
            .animation(.smooth(duration: 0.3), value: state.level == .large)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .id(Self.top)
        }
        // Given only some of your photos, say so, and offer the rest.
        if atlas.access == .limited {
            Section {
                Button(action: chooseMore) {
                    HStack(spacing: 12) {
                        symbol("photo.on.rectangle.angled", .blue).frame(width: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Choose More Photos").font(.body.weight(.medium)).foregroundStyle(Color.primary)
                            Text("Only the ones you chose are shown.").font(.subheadline).foregroundStyle(Color.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Rectangle().fill(.fill.tertiary))
            }
        }
        if list.familiar.count > 2 {
            Section {
                row("All Cities", detail: "", current: streets.city == nil && list.citiesInView(atlas) != nil) {
                    symbol("globe.americas.fill", .indigo)
                } action: {
                    atlas.openAll(list.visited.map(\.city))
                    putAway()
                }
            }
        }
        ForEach(list.sections, id: \.name) { section in
            Section {
                ForEach(section.items) { item in cityRow(item.city, detail: item.years, isHome: item.isHome) }
            } header: {
                Text(section.name)
            }
            .headerProminence(.increased)
        }
        // The odds and ends, at the bottom as in Maps.
        Section {
            if !atlas.excluded.isEmpty {
                Button { atlas.restore() } label: { extra("Restore Hidden Photos (\(atlas.excluded.count.formatted()))", "eye") }
            }
            Button { about = true } label: { extra("About Magrathea", "info.circle") }
            Link(destination: URL(string: "https://www.openstreetmap.org/copyright")!) { extra("Streets © OpenStreetMap", "map") }
        }
        .listRowBackground(Rectangle().fill(.fill.tertiary))
    }

    @ViewBuilder
    private var matches: some View {
        let cities = list.cities(atlas), districts = list.districts(atlas)
        if !cities.isEmpty || !districts.isEmpty || !list.results.isEmpty {
            Section {
                ForEach(cities) { cityRow($0) }
                ForEach(districts, id: \.self) { name in
                    row(name, detail: streets.city?.title ?? "") {
                        symbol("map.fill", .purple)
                    } action: {
                        streets.focus(district: name, in: atlas)
                        putAway()
                    }
                }
                ForEach(list.results, id: \.self) { item in
                    row(item.name ?? "Place", detail: item.address?.fullAddress ?? "") {
                        symbol("mappin", .red)
                    } action: {
                        list.go(item, atlas)
                        putAway()
                    }
                }
            }
        }
        if list.searching { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        if let message = list.message, cities.isEmpty, districts.isEmpty {
            Text(message).foregroundStyle(.secondary).listRowBackground(Color.clear)
        }
    }

    private func cityRow(_ city: City, detail: String? = nil, isHome: Bool = false) -> some View {
        row(city.title, detail: detail ?? city.place, current: streets.city?.id == city.id) {
            CityIcon(photo: atlas.covers.photos[city.id], isHome: isHome)
        } action: {
            atlas.open(city)
            putAway()
        }
    }

    /// The system's picker, over whatever's frontmost. The map follows along once it closes.
    private func chooseMore() {
        var front = UIApplication.shared.root
        while let next = front?.presentedViewController { front = next }
        if let front { PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: front) }
    }

    private func extra(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.body).foregroundStyle(Color.secondary).frame(width: 40).accessibilityHidden(true)
            Text(title).font(.body).foregroundStyle(Color.primary)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 32)
        .contentShape(.rect)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 52 }
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 40, height: 40).background(color.gradient, in: .circle)
            .accessibilityHidden(true)
    }

    /// What's on the map has a checkmark, as the sidebar highlights it on the Mac.
    private func row(_ title: String, detail: String, current: Bool = false,
                     @ViewBuilder icon: () -> some View, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                // Large text needs the width.
                if !type.isAccessibilitySize { icon().frame(width: 40) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(Color.primary)
                    if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(Color.secondary) }
                }
                // Large text takes as many lines as it needs.
                .lineLimit(type.isAccessibilitySize ? nil : 1)
                Spacer(minLength: 0)
                if current {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        // Closer than usual, so that three show with the sheet halfway.
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .listRowBackground(Rectangle().fill(.fill.tertiary))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 52 }
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
