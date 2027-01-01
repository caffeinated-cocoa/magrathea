#if os(macOS)
import MapKit

/// A trip as the map sees it: from where you were living to each place in turn.
struct TripJourney: Sendable, Identifiable {
    let id: DateInterval
    let home: MKMapPoint
    let homeName: String?
    let places: [(name: String?, point: MKMapPoint)]
    /// How many photos were taken at each, to say which lines matter most.
    let photos: [Int]
    /// Whether it sets out from home. One that doesn't is drawn from its first place, which is `home` here.
    let fromHome: Bool
    let points: [MKMapPoint]
    /// For its label, and for a menu under the year.
    var title: String?
    var days = "", dates = ""
    var year = 0

    init(id: DateInterval, home: MKMapPoint, homeName: String? = nil, places: [(name: String?, point: MKMapPoint)],
         photos: [Int] = [], fromHome: Bool = true, title: String? = nil, days: String = "", dates: String = "", year: Int = 0) {
        (self.id, self.home, self.homeName, self.places) = (id, home, homeName, places)
        (self.photos, self.fromHome) = (photos, fromHome)
        (self.title, self.days, self.dates, self.year) = (title, days, dates, year)
        var points = [home]
        let world = MKMapSize.world.width
        for (_, point) in places {
            let previous = points.last!.x
            points.append(MKMapPoint(x: previous + remainder(point.x - previous, world), y: point.y))
        }
        self.points = points
    }

    /// Gives a town that was named on several trips the same point on all of them, where you've been most.
    static func gather(_ journeys: [DateInterval: TripJourney]) -> [DateInterval: TripJourney] {
        var known: [String: [(point: MKMapPoint, uses: Int)]] = [:]
        func index(_ point: MKMapPoint, _ name: String) -> Int? { known[name]?.firstIndex { $0.point.distance(to: point) < 60_000 } }
        for journey in journeys.values.sorted(by: { $0.id.start < $1.id.start }) {
            for case (let name?, let point) in journey.places {
                if let i = known[name]?.firstIndex(where: { $0.point.x == point.x && $0.point.y == point.y }) { known[name]![i].uses += 1 }
                else { known[name, default: []].append((point, 1)) }
            }
        }
        for name in known.keys { known[name]!.sort { $0.uses > $1.uses } }
        return journeys.mapValues { journey in
            let places = journey.places.map { name, point in (name, name.flatMap { name in index(point, name).map { known[name]![$0].point } } ?? point) }
            return TripJourney(id: journey.id, home: journey.home, homeName: journey.homeName, places: places, photos: journey.photos,
                               fromHome: journey.fromHome, title: journey.title, days: journey.days, dates: journey.dates, year: journey.year)
        }
    }
}

/// Trips as lines: one from home to each place, however many trips went there. Places too close together to tell apart at
/// this zoom are one.
struct TripNetwork: Sendable {
    struct Spot: Hashable, Sendable {
        let x, y: Double
        init(_ point: MKMapPoint) { (x, y) = (wrappedX(point.x), point.y) }
        var point: MKMapPoint { MKMapPoint(x: x, y: y) }

        /// Map units, the short way around the world.
        func gap(_ other: Spot) -> Double { hypot(remainder(x - other.x, MKMapSize.world.width), y - other.y) }
    }

    struct Node: Sendable {
        let name: String?
        let isHome: Bool
        /// Nights and days there, over all the trips.
        fileprivate(set) var days: Double
        fileprivate(set) var trips: Set<DateInterval>
        /// Seconds until the first line gets here.
        fileprivate(set) var arrives = 0.0
    }

    struct Edge: Sendable {
        /// The same both ways.
        struct ID: Hashable, Sendable {
            let a, b: Spot
            init(_ a: Spot, _ b: Spot) { (self.a, self.b) = (a.x, a.y) < (b.x, b.y) ? (a, b) : (b, a) }
        }
        /// Away from home.
        let from, to: Spot
        let trips: Set<DateInterval>
        /// Whether it always shows, or only when its own trips are pointed at. Left out when it would run alongside
        /// one that matters more, or cross several.
        let isMain: Bool
        /// How high it arches, for how long it is.
        let arch: Double
        /// When it starts to grow, and for how long, in seconds.
        let begins, lasts: Double

