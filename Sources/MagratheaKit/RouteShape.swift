import Foundation
import simd

/// An estimated route drawn like a transit map, with straight runs in the streets' own directions and rounded corners.
/// Each drawing is sampled at the same places along the route, so neighbors can be blended without popping.
public struct RouteShape: Sendable {
    /// The closest drawing is for no farther out than this, in meters per point on screen.
    public static let closest = 0.75
    /// About the room the app frames a whole day in, in points.
    private static let framed = SIMD2(520.0, 620.0)
    /// In meters a second, and in seconds before it eases out at the end, which `AdventureTrace` adds.
    private enum TracePace {
        static let matched = 2800.0, uncertain = 4200.0
        static let shortest = 0.55, longest = 3.0
    }

    /// The zoom of the closest drawing. Each next one is twice as far out, and the last one shows the whole day.
    public let finest: Double
    /// The drawings, closest first: (longitude, latitude) at each place along the route. Longitudes carry on past
    /// ±180, so the line never jumps across the world.
    public let levels: [[SIMD2<Double>]]
    /// Whether each piece between two places is ridden.
    public let ridden: [Bool]
    /// In each drawing, whether a piece is a ride along something else that's drawn, like the way there on the way back.
    /// One set of dashes would fill the gaps in the other.
    public let doubled: [[Bool]]
    /// Where each photo falls in the drawings, as a vertex index plus a fraction of the next piece.
    public let photoPlaces: [Double]
    /// Seconds into the trace at each vertex, using the closest drawing's distance.
    public let traceTimes: [Double]

    /// The blend for a zoom: the closer of the two drawings, and how far it is toward the next.
    public func blend(metersPerPoint: Double) -> (level: Int, toward: Double) {
        Self.blend(metersPerPoint: metersPerPoint, finest: finest, levels: levels.count)
    }

    /// Each drawing shows by itself for a little around its own zoom, and turns gradually into the next between.
    public static func blend(metersPerPoint: Double, finest: Double, levels: Int) -> (level: Int, toward: Double) {
        let steps = min(Double(levels - 1), max(0, log2(max(metersPerPoint, 1e-9) / finest)))
        let level = max(0, min(levels - 1, Int(steps)))
        guard level < levels - 1 else { return (level, 0) }
        let part = min(1, max(0, (steps - Double(level) - 0.15) / 0.7))
        return part < 1 ? (level, part * part * (3 - 2 * part)) : (level + 1, 0)
    }

    public func points(metersPerPoint: Double) -> [SIMD2<Double>] {
        guard !levels.isEmpty else { return [] }
        let (level, toward) = blend(metersPerPoint: metersPerPoint)
        guard toward > 0 else { return levels[level] }
        return zip(levels[level], levels[level + 1]).map { $0 + ($1 - $0) * toward }
    }

