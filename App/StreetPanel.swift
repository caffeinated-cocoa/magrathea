import SwiftUI
import MagratheaKit
#if os(macOS)
import CoreText
#endif

extension Glass {
    /// Small pieces of regular glass turn white over bright fog, even in dark mode. Clear glass doesn't adapt, so tint that.
    static let night = Glass.clear.tint(Color(red: 0.12, green: 0.13, blue: 0.18).opacity(0.72))
}

/// How far back to look, a stop at a time: the past month at the bottom, all time at the top.
/// It's elastic: the handle tugs toward each stop, and pulling past either end stretches the whole thing.
struct TimeSlider: View {
    @Binding var window: TimeWindow
    /// Where the pointer is while it's held. Springs back when let go.
    @GestureState(resetTransaction: Transaction(animation: .spring(duration: 0.5, bounce: 0.55))) private var held: Double?
    static let width = 52.0
    private static let step = 25.0, inset = 22.0
    private static let stops = TimeWindow.allCases
    static let height = inset * 2 + step * Double(stops.count - 1)

    private var index: Int { Self.stops.firstIndex(of: window) ?? 0 }

    /// Where it and its label are, measured back from the bottom trailing corner it's padded from.
    static func covered(_ window: TimeWindow, padding: Double) -> [CGRect] {
        let top = -padding - height, handle = y(stops.firstIndex(of: window) ?? 0)
        // Room for the longest label.
        return [CGRect(x: -padding - width, y: top, width: width, height: height),
                CGRect(x: -padding - width - 8 - 96, y: top + handle - 22, width: 96, height: 44)]
    }

    private static func y(_ index: Int) -> Double { height - inset - Double(index) * step }

    /// How far it's stretched when held at `y`: negative past the top, positive past the bottom. Resists more the farther you pull.
    static func stretch(_ y: Double?) -> Double {
        guard let y else { return 0 }
        if y < inset { return -34 * (1 - exp((y - inset) / 90)) }
        if y > height - inset { return 22 * (1 - exp((height - inset - y) / 70)) }
        return 0
    }

    var body: some View {
        let stretch = Self.stretch(held), tall = Self.height + abs(stretch)
        let wide = Self.width - abs(stretch) * 0.22
        let rest = Self.y(index)
        let tug = held.map { (min(max($0, Self.inset), Self.height - Self.inset) - rest) * 0.55 } ?? 0
        /// Stops spread apart as it stretches.
        let spread = tall / Self.height, handle = (rest + tug) * spread
        ZStack {
            ForEach(Self.stops.indices, id: \.self) { stop in
                Capsule().fill(.white.opacity(stop <= index ? 0.75 : 0.28))
                    .frame(width: 14, height: 2)
                    .position(x: wide / 2, y: Self.y(stop) * spread)
            }
            Capsule().fill(.white)
                .frame(width: held == nil ? 28 : 31 - abs(tug) * 0.35, height: held == nil ? 7 : 9 + abs(tug) * 0.55)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .position(x: wide / 2, y: handle)
        }
        .frame(width: wide, height: tall)
        .glassEffect(.night, in: .rect(cornerRadius: 17))
        .overlay(alignment: .topTrailing) {
            VStack(spacing: -1) {
                if window != .lifetime {
                    Text("Past").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                }
                Text(window.span).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).contentTransition(.numericText())
            }
            .fixedSize()
            .padding(.horizontal, 13)
            .frame(height: 44)
            .glassEffect(.night, in: .rect(cornerRadius: 15))
            .offset(x: -wide - 8, y: handle - 22)
            .allowsHitTesting(false)
        }
        // The frame stays put, so the stretch never moves the pointer's own coordinates.
        .frame(width: Self.width, height: Self.height, alignment: stretch < 0 ? .bottom : .top)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0)
            .updating($held) { drag, y, transaction in
                y = drag.location.y
                transaction.animation = .interactiveSpring(duration: 0.18)
            }
            .onChanged { drag in
                pick(Int(((Self.height - Self.inset - drag.location.y) / Self.step).rounded()))
            })
#if os(macOS)
        .allowsWindowActivationEvents()
#endif
        .help(window.description)
        .accessibilityElement()
        .accessibilityLabel("Time range")
        .accessibilityValue(window.description)
        .accessibilityAdjustableAction { pick(index + ($0 == .increment ? 1 : -1)) }
    }

    private func pick(_ stop: Int) {
        let next = Self.stops[min(max(0, stop), Self.stops.count - 1)]
        guard next != window else { return }
        Platform.tick()
        withAnimation(.snappy(duration: 0.25)) { window = next }
    }
}

/// An Activity-style ring that closes as you cover more of a place.
struct ProgressRing: View, Animatable {
    var fraction: Double
    var width = 9.0
    var showTrack = true
    static let neon = [Float(0), 0.25, 0.5, 0.75].map { stop in
        let c = StreetOverlay.color(stop)
        return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }

    /// So the end stays on the arc all the way round as it fills.
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        ZStack {
            if showTrack { Circle().stroke(.white.opacity(0.09), lineWidth: width) }
            ZStack {
                Circle().trim(from: 0, to: fraction <= 0 ? 0 : max(0.012, fraction))
                    .stroke(AngularGradient(colors: Self.neon, center: .center,
                                            startAngle: .zero, endAngle: .degrees(360 * max(0.1, fraction))),
                            style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                // Nearly full, the end lies over the start, as in Activity.
                if fraction > 0.9 { end.rotationEffect(.degrees(360 * fraction)).transition(.identity) }
            }
            // One glow for the two, or the end would have its own.
            .compositingGroup()
            .shadow(color: Self.neon[1].opacity(0.75), radius: width * 0.7)
        }
        .padding(width / 2)
        .accessibilityHidden(true)
    }

    /// The round end, at 12 o'clock to be turned to where the ring ends.
    private var end: some View {
        GeometryReader { space in
            let top = CGPoint(x: space.size.width / 2, y: 0)
            ZStack {
                Circle().fill(.black.opacity(0.55)).frame(width: width, height: width).blur(radius: width * 0.2)
                    .position(x: top.x + width * 0.22, y: top.y)
                    // Only ahead of it, and only on the ring.
                    .mask {
                        Circle().trim(from: 0, to: min(0.08, max(0, fraction - 0.9)))
                            .stroke(style: StrokeStyle(lineWidth: width)).rotationEffect(.degrees(-90))
                    }
                    // Not while there's still a gap before the ends touch.
                    .opacity(min(1, max(0, (fraction - 0.97) / 0.015)))
                Circle().fill(Self.neon[3]).frame(width: width, height: width).position(top)
            }
        }
    }
}