        /// In points.
        var width: Double { 1.4 + 1.6 * min(1, log2(Double(max(1, trips.count))) / 4) }
    }

    private(set) var nodes: [Spot: Node] = [:]
    private(set) var edges: [Edge.ID: Edge] = [:]
    /// The place that stands in for each one.
    private(set) var hosts: [Spot: Spot] = [:]

    /// How close two places are before they're one, in points, and before a place is just home.
    static let reach = 26.0, homeReach = 13.0
    /// On a trip's own map, every place it was to is there. Only ones that can't be told apart at all are one.
    static let ownReach = 3.0
    /// All the lines are out by then, in seconds.
    static let longest = 1.2

    /// `scale` is points per map unit. What was showing in `previous` has a head start: its lines, their arches and its
    /// dots stay while they're still all right, though starting afresh might choose otherwise.
    init(_ journeys: [TripJourney], scale: Double, after previous: TripNetwork? = nil) {
        guard scale > 0, scale.isFinite, !journeys.isEmpty else { return }
        struct Site {
            var name: String?
            var starts = 0, days = 0.0
            var trips: Set<DateInterval> = []
        }
        var sites: [Spot: Site] = [:]
        for journey in journeys {
            if journey.fromHome {
                sites[Spot(journey.home), default: Site()].starts += 1
                if let name = journey.homeName { sites[Spot(journey.home)]!.name = name }
            }
            let days = max(1, journey.id.duration / 86_400) / Double(max(1, journey.places.count))
            for (name, point) in journey.places {
                let spot = Spot(point)
                sites[spot, default: Site()].name = sites[spot]?.name ?? name
                sites[spot]!.days += days
                sites[spot]!.trips.insert(journey.id)
            }
        }
        // Homes first, then places that had a dot of their own, then wherever you've been most.
        func hadDot(_ spot: Spot) -> Int { previous?.nodes[spot] == nil ? 0 : 1 }
        let order = sites.sorted { a, b in
            (a.value.starts, hadDot(a.key), a.value.trips.count, a.value.days, a.key.x, a.key.y) >
                (b.value.starts, hadDot(b.key), b.value.trips.count, b.value.days, b.key.x, b.key.y)
        }
        let single = !journeys.contains(where: \.fromHome)
        var spots: [Spot] = []
        for (spot, site) in order {
            func reach(_ host: Spot) -> Double { single ? Self.ownReach : nodes[host]!.isHome ? Self.homeReach : site.starts > 0 ? 0 : Self.reach }
            // Part of another stays so until they're clearly apart, and a dot of its own until it's clearly on top.
            let was = previous?.hosts[spot]
            let joined = was.flatMap { was in was != spot && nodes[was] != nil && was.gap(spot) * scale < reach(was) * Self.stillJoined ? was : nil }
            let keen = was == spot ? Self.stillApart : 1
            let host = joined ?? spots.map { ($0, $0.gap(spot) * scale) }.filter { host, gap in gap < reach(host) * keen }.min { $0.1 < $1.1 }?.0
            hosts[spot] = host ?? spot
            if let host {
                nodes[host]!.days += site.days
                nodes[host]!.trips.formUnion(site.trips)
            } else {
                spots.append(spot)
                nodes[spot] = Node(name: site.name, isHome: site.starts > 0, days: site.days, trips: site.trips)
            }
        }

        // The way out of home, and from each stop to the next.
        struct Leg {
            let from, to: Spot
            var trips: Set<DateInterval> = []
            var photos = 0
            var isOut = false
        }
        var legs: [Edge.ID: Leg] = [:]
        /// Where journeys start, and the order a single one goes in.
        var roots: Set<Spot> = [], route: [Edge.ID] = []
        for journey in journeys {
            guard let first = journey.fromHome ? journey.home : journey.places.first?.point else { continue }
            var here = hosts[Spot(first)]!, isOut = journey.fromHome
            roots.insert(here)
            for (i, place) in journey.places.enumerated() {
                let next = hosts[Spot(place.point)]!
                guard next != here else { continue }
                let id = Edge.ID(here, next)
                legs[id, default: Leg(from: here, to: next)].trips.insert(journey.id)
                legs[id]!.photos += journey.photos.indices.contains(i) ? journey.photos[i] : 0
                if isOut { legs[id]!.isOut = true }
                if !route.contains(id) { route.append(id) }
                (here, isOut) = (next, false)
            }
        }
        func offset(_ from: Spot, _ to: Spot) -> CGPoint {
            CGPoint(x: remainder(to.x - from.x, MKMapSize.world.width) * scale, y: (to.y - from.y) * scale)
        }
        /// The places it would seem to stop at, which make it look like a line there and another one on.
        func touching(_ from: Spot, _ to: Spot, _ path: [CGPoint]) -> Int {
            let b = offset(from, to)
            return spots.filter { $0 != from && $0 != to }.map { offset(from, $0) }
                .filter { hypot($0.x, $0.y) > 24 && hypot($0.x - b.x, $0.y - b.y) > 24 }
                .count { place in Self.distance(place, to: path) < 11 }
        }
        func path(_ from: Spot, _ to: Spot, _ arch: Double) -> [CGPoint] {
            let b = offset(from, to)
            return (0...Self.samples).map { Self.arc(.zero, b, Double($0) / Double(Self.samples), arch: arch) }
        }
        // A trip on its own shows all of its journey. With several, the lines that matter most go in first, and any
        // that would hide another, or cross a lot of them, wait until you point at them.
        var chosen: [Edge.ID: (arch: Double, isMain: Bool)] = [:]
        /// The line there was between the same two places, if any.
        func before(_ leg: Leg) -> Edge? {
            previous.flatMap { $0.edges[.init($0.hosts[leg.from] ?? leg.from, $0.hosts[leg.to] ?? leg.to)] }
        }
        let showing = Set(legs.filter { before($0.value)?.isMain == true }.keys)
        func allowance(_ id: Edge.ID) -> Allowance { previous == nil ? .fresh : showing.contains(id) ? .showing : .new }
        if !single {
            // A leg between stops only counts if it goes somewhere else, or far enough to tell apart from the fan.
            var ends: [Spot: Int] = [:]
            for leg in legs.values { ends[leg.from, default: 0] += 1; ends[leg.to, default: 0] += 1 }
            let candidates = legs.filter { id, leg in
                leg.isOut || leg.from.gap(leg.to) * scale >= Self.longLeg * allowance(id).longLeg || ends[leg.from] == 1 || ends[leg.to] == 1
            }
            let ranked = candidates.sorted { a, b in
                (a.value.trips.count, a.value.photos, a.value.isOut ? 1 : 0, a.key.a.x, a.key.a.y, a.key.b.x) >
                    (b.value.trips.count, b.value.photos, b.value.isOut ? 1 : 0, b.key.a.x, b.key.a.y, b.key.b.x)
            }
            var shown: [Drawn] = []
            /// The best arch that stays clear of what's in, if any. One that only gets clear by going through another
            /// place would look like it went there, and by weaving across the others would be hard to follow, so those
            /// don't count.
            func fit(_ id: Edge.ID, _ leg: Leg, among others: [Drawn]) -> Drawn? {
                func weave(_ drawn: Drawn) -> Int { others.count { drawn.crosses($0) } }
                let origin = offset(order[0].key, leg.from), allowance = allowance(id)
                // One that's showing keeps its arch or goes.
                if showing.contains(id), let arch = before(leg)?.arch {
                    let drawn = Drawn(id, origin, path(leg.from, leg.to, arch), arch: arch)
                    return drawn.clashes(with: others, allowing: allowance) ? nil : drawn
                }
                var options: [(places: Int, crossed: Int, drawn: Drawn)] = []
                var usual = (places: 0, crossed: 0)
                for arch in Self.arches {
                    let points = path(leg.from, leg.to, arch), drawn = Drawn(id, origin, points, arch: arch)
                    let places = touching(leg.from, leg.to, points), clear = !drawn.clashes(with: others, allowing: allowance)
                    if arch == Self.arches[0] {
                        // Most go in as usual, and nothing else needs looking at.
                        if clear, places == 0 { return drawn }
                        usual = (places, weave(drawn))
                    }
                    if clear { options.append((places, weave(drawn), drawn)) }
                }
                return options.filter { $0.drawn.arch == Self.arches[0] || $0.places <= usual.places && $0.crossed <= usual.crossed + 1 }
                    .min { ($0.places, $0.crossed) < ($1.places, $1.crossed) }?.drawn
            }
            // What's showing goes in before anything that isn't.
            let inTurn = ranked.filter { showing.contains($0.key) } + ranked.filter { !showing.contains($0.key) }
            /// Whether there's still room, counting the ones it crosses.
            func room(_ drawn: Drawn) -> Bool { shown.count(where: { drawn.cuts($0) }) < allowance(drawn.id).crossings }
            for (id, leg) in inTurn {
                if let drawn = fit(id, leg, among: shown), previous == nil || room(drawn) { shown.append(drawn) }
            }
            // One that crosses several of them goes too, though it matters more than each.
            var left: Set<Edge.ID> = []
            while true {
                let crossing = shown.enumerated().map { i, line in (i, shown.count { $0.id != line.id && line.cuts($0) }) }
                    .filter { $0.1 >= allowance(shown[$0.0].id).crossings }.max { ($0.1, $0.0) < ($1.1, $1.0) }
                guard let crossing else { break }
                left.insert(shown.remove(at: crossing.0).id)
            }
            for (id, leg) in inTurn where !left.contains(id) && !shown.contains(where: { $0.id == id }) {
                if let drawn = fit(id, leg, among: shown), room(drawn) { shown.append(drawn) }
            }
            // Nothing floats. A line with no way home by the lines that show gets the one from home put in, if there's
            // room for it, or goes too.
            func joined(to start: Set<Spot>) -> Set<Spot> {
                var reached = start, more = true
                while more {
                    more = false
                    for line in shown {
                        let leg = legs[line.id]!
                        if reached.contains(leg.from) != reached.contains(leg.to) {
                            reached.formUnion([leg.from, leg.to])
                            more = true
                        }
                    }
                }
                return reached
            }
            while true {
                let home = joined(to: roots)
                guard let loose = shown.first(where: { !home.contains(legs[$0.id]!.from) }) else { break }
                let island = joined(to: [legs[loose.id]!.from])
                let link = ranked.lazy.filter { _, leg in
                    roots.contains(leg.from) && island.contains(leg.to) || roots.contains(leg.to) && island.contains(leg.from)
                }.compactMap { id, leg in fit(id, leg, among: shown) }
                    .first(where: room)
                if let link { shown.append(link) }
                else { shown.removeAll { island.contains(legs[$0.id]!.from) } }
            }
            for drawn in shown { chosen[drawn.id] = (drawn.arch, true) }
        }
        for (id, leg) in legs where chosen[id] == nil {
            if let arch = before(leg)?.arch {
                chosen[id] = (arch, single)
                continue
            }
            let arches = Self.arches.map { ($0, touching(leg.from, leg.to, path(leg.from, leg.to, $0))) }
            let clear = arches.first { $0.1 == 0 } ?? arches.min { $0.1 < $1.1 }!
            chosen[id] = (clear.0, single)
        }

        // Lines set off from every home at once, a little apart, and each goes on from where another got to.
        func lasting(_ leg: Leg) -> Double { 0.32 + 0.26 * min(1, leg.from.gap(leg.to) * scale / 500) }
        var arrives: [Spot: Double] = [:]
        for spot in roots { arrives[spot] = 0 }
        var started: [Edge.ID: (from: Spot, to: Spot, begins: Double, lasts: Double)] = [:]
        if single {
            // In the order you went.
            var time = 0.0
            for id in route {
                let leg = legs[id]!, lasts = lasting(leg)
                started[id] = (leg.from, leg.to, time, lasts)
                time += lasts
                arrives[leg.to] = min(arrives[leg.to] ?? .infinity, time)
            }
        } else {
            var waiting = legs.filter { chosen[$0.key]!.isMain }.sorted { ($0.value.from.gap($0.value.to), $0.key.a.x) < ($1.value.from.gap($1.value.to), $1.key.a.x) }
            let out = Double(max(1, waiting.count))
            while !waiting.isEmpty {
                // One whose other end has nothing drawn to it sets off from where you went first.
                let i = waiting.firstIndex { arrives[$0.value.from] != nil || arrives[$0.value.to] != nil } ?? 0
                let (id, leg) = waiting.remove(at: i)
                if arrives[leg.from] == nil, arrives[leg.to] == nil { arrives[leg.from] = 0 }
                let isForward = arrives[leg.from].map { from in arrives[leg.to].map { from <= $0 } ?? true } ?? false
                let (from, to) = isForward ? (leg.from, leg.to) : (leg.to, leg.from)
                let begins = arrives[from]! + (nodes[from]!.isHome ? 0.3 * Double(started.count) / out : 0), lasts = lasting(leg)
                started[id] = (from, to, begins, lasts)
                arrives[to] = min(arrives[to] ?? .infinity, begins + lasts)
            }
        }
        let hurry = min(1, Self.longest / max(0.01, started.values.map { $0.begins + $0.lasts }.max() ?? 0))
        for spot in spots { nodes[spot]!.arrives = (arrives[spot] ?? 0) * hurry }
        for (id, leg) in legs {
            let start = started[id]
            edges[id] = Edge(from: start?.from ?? leg.from, to: start?.to ?? leg.to, trips: leg.trips, isMain: chosen[id]!.isMain, arch: chosen[id]!.arch,
                             begins: (start?.begins ?? 0) * hurry, lasts: (start?.lasts ?? lasting(leg)) * hurry)
        }
    }

