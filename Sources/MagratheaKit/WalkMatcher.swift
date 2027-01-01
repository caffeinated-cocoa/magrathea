import Foundation

public struct WalkMatcher: Sendable {
    private let segments: StreetSegments

    public init(segments: [StreetSegment]) {
        self.init(segments: StreetSegments(segments))
    }

    public init(segments: StreetSegments) {
        self.segments = segments
    }

    /// Everything the photos suggest: the streets they were taken on, the walks between a day's photos,
    /// and the stretches of trail that repeated visits imply.
    public func history(for photos: [Photo], calendar: Calendar) throws -> WalkHistory {
        guard !photos.isEmpty, !segments.isEmpty else { return WalkHistory(visits: [], photos: [:]) }
        // Most of a big region is nowhere near a photo, so leave it out.
        var vicinity = Vicinity(around: segments)
        for photo in photos { vicinity.include(latitude: photo.latitude, longitude: photo.longitude, meters: 1_000) }
        let close = segments.map(vicinity.contains)
        var index = try StreetIndex(segments: segments, where: close)
        let observations = try observe(photos, in: index, calendar: calendar)
        let direct = try visits(from: observations, in: index)
        var onStreet: [Int: [Photo]] = [:]
        for observation in observations {
            if let match = observation.match { onStreet[match.segment, default: []].append(observation.photo) }
        }

        // Each photo you could have walked to from the one before it.
        var legs: [(from: Observation, to: Observation, limit: Double)] = [], previous: Observation?
        for observation in observations {
            guard !observation.inVehicle, let match = observation.match else { continue }
            defer { previous = observation }
            guard let previous, previous.day == observation.day, let from = previous.match, from.segment != match.segment else { continue }
            let elapsed = observation.photo.date.timeIntervalSince(previous.photo.date)
            let separation = from.point.distance(to: match.point)
            // Slower than a jog. After a long gap you could have gone anywhere, so stay closer.
            guard separation <= elapsed * 2.4 + 40, separation <= (elapsed < 2 * 3600 ? 3_000 : 1_200) else { continue }
            legs.append((previous, observation, separation * 1.7 + 150))
        }
        // No route is longer than its limit at the easiest pace, so none strays farther than half of that from the middle.
        for leg in legs {
            vicinity.include(latitude: (leg.from.photo.latitude + leg.to.photo.latitude) / 2, longitude: (leg.from.photo.longitude + leg.to.photo.longitude) / 2,
                             meters: leg.limit / Self.easiest / 2 + 60)
        }
        let reachable = segments.map(vicinity.contains)
        try index.add(segments, where: zip(close, reachable).map { !$0 && $1 })

        // People repeat themselves, so routes lean toward streets with photos and toward trails.
        let days = Dictionary(grouping: direct, by: \.segment).mapValues(\.count)
        var router = Router(index: index, ease: segments.indices.map {
            guard reachable[$0] else { return 1 }
            let habit = 1 - 0.3 * min(1, Double(days[$0] ?? 0) / 5)
            return habit * (Corridors.isTrail(segments[$0].name) ? 0.9 : 1)
        })
        var walked: [VisitKey: StreetVisit] = [:]
        for leg in legs {
            try Task.checkCancellation()
            guard let from = leg.from.match, let to = leg.to.match else { continue }
            for segment in router.route(from: from, to: to, limit: leg.limit) {
                let key = VisitKey(segment: segment, day: leg.to.day)
                if walked[key] == nil {
                    walked[key] = StreetVisit(segment: segment, date: leg.from.photo.date, inferred: true, photoID: leg.from.photo.id)
                }
            }
        }

        let corridors = try Corridors(segments: segments, where: reachable)
        let trails = try corridors.linkTrails(direct, calendar: calendar)
        let filled = try corridors.fill(direct + trails, calendar: calendar)
        var visits: [VisitKey: StreetVisit] = [:]
        var day: DateInterval?
        // Direct evidence first, so it wins.
        for visit in direct + (Array(walked.values) + trails + filled).sorted(by: { ($0.date, $0.segment) < ($1.date, $1.segment) }) {
            if !(day.map { $0.start <= visit.date && visit.date < $0.end } ?? false) {
                day = calendar.dateInterval(of: .day, for: visit.date)
            }
            guard let day else { continue }
            let key = VisitKey(segment: visit.segment, day: day.start)
            if visits[key] == nil { visits[key] = visit }
        }
        return WalkHistory(visits: visits.values.sorted { ($0.date, $0.segment) < ($1.date, $1.segment) }, photos: onStreet)
    }

