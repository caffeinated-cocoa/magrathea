import MapKit

/// Neon dots shining through the fog: your cities from far away, and places in a city that streets don't show well.
struct NeonDots: Sendable {
    struct Item: Sendable {
        let id: String
        let place: MKMapPoint
        /// 0 to 1, for how much you've done there. Nothing if it's dark.
        let power: Float?
        /// 1 unless it should be hard to notice.
        var light: Float = 1
        /// How close you have to be to see it at all, in points per map unit.
        var from = 0.0
        /// How much more it clears the fog than its light says.
        var clears: Float = 1
        /// The lit streets around it, if there's anything to say about them.
        var around: Around?
    }

    /// How much warm street is lit around a place, at several distances, so a dot can be calm where the streets already
    /// glow. Only the known streets count. Among quiet ones a dot is still what you'd find.
    struct Around: Sendable, Equatable {
        /// The nearest distance, in map units. Each one after is twice as far.
        let nearest: Double
        /// For each distance, the length of street within it over the distance, weighted by how warm and wide.
        private(set) var lit = [Float](repeating: 0, count: 7)
        /// The same, times the warmth, for the average.
        private var warm = [Float](repeating: 0, count: 7)

        init(nearest: Double) { self.nearest = nearest }

        /// How far out it looks.
        var farthest: Double { nearest * Double(1 << (lit.count - 1)) }

        /// A bit of lit street so far away.
        mutating func add(length: Double, at distance: Double, warmth: Float) {
            let weight = smooth(0.25, 0.7, warmth) * (0.55 + 1.75 * warmth) / 2.3
            guard weight > 0 else { return }
            for i in lit.indices where distance <= nearest * Double(1 << i) {
                let part = Float(length / (nearest * Double(1 << i))) * weight
                lit[i] += part
                warm[i] += part * warmth
            }
        }

        /// On a view with so many points per map unit: how much the streets outshine a dot, from 0 to 1, and how warm
        /// they are. It changes smoothly with the zoom.
        func glow(scale: Double) -> (amount: Float, warmth: Float) {
            // The streets within about 40 points are what a dot is seen against.
            let level = Float(min(Double(lit.count - 1), max(0, log2(40 / scale / nearest))))
            let i = min(lit.count - 2, Int(level)), part = level - Float(i)
            let length = lit[i] + (lit[i + 1] - lit[i]) * part
            guard length > 0 else { return (0, 0) }
            // The share of that circle the streets cover, at the width they're drawn.
            let covered = length * Float(StreetOverlay.baseWidth(zoomScale: scale)) / (.pi * 40)
            return (smooth(0.03, 0.14, covered), (warm[i] + (warm[i + 1] - warm[i]) * part) / length)
        }
    }
    let items: [Item]
    /// How close you have to be, in points per map unit, before each one has room next to a brighter neighbor.
    private let room: [Double]

    /// How near a dot you can click, in points.
    private static let reach = 24.0

    /// `spacing` is how far apart two have to be before both show, in points.
    init(_ items: [Item], spacing: Double = 16) {
        self.items = items
        var room = items.map(\.from)
        let order = items.indices.filter { items[$0].power != nil }.sorted { (items[$0].power!, $1) > (items[$1].power!, $0) }
        for (i, item) in order.enumerated() {
            for bigger in order[..<i] {
                let needed = spacing / max(1, Self.gap(items[bigger].place, items[item].place))
                // A neighbor that's hidden itself doesn't take any room.
                if needed > room[bigger] { room[item] = max(room[item], needed) }
            }
        }
        self.room = room
    }

    /// A worldwide set can lay out its neighbors ahead of time.
    init(_ items: [Item], room: [Double]) {
        (self.items, self.room) = (items, room)
    }

    /// The size of a dot inside a city, next to its size up close. It goes with the width of the streets.
    static func proportion(at scale: Double) -> Float {
        Float(StreetOverlay.baseWidth(zoomScale: scale) / StreetOverlay.baseWidth(zoomScale: 1))
    }

    /// Map units between two points, the short way around the world.
    private static func gap(_ a: MKMapPoint, _ b: MKMapPoint) -> Double {
        hypot(remainder(a.x - b.x, MKMapSize.world.width), a.y - b.y)
    }

    /// Which dot is under a point, and exactly where it is. `without` leaves out ones that aren't showing.
    func nearest(to point: MKMapPoint, scale: Double, without hidden: Set<String> = [], among candidates: [Int]? = nil)
        -> (index: Int, place: MKMapPoint)? {
        let nearest = (candidates ?? Array(items.indices)).lazy.filter {
            items[$0].power != nil && scale > room[$0] && !hidden.contains(items[$0].id)
        }.min { Self.gap(items[$0].place, point) < Self.gap(items[$1].place, point) }
        guard let nearest, Self.gap(items[nearest].place, point) * scale < Self.reach else { return nil }
        // The world repeats past the date line.
        let world = MKMapSize.world.width, place = items[nearest].place
        return (nearest, MKMapPoint(x: place.x + ((point.x - place.x) / world).rounded() * world, y: place.y))
    }