    /// How high a line can arch, the usual first.
    private static let arches = [0.2, 0.15, 0.25, 0.1, 0.3, 0.36]
    /// How many points along a line are looked at.
    private static let samples = 32
    /// How long a leg between stops has to be, in points, to be drawn when both ends have a line already.
    private static let longLeg = 90.0
    /// Lines from one home always meet there, so what's near an end they share isn't counted, in points.
    private static let sharedEnd = 30.0
    /// How much farther than usual places in one dot can get before they're two, and how much closer two dots can come
    /// before they're one, when that's how they are already.
    private static let stillJoined = 1.35, stillApart = 0.85

    /// How much closeness and crossing is put up with. What's showing is judged more kindly than what would be new, so
    /// a small change of zoom changes nothing.
    private struct Allowance {
        /// Closer than this, in points, two lines are together: with its usual arch, and with another.
        let close, turned: Double
        /// Together for more than this share of the shorter one, they run alongside.
        let share: Double
        /// Or for this far in points, while their far ends are nearer than that.
        let together, endsNear: Double
        /// How many others it can cross before it's left out.
        let crossings: Int
        /// How much of the usual length a leg between stops needs.
        let longLeg: Double

        /// With another arch it has to be well clear: bending a little differently doesn't make two lines of them.
        static let fresh = Allowance(close: 12, turned: 19, share: 0.5, together: 250, endsNear: 200, crossings: 3, longLeg: 1)
        static let showing = Allowance(close: 10, turned: 15, share: 0.58, together: 290, endsNear: 180, crossings: 3, longLeg: 0.8)
        /// Only where there's clearly room.
        static let new = Allowance(close: 19, turned: 19, share: 0.4, together: 210, endsNear: 250, crossings: 3, longLeg: 1.25)
    }
    /// How much of the longer one's length the shorter needs, to run alongside it.
    private static let alike = 0.55
    /// A line shorter than this isn't really seen, in points.
    private static let tooShort = 28.0