    /// `legs` in order, as (longitude, latitude), and the streets around them, which a calmer line keeps to.
    public init(_ legs: [AdventureLeg], streets: [[SIMD2<Double>]] = []) {
        let degree = 111_320.0
        guard let origin = legs.lazy.compactMap(\.points.first).first else {
            (finest, levels, ridden, doubled, photoPlaces, traceTimes) = (Self.closest, [], [], [], [], [])
            return
        }
        let narrowing = max(0.1, cos(origin.y * .pi / 180))
        var previous = origin.x
        func project(_ point: SIMD2<Double>) -> SIMD2<Double> {
            previous += remainder(point.x - previous, 360)
            return SIMD2(previous * degree * narrowing, point.y * degree)
        }
        // The whole way, how far along each photo comes, and which stretches were ridden or are guesses.
        var path: [RouteVertex] = [], shots: [RouteVertex] = []
        var spans: [(end: Double, ride: Bool, speed: Double, inferredWalk: Bool)] = []
        var along = 0.0, low = SIMD2(Double.infinity, Double.infinity), high = -low
        func add(_ point: SIMD2<Double>) {
            if let last = path.last {
                let step = simd_distance(last.at, point)
                guard step > 0.01 else { return }
                along += step
            }
            path.append(RouteVertex(point, along))
        }
        for (number, leg) in legs.enumerated() {
            let line = leg.points.map(project)
            guard let first = line.first, let end = line.last else { continue }
            for point in line { low = simd_min(low, point); high = simd_max(high, point) }
            if shots.isEmpty { shots.append(RouteVertex(first, 0)); add(first) }
            let matched = line.count > 2
            if leg.ride, !matched {
                // A shallow arc, so a ride doesn't look like a street when nobody knows which way it went.
                let a = path[path.count - 1].at, middle = (a + end) / 2 + SIMD2(-(end.y - a.y), end.x - a.x) * 0.16
                for i in 1...24 {
                    let t = Double(i) / 24, rest = 1 - t
                    add(rest * rest * a + 2 * t * rest * middle + t * t * end)
                }
            } else {
                // A matched way runs from street to street. The photos beside it don't pull it off.
                func beside(_ photo: SIMD2<Double>, _ street: SIMD2<Double>) -> Bool { simd_distance(photo, street) < 60 }
                let low = matched && beside(first, line[1]) ? 1 : 0
                let high = matched && beside(end, line[line.count - 2]) ? line.count - 1 : line.count
                let inner = line[low..<max(low, high)]
                for point in inner { add(point) }
                if number == legs.count - 1, high < line.count { add(end) }
            }
            shots.append(RouteVertex(end, along))
            let speed = leg.ride || !matched ? TracePace.uncertain : TracePace.matched
            spans.append((along, leg.ride, speed, leg.inferredWalk))
        }
        func output(_ point: SIMD2<Double>) -> SIMD2<Double> { SIMD2(point.x / degree / narrowing, point.y / degree) }
        guard path.count > 1 else {
            finest = Self.closest
            (levels, ridden, doubled) = ([[output(path.first?.at ?? project(origin))]], [], [[]])
            photoPlaces = shots.map { _ in 0 }
            traceTimes = [0]
            return
        }
        // From close up out to where the whole route is in view. That far and farther, there's one drawing.
        let size = high - low
        let fit = max(size.x / Self.framed.x, size.y / Self.framed.y, Self.closest)
        let count = 1 + max(0, min(10, Int(log2(fit / Self.closest).rounded(.up))))
        let finest = fit / pow(2, Double(count - 1))
        self.finest = finest
        let map = RouteStreets(streets.map { $0.map { SIMD2($0.x, $0.y) }.map { point in
            SIMD2((origin.x + remainder(point.x - origin.x, 360)) * degree * narrowing, point.y * degree)
        } })
        var drawings: [[RouteVertex]] = []
        var calm = path
        // Often enough along it to tell when a drawing has strayed.
        let real = RouteCalm.dense(path, spacing: max(20, along / 5_000))
        for level in 0..<count {
            let scale = finest * pow(2, Double(level))
            calm = RouteCalm.draw(calm, scale: scale, route: real, shots: shots, streets: map)
            if level == count - 1 { calm = RouteCalm.joinReturns(calm, scale: scale, route: real, shots: shots, streets: map) }
            drawings.append(Self.rounded(calm, scale: scale))
        }

        // Every drawing at every place any of them turns, and often enough to tell where a ride doubles back.
        let often = spans.contains(where: \.ride) ? max(20, along / 3_000) : along
        var places = (drawings.flatMap { $0.flatMap { $0.cut ? [$0.along, $0.leave] : [$0.along] } } + spans.map(\.end) + stride(from: often, to: along, by: often)).sorted()
        var kept = [0.0]
        for place in places where along - place > 0.05 && place - kept[kept.count - 1] > 0.05 { kept.append(place) }
        kept.append(along)
        places = kept
        let placed = drawings.map { line in
            var i = 0
            return places.map { place in
                // A snapped return can have two vertices at the same distance at the end of the day.
                // The last sample belongs at the actual endpoint, not the earlier vertex on the shared line.
                if place == 0 { return path[0].at }
                if place == along { return path[path.count - 1].at }
                while i < line.count - 2, line[i + 1].along < place { i += 1 }
                let a = line[i], b = line[i + 1], span = b.along - a.leave
                return a.at + (b.at - a.at) * (span > 0 ? min(1, max(0, (place - a.leave) / span)) : place > a.along ? 1 : 0)
            }
        }
        levels = placed.map { $0.map(output) }
        var span = 0
        let styles = zip(places, places.dropFirst()).map { a, b in
            let middle = (a + b) / 2
            while span < spans.count - 1, spans[span].end < middle { span += 1 }
            return (ride: spans[span].ride, inferredWalk: spans[span].inferredWalk)
        }
        let rides = Self.continuousStyle(styles, on: placed[count - 1], scale: fit)
        ridden = rides
        doubled = placed.enumerated().map { Self.doubled($1, along: places, rides: rides, scale: finest * pow(2, Double($0))) }
        photoPlaces = Self.nearest(shots, on: placed[count - 1], along: places, leeway: 60 * fit)
        // Timed by the line as it's first seen, so the trace doesn't dawdle over what was left out.
        var stretch = 0, times = [0.0]
        for (i, end) in places.dropFirst().enumerated() {
            let middle = (places[i] + end) / 2
            while stretch < spans.count - 1, spans[stretch].end < middle { stretch += 1 }
            times.append(times[i] + simd_distance(placed[count - 1][i], placed[count - 1][i + 1]) / spans[stretch].speed)
        }
        let duration = times[times.count - 1]
        let pace = duration > 0 ? min(TracePace.longest, max(TracePace.shortest, duration)) / duration : 1
        traceTimes = times.map { $0 * pace }
    }