    /// The least a meter can cost a route, which is on a trail you know well.
    private static let easiest = 0.7 * 0.9

    public func visits(for photos: [Photo], calendar: Calendar) throws -> [StreetVisit] {
        try Task.checkCancellation()
        guard !photos.isEmpty, !segments.isEmpty else { return [] }
        let index = try StreetIndex(segments: segments)
        return try visits(from: observe(photos, in: index, calendar: calendar), in: index)
    }

    private func observe(_ photos: [Photo], in index: StreetIndex, calendar: Calendar) throws -> [Observation] {
        guard !index.roads.isEmpty else { return [] }
        let ordered = photos.filter {
            $0.date.timeIntervalSinceReferenceDate.isFinite
                && Projection.isValid(latitude: $0.latitude, longitude: $0.longitude)
        }.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            if $0.id != $1.id { return $0.id < $1.id }
            if $0.latitude != $1.latitude { return $0.latitude < $1.latitude }
            return $0.longitude < $1.longitude
        }

        var day: DateInterval?
        var observations: [Observation] = []
        observations.reserveCapacity(ordered.count)
        for photo in ordered {
            try Task.checkCancellation()
            if day.map({ photo.date >= $0.end }) ?? true {
                day = calendar.dateInterval(of: .day, for: photo.date)
            }
            guard let day else { continue }
            let point = index.projection.point(latitude: photo.latitude, longitude: photo.longitude)
            observations.append(Observation(photo: photo, day: day.start, point: point, match: index.match(point)))
        }

        if observations.count >= 3 {
            var previousLeg: Double?
            for i in 1..<observations.count {
                try Task.checkCancellation()
                let leg = fastLeg(from: observations[i - 1], to: observations[i])
                // Two fast legs that make progress distinguish a drive from one GPS jump.
                if let previousLeg, let leg,
                   observations[i - 2].point.distance(to: observations[i].point) >= max(65, (previousLeg + leg) * 0.5) {
                    observations[i - 2].inVehicle = true
                    observations[i - 1].inVehicle = true
                    observations[i].inVehicle = true
                }
                previousLeg = leg
            }
        }

        return observations
    }

    private func visits(from observations: [Observation], in index: StreetIndex) throws -> [StreetVisit] {
        var visits: [VisitKey: StreetVisit] = [:]
        for (i, observation) in observations.enumerated() {
            try Task.checkCancellation()
            guard !observation.inVehicle, let match = observation.match else { continue }
            let key = VisitKey(segment: match.segment, day: observation.day)
            if visits[key]?.inferred != false {
                visits[key] = StreetVisit(segment: match.segment, date: observation.photo.date,
                                          inferred: false, photoID: observation.photo.id)
            }
            guard i > 0, !observations[i - 1].inVehicle else { continue }
            let previous = observations[i - 1]
            let elapsed = observation.photo.date.timeIntervalSince(previous.photo.date)
            guard observation.day == previous.day, elapsed > 0, elapsed <= 20 * 60,
                  let start = previous.match, start.error <= 20, match.error <= 20,
                  fastLeg(from: previous, to: observation) == nil else { continue }
            let separation = start.point.distance(to: match.point)
            // The minimum is based on progress, so a long pause can't justify a detour.
            let limit = min(1_500, elapsed * 2.2 + 12, separation * 1.4 + 35)
            guard separation + 15 >= elapsed * 0.35, separation <= limit else { continue }

            let inferred: [Int]
            let evidence: Photo
            if start.segment == match.segment {
                guard elapsed <= 120, separation >= 18,
                      let continuation = index.continuation(from: start, to: match) else { continue }
                inferred = [continuation]
                evidence = observation.photo
            } else {
                inferred = try index.route(from: start, to: match, limit: limit)
                evidence = previous.photo
            }
            for segment in inferred {
                let key = VisitKey(segment: segment, day: observation.day)
                if visits[key] == nil {
                    visits[key] = StreetVisit(segment: segment, date: evidence.date, inferred: true, photoID: evidence.id)
                }
            }
        }
        try Task.checkCancellation()
        return visits.values.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.segment < $1.segment
        }
    }

    private struct VisitKey: Hashable {
        let segment: Int
        let day: Date
    }

    private struct Observation {
        let photo: Photo
        let day: Date
        let point: Point
        let match: Match?
        var inVehicle = false
    }

    private func fastLeg(from start: Observation, to end: Observation) -> Double? {
        let elapsed = end.photo.date.timeIntervalSince(start.photo.date)
        guard start.day == end.day, elapsed > 0, elapsed <= 120 else { return nil }
        let distance = start.point.distance(to: end.point)
        guard distance >= max(30, elapsed * 6 + 12), distance <= elapsed * 55 + 25 else { return nil }
        return distance
    }
}

