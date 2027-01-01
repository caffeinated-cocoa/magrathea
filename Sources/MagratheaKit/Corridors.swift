import Foundation

/// Photos mark points on a walk, not the whole walk. If you keep turning up at both ends of a stretch of
/// street or trail, you've almost certainly walked the part between them.
struct Corridors {
    /// Runs of segments that carry straight on through each junction.
    private(set) var chains: [[Int]] = []
    private let segments: StreetSegments
    private let included: [Bool]

    /// Only looks at some of the segments, if you say which.
    init(segments: StreetSegments, where included: [Bool]? = nil) throws {
        let included = included ?? [Bool](repeating: true, count: segments.count)
        self.segments = segments
        self.included = included
        // Two ends per segment: 2 * id at `a`, 2 * id + 1 at `b`.
        var ends: [Int: [Int]] = [:]
        for (id, segment) in segments.enumerated() where included[id] && segment.points.count > 1 && segment.a != segment.b {
            ends[segment.a, default: []].append(2 * id)
            ends[segment.b, default: []].append(2 * id + 1)
        }
        var partner = [Int](repeating: -1, count: segments.count * 2)
        for meeting in ends.values where meeting.count > 1 {
            try Task.checkCancellation()
            var pairs: [(score: Double, a: Int, b: Int)] = []
            // Which way each sets off. Worked out here: a table for every section of a very large city takes 30 MB.
            let headings = meeting.map { end in
                let points = segments[end / 2].points
                return end % 2 == 0 ? Self.heading(points) : Self.heading(points.reversed())
            }
            for (i, a) in meeting.enumerated() {
                for (j, b) in meeting.enumerated().dropFirst(i + 1) where a / 2 != b / 2 {
                    let u = headings[i], v = headings[j]
                    // 1 when the two leave the junction in opposite directions.
                    let straight = -(u * v).sum()
                    let same = segments[a / 2].name == segments[b / 2].name
                    // Follow a street around a bend, but only cross onto another name when nearly straight.
                    guard straight > (same ? 0.5 : 0.87) || (same && meeting.count == 2) else { continue }
                    pairs.append((straight + (same ? 1 : 0), a, b))
                }
            }
            for pair in pairs.sorted(by: { ($0.score, $1.a, $1.b) > ($1.score, $0.a, $0.b) })
            where partner[pair.a] < 0 && partner[pair.b] < 0 {
                partner[pair.a] = pair.b
                partner[pair.b] = pair.a
            }
        }
        var used = included.map { !$0 }
        func follow(from end: Int) -> [Int] {
            var chain: [Int] = [], end = end
            while end >= 0, !used[end / 2] {
                used[end / 2] = true
                chain.append(end / 2)
                end = partner[end ^ 1]
            }
            return chain
        }
        // Start at loose ends, then pick up closed loops.
        for end in partner.indices where partner[end] < 0 && !used[end / 2] { chains.append(follow(from: end)) }
        for id in segments.indices where !used[id] { chains.append(follow(from: 2 * id)) }
    }

    private static func heading(_ points: some Collection<SIMD2<Double>>) -> SIMD2<Double> {
        let origin = points[points.startIndex], scale = cos(origin[1] * .pi / 180)
        var result = SIMD2<Double>.zero
        for point in points.dropFirst() {
            result = SIMD2((point[0] - origin[0]) * scale, point[1] - origin[1]) * 111_195
            // Look past little wiggles at the junction.
            if (result * result).sum() > 225 { break }
        }
        let length = (result * result).sum().squareRoot()
        return length > 0 ? result / length : .zero
    }

    /// Inferred visits for quieter sections that lie between busier ones.
    func fill(_ visits: [StreetVisit], calendar: Calendar) throws -> [StreetVisit] {
        let known = byDay(visits, calendar: calendar)
        var result: [StreetVisit] = []
        for chain in chains where chain.count > 2 {
            try Task.checkCancellation()
            let places = chain.indices.filter { known[chain[$0]] != nil }
            guard let first = places.first, let last = places.last, last > first + 1 else { continue }
            var middle: [Double] = [], total = 0.0
            for id in chain {
                middle.append(total + segments[id].meters / 2)
                total += segments[id].meters
            }

            /// Days seen near the closest evidence on one side, and how far away that is.
            func evidence(from start: Int, step: Int) -> (gap: Double, days: [Int: StreetVisit])? {
                var i = start + step, nearest: Double?
                var days: [Int: StreetVisit] = [:]
                while chain.indices.contains(i) {
                    let distance = abs(middle[i] - middle[start])
                    if distance > (nearest.map { $0 + Self.neighborhood } ?? Self.farthest) { break }
                    if let here = known[chain[i]] {
                        nearest = nearest ?? distance
                        days.merge(here) { old, _ in old }
                    }
                    i += step
                }
                return nearest.map { ($0, days) }
            }
            for i in (first + 1)..<last {
                guard let before = evidence(from: i, step: -1), let after = evidence(from: i, step: 1) else { continue }
                // One visit at each end says little. A habit bridges a long gap.
                let quieter = before.days.count <= after.days.count ? before.days : after.days
                guard before.gap + after.gap <= min(Self.farthest, 100 + 75 * Double(quieter.count)) else { continue }
                for (day, visit) in quieter where known[chain[i]]?[day] == nil {
                    result.append(StreetVisit(segment: chain[i], date: visit.date, inferred: true, photoID: visit.photoID))
                }
            }
        }
        return result
    }