    private static func distance(_ point: CGPoint, to path: [CGPoint]) -> Double {
        var least = Double.infinity
        for (a, b) in zip(path, path.dropFirst()) {
            let x = b.x - a.x, y = b.y - a.y
            let t = min(1, max(0, ((point.x - a.x) * x + (point.y - a.y) * y) / max(1e-9, x * x + y * y)))
            least = min(least, hypot(a.x + x * t - point.x, a.y + y * t - point.y))
        }
        return least
    }

    /// A line as it'd be drawn, to see what it gets in the way of.
    private struct Drawn {
        let id: Edge.ID
        let arch: Double
        let path: [CGPoint]
        let box: CGRect
        let length: Double

        init(_ id: Edge.ID, _ origin: CGPoint, _ points: [CGPoint], arch: Double) {
            (self.id, self.arch) = (id, arch)
            path = points.map { CGPoint(x: $0.x + origin.x, y: $0.y + origin.y) }
            let xs = path.map(\.x), ys = path.map(\.y)
            box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            length = zip(path, path.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        }

        /// The ends it has in common with another.
        private func shared(_ other: Drawn) -> [CGPoint] {
            [path.first!, path.last!].filter { end in
                [other.path.first!, other.path.last!].contains { hypot($0.x - end.x, $0.y - end.y) < 2 }
            }
        }

        func clashes(with others: [Drawn], allowing allowance: Allowance) -> Bool {
            let reach = arch == TripNetwork.arches[0] ? allowance.close : allowance.turned
            guard length >= TripNetwork.tooShort else { return false }
            var crossed = 0
            for other in others where other.length >= TripNetwork.tooShort {
                guard box.insetBy(dx: -reach, dy: -reach).intersects(other.box) else { continue }
                if runs(alongside: other, within: reach, allowing: allowance) { return true }
                if cuts(other) { crossed += 1 }
            }
            return crossed >= allowance.crossings
        }

        /// Whether the two keep close together for much of the way, or for a long way with their ends still near. One
        /// that only lies along the start of a much longer one has its own end, and is easy to tell.
        private func runs(alongside other: Drawn, within reach: Double, allowing allowance: Allowance) -> Bool {
            let (short, long) = length < other.length ? (self, other) : (other, self)
            guard short.length > long.length * TripNetwork.alike else { return false }
            let ends = shared(other)
            func apart(_ point: CGPoint) -> Bool { !ends.contains { hypot($0.x - point.x, $0.y - point.y) < TripNetwork.sharedEnd } }
            var told = 0.0, together = 0.0
            for (a, b) in zip(short.path, short.path.dropFirst()) {
                let middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                guard apart(middle) else { continue }
                let length = hypot(b.x - a.x, b.y - a.y)
                told += length
                if TripNetwork.distance(middle, to: long.path) < reach { together += length }
            }
            // Mostly inside the shared stretch, it's only the start of the other.
            guard told >= short.length / 4 else { return false }
            if together > told * allowance.share { return true }
            // Two that set off side by side do so at any zoom. Closer in their ends come apart, and then there's room.
            return together > allowance.together && hypot(path.last!.x - other.path.last!.x, path.last!.y - other.path.last!.y) < allowance.endsNear
        }

        /// Whether it crosses one that has no place in common with it. Lines that share an end fan out from there, and
        /// crossing near it is no trouble to follow.
        func cuts(_ other: Drawn) -> Bool { shared(other).isEmpty && crosses(other) }

        func crosses(_ other: Drawn) -> Bool {
            guard length >= TripNetwork.tooShort, other.length >= TripNetwork.tooShort, box.intersects(other.box) else { return false }
            let ends = shared(other)
            for (a, b) in zip(path, path.dropFirst()) {
                for (c, d) in zip(other.path, other.path.dropFirst()) {
                    let r = CGPoint(x: b.x - a.x, y: b.y - a.y), q = CGPoint(x: d.x - c.x, y: d.y - c.y)
                    let turn = r.x * q.y - r.y * q.x
                    guard turn != 0 else { continue }
                    let t = ((c.x - a.x) * q.y - (c.y - a.y) * q.x) / turn, u = ((c.x - a.x) * r.y - (c.y - a.y) * r.x) / turn
                    guard t >= 0, t < 1, u >= 0, u < 1 else { continue }
                    let at = CGPoint(x: a.x + r.x * t, y: a.y + r.y * t)
                    if !ends.contains(where: { hypot($0.x - at.x, $0.y - at.y) < TripNetwork.sharedEnd }) { return true }
                }
            }
            return false
        }
    }