private struct Point {
    let x: Double
    let y: Double

    func distance(to other: Point) -> Double {
        hypot(other.x - x, other.y - y)
    }
}

/// A local metric grid centered on the street network. Wrapping longitude keeps
/// nearby coordinates on either side of the antimeridian in the same grid.
private struct Projection {
    private static let metersPerDegree = 111_195.08
    let latitude: Double
    let longitude: Double
    let longitudeScale: Double

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
        longitudeScale = Self.metersPerDegree * cos(latitude * .pi / 180)
    }

    static func isValid(latitude: Double, longitude: Double) -> Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    func point(latitude: Double, longitude: Double) -> Point {
        var offset = longitude - self.longitude
        if offset > 180 { offset -= 360 }
        if offset < -180 { offset += 360 }
        return Point(x: offset * longitudeScale, y: (latitude - self.latitude) * Self.metersPerDegree)
    }
}

/// Which parts of a street network are worth looking at, in squares of about a kilometer.
private struct Vicinity {
    private static let tall = 0.01
    private let origin: SIMD2<Double>, wide: Double
    private var squares: Set<SIMD2<Int32>> = []

    init(around segments: StreetSegments) {
        origin = segments.first { !$0.points.isEmpty }?.points[0] ?? .zero
        wide = Self.tall / max(0.05, cos(origin[1] * .pi / 180))
    }

    private func square(latitude: Double, longitude: Double) -> SIMD2<Int32> {
        let x = remainder(longitude - origin[0], 360), y = latitude - origin[1]
        guard x.isFinite, y.isFinite, abs(y) <= 180 else { return .init(.max, .max) }
        return .init(Int32((x / wide).rounded(.down)), Int32((y / Self.tall).rounded(.down)))
    }

    mutating func include(latitude: Double, longitude: Double, meters: Double) {
        let middle = square(latitude: latitude, longitude: longitude)
        guard middle.x != .max else { return }
        // Squares get narrower away from the equator, so leave a little room.
        let reach = Int32((meters * 1.05 / (Self.tall * 111_195)).rounded(.up))
        for x in -reach...reach { for y in -reach...reach { squares.insert(middle &+ SIMD2(x, y)) } }
    }

    func contains(_ segment: StreetSection) -> Bool {
        func holds(_ point: SIMD2<Double>?) -> Bool {
            guard let point else { return false }
            return squares.contains(square(latitude: point[1], longitude: point[0]))
        }
        return holds(segment.points.first) || holds(segment.points.last)
    }
}

private struct Match {
    let segment: Int
    let point: Point
    let offset: Double
    let error: Double
}

private struct StreetIndex {
    private static let radius = 30.0
    private static let cellSize = 50.0
    // The network importer supplies these labels when a way has no name.
    private static let unnamedRoads: Set<String> = ["", "Road", "Path", "Steps"]

    private struct Cell: Hashable {
        let x: Int
        let y: Int

        init(x: Int, y: Int) {
            self.x = x
            self.y = y
        }

        init(containing point: Point) {
            self.init(x: Int(floor(point.x / StreetIndex.cellSize)), y: Int(floor(point.y / StreetIndex.cellSize)))
        }
    }

    struct Road {
        let a: Int
        let b: Int
        let name: String
        let length: Double
        let geometryLength: Double
        let points: [Point]
    }

    let projection: Projection
    private(set) var roads: [Int: Road] = [:]
    private var cells: [Cell: [Int]] = [:]
    private var adjacency: [Int: [Int]] = [:]

    init(segments: StreetSegments, where included: [Bool]? = nil) throws {
        var origin: SIMD2<Double>?
        for segment in segments {
            try Task.checkCancellation()
            if let first = segment.points.first, Self.validCoordinate(first) {
                origin = first
                break
            }
        }
        projection = Projection(latitude: origin?[1] ?? 0, longitude: origin?[0] ?? 0)
        roads.reserveCapacity(included.map { $0.count { $0 } } ?? segments.count)
        try add(segments, where: included)
    }