    /// What the shader draws, in points.
    struct Dot: BitwiseCopyable {
        var x: Float, y: Float
        var light: Float, power: Float, swell: Float
        /// How far it clears the fog, in points.
        var clearing: Float
        /// Times its usual size.
        var grow: Float
        /// For the shape of the fog around it, which goes by where it is, so it holds still as the dot changes.
        var seed: Float
        /// How much the streets around it outshine it, and how warm they are.
        var calm: Float = 0, warmth: Float = 0
        /// Its brightness once it's all the way in, which sets its size. Fading in doesn't make it grow.
        var body: Float = 1
        /// How much more it clears the fog than its light says.
        var clears: Float = 1
    }

    /// The dots on screen, easing toward what they should be.
    struct Field {
        private struct State {
            var place: MKMapPoint
            var light: Float = 0, power: Float = 0, swell: Float = 0, calm: Float = 0, warmth: Float = 0, body: Float = 0, clears: Float = 1
        }
        private var states: [String: State] = [:]

        /// Moves the dots along, and says whether they're still changing. With hardly anything else on screen, even the
        /// ones that wait until you're close come out, as much as it's `lonely`.
        /// Puts these out at once, with no fade.
        mutating func putOut(_ ids: Set<String>) {
            for id in ids { states[id]?.light = 0 }
        }

        mutating func ease(toward dots: NeonDots?, hovering: String?, scale: Double, by elapsed: Double, lonely: Float = 0,
                           among indices: [Int]? = nil, share: (String) -> Float = { _ in 1 }, keeping: [MKMapPoint] = []) -> Bool {
            guard dots != nil || !states.isEmpty else { return false }
            let quick = Float(1 - exp(-elapsed * 14)), slow = Float(1 - exp(-elapsed * 6))
            var busy = false
            func move(_ value: inout Float, to goal: Float, _ step: Float) {
                guard value != goal else { return }
                busy = true
                value = abs(goal - value) < 0.004 ? goal : value + (goal - value) * step
            }
            var next: [String: State] = [:]
            if let dots {
                for index in indices?.indices ?? dots.items.indices {
                    let i = indices?[index] ?? index
                    let item = dots.items[i], room = dots.room[i]
                    let glow = item.around?.glow(scale: scale) ?? (amount: 0, warmth: 0)
                    // A new one starts as it should be. Others ease, as when the time range changes the streets.
                    var state = states.removeValue(forKey: item.id) ?? State(place: item.place)
                    // A remote stop can keep its square when hiding a photo moves its center.
                    if indices != nil { state.place = item.place }
                    // One that isn't showing yet starts as it should be, so all it does is fade in. One that's there
                    // eases, as when the time range changes it.
                    if state.light == 0 {
                        (state.power, state.body) = (item.power ?? state.power, item.light)
                        (state.calm, state.warmth) = (glow.amount, glow.warmth)
                    }
                    state.clears = item.clears
                    if state.calm == 0 { state.warmth = glow.warmth }
                    move(&state.calm, to: glow.amount, slow)
                    if glow.amount > 0 { move(&state.warmth, to: glow.warmth, slow) }
                    move(&state.body, to: item.light, slow)
                    // Room next to a brighter neighbor, and close enough to see it at all.
                    let near: Float = scale > item.from ? 1 : lonely
                    move(&state.light, to: item.power != nil && (scale > room || room == item.from) ? item.light * near * share(item.id) : 0, slow)
                    if let power = item.power { move(&state.power, to: power, slow) }
                    move(&state.swell, to: item.id == hovering ? 1 : 0, quick)
                    next[item.id] = state
                }
            }
            // Whatever's left is on its way out.
            for (id, var state) in states {
                if keeping.contains(where: { abs($0.x - state.place.x) < 1 && abs($0.y - state.place.y) < 1 }) {
                    next[id] = state
                    continue
                }
                move(&state.light, to: 0, slow)
                if state.light > 0 { next[id] = state }
            }
            states = next
            return busy
        }