/// Neon chasing its tail around the ring while a city loads.
private struct Sweep: View {
    var width = 9.0
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSince(start)
            // It stretches and gathers as it goes. The tail does the stretching, so the front keeps a steady pace.
            let length = calm ? 0.3 : 0.42 - 0.24 * cos(time * 2.4), front = calm ? 0.3 : time * 0.85
            let first = 0.06, last = first + length
            Circle().trim(from: first, to: last)
                .stroke(AngularGradient(stops: [.init(color: ProgressRing.neon[0].opacity(0), location: 0), .init(color: ProgressRing.neon[0], location: 0.4),
                                                .init(color: ProgressRing.neon[1], location: 0.6), .init(color: ProgressRing.neon[2], location: 0.8),
                                                .init(color: ProgressRing.neon[3], location: 0.96)],
                                        center: .center, startAngle: .degrees(360 * first), endAngle: .degrees(360 * (last + 0.03))),
                        style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(360 * (front - last) - 90))
                .shadow(color: ProgressRing.neon[2].opacity(0.8), radius: width * 0.8)
                .opacity(calm ? 0.65 + 0.35 * cos(time * 2) : 1)
        }
        .padding(width / 2)
        .accessibilityHidden(true)
    }
}

/// What shows while anything loads: the ring, with neon going around it.
struct LoadingRing: View {
    var size = 124.0
    /// Whether it says so inside, as a city's ring does.
    var showsWord = false
    @State private var isShown = false

    var body: some View {
        let width = max(2.4, size * 9 / 124)
        ZStack {
            if isShown {
                Circle().stroke(.white.opacity(0.09), lineWidth: width).padding(width / 2)
                Sweep(width: width)
                if showsWord { LoadingWord() }
            }
        }
        .frame(width: size, height: size)
        .task {
            // Most small things load before this is worth showing.
            if size < 60 { do { try await Task.sleep(for: .milliseconds(300)) } catch { return } }
            withAnimation(.easeIn(duration: 0.2)) { isShown = true }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading")
    }
}

private struct LoadingWord: View {
    var body: some View { Text("Loading").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.67)) }
}

/// The ring with its percentage, which counts along as it moves.
private struct CityRing: View, Animatable {
    var fraction: Double
    var isLoading = false
    var size = 124.0
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        ZStack {
            ProgressRing(fraction: fraction, showTrack: size == 124).frame(width: size, height: size)
            // Often it's done before the sweep and the word are worth showing.
            if isLoading {
                Sweep().frame(width: size, height: size)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeIn(duration: 0.25).delay(0.12)), removal: .opacity.animation(.easeOut(duration: 0.35))))
                // The word is gone before the number comes, so neither is drawn over the other.
                LoadingWord()
                    .transition(.asymmetric(insertion: .opacity.animation(.easeIn(duration: 0.25).delay(0.12)), removal: .opacity.animation(.linear(duration: 0.05))))
            } else {
                readout.transition(.opacity.animation(.easeOut(duration: 0.25).delay(0.1)))
            }
        }
    }

    @ViewBuilder
    private var readout: some View {
#if os(macOS)
        if size != 124 {
            OpticalReadout(percentage: explored(fraction)).frame(width: size, height: size)
        } else {
            standardReadout
        }
#else
        standardReadout
#endif
    }

    private var standardReadout: some View {
        VStack(spacing: -1) {
            Text(explored(fraction)).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
            Text("Explored").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
    }
}

private struct Arriving: View {
    let fraction: Double, isLoading: Bool
    var size = 124.0
    @State private var shown = 0.0

    var body: some View {
        CityRing(fraction: shown, isLoading: isLoading, size: size)
            .onChange(of: fraction, initial: true) { withAnimation(.smooth(duration: 0.8)) { shown = fraction } }
    }
}

func explored(_ fraction: Double) -> String {
    fraction > 0 && fraction < 0.01 ? "<1%" : fraction.formatted(.percent.precision(.fractionLength(0)))
}

/// The city on the map, at the top of the sidebar. It stays there while the list scrolls.
struct CityProgress: View {
    let atlas: Atlas
    let streets: Exploration
    /// When you were last in each city, and each time you were away from home.
    let visits: [Date], trips: [DateInterval]
    /// Nil if you've hardly been to the city on the map.
    let city: Summary?
    /// Whether the cities have been worked out. Until then, there's no saying there's nothing to show.
    var isCounted = true

    struct Summary {
        let trips: [DateInterval]
        /// As in "Aug 2012 – Nov 2026". Nil at home.
        let years: String?
    }

    /// How tall each state is. The list below follows the current one's smoothly.
    @State private var heights: [Showing: CGFloat] = [:]

    private enum Showing {
        case city, message
#if os(iOS)
        case totals
#endif
    }

    private var showing: Showing {
#if os(macOS)
        .message
#else
        if streets.error != nil { .message } else if atlas.sidebarCity != nil { .city } else if !visits.isEmpty || !trips.isEmpty { .totals } else { .message }
#endif
    }

    var body: some View {
        ZStack(alignment: .top) {
            switch showing {
            case .city: measured(ring, .city)
#if os(iOS)
            case .totals: measured(totals, .totals)
#endif
            case .message: measured(status, .message)
            }
        }
        .frame(maxWidth: .infinity)
        .modifier(Height(value: heights[showing] ?? heights.values.max()))
        // After the height, so the list moves along with it.
        .animation(showing == .city ? Self.opening : Self.closing, value: showing)
        // In line with the search field.
        .padding(.horizontal, 10)
        .help(atlas.sidebarCity == nil ? "" : "Streets near where you’ve walked. Livelier areas count more.")
    }

    /// The list makes room for a city's circle right away, but only closes up once the circle has gone and what's
    /// shorter is there. Before that, its first row would slide in under the circle.
    private static let opening = Animation.smooth(duration: 0.3), closing = Animation.smooth(duration: 0.35).delay(0.3)