    mutating func add(_ segments: StreetSegments, where included: [Bool]?) throws {
        for (id, segment) in segments.enumerated() where included?[id] ?? true {
            try Task.checkCancellation()
            guard segment.points.count >= 2, segment.points.allSatisfy(Self.validCoordinate) else { continue }
            let points = segment.points.map { projection.point(latitude: $0[1], longitude: $0[0]) }
            var minX = points[0].x
            var maxX = minX
            var minY = points[0].y
            var maxY = minY
            var geometryLength = 0.0
            for i in 1..<points.count {
                let point = points[i]
                geometryLength += points[i - 1].distance(to: point)
                minX = min(minX, point.x)
                maxX = max(maxX, point.x)
                minY = min(minY, point.y)
                maxY = max(maxY, point.y)
            }
            // The input is split into short segments; reject broken geometry before filling the grid.
            guard geometryLength > 0, geometryLength <= 500 else { continue }
            let length = segment.meters.isFinite && segment.meters > 0 ? segment.meters : geometryLength
            roads[id] = Road(a: segment.a, b: segment.b, name: segment.name, length: length,
                             geometryLength: geometryLength, points: points)
            adjacency[segment.a, default: []].append(id)
            if segment.a != segment.b { adjacency[segment.b, default: []].append(id) }

            let low = Cell(containing: Point(x: minX - Self.radius, y: minY - Self.radius))
            let high = Cell(containing: Point(x: maxX + Self.radius, y: maxY + Self.radius))
            for y in low.y...high.y {
                for x in low.x...high.x {
                    cells[Cell(x: x, y: y), default: []].append(id)
                }
            }
        }
    }

    private static func validCoordinate(_ coordinate: SIMD2<Double>) -> Bool {
        Projection.isValid(latitude: coordinate[1], longitude: coordinate[0])
    }

    func match(_ point: Point) -> Match? {
        guard let candidates = cells[Cell(containing: point)] else { return nil }
        var nearest: Match?
        var bestSquared = Self.radius * Self.radius
        for id in candidates {
            guard let road = roads[id] else { continue }
            var traveled = 0.0
            for i in 1..<road.points.count {
                let start = road.points[i - 1]
                let end = road.points[i]
                let dx = end.x - start.x
                let dy = end.y - start.y
                let squared = dx * dx + dy * dy
                guard squared > 0 else { continue }
                let length = sqrt(squared)
                let fraction = max(0, min(1, ((point.x - start.x) * dx + (point.y - start.y) * dy) / squared))
                let snapped = Point(x: start.x + dx * fraction, y: start.y + dy * fraction)
                let errorX = point.x - snapped.x
                let errorY = point.y - snapped.y
                let errorSquared = errorX * errorX + errorY * errorY
                // The grid lists segments in input order, which breaks exact ties.
                if errorSquared < bestSquared || (nearest == nil && errorSquared == bestSquared) {
                    bestSquared = errorSquared
                    let progress = min(1, (traveled + length * fraction) / road.geometryLength)
                    nearest = Match(segment: id, point: snapped, offset: progress * road.length,
                                    error: sqrt(errorSquared))
                }
                traveled += length
            }
        }
        return nearest
    }

    /// Two good fixes heading toward an unbranched join can support one short continuation.
    func continuation(from start: Match, to end: Match) -> Int? {
        guard start.error <= 12, end.error <= 12, abs(end.offset - start.offset) >= 20,
              let road = roads[start.segment], road.a != road.b, road.length <= 70,
              !Self.unnamedRoads.contains(road.name) else { return nil }
        let forward = end.offset > start.offset
        let node = forward ? road.b : road.a
        let remaining = forward ? road.length - end.offset : end.offset
        guard remaining <= 12, let edges = adjacency[node], edges.count == 2,
              let nextID = edges.first(where: { $0 != start.segment }), let next = roads[nextID],
              next.a != next.b, next.name == road.name, next.length <= 60 else { return nil }
        let junction = forward ? road.points[road.points.count - 1] : road.points[0]
        let enterAtA = next.a == node
        let entry = enterAtA ? next.points[0] : next.points[next.points.count - 1]
        let exit = enterAtA ? next.points[next.points.count - 1] : next.points[0]
        // Compare the direction of the two fixes to both the start and span of the continuation.
        let outgoing = enterAtA
            ? next.points.first(where: { $0.distance(to: entry) >= 2 })
            : next.points.reversed().first(where: { $0.distance(to: entry) >= 2 })
        guard junction.distance(to: entry) <= 2, let outgoing else { return nil }

        func continues(toward point: Point) -> Bool {
            let dot = (end.point.x - start.point.x) * (point.x - entry.x)
                + (end.point.y - start.point.y) * (point.y - entry.y)
            let scale = end.point.distance(to: start.point) * point.distance(to: entry)
            return scale > 0 && dot >= 0.866 * scale  // Within 30°.
        }
        guard continues(toward: outgoing), continues(toward: exit) else { return nil }
        return nextID
    }