    /// A line that's about to grow from `from` to `to`, or draw back.
    struct Leg {
        let from, to: Spot
        /// The soonest it can start, and how long it takes, in seconds.
        let delay, lasts: Double
    }

    /// When each starts: growing, after the ones that get to where it starts; drawing back, after the ones that go on
    /// from where it ends. If that takes longer than all the lines should, everything's quicker by `hurry`.
    static func order(_ legs: [Leg], backwards: Bool) -> (starts: [Double], hurry: Double) {
        var starts = legs.map(\.delay)
        // Each pass settles another leg of the longest run. Never more than there are.
        for _ in legs.indices {
            var changed = false
            var done: [Spot: Double] = [:]
            for (i, leg) in legs.enumerated() {
                let spot = backwards ? leg.from : leg.to
                done[spot] = max(done[spot] ?? 0, starts[i] + leg.lasts)
            }
            for (i, leg) in legs.enumerated() {
                if let after = done[backwards ? leg.to : leg.from], after > starts[i] { (starts[i], changed) = (after, true) }
            }
            if !changed { break }
        }
        let end = zip(legs, starts).map { $0.lasts + $1 }.max() ?? 0
        let hurry = min(1, longest / max(0.01, end))
        return (starts.map { $0 * hurry }, hurry)
    }