    /// Keep an isolated short change of stroke from looking like a separate leg.
    private static func continuousStyle(_ styles: [(ride: Bool, inferredWalk: Bool)],
                                        on line: [SIMD2<Double>], scale: Double) -> [Bool] {
        let rides = styles.map(\.ride)
        var runs: [(range: Range<Int>, length: Double)] = []
        var start = 0, length = 0.0
        for i in rides.indices {
            length += simd_distance(line[i], line[i + 1])
            if i == rides.count - 1 || rides[i] != rides[i + 1] {
                runs.append((start..<(i + 1), length))
                (start, length) = (i + 1, 0)
            }
        }
        let short = 76 * scale
        var styled = rides
        for i in runs.indices.dropFirst().dropLast() {
            let run = runs[i]
            // At a sparse point in a walk, the matcher can still have a likely street route. Keep that
            // small gap part of the walk, even if it takes up more of the screen on a short day.
            let onStreets = run.length <= 680 && run.range.allSatisfy { styles[$0].inferredWalk }
            guard run.length < short || onStreets else { continue }
            // A series of short, alternating pieces does not establish either surrounding style.
            guard runs[i - 1].length >= short, runs[i + 1].length >= short else { continue }
            for piece in run.range { styled[piece].toggle() }
        }
        return styled
    }

    /// Where each photo ties to the line: the nearest place around its turn in the day, and never before the one
    /// taken before it.
    private static func nearest(_ shots: [RouteVertex], on line: [SIMD2<Double>], along: [Double], leeway: Double) -> [Double] {
        var least = 0.0, piece = 0
        return shots.enumerated().map { number, shot in
            while piece < along.count - 2, along[piece + 1] < shot.along { piece += 1 }
            let span = along[piece + 1] - along[piece]
            var best = Double(piece) + (span > 0 ? min(1, max(0, (shot.along - along[piece]) / span)) : 0)
            let spot = line[piece] + (line[piece + 1] - line[piece]) * (best - Double(piece))
            var close = simd_distance(spot, shot.at)
            let window = 2 * close + leeway
            // The ends of the day are the ends of the line.
            if number > 0, number < shots.count - 1 {
                for i in 0..<along.count - 1 where along[i + 1] >= shot.along - window && along[i] <= shot.along + window {
                    let way = line[i + 1] - line[i], size = simd_length_squared(way)
                    let t = size > 0 ? min(1, max(0, simd_dot(shot.at - line[i], way) / size)) : 0
                    let distance = simd_distance(line[i] + way * t, shot.at)
                    if distance < close - 0.5, Double(i) + t >= least { (best, close) = (Double(i) + t, distance) }
                }
            }
            least = max(least, best)
            return least
        }
    }