    private struct Step {
        let distance: Double
        let previous: (node: Int, segment: Int)?
    }

    func route(from start: Match, to end: Match, limit: Double) throws -> [Int] {
        try path(from: start, to: end, limit: limit)?.edges.map(\.segment) ?? []
    }

    /// Backwards from the destination. An empty path can be a shared junction.
    func path(from start: Match, to end: Match, limit: Double) throws -> (junction: Int, edges: [(segment: Int, to: Int)])? {
        guard let source = roads[start.segment], let target = roads[end.segment] else { return nil }
        var queue = NodeQueue()
        var steps: [Int: Step] = [:]
        for (node, distance) in [(source.a, start.offset), (source.b, source.length - start.offset)] {
            guard distance <= limit, distance < (steps[node]?.distance ?? .infinity) else { continue }
            steps[node] = Step(distance: distance, previous: nil)
            queue.push(NodeDistance(node: node, distance: distance))
        }

        var destination: Int?
        var best = limit
        var settled = 0
        while let next = queue.pop() {
            try Task.checkCancellation()
            if next.distance > best { break }
            guard steps[next.node]?.distance == next.distance else { continue }
            // Extremely dense or malformed networks must not hold up the whole library.
            settled += 1
            if settled > 4_096 { return nil }

            var remaining = Double.infinity
            if next.node == target.a { remaining = end.offset }
            if next.node == target.b { remaining = min(remaining, target.length - end.offset) }
            let total = next.distance + remaining
            if total < best || (total == best && destination == nil) {
                best = total
                destination = next.node
            }

            // Partial distances on the source and target segments are accounted for above.
            for id in adjacency[next.node] ?? [] where id != start.segment && id != end.segment {
                guard let road = roads[id] else { continue }
                let neighbor = road.a == next.node ? road.b : road.a
                let distance = next.distance + road.length
                guard distance <= best, distance < (steps[neighbor]?.distance ?? .infinity) else { continue }
                steps[neighbor] = Step(distance: distance, previous: (next.node, id))
                queue.push(NodeDistance(node: neighbor, distance: distance))
            }
        }

        var route: [(Int, Int)] = []
        while let node = destination, let previous = steps[node]?.previous {
            route.append((previous.segment, node))
            destination = previous.node
        }
        guard let destination else { return nil }
        return (destination, route)
    }
}

public struct AdventureLeg: Sendable {
    public let ride: Bool
    /// Longitude, latitude, including the actual photo at each end.
    public let points: [SIMD2<Double>]
    /// A short walk across a gap with a plausible way along mapped streets.
    let inferredWalk: Bool

    init(ride: Bool, points: [SIMD2<Double>], inferredWalk: Bool = false) {
        self.ride = ride
        self.points = points
        self.inferredWalk = inferredWalk
    }
}

extension Adventure {
    /// An unmatched walk this long, in meters, would cut straight across blocks.
    private static let farWalk = 400.0