    /// Each keeps its own height, because one that's fading out still changes as its words go.
    private func measured(_ state: some View, _ kind: Showing) -> some View {
        // The list blurs behind the last few points of this, before it gets to the words.
#if os(macOS)
        let below = 12.0
#else
        let below = 24.0
#endif
        return state.padding(.top, 10).padding(.bottom, below).fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { next in
                guard let tallest = heights.values.max() else { return heights[kind] = next }
                withAnimation(heights[kind] == nil && next < tallest ? Self.closing : .smooth(duration: 0.4)) { heights[kind] = next }
            }
            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.12)), removal: .opacity.animation(.easeOut(duration: 0.15))))
    }

    /// The same before it's loaded as after, so nothing moves when the percentage comes in.
    @ViewBuilder
    private var ring: some View {
        let coverage = atlas.sidebarCoverage, fraction = coverage?.city.fraction ?? 0
        VStack(spacing: 4) {
            Button {
                // Back out to the whole city.
                if let city = atlas.sidebarCity { atlas.open(city) }
            } label: {
                VStack(spacing: 4) {
                    // Each city counts up from zero.
                    Arriving(fraction: fraction, isLoading: coverage == nil).id(atlas.sidebarCity?.id).padding(.top, 6)
                    Text(atlas.sidebarCity?.title ?? "").font(.title2.weight(.semibold)).lineLimit(1)
#if os(iOS)
                        .minimumScaleFactor(0.6)
#endif
                        .padding(.top, 8)
                    if coverage == nil, let progress = atlas.progress {
                        Text(progress).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    } else if let subtitle {
                        Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8).contentTransition(.numericText())
                            .transition(.opacity)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the whole city")
            if let coverage, coverage.districts.count > 1, let name = atlas.sidebarDistrict, let area = coverage.districts[name] {
                HStack(spacing: 7) {
                    ProgressRing(fraction: area.fraction, width: 3.5).frame(width: 20, height: 20)
                    Text(name).lineLimit(1)
                    Text(explored(area.fraction)).foregroundStyle(.secondary).monospacedDigit()
                        .contentTransition(.numericText(value: area.fraction))
                }
                .font(.callout)
                .padding(.top, 8)
                .transition(.opacity)
#if os(iOS)
                .accessibilityElement(children: .combine)
#endif
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// As in "8 trips • Jul 2012 – Aug 2017", or "2 trips • Past Year".
    private var subtitle: String? {
        let since = streets.cutoff ?? .distantPast, count = city?.trips.count { $0.end >= since } ?? 0
        let parts = [count > 0 ? "\(count) \(count == 1 ? "trip" : "trips")" : nil, streets.cutoff == nil ? city?.years : "Past \(streets.window.span)"]
        return parts.contains { $0 != nil } ? parts.compactMap(\.self).joined(separator: " • ") : nil
    }

#if os(iOS)
    private var totals: some View {
        let counts = Self.counts(visits: visits, trips: trips, since: streets.cutoff)
        return Totals(cities: counts.cities, trips: counts.trips,
                      period: streets.cutoff == nil ? nil : "Past \(streets.window.span)")
    }
#endif

    static func counts(visits: [Date], trips: [DateInterval], since cutoff: Date?) -> (cities: Int, trips: Int) {
        let since = cutoff ?? .distantPast
        return (visits.count { $0 >= since }, trips.count { $0.end >= since })
    }

    private var isLoading: Bool {
#if os(macOS)
        return atlas.earthIsLoading
#else
        guard streets.error == nil else { return false }
        return atlas.loading != nil || atlas.hasAccess && !atlas.readFailed && !isCounted
#endif
    }

    private var status: some View {
        Group {
            if isLoading {
                VStack(spacing: 12) {
                    LoadingRing(showsWord: true).padding(.top, 6)
                    // Its line is kept, so nothing jumps when the count comes and goes.
                    Text(atlas.loading?.count.map { "\($0) photos" } ?? " ").font(.callout).monospacedDigit()
                }
                // Neither is ever drawn over the other: what's leaving goes at once.
                .transition(.asymmetric(insertion: .opacity.animation(.easeIn(duration: 0.2).delay(0.25)),
                                        removal: .opacity.animation(.linear(duration: 0.01))))
            } else {
                Text(message).font(.title3)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeIn(duration: 0.2)), removal: .opacity.animation(.linear(duration: 0.01))))
            }
        }
        .foregroundStyle(.secondary).multilineTextAlignment(.center)
        // Sidebars keep text to one line unless told otherwise.
        .lineLimit(4).fixedSize(horizontal: false, vertical: true)
        // As tall as the totals, which usually come next.
        .frame(maxWidth: .infinity, minHeight: 100)
    }

    /// The list only moves along smoothly if it hears about every step.
    private struct Height: ViewModifier, Animatable {
        var value: CGFloat?
        var animatableData: CGFloat {
            get { value ?? 0 }
            set { if value != nil { value = newValue } }
        }

        func body(content: Content) -> some View { content.frame(height: value, alignment: .top) }
    }

    private var message: String {
        streets.error ?? (atlas.total == 0 && atlas.hasAccess ? "No Photos" : "Choose a city")
    }
}

/// Everywhere you've been, when the map's too far out for one city.
#if os(iOS)
struct Totals: View {
    static let height = 100.0
    let cities: Int, trips: Int
    /// Nil for all time, which goes without saying.
    let period: String?
    @State private var shown = Shown()

    private struct Shown: Equatable {
        var first = 0.0, second = 0.0
    }

    private static let cool = LinearGradient(colors: [Color(red: 0.20, green: 0.84, blue: 1), Color(red: 0.30, green: 0.50, blue: 1)], startPoint: .topLeading, endPoint: .bottomTrailing)
    private static let warm = LinearGradient(colors: [Color(red: 0.68, green: 0.42, blue: 1), Color(red: 1, green: 0.32, blue: 0.80)], startPoint: .topLeading, endPoint: .bottomTrailing)

    var body: some View {
        let next = Shown(first: Double(cities), second: Double(trips))
        VStack(alignment: .leading, spacing: 10) {
            if let period {
                Text(period).font(.system(size: 20, weight: .bold, design: .rounded)).contentTransition(.numericText()).padding(.leading, 2)
                    .transition(.opacity)
            }
            tiles(size: 44, padding: 14).frame(height: Self.height)
        }
        // Along with the list below.
        .animation(.smooth(duration: 0.4), value: period)
        .onChange(of: next, initial: true) { withAnimation(.smooth(duration: 0.8)) { shown = next } }
    }

    private func tiles(size: Double, padding: Double) -> some View {
        HStack(spacing: 8) {
            count(shown.first, cities == 1 ? "City" : "Cities", "building.2.fill", Self.cool, size: size, padding: padding)
                .background(.quinary, in: .rect(cornerRadius: 14))
                .accessibilityElement(children: .combine)
            count(shown.second, trips == 1 ? "Trip" : "Trips", "airplane", Self.warm, size: size, padding: padding)
                .background(.quinary, in: .rect(cornerRadius: 14))
                .accessibilityElement(children: .combine)
        }
    }

    private func count(_ value: Double, _ name: String, _ symbol: String, _ color: LinearGradient,
                       size: Double, padding: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                Text(name).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(color)
            Spacer(minLength: 0)
            Counter(value: value, size: size).foregroundStyle(color)
        }
        .padding(.horizontal, padding).padding(.top, 13).padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// Counts along as it changes.
    private struct Counter: View, Animatable {
        var value: Double
        let size: Double
        var animatableData: Double {
            get { value }
            set { value = newValue }
        }

        var body: some View {
            let text = Text(Int(value.rounded()), format: .number)
            text.background { text.blur(radius: 9).opacity(0.7).accessibilityHidden(true) }
                .font(.system(size: size, weight: .semibold, design: .rounded)).lineLimit(1)
#if os(iOS)
                .minimumScaleFactor(0.5)
#endif
        }
    }
}

#endif

/// What you did around one spot: how often you've been and the photos you took there.
/// Opens beside the sidebar, like places in Apple Maps. On iPhone, it's in the sheet.
struct PlacePanel: View {
    let atlas: Atlas
    let streets: Exploration
    let vicinity: Vicinity
#if os(macOS)
    static let width = 295.0
    private static let button = 34.0
    private let tall = 300.0
    @State private var position = ScrollPosition()
    @State private var offset = 0.0
    /// How far down it can scroll, once it's laid out.
    @State private var reach = 0.0
    /// Whether it's listing all of the place's adventures, in place of its photos.
    @State private var expanded: Bool

    init(atlas: Atlas, streets: Exploration, vicinity: Vicinity) {
        (self.atlas, self.streets, self.vicinity) = (atlas, streets, vicinity)
        // Back from one of its adventures, it's as you left it.
        let place = atlas.adventures.returning
        _expanded = State(initialValue: place?.spot.id == vicinity.id && place?.expanded == true)
    }
#else
    // Short enough to show the first photos with the sheet halfway up, and a button big enough to tap.
    private static let button = 44.0
#endif
    /// Whether the title over the photo has scrolled away.
    @State private var scrolled = false
#if os(iOS)
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var height
    // Sideways, the card isn't tall.
    private var tall: Double { height == .compact ? 220 : 300 }
#endif

    var body: some View {
        ScrollView {
#if os(macOS)
            if expanded { allAdventures } else { overview }
#else
            overview
#endif
        }
#if os(iOS)
        .scrollIndicators(.never)
#else
        .modifier(PanelScroller())
        .scrollPosition($position)
        .onScrollGeometryChange(for: Double.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, now in offset = now }
        .onScrollGeometryChange(for: Double.self) { $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom - $0.containerSize.height } action: { _, now in reach = now }
        .task {
            guard let place = atlas.adventures.returning, place.spot.center.x == vicinity.center.x,
                  place.spot.center.y == vicinity.center.y else { return }
            atlas.adventures.returning = nil
            // Asked before there's anything that far down, it would stay at the top.
            for _ in 0..<30 where reach < place.scroll { try? await Task.sleep(for: .milliseconds(16)) }
            // At once, because the panel is still arriving, and that stops a scroll that's animated partway.
            var still = Transaction()
            still.disablesAnimations = true
            for _ in 0..<20 where abs(offset - place.scroll) > 1 {
                withTransaction(still) { position.scrollTo(y: place.scroll) }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
#endif
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > titled } action: { _, now in
            withAnimation(.smooth(duration: 0.2)) { scrolled = now }
        }
        // The same spot stays where you scrolled it, when a photo there is hidden or its city's streets are read again.
        .id(page)
        .transition(.opacity)
#if os(macOS)
        .onChange(of: spot) { expanded = false }
#endif
        .animation(.smooth(duration: 0.3), value: vicinity.id)
#if os(iOS)
        .overlay(alignment: .top) { bar }
        // A two-finger scrub anywhere in it closes it. On a container, or it'd take over the close button's frame.
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { streets.select(nil) }
#endif
#if os(macOS)
        .modifier(PlacePanelGlass())
        // Over the glass, because a material inside it leaves a dark strip along the bottom.
        .overlay(alignment: .top) { bar.clipShape(.rect(topLeadingRadius: PlacePanelGlass.corner, topTrailingRadius: PlacePanelGlass.corner, style: .continuous)) }
#endif
    }

#if os(macOS)
    /// The days out that have photos here, if any.
    @ViewBuilder
    private var adventures: some View {
        let days = atlas.adventures(at: vicinity), few = 5
        VStack(alignment: .leading, spacing: 4) {
            if !days.isEmpty {
                Text("Adventures").font(.headline).padding(.top, 8).accessibilityAddTraits(.isHeader)
            }
            ForEach(days.prefix(few), content: row)
            if days.count > few {
                Button { show(all: true) } label: {
                    Text("View All \(days.count.formatted()) Adventures").fontWeight(.medium).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).controlSize(.large)
                .padding(.top, 6).padding(.bottom, 4)
            }
        }
        .padding(.horizontal, 14)
        .transition(.opacity)
        .animation(.smooth(duration: 0.3), value: days.isEmpty)
    }

    /// Every one of them, by when it was.
    private var allAdventures: some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Adventures").font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(title).font(.callout).foregroundStyle(.secondary)
            }
            // On a line with the buttons.
            .padding(.horizontal, 40)
            AdventureRows(atlas: atlas, entries: atlas.adventures(at: vicinity)) {
                atlas.chooseAdventure($0, from: vicinity, scroll: offset, expanded: expanded)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 13).padding(.bottom, 16)
    }

    private func row(_ entry: AdventureBrowse.Entry) -> some View {
        AdventureRow(atlas: atlas, entry: entry) {
            atlas.chooseAdventure(entry.id, from: vicinity, scroll: offset, expanded: expanded)
        }
    }

    private func show(all: Bool) {
        // Each starts at its top.
        (position, offset, reach, scrolled) = (ScrollPosition(), 0, 0, false)
        withAnimation(.smooth(duration: 0.3)) { expanded = all }
    }

    private var page: String { expanded ? spot + " adventures" : spot }
    /// How far down the title has left, so the bar shows it.
    private var titled: Double { expanded ? 34 : tall - 132 }
#else
    private var page: String { spot }
    private var titled: Double { tall - 132 }
#endif

    private var overview: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            hero
#if os(macOS)
            adventures
            // Not while they're still being put in order.
            if vicinity.photos.isEmpty, streets.vicinity?.photos.isEmpty == false {
                Text("No photos from the past \(streets.window.span.lowercased()).").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.top, 24)
            }
            PlacePhotoYears(atlas: atlas, album: vicinity).padding(.horizontal, 14)