        /// `lonely` is 1 when there's hardly anything else on screen, and makes them bigger so you can find them. With
        /// `faintOnly`, the fainter a dot the more it grows, and the brightest stay as they are.
        func visible(in rect: MKMapRect, scale: Double, strength: Float, clearing: ClosedRange<Float>, lonely: Float = 0, faintOnly: Bool = false) -> [Dot] {
            guard strength > 0 else { return [] }
            // Enough for the glow around the biggest, so none appear out of nowhere at the edge.
            let world = MKMapSize.world.width, margin = max(150, Double(clearing.upperBound) * 3), view = rect.insetBy(dx: -margin / scale, dy: -margin / scale)
            return states.values.flatMap { state -> [Dot] in
                guard state.light > 0, view.minY < state.place.y, state.place.y < view.maxY else { return [] }
                let first = Int(((view.minX - state.place.x) / world).rounded(.up)), last = Int(((view.maxX - state.place.x) / world).rounded(.down))
                guard first <= last else { return [] }
                let need = faintOnly ? lonely * (1 - state.power) : lonely
                return (first...last).map { turn in
                    Dot(x: Float((state.place.x + Double(turn) * world - rect.minX) * scale), y: Float((state.place.y - rect.minY) * scale),
                        // Bigger is what makes them easy to find. Only a little brighter, so the faint stay fainter.
                        light: min(1, state.light * (1 + (faintOnly ? 1 : 0.3) * need)) * strength, power: state.power, swell: state.swell,
                        clearing: clearing.lowerBound + (clearing.upperBound - clearing.lowerBound) * state.power,
                        grow: 1 + (faintOnly ? 1.5 : 1) * need,
                        seed: Float((state.place.x * 0.000_137 + state.place.y * 0.000_291).truncatingRemainder(dividingBy: 200)),
                        calm: state.calm, warmth: state.warmth,
                        body: min(1, state.body * (1 + (faintOnly ? 1 : 0.3) * need)), clears: state.clears)
                }
            }
        }
    }
}

/// Your cities from far away, and stops the catalog doesn't account for.
struct NightLights: Sendable {
    let cities: [City]
    let dots: NeonDots
    let id = UUID()
#if os(macOS)
    let remote: RemoteLights?

    init(_ cities: NightLights, remote: RemoteLights?) {
        (self.cities, dots, self.remote) = (cities.cities, cities.dots, remote)
    }
#endif

    init(_ visits: [(city: City, dates: [Date])], since: Date?, until: Date) {
        cities = visits.map(\.city)
#if os(macOS)
        remote = nil
#endif
        // By days there, not photos. A hundred photos from one stop is still passing through.
        let days = visits.map { visit in
            Set(visit.dates.lazy.filter { $0 >= since ?? .distantPast && $0 <= until }.map { Int($0.timeIntervalSinceReferenceDate / 86_400) }).count
        }
        // Where they'd be a clump of light, the one you've been to most stands for the others until you're closer.
        dots = Self.dots(zip(cities, days).map { ($0.id, MKMapPoint($0.mapCenter), $1) }, spacing: 28)
    }

    /// Anywhere at all, with how many days you were there. One of the `cities` goes by its ID, and its light gives way
    /// to its streets.
    init(_ places: [(id: String, point: MKMapPoint, days: Int)], cities: [City] = []) {
        self.cities = cities
#if os(macOS)
        remote = nil
#endif
        dots = Self.dots(places)
    }

    private static func dots(_ places: [(id: String, point: MKMapPoint, days: Int)], spacing: Double = 16) -> NeonDots {
        let most = log2(Float(min(100, max(20, places.map(\.days).max() ?? 0))))
        return NeonDots(places.map { id, point, days in
            // 0 for a single day up to 1, in even steps each time the days double. The shader grows size as power to
            // the one and a half, so this keeps the steps in size even too.
            let part = min(1, log2(Float(max(1, days))) / most)
            return .init(id: id, place: point, power: days > 0 ? pow(part, 2 / 3) : nil, light: 0.35 + 0.65 * part)
        }, spacing: spacing)
    }

    /// How far you are, from 0, where streets show, to 1, where only lights do. A big island gets some leeway.
    static func distance(at scale: Double, leeway: Float = 0) -> Float { smooth(8.4 + leeway, 9.8 + leeway, Float(log2(1 / scale))) }

    /// The city whose light is under a point, and exactly where the light is.
    func city(at point: MKMapPoint, scale: Double, leeway: Float = 0, without hidden: Set<City.ID> = []) -> (city: City, place: MKMapPoint)? {
        guard !cities.isEmpty, Self.distance(at: scale, leeway: leeway) > 0.5 else { return nil }
        return dots.nearest(to: point, scale: scale, without: hidden).flatMap { index, place in
            cities.first { $0.id == dots.items[index].id }.map { ($0, place) }
        }
    }

    /// The lights that give way to the open city's streets: its own, and those of cities inside it. A light and its
    /// streets never show together.
    func covered(by open: City) -> Set<City.ID> {
        Set(cities.filter { $0.id == open.id || open.contains($0.region.center) }.map(\.id))
    }

    /// 1 while a city is big enough on screen to read as a shape, and 0 once its streets are no more than a light.
    static func shape(of city: City, scale: Double) -> Float {
        smooth(log2(24), log2(48), Float(log2(city.extent * scale)))
    }

    /// How much of a city's streets to show. As it shrinks to nothing from far away, they turn into its light.
    static func streets(of city: City, scale: Double, leeway: Float = 0) -> Float {
        1 - (1 - shape(of: city, scale: scale)) * distance(at: scale, leeway: leeway)
    }
}