    /// Pack node numbers are local. Try each network independently, in preference order.
    public func route(in packs: [[StreetSegment]] = []) throws -> [AdventureLeg] {
        try Task.checkCancellation()
        var pending = Set<Int>(), rides = Set<Int>(), far = Set<Int>()
        /// Ways along the streets for long walks no map could follow, and the ones with streets at both ends.
        var likely: [Int: [SIMD2<Double>]] = [:], mapped = Set<Int>()
        var legs: [AdventureLeg] = []
        for (a, b) in zip(photos, photos.dropFirst()) {
            let meters = a.separation(from: b)
            let seconds = b.date.timeIntervalSince(a.date)
            // Use the last departure and first arrival shot, excluding time photographed at
            // either stop. A long silence is weak evidence for walking the entire distance.
            // Nobody rides a block or two. That's a location that hasn't caught up.
            let ride = meters >= 400 && meters > seconds * 2.4 + 40 || meters > (seconds >= 3600 ? 1500 : 3000)
            if ride { if meters <= 30_000 { rides.insert(legs.count) } } else if meters >= 30 {
                pending.insert(legs.count)
                if meters >= Self.farWalk { far.insert(legs.count) }
            }
            legs.append(AdventureLeg(ride: ride, points: [.init(a.longitude, a.latitude), .init(b.longitude, b.latitude)]))
        }
        for pack in packs where !(pending.isEmpty && rides.isEmpty) && !pack.isEmpty {
            try Task.checkCancellation()
            let sections = StreetSegments(pack)
            var vicinity = Vicinity(around: sections)
            for i in pending {
                let a = photos[i], b = photos[i + 1]
                vicinity.include(latitude: (a.latitude + b.latitude) / 2,
                                 longitude: a.longitude + remainder(b.longitude - a.longitude, 360) / 2,
                                 meters: a.separation(from: b) + 200)
            }
            for i in rides.union(far.intersection(pending)) {
                // Along the way there, and wide enough to go around something.
                let a = photos[i], b = photos[i + 1], meters = a.separation(from: b)
                let wide = max(1_000, meters * 0.22), steps = Int((meters / wide).rounded(.up))
                for step in 0...steps {
                    let t = Double(step) / Double(steps)
                    vicinity.include(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                     longitude: a.longitude + remainder(b.longitude - a.longitude, 360) * t, meters: wide)
                }
            }
            let index = try StreetIndex(segments: sections, where: sections.map(vicinity.contains))
            for i in pending {
                try Task.checkCancellation()
                let ends = legs[i].points
                guard let walk = try index.walk(ends[0], ends[1], pack: pack) else { continue }
                legs[i] = AdventureLeg(ride: false, points: [ends[0]] + walk + [ends[1]])
                pending.remove(i)
            }
            for i in far.intersection(pending) where likely[i] == nil {
                let ends = legs[i].points
                // A guess at a walk has to be fairly direct to be worth drawing.
                if let way = try index.ride(ends[0], ends[1], pack: pack, around: 1.35) { likely[i] = way }
                else if index.hasStreets(near: ends[0]), index.hasStreets(near: ends[1]) { mapped.insert(i) }
            }
            for i in rides {
                let ends = legs[i].points
                guard let ride = try index.ride(ends[0], ends[1], pack: pack) else { continue }
                legs[i] = AdventureLeg(ride: true, points: [ends[0]] + ride + [ends[1]])
                rides.remove(i)
            }
        }
        // Nobody knows which way these went, so they're dashed.
        for i in far.intersection(pending) where likely[i] != nil || mapped.contains(i) {
            let ends = legs[i].points
            let inferred = likely[i] != nil && photos[i].separation(from: photos[i + 1]) <= 650
            legs[i] = AdventureLeg(ride: true, points: [ends[0]] + (likely[i] ?? []) + [ends[1]], inferredWalk: inferred)
        }
        return legs
    }
}