#else
            Group {
                ForEach(vicinity.years, id: \.year) { group in
                    Text(String(group.year)).font(.headline).padding(.top, 14)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                        ForEach(vicinity.photos[group.photos]) { photo in
                            tile(photo).aspectRatio(1, contentMode: .fit)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
#endif
        }
        .padding(.bottom, 16)
    }

    private var spot: String { "\(vicinity.center.x) \(vicinity.center.y)" }

    private var title: String { streets.place ?? " " }

    /// The neighborhood, or failing that the city. Under a city, its state or country.
    private var subtitle: String {
        vicinity.city.map { Vicinity.setting(under: $0.title, district: $0.place, city: "") } ?? streets.setting
    }

    private var bar: some View {
        HStack {
#if os(macOS)
            if expanded {
                PanelButton(symbol: "chevron.left", title: "Back", atlas: atlas) { show(all: false) }
            } else {
                Spacer().frame(width: Self.button)
            }
            let title = expanded ? "Adventures" : title
#else
            Spacer().frame(width: Self.button)
#endif
            Text(title).font(.headline).lineLimit(1).frame(maxWidth: .infinity).opacity(scrolled ? 1 : 0)
#if os(macOS)
            PanelButton(symbol: "xmark", title: "Close", atlas: atlas, action: atlas.closePlace)
#else
            Button { withAnimation(.smooth(duration: 0.3)) { streets.select(nil) } } label: {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                    .frame(width: Self.button, height: Self.button).contentShape(.circle)
                    .glassEffect(.night.interactive(), in: .circle)
            }
            .buttonStyle(.plain)
            .help("Close").accessibilityLabel("Close")
#endif
        }
#if os(macOS)
        .padding(.horizontal, 10).padding(.top, PanelButton.topInset).padding(.bottom, 10)
#else
        .padding(10)
#endif
        .background {
            Rectangle().fill(.ultraThinMaterial)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                .opacity(scrolled ? 1 : 0)
                .allowsHitTesting(false)
        }
    }

    /// The best photo, with the title over it, melting into the panel below.
    @ViewBuilder
    private var hero: some View {
        if let best = vicinity.cover {
            ViewerThumbnail(photo: best, pixels: 1000, radius: 0, atlas: atlas, photos: vicinity.album ?? vicinity.photos) {
                Picture(photo: best, pixels: 1000)
                    .overlay {
                        // Soften the photo behind the words.
                        Picture(photo: best, pixels: 220).blur(radius: 16, opaque: true)
                            .mask(LinearGradient(stops: [.init(color: .clear, location: 0.42), .init(color: .black, location: 0.72)],
                                                 startPoint: .top, endPoint: .bottom))
                    }
                    .overlay {
                        LinearGradient(stops: [.init(color: .clear, location: 0.38), .init(color: .black.opacity(0.5), location: 0.85)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .frame(height: tall)
                    .clipped()
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(best.date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: vicinity.calendar.timeZone)))
            // Pull down and it stretches.
            .visualEffect { content, proxy in
                let pull = max(0, proxy.frame(in: .scrollView).minY)
                return content.scaleEffect(1 + pull / proxy.size.height, anchor: .bottom)
            }
            .overlay(alignment: .bottom) { heading.allowsHitTesting(false) }
        } else {
            // A city with no picture of its own yet. The same size, so nothing jumps.
            Color.clear.frame(height: tall).overlay(alignment: .bottom) { heading }
        }
    }

    private var heading: some View {
        VStack(spacing: 3) {
            Text(title).font(Self.name).lineLimit(2).minimumScaleFactor(0.7)
                .opacity(streets.place == nil ? 0 : 1).animation(.smooth(duration: 0.2), value: streets.place)
            if !subtitle.isEmpty { Text(subtitle).font(.callout.weight(.medium)).opacity(0.85).lineLimit(1) }
            facts {
                fact(vicinity.inferred ? "~\(vicinity.days.formatted())" : vicinity.days.formatted(), vicinity.days == 1 ? "visit" : "visits")
                fact(vicinity.photos.count.formatted(), vicinity.photos.count == 1 ? "photo" : "photos")
                if let last = vicinity.lastVisit { fact(last.formatted(Date.FormatStyle(timeZone: vicinity.calendar.timeZone).month(.abbreviated).year()), "last visit") }
            }
            .padding(.top, 14)
            // Not "0 photos" while they're still being put in order.
            .opacity(vicinity.photos.isEmpty ? 0 : 1)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        .padding(.horizontal, 14).padding(.bottom, 12)
#if os(iOS)
        // It has only the photo's height to grow in.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
#endif
    }

#if os(macOS)
    private static let name = Font.system(size: 28, weight: .bold)
    private var facts: HStackLayout { HStackLayout(alignment: .top, spacing: 0) }
    private var fact: VStackLayout { VStackLayout(spacing: 0) }
#else
    private static let name = Font.title.weight(.bold)
    // Side by side, large text would be cut off. Then they're one under another, each on a line.
    private var facts: AnyLayout {
        type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
    }
    private var fact: AnyLayout {
        type.isAccessibilitySize ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6)) : AnyLayout(VStackLayout(spacing: 0))
    }
#endif

    private func fact(_ value: String, _ label: String) -> some View {
        fact {
            Text(value).font(.system(.title3, design: .rounded, weight: .semibold))
            Text(label).font(.caption).opacity(0.75)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
#if os(iOS)
        // Read as one: "12 photos".
        .accessibilityElement(children: .combine)
#endif
    }

#if os(iOS)
    private func tile(_ photo: Photo) -> some View {
        ViewerThumbnail(photo: photo, pixels: 220, radius: 7, atlas: atlas, photos: vicinity.photos) {
            Picture(photo: photo, pixels: 220)
                .clipShape(.rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(photo.date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: vicinity.calendar.timeZone)))
        .accessibilityValue(photo.kind == .video ? "Video" : "")
    }
#endif

}

#if os(macOS)
/// The number carries more weight than the label. Center their ink just below the circle's middle.
private struct OpticalReadout: View {
    let percentage: String
    private static let digits: NSFont = {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 27, weight: .semibold)
        return font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 27) } ?? font
    }()
    private static let label = line("Explored", font: .systemFont(ofSize: 11, weight: .medium), alpha: 0.67)

    var body: some View {
        Canvas { context, size in
            let number = Self.line(percentage, font: Self.digits, alpha: 1)
            let digits = CTLineGetBoundsWithOptions(number, .useGlyphPathBounds)
            let label = CTLineGetBoundsWithOptions(Self.label, .useGlyphPathBounds)
            let numberBaseline = label.maxY + 4 - digits.minY
            let middle = (numberBaseline + digits.maxY) / 2
            let scale = size.width / 112
            context.withCGContext { cg in
                cg.translateBy(x: size.width / 2, y: size.height / 2 + 3 * scale)
                cg.scaleBy(x: scale, y: -scale)
                cg.textMatrix = .identity
                cg.textPosition = CGPoint(x: 0.8 - digits.midX, y: numberBaseline - middle)
                CTLineDraw(number, cg)
                cg.textPosition = CGPoint(x: -label.midX, y: -middle)
                CTLineDraw(Self.label, cg)
            }
        }
        .accessibilityLabel("\(percentage) explored")
    }

    private static func line(_ text: String, font: NSFont, alpha: CGFloat) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: NSColor.white.withAlphaComponent(alpha)
        ]))
    }
}

