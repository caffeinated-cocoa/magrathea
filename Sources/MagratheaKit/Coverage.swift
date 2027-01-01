import Foundation

public struct StreetProgress: Sendable {
    public private(set) var totalMeters = 0.0
    public private(set) var familiarMeters = 0.0
    private var total = 0.0, familiar = 0.0
    /// Streets with more to see nearby count for more.
    public var fraction: Double { total > 0 ? min(1, familiar / total) : 0 }
    /// Every street counts the same.
    public var streets: Double { totalMeters > 0 ? min(1, familiarMeters / totalMeters) : 0 }

    fileprivate mutating func add(_ street: StreetSection, familiar known: Bool) {
        totalMeters += street.meters
        total += street.weight
        guard known else { return }
        familiarMeters += street.meters
        familiar += street.weight
    }
}

/// Familiarity is proximity, weighted by length and by how much there is to see. Only WalkMatcher can record actual visits.
public struct Coverage: Sendable {
    public private(set) var city = StreetProgress()
    public private(set) var districts: [String: StreetProgress] = [:]

    public init(segments: [StreetSegment], nearby: Familiarity, since: Date?) {
        self.init(segments: StreetSegments(segments), nearby: nearby, since: since)
    }

    public init(segments: StreetSegments, nearby: Familiarity, since: Date?) {
        precondition(segments.count == nearby.latest.count)
        let start = (since ?? .distantPast).timeIntervalSinceReferenceDate
        for (id, edge) in segments.enumerated() {
            let familiar = nearby.latest[id] >= start
            if !edge.outside { city.add(edge, familiar: familiar) }
            districts[edge.district, default: StreetProgress()].add(edge, familiar: familiar)
        }
    }
}

/// For each short street section, find the newest visit within 200 m of its
/// midpoint. Compute once per city so scrubbing only needs date comparisons.
public struct Familiarity: Sendable {
    // Real visit dates are finite. NaN keeps an unset entry in the same eight bytes as a date.
    fileprivate let latest: [Double]
    private struct Cell: Hashable { let x, y: Int }
    private typealias Point = SIMD2<Double>

    public init(segments: [StreetSegment], visits: [StreetVisit]) throws {
        try self.init(segments: StreetSegments(segments), visits: visits)
    }

    public init(segments: StreetSegments, visits: [StreetVisit]) throws {
        var dates = [Double](repeating: .nan, count: segments.count)
        guard !visits.isEmpty, let origin = segments.first?.points.first else {
            latest = dates
            return
        }
        let radius = 200.0
        let scale = Point(cos(origin[1] * .pi / 180), 1) * (111_195 / radius)
        func project(_ pair: SIMD2<Double>) -> Point {
            var dx = pair[0] - origin[0]
            if dx > 180 { dx -= 360 }
            if dx < -180 { dx += 360 }
            return Point(dx, pair[1] - origin[1]) * scale
        }
        func reach(_ a: Point, _ b: Point, _ each: (Cell) -> Void) {
            for x in Int(floor(min(a.x, b.x) - 1))...Int(floor(max(a.x, b.x) + 1)) {
                for y in Int(floor(min(a.y, b.y) - 1))...Int(floor(max(a.y, b.y) + 1)) { each(Cell(x: x, y: y)) }
            }
        }
        // Only squares within reach of somewhere you've been matter.
        var wanted = Set<Cell>()
        for id in Set(visits.map(\.segment)) {
            let points = segments[id].points.map(project)
            for (a, b) in zip(points, points.dropFirst()) { reach(a, b) { wanted.insert($0) } }
        }
        // The city pack splits long roads at intervals of at most 100 m.
        // Index candidate midpoints in radius-sized cells, in local units.
        var cells: [Cell: [(Int, Point)]] = [:]
        for (id, edge) in segments.enumerated() {
            guard let first = edge.points.first, let last = edge.points.last else { continue }
            let point = (project(first) + project(last)) * 0.5
            let cell = Cell(x: Int(floor(point.x)), y: Int(floor(point.y)))
            if wanted.contains(cell) { cells[cell, default: []].append((id, point)) }
        }
        var seen = Set<Int>()
        for visit in visits.sorted(by: { $0.date > $1.date }) where seen.insert(visit.segment).inserted {
            try Task.checkCancellation()
            let edge = segments[visit.segment]
            let date = visit.date.timeIntervalSinceReferenceDate
            if dates[visit.segment].isNaN { dates[visit.segment] = date }
            guard let first = edge.points.first else { continue }
            var a = project(first)
            for pair in edge.points.dropFirst() {
                let b = project(pair)
                let v = b - a
                let length2 = (v * v).sum()
                reach(a, b) { cell in
                    guard let index = cells.index(forKey: cell) else { return }
                    // A section has its date once and for all, so it needn't be looked at again. The busiest streets
                    // are walked thousands of times.
                    cells.values[index].removeAll { id, point in
                        let delta = point - a
                        let t = length2 > 0 ? min(1, max(0, (delta * v).sum() / length2)) : 0
                        let d = delta - t * v
                        guard dates[id].isNaN else { return true }
                        if (d * d).sum() <= 1 { dates[id] = date }
                        return !dates[id].isNaN
                    }
                }
                a = b
            }
        }
        latest = dates
    }
}