private extension StreetIndex {
    /// A likely way by car, bus or bike: mostly along streets that go on for a while, without many turns. Nil if the map
    /// has no reasonable one, as across water, or by train.
    func ride(_ a: SIMD2<Double>, _ b: SIMD2<Double>, pack: [StreetSegment], around: Double = 1.8) throws -> [SIMD2<Double>]? {
        let start = projection.point(latitude: a.y, longitude: a.x), end = projection.point(latitude: b.y, longitude: b.x)
        let direct = start.distance(to: end)
        var lengths: [String: Double] = [:]
        for road in roads.values { lengths[road.name, default: 0] += road.length }
        /// How much a meter there counts. The map doesn't say what kind of street each is, but the main ones are long.
        let main = 0.6
        let ease = lengths.mapValues { $0 > 8_000 ? main : $0 > 4_000 ? 0.72 : $0 > 2_000 ? 0.88 : 1.1 }
            .merging(["": 3, "Path": 3, "Road": 1.5, "Steps": 9]) { $1 }
        func cost(_ road: Road) -> Double {
            if road.name.contains("Trail") || road.name.contains("Bike") || road.name.contains("Promenade") { return 3 * road.length }
            return ease[road.name, default: 1.1] * road.length
        }
        var places: [Int: Point] = [:], near: (from: (node: Int, meters: Double), to: (node: Int, meters: Double)) = ((-1, 400), (-1, 400))
        for road in roads.values where !["Path", "Steps"].contains(road.name) {
            for (node, point) in [(road.a, road.points[0]), (road.b, road.points[road.points.count - 1])] where places[node] == nil {
                places[node] = point
                let from = point.distance(to: start), to = point.distance(to: end)
                if from < near.from.meters || from == near.from.meters && node < near.from.node { near.from = (node, from) }
                if to < near.to.meters || to == near.to.meters && node < near.to.node { near.to = (node, to) }
            }
        }
        let first = near.from.node, last = near.to.node
        guard first != -1, last != -1, first != last else { return nil }
        var costs = [first: 0.0], from: [Int: (node: Int, segment: Int)] = [:]
        var queue = NodeQueue()
        queue.push(NodeDistance(node: first, distance: 0))
        var settled = Set<Int>()
        while let next = queue.pop(), next.node != last {
            try Task.checkCancellation()
            guard settled.insert(next.node).inserted, settled.count < 60_000, let here = costs[next.node] else { continue }
            let street = from[next.node].flatMap { roads[$0.segment]?.name }
            for id in adjacency[next.node] ?? [] {
                guard let road = roads[id] else { continue }
                let node = road.a == next.node ? road.b : road.a
                let total = here + cost(road) + (street == nil || street == road.name ? 0 : 60)
                guard !settled.contains(node), total < costs[node] ?? .infinity else { continue }
                costs[node] = total
                from[node] = (next.node, id)
                let place = road.a == node ? road.points[0] : road.points[road.points.count - 1]
                queue.push(NodeDistance(node: node, distance: total + place.distance(to: end) * main))
            }
        }
        var pieces: [[SIMD2<Double>]] = [], node = last, length = 0.0
        while node != first {
            guard let step = from[node] else { return nil }
            let street = pack[step.segment]
            length += street.meters
            pieces.append(street.b == node ? street.points : street.points.reversed())
            node = step.node
        }
        // Much farther around than across means it went another way.
        guard length < direct * around + 300 else { return nil }
        return pieces.reversed().flatMap { $0 }
    }

    /// Whether there's a street within a few blocks.
    func hasStreets(near point: SIMD2<Double>) -> Bool {
        let spot = projection.point(latitude: point.y, longitude: point.x)
        return roads.values.contains { $0.points[0].distance(to: spot) < 400 }
    }

    func walk(_ a: SIMD2<Double>, _ b: SIMD2<Double>, pack: [StreetSegment]) throws -> [SIMD2<Double>]? {
        guard let start = match(projection.point(latitude: a.y, longitude: a.x)),
              let end = match(projection.point(latitude: b.y, longitude: b.x)),
              let first = roads[start.segment], let last = roads[end.segment] else { return nil }
        let limit = start.point.distance(to: end.point) * 1.7 + 150
        var result: [SIMD2<Double>] = []
        // Include only the bends between the two offsets, even when walking backwards.
        func append(_ id: Int, _ road: Road, from: Double, to: Double) {
            let points = pack[id].points
            let lower = min(from, to), upper = max(from, to)
            let begin = result.count
            var distance = 0.0
            for i in 1..<points.count {
                let next = distance + road.points[i - 1].distance(to: road.points[i]) * road.length / road.geometryLength
                if next > distance, next >= lower, distance <= upper {
                    func point(_ offset: Double) -> SIMD2<Double> {
                        var delta = points[i] - points[i - 1]
                        delta.x = remainder(delta.x, 360)
                        var p = points[i - 1] + delta * ((offset - distance) / (next - distance))
                        p.x = remainder(p.x, 360)
                        return p
                    }
                    if result.count == begin { result.append(point(max(lower, distance))) }
                    result.append(point(min(upper, next)))
                }
                distance = next
            }
            if to < from { result[begin...].reverse() }
        }
        if start.segment == end.segment {
            guard abs(end.offset - start.offset) <= limit else { return nil }
            append(start.segment, first, from: start.offset, to: end.offset)
        } else {
            guard let path = try path(from: start, to: end, limit: limit) else { return nil }
            append(start.segment, first, from: start.offset, to: path.junction == first.a ? 0 : first.length)
            for edge in path.edges.reversed() {
                let street = pack[edge.segment]
                if street.b == edge.to { result += street.points }
                else { result += street.points.reversed() }
            }
            let entry = path.edges.first?.to ?? path.junction
            append(end.segment, last, from: entry == last.a ? 0 : last.length, to: end.offset)
        }
        return result
    }
}