struct CityPageRing: View {
    let fraction: Double
    var isLoading = false

    var body: some View {
        ZStack {
            backing.accessibilityHidden(true)
            Arriving(fraction: fraction, isLoading: isLoading, size: 112)
        }
        .frame(width: 112, height: 112)
        .help("Streets near where you’ve walked. Livelier areas count more.")
    }

    /// Behind the colored part: clear glass with Apple's fill for an empty track, and a dark middle that leaves the rim
    /// of the glass showing. A whole circle, because glass cut into a ring shows a jagged line down its middle.
    private var backing: some View {
        ZStack {
            Color.clear.glassEffect(.clear, in: .circle)
            Circle().strokeBorder(.quaternary, lineWidth: 9)
            Circle().fill(.ultraThinMaterial)
                .overlay { Circle().fill(Color(red: 0.11, green: 0.13, blue: 0.19).opacity(0.75)) }
                .frame(width: 94, height: 94)
        }
    }
}

struct CityPage: View {
    let atlas: Atlas
    /// Nil for a place on a trip without a map of its streets.
    let city: City?
    let summary: CityList.Familiar?
    let album: Vicinity?
    let coverage: Coverage?
    /// Set when it's only for what's from one trip.
    var trip: TripPage? = nil
    /// Search results are in its place, so its button, which gets clicks its own way, mustn't be there to take them.
    var isCovered = false
    /// How far it's scrolled toward passing behind the search field, from 0 to 1.
    @State private var faded = 0.0
    /// Whether what goes under the name has come in. It stays in, whatever the time range does after.
    @State private var arrived = false
    /// The thumbnails last fetched ahead of showing them.
    @State private var fetched: [Photo.ID] = []
    @Environment(\.accessibilityReduceMotion) private var calm
    /// Tall enough that the ring under it starts clear of the search field.
    private static let photoHeight = 226.0
    private static let overhang = 1.0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                heading
                if isShown {
                    trips.padding(.horizontal, 14).transition(arrival)
                    adventures.padding(.horizontal, 14).transition(arrival)
                    if let album { PlacePhotoYears(atlas: atlas, album: album, onCityPage: true, heading: trip == nil ? nil : "Photos").padding(.horizontal, 14).transition(arrival) }
                    if let trip { stops(of: trip).padding(.horizontal, 14).transition(arrival) }
                }
            }
            .padding(.bottom, 16).padding(.horizontal, Self.overhang)
            // Everything comes in together.
            .animation(.easeOut(duration: 0.35), value: isShown)
        }
        .modifier(PanelScroller())
        // A point wider than the column on each side, which the card cuts off. AppKit puts the system's edge behind the
        // search field on any scroll view just as wide as the column, over the photo, and nothing in SwiftUI turns that
        // one off.
        .padding(.horizontal, -Self.overhang)
        // In twentieths, so scrolling doesn't redraw the page at every point.
        .onScrollGeometryChange(for: Double.self) {
            // Only the sidebar has a search field over it.
            trip != nil ? 0 : (min(1, max(0, Double($0.contentOffset.y + $0.contentInsets.top) / 40)) * 20).rounded() / 20
        } action: { _, now in
            faded = now
        }
        // Nothing readable passes behind the window buttons or the search field, and it's gone a little below the
        // field, so no line shows sliced along its edge.
        .mask {
            LinearGradient(stops: [.init(color: .black.opacity(1 - faded), location: 0),
                                   .init(color: .black.opacity(1 - faded), location: 92 / 124),
                                   .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: 124)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(alignment: .bottom) { Color.black.padding(.top, 124) }
        }
        .overlay(alignment: .topTrailing) {
            if trip != nil {
                HStack {
                    if atlas.tripBack != nil { PanelButton(symbol: "chevron.left", title: "Back to Trips", atlas: atlas, action: atlas.leaveTrip) }
                    Spacer()
                    PanelButton(symbol: "xmark", title: "Close", atlas: atlas) { if atlas.tripBack == nil { atlas.leaveTrip() } else { atlas.closeTrip() } }
                }
                .padding(.horizontal, 10).padding(.top, PanelButton.topInset)
            } else if !isCovered {
                // Where the second panel has its own, above the search field.
                PanelButton(symbol: "xmark", title: "Close", atlas: atlas, action: atlas.openEarth)
                    .padding(.trailing, 10).padding(.top, PanelButton.topInset)
            }
        }
        .onChange(of: isShown, initial: true) { if isShown { arrived = true } }
        .task(id: wanted) {
            guard !arrived, let wanted else { return }
            for id in wanted {
                await atlas.mapRest()
                guard !Task.isCancelled else { return }
                await atlas.streets.fetchThumbnail(id)
            }
            fetched = wanted
            // Streets can take a while. The rest needn't wait long for them.
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            arrived = true
        }
    }

    /// Brief stops elsewhere on a trip to one place, each under its name.
    private func stops(of trip: TripPage) -> some View {
        ForEach(trip.stops, id: \.center.x) { stop in
            let photos = stop.photos.filter { !atlas.excluded.contains($0.id) }
            if !photos.isEmpty {
                PhotoGrid(atlas: atlas, title: stop.name ?? "Other Places", photos: photos[...], all: photos,
                          zone: stop.city?.calendar.timeZone ?? PhotoZones.zone(at: stop.center.coordinate), onCityPage: true)
            }
        }
    }

    /// The first photos on the page, once they're all in order.
    private var wanted: [Photo.ID]? { Self.firstThumbnails(album) }
    private var isLoadingStreets: Bool {
        if let trip { return trip.isLoadingStreets }
        return coverage == nil && city?.fileURL != nil && atlas.streets.error == nil
    }
    /// Right away for a city that was readied ahead of time.
    private var isShown: Bool {
        !atlas.earthIsLoading && (arrived || Self.isReady(wanted, has: { fetched.contains($0) || atlas.streets.hasThumbnail($0) },
                                                       streetsDone: !isLoadingStreets))
    }
    private var arrival: AnyTransition { calm ? .opacity : .opacity.combined(with: .offset(y: 10)) }

    /// What shows of the photos before the page is scrolled. Nil while the city's photos are still being put in order.
    static func firstThumbnails(_ album: Vicinity?) -> [Photo.ID]? {
        album.flatMap { $0.isOrdered ? $0.photos.prefix(6).map(\.id) : nil }
    }

    /// Only a city that's all in and turns out to have no photo goes without the room for one.
    static func keepsRoomForPhoto(_ album: Vicinity?) -> Bool { album?.cover != nil || album?.isOrdered != true }

    static func isReady(_ thumbnails: [Photo.ID]?, has: (Photo.ID) -> Bool, streetsDone: Bool) -> Bool {
        streetsDone && thumbnails?.allSatisfy(has) == true
    }

    private var heading: some View {
        VStack(spacing: 0) {
            if let album, let cover = album.cover {
                ViewerThumbnail(photo: cover, pixels: 680, radius: 0, atlas: atlas, photos: album.album ?? album.photos) {
                    // The big ring is the heading's only spinner.
                    // Drawn again once a trip's is ready, which finds it below.
                    let _ = trip?.hasPicture
                    Picture(photo: cover, pixels: 680, waitForMap: atlas,
                            placeholder: PhotoLibrary.cachedImage(for: cover.id, pixels: 680) ?? CityIcon.cached(cover.id), quiet: true)
                        .frame(height: Self.photoHeight)
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                                             startPoint: .top, endPoint: .bottom))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("City photo")
                .padding(.bottom, -74)
            } else if Self.keepsRoomForPhoto(album) {
                // The photo's room, so the ring and name don't move down when it comes.
                Color.clear.frame(height: Self.photoHeight).padding(.bottom, -74)
            } else {
                // The ring starts clear of the search field here too.
                Spacer().frame(height: 92)
            }
            Button {
                // Back out to the whole city.
                if let trip { atlas.showTripPlace(trip.place) } else if let city { atlas.open(city) }
            } label: {
                VStack(spacing: 0) {
                    if hasRing {
                        CityPageRing(fraction: isShown ? coverage?.city.fraction ?? 0 : 0, isLoading: !isShown || isLoadingStreets)
                            .padding(.bottom, 8)
                    } else {
                        Color.clear.frame(height: 62)
                    }
                    Text(trip?.album.title ?? city?.title ?? "").font(.system(size: 26, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                        .multilineTextAlignment(.center).padding(.horizontal, 12).accessibilityAddTraits(.isHeader)
                    if isShown {
                        Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                            .padding(.top, 3).padding(.horizontal, 10).transition(arrival)
                    }
                }
                .frame(maxWidth: .infinity)
                // Beside the ring is still the photo.
                .contentShape(UnderRing(hasRing: hasRing))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the whole city")
        }
        .frame(maxWidth: .infinity)
    }

    /// The ring, and everything below it.
    private struct UnderRing: Shape {
        let hasRing: Bool

        func path(in rect: CGRect) -> Path {
            var path = Path()
            if hasRing { path.addEllipse(in: CGRect(x: rect.midX - 56, y: rect.minY, width: 112, height: 112)) }
            let top = hasRing ? 112.0 : 62
            path.addRect(CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: max(0, rect.height - top)))
            return path
        }
    }

    /// Everywhere but a place on a trip with no streets of its own to have explored.
    private var hasRing: Bool { trip?.isMeasured != false }

    private var subtitle: String {
        let photos = album?.photos ?? []
        let time: String?
        if let trip { time = trip.dates }
        else if atlas.streets.cutoff != nil { time = "Past \(atlas.streets.window.span)" }
        else if let summary, summary.trips.count == 1, let trip = summary.trips.first,
                trip.start <= summary.first, summary.last <= trip.end, let city, let row = cityTrips.first {
            time = atlas.cityTrip(row, in: city)?.dates ?? row.dates
        } else { time = summary?.years }
        return ["\(photos.count.formatted()) \(photos.count == 1 ? "photo" : "photos")", time].compactMap { $0 }.joined(separator: " • ")
    }

    private var cityTrips: [TripList.Row] {
        guard trip == nil, let city, summary?.isAroundHome != true else { return [] }
        return atlas.tripYears(in: city).flatMap(\.rows)
    }

    @ViewBuilder
    private var trips: some View {
        let rows = cityTrips
        if let city, rows.count >= 2 {
            VStack(alignment: .leading, spacing: 4) {
                sectionHeading("Trips", more: rows.count > 2 ? "View all \(rows.count.formatted()) trips" : nil) {
                    atlas.showAllTrips(in: city)
                }
                ForEach(rows.prefix(2)) { row in
                    CityTripRow(atlas: atlas, city: city, row: row) { atlas.chooseCityTrip(row.id, in: city) }
                        // Its highlight hangs over the edges, so the pictures line up with the adventures.
                        .padding(.horizontal, -4)
                }
                if rows.count > 2 {
                    moreButton("View All \(rows.count.formatted()) Trips") { atlas.showAllTrips(in: city) }
                }
            }
            .padding(.top, 10)
        }
    }

    @ViewBuilder
    private func sectionHeading(_ title: String, more: String?, action: @escaping () -> Void) -> some View {
        if let more {
            Button(action: action) {
                HStack(spacing: 5) {
                    Text(title).font(.headline)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(more).accessibilityAddTraits(.isHeader)
        } else {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
        }
    }

    private func moreButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).fontWeight(.medium).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered).controlSize(.large).padding(.top, 6)
    }

    @ViewBuilder
    private var adventures: some View {
        let days = trip.map { atlas.adventures(among: $0.group.photos) } ?? city.map(atlas.adventures(in:)) ?? [], finding = atlas.adventures.isFinding
        // A trip only has so many.
        let recent = trip == nil ? Atlas.recentAdventures(days) : days
        if !days.isEmpty || finding {
            VStack(alignment: .leading, spacing: 4) {
                sectionHeading("Adventures", more: days.count > recent.count ? "View all \(days.count.formatted()) adventures" : nil) {
                    if let city { atlas.showAllAdventures(in: city) }
                }
                if finding {
                    HStack(spacing: 10) {
                        LoadingRing(size: 22)
                        Text("Finding adventures…").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
                ForEach(recent) { entry in
                    AdventureRow(atlas: atlas, entry: entry, onCityPage: true) {
                        if trip == nil { atlas.chooseAdventure(entry.id) } else { atlas.chooseTripAdventure(entry.id) }
                    }
                }
                if let city, days.count > recent.count {
                    moreButton("View All \(days.count.formatted()) Adventures") { atlas.showAllAdventures(in: city) }
                }
            }
            .padding(.top, 12)
        }
    }
}

extension CityPage {
    /// One place on a trip, in the second panel.
    init(atlas: Atlas, trip: TripPage) {
        self.init(atlas: atlas, city: trip.group.city, summary: nil, album: trip.album, coverage: trip.coverage, trip: trip)
    }
}

private struct PlacePhotoYears: View {
    let atlas: Atlas
    let album: Vicinity
    var onCityPage = false
    /// One for all of them, in place of the years.
    var heading: String? = nil

    var body: some View {
        if let heading {
            if !album.photos.isEmpty { PhotoGrid(atlas: atlas, title: heading, photos: album.photos[...], all: album.photos, zone: album.calendar.timeZone, onCityPage: onCityPage) }
        } else {
            ForEach(album.years, id: \.year) { group in
                PhotoGrid(atlas: atlas, title: String(group.year), photos: album.photos[group.photos], all: album.photos, zone: album.calendar.timeZone, onCityPage: onCityPage)
            }
        }
    }
}

private struct PhotoGrid: View {
    let atlas: Atlas
    let title: String
    let photos: ArraySlice<Photo>
    /// What a photo opens among.
    let all: [Photo]
    let zone: TimeZone
    let onCityPage: Bool

    var body: some View {
        Text(title).font(.headline).padding(.top, 14).accessibilityAddTraits(.isHeader)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
            ForEach(photos) { photo in
                PlacePhotoTile(photo: photo, zone: zone, atlas: atlas, photos: all, onCityPage: onCityPage)
                    .aspectRatio(1, contentMode: .fit)
            }
        }
    }
}