    /// Where a line is, from 0 at one end to 1 at the other. They all arch north, like the way a plane goes, and a longer
    /// one goes higher, so two in the same direction stay apart.
    static func arc(_ a: CGPoint, _ b: CGPoint, _ t: Double, arch: Double) -> CGPoint {
        let top = bend(a, b, arch), back = 1 - t
        return CGPoint(x: back * back * a.x + 2 * back * t * top.x + t * t * b.x, y: back * back * a.y + 2 * back * t * top.y + t * t * b.y)
    }

    /// What pulls it off the straight way.
    static func bend(_ a: CGPoint, _ b: CGPoint, _ arch: Double) -> CGPoint {
        let side = b.x > a.x ? arch : -arch
        return CGPoint(x: (a.x + b.x) / 2 + (b.y - a.y) * side, y: (a.y + b.y) / 2 - (b.x - a.x) * side)
    }
}

/// Zoom in half steps, for what comes apart as you get closer. It takes going a bit past a step to change, so nothing
/// flickers at one.
struct ZoomStep: Equatable {
    private(set) var step: Int?
    /// Points per map unit.
    var scale: Double { exp2(Double(step ?? 0) / 2) }

    /// Whether it changed.
    mutating func update(_ scale: Double) -> Bool {
        guard scale > 0, scale.isFinite else { return false }
        let exact = log2(scale) * 2
        if let step, abs(exact - Double(step)) < 0.7 { return false }
        step = Int(exact.rounded())
        return true
    }
}

/// Adventures in one city, or in several too close together to tell apart.
struct CountGroup: Sendable, Equatable {
    let city: City.ID
    let point: MKMapPoint
    /// The most first.
    var cities: [OverviewMap.Count]
    var total: Int