    /// Which pieces of a drawing are rides beside a walk or an earlier ride, whichever way each was going.
    private static func doubled(_ line: [SIMD2<Double>], along: [Double], rides: [Bool], scale: Double) -> [Bool] {
        var out = rides.map { _ in false }
        guard rides.contains(true) else { return out }
        // Closer than this, in points on screen, two lines look like one.
        let near = 7 * scale, square = max(4 * near, 40)
        struct Square: Hashable { let x, y: Int }
        func at(_ value: Double) -> Int { Int((value / square).rounded(.down)) }
        var drawn: [Square: [Int]] = [:]
        func add(_ i: Int) {
            let low = simd_min(line[i], line[i + 1]) - 2 * near, high = simd_max(line[i], line[i + 1]) + 2 * near
            for x in at(low.x)...at(high.x) { for y in at(low.y)...at(high.y) { drawn[Square(x: x, y: y), default: []].append(i) } }
        }
        for i in rides.indices where !rides[i] { add(i) }
        for i in rides.indices where rides[i] {
            let way = line[i + 1] - line[i], length = simd_length(way), middle = (line[i] + line[i + 1]) / 2
            guard length > 0 else { out[i] = i > 0 && out[i - 1]; continue }
            out[i] = (drawn[Square(x: at(middle.x), y: at(middle.y))] ?? []).contains { j in
                let other = line[j + 1] - line[j], long = simd_length(other)
                guard long > 0 else { return false }
                let alike = simd_dot(way, other) / length / long
                // Crossing something isn't following it, and neither is going on from it.
                guard abs(alike) > 0.8, alike < 0 || abs(along[i] - along[j]) > 4 * near else { return false }
                let t = min(1, max(0, simd_dot(middle - line[j], other) / (long * long)))
                return simd_distance(line[j] + other * t, middle) < near
            }
            if !out[i] { add(i) }
        }
        // No short bits in between, where the two only drift apart for a moment, and not so far that hiding it
        // would leave a gap.
        func beside(_ i: Int) -> Bool {
            let middle = (line[i] + line[i + 1]) / 2
            return (drawn[Square(x: at(middle.x), y: at(middle.y))] ?? []).contains { j in
                let other = line[j + 1] - line[j], long = simd_length_squared(other)
                let t = long > 0 ? min(1, max(0, simd_dot(middle - line[j], other) / long)) : 0
                return j != i && simd_distance(line[j] + other * t, middle) < 1.5 * near
            }
        }
        var last: Int?
        for i in out.indices where out[i] {
            if let last, i > last + 1, along[i] - along[last + 1] < 40 * scale,
               (last + 1..<i).allSatisfy({ !rides[$0] || beside($0) }) {
                for k in last + 1..<i where rides[k] { out[k] = true }
            }
            last = i
        }
        // Nor anything left out that has nothing drawn beside it after all.
        drawn = [:]
        for i in rides.indices where !out[i] { add(i) }
        for i in out.indices where out[i] && simd_distance(line[i], line[i + 1]) > 0 && !beside(i) {
            out[i] = false
            add(i)
        }
        // And none left out where they only touch.
        var start = 0
        for i in out.indices where i == out.count - 1 || out[i + 1] != out[i] {
            if out[i], along[i + 1] - along[start] < 12 * scale { for k in start...i { out[k] = false } }
            start = i + 1
        }
        // A nearby stroke can stand in for a double, but at either end it must actually reach the dot.
        for pieces in [Array(out.indices), Array(out.indices.reversed())] {
            var continuous = 0.0
            for i in pieces {
                let a = line[i], b = line[i + 1], length = simd_distance(a, b)
                guard length > 0.01 else { continue }
                if out[i] {
                    let middle = (a + b) / 2
                    let nearby = drawn[Square(x: at(middle.x), y: at(middle.y))] ?? []
                    let covered = [a, middle, b].allSatisfy { point in
                        nearby.contains { j in
                            simd_distance(line[j], line[j + 1]) > 0.01 &&
                                RouteCalm.distance(point, line[j], line[j + 1]) <= scale
                        }
                    }
                    if !covered { out[i] = false }
                    else { break }
                    continuous = 0
                } else {
                    continuous += length
                    if continuous >= 6 * scale { break }
                }
            }
        }
        return out
    }

    /// Rounds only the corner. The runs on either side stay right where they were. A gentle bend between short
    /// pieces is the street curving, so it's eased from the middle of one to the middle of the next.
    private static func rounded(_ line: [RouteVertex], scale: Double) -> [RouteVertex] {
        guard line.count > 2 else { return line }
        let radius = min(32, 6 * scale)
        var out = [line[0]]
        for i in 1..<(line.count - 1) {
            let a = line[i - 1], b = line[i], c = line[i + 1]
            let before = b.at - a.at, after = c.at - b.at
            let incoming = simd_length(before), outgoing = simd_length(after)
            guard incoming > 0.01, outgoing > 0.01 else { out.append(b); continue }
            let forward = before / incoming, onward = after / outgoing
            let turn = simd_dot(forward, onward)
            // A dead end is a real turnaround, even if there's no room for a curve.
            guard turn < 0.998, turn > -0.995, !b.cut else { out.append(b); continue }
            let bend = turn >= RouteCalm.turn || b.curve
            let cut = bend ? min(max(radius, 30 * scale), 0.5 * min(incoming, outgoing)) : min(radius, 0.45 * min(incoming, outgoing))
            let start = b.at - cut * forward, end = b.at + cut * onward
            let begin = b.along - (b.along - a.leave) * cut / incoming
            let finish = b.along + (c.along - b.leave) * cut / outgoing
            let steps = turn < -0.5 ? 12 : turn < 0.7 ? 6 : bend ? max(2, min(8, Int(cut / (6 * scale)))) : 2
            for step in 0...steps {
                let t = Double(step) / Double(steps), rest = 1 - t
                let point = rest * rest * start + 2 * t * rest * b.at + t * t * end
                out.append(RouteVertex(point, begin + (finish - begin) * t))
            }
        }
        out.append(line[line.count - 1])
        return out
    }
}