/// A* over dense arrays, because a library can hold tens of thousands of walks.
private struct Router {
    private struct Edge { let segment: Int32, node: Int32, cost: Double }
    private var numbers: [Int: Int32] = [:]
    private var places: [Point] = []
    private var edges: [[Edge]] = []
    private let index: StreetIndex
    private let ease: [Double]
    private let easiest: Double
    // Valid only where `stamp` matches the current search.
    private var stamp: [Int32] = []
    private var cost: [Double] = []
    private var from: [(node: Int32, segment: Int32)] = []
    private var search: Int32 = 0

    init(index: StreetIndex, ease: [Double]) {
        self.index = index
        self.ease = ease
        easiest = ease.min() ?? 1
        func number(_ node: Int, _ place: Point) -> Int32 {
            if let known = numbers[node] { return known }
            let next = Int32(places.count)
            numbers[node] = next
            places.append(place)
            edges.append([])
            return next
        }
        for (id, road) in index.roads.sorted(by: { $0.key < $1.key }) {
            let a = number(road.a, road.points[0]), b = number(road.b, road.points[road.points.count - 1])
            let cost = road.length * ease[id]
            edges[Int(a)].append(Edge(segment: Int32(id), node: b, cost: cost))
            if a != b { edges[Int(b)].append(Edge(segment: Int32(id), node: a, cost: cost)) }
        }
        stamp = [Int32](repeating: 0, count: places.count)
        cost = [Double](repeating: 0, count: places.count)
        from = [(node: Int32, segment: Int32)](repeating: (-1, -1), count: places.count)
    }

    /// The segments between two spots, not counting the ones they're on. Empty if there's no route within `limit`.
    mutating func route(from start: Match, to end: Match, limit: Double) -> [Int] {
        guard start.segment != end.segment, let source = index.roads[start.segment], let target = index.roads[end.segment],
              let a = numbers[source.a], let b = numbers[source.b],
              let c = numbers[target.a], let d = numbers[target.b] else { return [] }
        search += 1
        var queue = NodeQueue()
        func remaining(_ node: Int32) -> Double { places[Int(node)].distance(to: end.point) * easiest }
        func reach(_ node: Int32, _ value: Double, via: (Int32, Int32)) {
            let i = Int(node)
            guard stamp[i] != search || value < cost[i] else { return }
            let total = value + remaining(node)
            guard total <= limit else { return }
            stamp[i] = search
            cost[i] = value
            from[i] = via
            queue.push(NodeDistance(node: i, distance: total))
        }
        reach(a, start.offset, via: (-1, -1))
        reach(b, source.length - start.offset, via: (-1, -1))
        var best = limit, arrival: Int32 = -1, settled = 0
        while let next = queue.pop(), next.distance < best {
            let node = Int32(next.node)
            guard next.distance <= cost[next.node] + remaining(node) + 1e-6 else { continue }
            settled += 1
            if settled > 30_000 { return [] }
            for (end, rest) in [(c, end.offset), (d, target.length - end.offset)] where end == node {
                if cost[next.node] + rest < best { best = cost[next.node] + rest; arrival = node }
            }
            for edge in edges[next.node] { reach(edge.node, cost[next.node] + edge.cost, via: (node, edge.segment)) }
        }
        var route: [Int] = []
        while arrival >= 0, from[Int(arrival)].segment >= 0 {
            let step = from[Int(arrival)]
            if step.segment != Int32(start.segment), step.segment != Int32(end.segment) { route.append(Int(step.segment)) }
            arrival = step.node
        }
        return route
    }
}

struct NodeDistance: Comparable {
    let node: Int
    let distance: Double

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
        return lhs.node < rhs.node
    }
}

struct NodeQueue {
    private var nodes: [NodeDistance] = []

    mutating func push(_ entry: NodeDistance) {
        nodes.append(entry)
        var child = nodes.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard nodes[child] < nodes[parent] else { break }
            nodes.swapAt(child, parent)
            child = parent
        }
    }

    mutating func pop() -> NodeDistance? {
        guard let first = nodes.first else { return nil }
        let last = nodes.removeLast()
        if !nodes.isEmpty {
            nodes[0] = last
            var parent = 0
            while true {
                let left = parent * 2 + 1
                guard left < nodes.count else { break }
                let right = left + 1
                var child = left
                if right < nodes.count, nodes[right] < nodes[left] { child = right }
                guard nodes[child] < nodes[parent] else { break }
                nodes.swapAt(parent, child)
                parent = child
            }
        }
        return first
    }
}