    static func == (a: Self, b: Self) -> Bool { a.city == b.city && a.total == b.total && a.cities.map(\.city.id) == b.cities.map(\.city.id) }

    /// In points. Three sizes, unless the number needs more.
    static func radius(_ total: Int) -> Double { total > 999 ? 21 : total > 99 ? 17 : total > 20 ? 14 : 11 }

    /// A dominant city, or a cluster close enough to be one outing. Otherwise let the map separate them.
    static func destination(_ counts: [OverviewMap.Count]) -> City? {
        guard let first = counts.sorted(by: { ($0.entries, $1.city.id) > ($1.entries, $0.city.id) }).first else { return nil }
        let total = counts.reduce(0) { $0 + $1.entries }
        if first.entries * 3 >= total * 2 { return first.city }
        let center = MKMapPoint(first.city.mapCenter)
        return counts.allSatisfy { center.distance(to: MKMapPoint($0.city.mapCenter)) <= 200_000 } ? first.city : nil
    }

    /// None of these overlap.
    static func make(_ counts: [OverviewMap.Count], scale: Double) -> [CountGroup] {
        guard scale > 0, scale.isFinite else { return [] }
        var groups = counts.sorted { ($0.entries, $1.city.id) > ($1.entries, $0.city.id) }
            .map { CountGroup(city: $0.city.id, point: MKMapPoint($0.city.mapCenter), cities: [$0], total: $0.entries) }
        func gap(_ a: CountGroup, _ b: CountGroup) -> Double {
            hypot(remainder(a.point.x - b.point.x, MKMapSize.world.width), a.point.y - b.point.y) * scale - radius(a.total) - radius(b.total)
        }
        // The closest two first. A bigger sum can take more room, so look again each time.
        while true {
            var closest: (a: Int, b: Int, gap: Double)?
            for b in groups.indices.dropFirst() {
                for a in 0..<b {
                    let gap = gap(groups[a], groups[b])
                    if gap < 3, gap < closest?.gap ?? .infinity { closest = (a, b, gap) }
                }
            }
            guard let closest else { return groups }
            let joining = groups.remove(at: closest.b)
            groups[closest.a].cities = (groups[closest.a].cities + joining.cities).sorted { ($0.entries, $1.city.id) > ($1.entries, $0.city.id) }
            groups[closest.a].total += joining.total
        }
    }
}
#endif