struct PlacePhotoTile: View {
    let photo: Photo
    /// Where it was taken, for its date.
    let zone: TimeZone
    let atlas: Atlas
    let photos: [Photo]
    var onCityPage = false
    var open: ((Photo, PhotoOrigin) -> Void)? = nil

    var body: some View {
        ViewerThumbnail(photo: photo, pixels: 220, radius: 7, atlas: atlas, photos: photos, open: open) {
            // Already fetched ones come in with the page, rather than a moment after it.
            Picture(photo: photo, pixels: 220, waitForMap: onCityPage ? atlas : nil,
                    placeholder: onCityPage ? PhotoLibrary.cachedImage(for: photo.id, pixels: 220) : nil)
                .clipShape(.rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(photo.date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: zone)))
    }
}

struct PlacePanelGlass: ViewModifier {
    static let corner = 18.0

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        content.frame(width: PlacePanel.width).clipShape(shape).glassEffect(.regular, in: shape)
    }
}

/// Keeps the scroll indicator clear of the button at the top and the round corner at the bottom.
struct PanelScroller: ViewModifier {
    func body(content: Content) -> some View {
        content.contentMargins(.top, 50, for: .scrollIndicators).contentMargins(.bottom, 10, for: .scrollIndicators)
    }
}

struct PanelButton: View {
    static let size = 34.0
    static let topInset = 8.0
    let symbol: String
    let title: String
    let atlas: Atlas
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Self.icon(symbol)
                .frame(width: Self.size, height: Self.size).contentShape(.circle)
                // Dark under the glass too, or a bright photo behind washes it pale.
                .background(Color(red: 0.11, green: 0.13, blue: 0.19).opacity(0.55), in: .circle)
                .glassEffect(.night.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .background { UnderToolbar(isOn: atlas.viewing == nil, action: action) }
        .help(title).accessibilityLabel(title)
    }

    static func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
    }
}
#endif