    private func byDay(_ visits: [StreetVisit], calendar: Calendar) -> [Int: [Int: StreetVisit]] {
        var known: [Int: [Int: StreetVisit]] = [:]
        var day: DateInterval?, number = 0
        for visit in visits.sorted(by: { $0.date < $1.date }) {
            if day.map({ visit.date >= $0.end }) ?? true {
                day = calendar.dateInterval(of: .day, for: visit.date)
                number += 1
            }
            known[visit.segment, default: [:]][number] = visit
        }
        return known
    }

    /// Unlike a street grid, a trail offers one natural way between two places. Being at both,
    /// even on different days, suggests walking the path between them on those days.
    func linkTrails(_ visits: [StreetVisit], calendar: Calendar) throws -> [StreetVisit] {
        let trail = zip(segments, included).map { $1 && Self.isTrail($0.name) }
        let known = byDay(visits, calendar: calendar)
        let anchors = known.keys.filter { trail[$0] }.sorted()
        guard anchors.count > 1 else { return [] }
        var adjacency: [Int: [Int]] = [:], places: [Int: SIMD2<Double>] = [:]
        for (id, segment) in segments.enumerated() where included[id] {
            guard let first = segment.points.first, let last = segment.points.last else { continue }
            adjacency[segment.a, default: []].append(id)
            adjacency[segment.b, default: []].append(id)
            places[segment.a] = first
            places[segment.b] = last
        }
        // Mapped paths often stop at each curb. Step across to the one on the other side.
        var crossings: [Int: [(node: Int, meters: Double)]] = [:]
        var trailEnds: [Int: Int] = [:]
        for id in segments.indices where trail[id] {
            trailEnds[segments[id].a, default: 0] += 1
            trailEnds[segments[id].b, default: 0] += 1
        }
        func cell(_ place: SIMD2<Double>) -> SIMD2<Int> { SIMD2(Int((place[0] * 2_000).rounded(.down)), Int((place[1] * 2_000).rounded(.down))) }
        var nearby: [SIMD2<Int>: [Int]] = [:]
        for node in trailEnds.keys.sorted() { nearby[cell(places[node]!), default: []].append(node) }
        for (node, count) in trailEnds where count == 1 {
            let center = cell(places[node]!)
            for dy in -1...1 {
                for dx in -1...1 {
                    for other in nearby[center &+ SIMD2(dx, dy)] ?? [] where other != node {
                        let distance = meters(node, other)
                        guard distance <= 40 else { continue }
                        crossings[node, default: []].append((other, distance))
                        crossings[other, default: []].append((node, distance))
                    }
                }
            }
        }
        func meters(_ a: Int, _ b: Int) -> Double {
            guard let p = places[a], let q = places[b] else { return .infinity }
            return hypot((p[0] - q[0]) * cos(p[1] * .pi / 180), p[1] - q[1]) * 111_195
        }

        var added: [Int: [Int: StreetVisit]] = [:]
        for anchor in anchors {
            try Task.checkCancellation()
            let start = segments[anchor]
            var queue = NodeQueue()
            var steps: [Int: (cost: Double, node: Int, segment: Int)] = [:]
            for node in [start.a, start.b] {
                steps[node] = (0, -1, -1)
                queue.push(NodeDistance(node: node, distance: 0))
            }
            var reached: Set<Int> = [anchor]
            while let next = queue.pop() {
                guard steps[next.node]?.cost == next.distance else { continue }
                for crossing in crossings[next.node] ?? [] {
                    let cost = next.distance + crossing.meters * 1.5
                    guard cost <= Self.longestLink, cost < steps[crossing.node]?.cost ?? .infinity else { continue }
                    steps[crossing.node] = (cost, next.node, -1)
                    queue.push(NodeDistance(node: crossing.node, distance: cost))
                }
                for id in adjacency[next.node] ?? [] {
                    if trail[id], let there = known[id], reached.insert(id).inserted {
                        var route: [Int] = [], length = 0.0, node = next.node
                        while let step = steps[node], step.node >= 0 {
                            if step.segment >= 0 { route.append(step.segment) }
                            length += step.segment >= 0 ? segments[step.segment].meters : meters(node, step.node)
                            node = step.node
                        }
                        // Skip roundabout routes, which say little about the way you went.
                        if !route.isEmpty, length <= meters(node, next.node) * 1.35 + 30 {
                            let days = known[anchor]!.merging(there) { old, _ in old }
                            for segment in route { added[segment, default: [:]].merge(days) { old, _ in old } }
                        }
                    }
                    // Stop at the nearest known place in each direction. It has links of its own.
                    if trail[id], known[id] != nil { continue }
                    let segment = segments[id]
                    let neighbor = segment.a == next.node ? segment.b : segment.a
                    // Trails may cross a street, but shouldn't follow one.
                    let cost = next.distance + segment.meters * (trail[id] ? 1 : 3)
                    guard cost <= Self.longestLink, cost < steps[neighbor]?.cost ?? .infinity else { continue }
                    steps[neighbor] = (cost, next.node, id)
                    queue.push(NodeDistance(node: neighbor, distance: cost))
                }
            }
        }
        return added.flatMap { segment, days in
            days.compactMap { day, visit in
                known[segment]?[day] == nil
                    ? StreetVisit(segment: segment, date: visit.date, inferred: true, photoID: visit.photoID) : nil
            }
        }
    }

    static func isTrail(_ name: String) -> Bool {
        name == "Steps" || ["path", "trail", "greenway", "promenade", "boardwalk", "walkway"].contains {
            name.lowercased().hasSuffix($0)
        }
    }

    private static let longestLink = 600.0
    private static let neighborhood = 160.0
    private static let farthest = 700.0
}
