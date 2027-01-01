import Foundation
import simd

/// A place on a route, in meters, and how far along the route it is.
struct RouteVertex {
    var at: SIMD2<Double>
    var along: Double
    /// How far along it is when the line goes on from here. More than `along` where something was left out, so
    /// that none of what's gone is spread over the rest of the line.
    var leave: Double
    /// Where the streets wind, the line follows their curve and isn't squared up.
    var curve = false

    init(_ at: SIMD2<Double>, _ along: Double, leave: Double? = nil, curve: Bool = false) {
        (self.at, self.along, self.leave, self.curve) = (at, along, leave ?? along, curve)
    }

    var cut: Bool { leave > along + 1 }

    /// Leaves out everything between here and `next`.
    mutating func skip(to next: RouteVertex) {
        leave = max(leave, next.along - simd_distance(at, next.at))
    }
}

/// Where the streets are around a route, to tell a way along them from one across the blocks.
struct RouteStreets {
    private static let square = 80.0, near = 18.0, block = 160.0
    private var squares: [SIMD2<Int32>: [(SIMD2<Double>, SIMD2<Double>)]] = [:]
    /// For each block, which way its streets run, as four times the angle so that a grid adds up, and how much there is.
    private var grain: [SIMD2<Int32>: (way: SIMD2<Double>, length: Double)] = [:]

    init(_ lines: [[SIMD2<Double>]]) {
        for line in lines {
            for (a, b) in zip(line, line.dropFirst()) {
                let low = Self.square(simd_min(a, b) - Self.near), high = Self.square(simd_max(a, b) + Self.near)
                guard high.x - low.x < 64, high.y - low.y < 64 else { continue }
                let way = b - a, angle = 4 * atan2(way.y, way.x), length = simd_length(way), middle = (a + b) / 2
                let key = SIMD2(Int32((middle.x / Self.block).rounded(.down)), Int32((middle.y / Self.block).rounded(.down)))
                let had = grain[key] ?? (.zero, 0)
                grain[key] = (had.way + SIMD2(cos(angle), sin(angle)) * length, had.length + length)
                for x in low.x...high.x { for y in low.y...high.y { squares[SIMD2(x, y), default: []].append((a, b)) } }
            }
        }
    }

    private static func square(_ p: SIMD2<Double>) -> SIMD2<Int32> {
        SIMD2(Int32((p.x / square).rounded(.down)), Int32((p.y / square).rounded(.down)))
    }

    var isEmpty: Bool { squares.isEmpty }

    /// Whether the streets around here wind, instead of running in a grid.
    func winds(at p: SIMD2<Double>) -> Bool {
        let key = SIMD2(Int32((p.x / Self.block).rounded(.down)), Int32((p.y / Self.block).rounded(.down)))
        var way = SIMD2<Double>.zero, length = 0.0
        for x: Int32 in -1...1 {
            for y: Int32 in -1...1 {
                guard let here = grain[SIMD2(key.x &+ x, key.y &+ y)] else { continue }
                way += here.way
                length += here.length
            }
        }
        return length > 400 && simd_length(way) < 0.42 * length
    }

    /// How much of the way through these is along a street, from 0 to 1. All of it where there's no map.
    func share(_ way: [SIMD2<Double>]) -> Double {
        guard !squares.isEmpty else { return 1 }
        var on = 0, all = 0
        for (a, b) in zip(way, way.dropFirst()) {
            let steps = max(1, min(400, Int(simd_distance(a, b) / 25)))
            for step in 0..<steps {
                let p = a + (b - a) * ((Double(step) + 0.5) / Double(steps))
                all += 1
                if squares[Self.square(p)]?.contains(where: { RouteCalm.distance(p, $0.0, $0.1) < Self.near }) == true { on += 1 }
            }
        }
        return all == 0 ? 1 : Double(on) / Double(all)
    }
}

/// Draws a route the way a transit map would: what's too small to read at a zoom goes, so that it runs straight
/// along the streets and turns as seldom as it can. The ends never move. Everything here is measured in points on
/// screen, at `scale` meters each.
enum RouteCalm {
    /// The shortest run between two turns. A bit over 24 points, so it holds a little farther out too.
    private static let leg = 30.0
    /// Side trips and loops no deeper than this go.
    private static let trip = 40.0
    /// Wandering that stays this near one spot is drawn as one pass through it.
    private static let knot = 28.0
    /// Two passes closer together than this are drawn as one.
    private static let beside = 24.0
    /// Loops that cross themselves and are no wider than this go.
    private static let loop = 100.0
    /// Branches out and back along the same way, no longer than this, go unless much was seen at the far end.
    private static let branch = 90.0
    /// A bend sharper than this is a turn. Gentler ones are the street curving.
    static let turn = cos(35 * Double.pi / 180)

    /// `shots` are where the photos were taken, in order, with how far along the route each was.
    static func draw(_ line: [RouteVertex], scale: Double, route: [RouteVertex], shots: [RouteVertex],
                     streets: RouteStreets) -> [RouteVertex] {
        var line = unspur(line, scale: scale)
        line = unknot(line, scale: scale, shots: shots, streets: streets)
        line = simplify(line, tolerance: min(48, 3 * scale))
        line = ease(line, scale: scale, streets: streets)
        line = unstair(line, scale: scale, route: route, shots: shots, streets: streets)
        line = lengthen(line, scale: scale, route: route, shots: shots, streets: streets)
        line = merge(line, scale: scale)
        line = unbranch(unloop(unspur(line, scale: scale), scale: scale, shots: shots), scale: scale, shots: shots)
        line = lengthen(line, scale: scale, route: route, shots: shots, streets: streets)
        // Squaring things up can close a new little loop.
        line = unloop(unspur(line, scale: scale), scale: scale, shots: shots)
        return simplify(line, tolerance: 0.5)
    }

    /// Only widen the search at the whole-day view, where two street blocks can look like a spurious loop.
    static func joinReturns(_ drawing: [RouteVertex], scale: Double, route: [RouteVertex], shots: [RouteVertex],
                            streets: RouteStreets) -> [RouteVertex] {
        let close = min(320, 55 * scale)
        var line = drawing
        while true {
            let simple = simplify(line.map { RouteVertex($0.at, $0.along) }, tolerance: 4 * scale)
            var cursor = 0
            let corners = simple.map { vertex in
                while line[cursor].at != vertex.at || line[cursor].along != vertex.along { cursor += 1 }
                defer { cursor += 1 }
                return cursor
            }
            var changed = false
            search: for (i, j) in zip(corners, corners.dropFirst()).dropLast(2) {
                let a = line[i].at, b = line[j].at, way = direction(a, b)
                guard simd_distance(a, b) > 12 * scale else { continue }
                for (k, l) in zip(corners, corners.dropFirst()) where k > j {
                    let c = line[k].at, d = line[l].at
                    guard simd_dot(way, direction(c, d)) < -0.88 else { continue }
                    let size = simd_distance(a, b)
                    let overlap = min(size, simd_dot(c - a, way)) - max(0, simd_dot(d - a, way))
                    let offset = c - a
                    let apart = abs(offset.x * way.y - offset.y * way.x)
                    guard apart > 4 * scale, apart < close, overlap > max(15 * scale, 1.25 * apart) else { continue }

                    // A box in the middle of a return is bounded by two turns off the shared street and back.
                    for (from, to, start, end) in [(k, l, a, b), (i, j, c, d)] {
                        guard let first = corners.firstIndex(of: from), first > 0, first + 2 < corners.count else { continue }
                        let previous = corners[first - 1], next = corners[first + 2]
                        let path = [line[previous].at, line[next].at]
                        guard path.allSatisfy({ distance($0, start, end) < 7 * scale }),
                              !supportsSide(line[previous...next], instead: path, shots: shots, scale: scale) else { continue }
                        line.removeSubrange((previous + 1)..<next)
                        changed = true
                        break search
                    }

                    // One pass can turn onto the shared street a block earlier than the other. If both
                    // cross streets actually join up, use the same corner for both passes.
                    if let at = corners.firstIndex(of: l), at + 1 < corners.count,
                       let join = crossing(a, way, d, direction(d, line[corners[at + 1]].at)),
                       distance(join, a, b) < 6 * scale, distance(join, d, line[corners[at + 1]].at) < 8 * scale,
                       let after = corners.firstIndex(of: j), after + 1 < corners.count {
                        let next = corners[after + 1]
                        let shared = [join, d, c]
                        if simd_distance(line[next].at, c) < 7 * scale,
                           !supportsSide(line[i...next], instead: [a] + shared, shots: shots, scale: scale) {
                            let from = line[i].along, to = line[next].along
                            let total = length([a] + shared)
                            let first = from + (to - from) * simd_distance(a, join) / total
                            let second = to - (to - from) * simd_distance(d, c) / total
                            line.replaceSubrange((i + 1)..<next, with: [RouteVertex(join, first), RouteVertex(d, second)])
                            changed = true
                            break search
                        }
                    }

                    // At a turnaround the cap connects the two opposing sides. Keep the side closer to the
                    // original route and meet it along the street the other side used to get there.
                    guard line[j...k].allSatisfy({ distance($0.at, b, c) < 6 * scale }),
                          simd_distance(b, c) < close else { continue }
                    let beside = shots.filter { simd_distance($0.at, b) > close && simd_distance($0.at, c) > close }
                    if let first = corners.firstIndex(of: i), first > 0 {
                        let previous = corners[first - 1], approach = direction(line[previous].at, a)
                        if let join = crossing(line[previous].at, approach, c, direction(c, d)),
                           distance(join, line[previous].at, a) < 7 * scale,
                           !supportsSide(line[i...k], instead: [join, c], shots: beside, scale: scale) {
                            let original = route.filter { $0.along >= line[i].along && $0.along <= line[l].along }.map(\.at)
                            if distance((join + c) / 2, to: original) < distance((a + b) / 2, to: original) + 10 {
                                line.replaceSubrange(i...k, with: [RouteVertex(join, line[i].along), RouteVertex(c, line[k].along)])
                                changed = true
                                break search
                            }
                        }
                    }
                    // Or the return rejoins the earlier street after the tip. Follow it back as far as that
                    // junction, leaving the next street (or the last dot) just where it was.
                    if let end = corners.first(where: { $0 >= l && distance(line[$0].at, a, b) < 9 * scale }),
                       line[k...end].allSatisfy({ distance($0.at, a, b) < close }),
                       !supportsSide(line[k...end], instead: [a, b], shots: beside, scale: scale) {
                        let exit = line[end]
                        let foot = a + way * min(size, max(0, simd_dot(exit.at - a, way)))
                        let offset = simd_distance(foot, exit.at)
                        if simd_distance(b, foot) > 15 * scale, offset < 9 * scale {
                            line.replaceSubrange((j + 1)..<end, with: [RouteVertex(foot, exit.along - offset)])
                            changed = true
                            break search
                        }
                    }
                }
            }
            if !changed { return shortenReturnExit(line, scale: scale, shots: shots, streets: streets) }
        }
    }

    /// After a retraced street, take the short exit toward the end dot instead of going past it around a block.
    private static func shortenReturnExit(_ line: [RouteVertex], scale: Double, shots: [RouteVertex],
                                         streets: RouteStreets) -> [RouteVertex] {
        guard !streets.isEmpty, let end = line.last else { return line }
        let limit = min(430, 75 * scale)
        for i in line.indices.dropFirst().dropLast(3) {
            let a = line[i - 1].at, b = line[i].at
            let direct = simd_distance(b, end.at)
            guard direct < limit, simd_distance(a, b) > 3 * limit else { continue }
            let earlier = zip(line[..<(i - 1)], line.dropFirst().prefix(i - 1))
            guard earlier.contains(where: { c, d in
                simd_dot(direction(a, b), direction(c.at, d.at)) < -0.88 &&
                    distance((a + b) / 2, c.at, d.at) < 8 * scale
            }) else { continue }
            let old = line[i...]
            guard length(old.map(\.at)) > 1.8 * direct, old.allSatisfy({ simd_distance($0.at, b) < 1.6 * limit }) else { continue }
            let way = [b] + elbow(b, end.at, grain: grain(line[(i - 1)...]), streets: streets)
            guard streets.share(way) >= 0.75, !supportsSide(old, instead: way, shots: shots, scale: scale) else { continue }
            let middle = way.dropFirst().dropLast().map { RouteVertex($0, (line[i].along + end.along) / 2) }
            return Array(line[...i]) + middle + [end]
        }
        return line
    }

    static func distance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let ab = b - a, length = simd_length_squared(ab)
        let t = length > 0 ? min(1, max(0, simd_dot(p - a, ab) / length)) : 0
        return simd_distance(p, a + ab * t)
    }

    private static func distance(_ p: SIMD2<Double>, to line: [SIMD2<Double>]) -> Double {
        zip(line, line.dropFirst()).map { distance(p, $0, $1) }.min() ?? .infinity
    }

    private static func direction(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
        let way = b - a, length = simd_length(way)
        return length > 0 ? way / length : .zero
    }

    /// Where two lines cross, each given by a point and a direction. Nil if they hardly do.
    private static func crossing(_ a: SIMD2<Double>, _ u: SIMD2<Double>, _ b: SIMD2<Double>, _ v: SIMD2<Double>) -> SIMD2<Double>? {
        let across = u.x * v.y - u.y * v.x
        guard abs(across) > 0.25 else { return nil }
        return a + u * (((b - a).x * v.y - (b - a).y * v.x) / across)
    }

    private static func length(_ way: [SIMD2<Double>]) -> Double {
        zip(way, way.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
    }

    /// The same line with places no more than `spacing` apart.
    static func dense(_ line: [RouteVertex], spacing: Double) -> [RouteVertex] {
        guard var last = line.first else { return [] }
        var out = [last]
        for next in line.dropFirst() {
            let pieces = max(1, Int((simd_distance(last.at, next.at) / spacing).rounded(.up)))
            for piece in 1..<max(1, pieces) {
                let t = Double(piece) / Double(pieces)
                out.append(RouteVertex(last.at + (next.at - last.at) * t, last.leave + (next.along - last.leave) * t,
                                       curve: last.curve && next.curve))
            }
            out.append(next)
            last = next
        }
        return out
    }

    /// Cuts side trips there and back, and little loops: wherever the line comes back to where it just was without
    /// having gone far. Going somewhere farther and returning stays.
    private static func unspur(_ line: [RouteVertex], scale: Double) -> [RouteVertex] {
        guard line.count > 2 else { return line }
        let depth = trip * scale, near = 9 * scale, spacing = max(4, 6 * scale)
        let points = dense(line, spacing: spacing)
        var run = [0.0]
        for i in points.indices.dropFirst() { run.append(run[i - 1] + simd_distance(points[i - 1].at, points[i].at)) }
        let step = Int((2 * near / spacing).rounded(.up)) + 1
        var out = [points[0]], i = 0
        while i < points.count - 1 {
            var back: Int?, j = i + 1, deepest = 0.0
            while j < points.count, run[j] - run[i] <= 6 * depth {
                let away = simd_distance(points[i].at, points[j].at)
                deepest = max(deepest, away)
                if deepest > depth + near { break }
                if away < near, run[j] - run[i] > 2.5 * away + 2.5 * near, !(i == 0 && j == points.count - 1),
                   // All of it, not the far end of going somewhere and back the same way.
                   i < step || j + step >= points.count || simd_distance(points[i - step].at, points[j + step].at) > 2 * near {
                    back = j
                }
                j += 1
            }
            if let back { out[out.count - 1].skip(to: points[back]) }
            i = back ?? i + 1
            out.append(points[i])
        }
        return simplify(out, tolerance: 0.5)
    }

    /// Where the line crosses over itself and what's between is small, goes straight on from the crossing.
    private static func unloop(_ line: [RouteVertex], scale: Double, shots: [RouteVertex]) -> [RouteVertex] {
        let size = loop * scale
        var line = line, i = 0
        while i + 3 < line.count {
            let a = line[i].at, along = line[i + 1].at - a
            var cut: (end: Int, at: SIMD2<Double>, from: Double, to: Double)?
            var j = i + 2
            while j + 1 < line.count {
                let b = line[j].at, onward = line[j + 1].at - b
                let across = along.x * onward.y - along.y * onward.x
                if abs(across) > 1e-9 {
                    let t = ((b - a).x * onward.y - (b - a).y * onward.x) / across
                    let u = ((b - a).x * along.y - (b - a).y * along.x) / across
                    if t > 0, t < 1, u > 0, u < 1 {
                        let spot = a + along * t
                        let from = line[i].leave + (line[i + 1].along - line[i].leave) * t
                        let to = line[j].leave + (line[j + 1].along - line[j].leave) * u
                        if line[(i + 1)...j].allSatisfy({ simd_distance($0.at, spot) < size }),
                           !destination(shots, from: from, to: to, beyond: spot, scale: scale) {
                            cut = (j, spot, from, to)
                        }
                    }
                }
                j += 1
            }
            if let cut { line.replaceSubrange((i + 1)...cut.end, with: [RouteVertex(cut.at, cut.from, leave: cut.to)]) }
            i += 1
        }
        return line
    }

    /// Whether so much was photographed in this part of the day, away from `spot`, that it was somewhere to go.
    private static func destination(_ shots: [RouteVertex], from: Double, to: Double, beyond spot: SIMD2<Double>,
                                    scale: Double) -> Bool {
        let there = shots.count { $0.along > from && $0.along < to && simd_distance($0.at, spot) > 30 * scale }
        return there >= max(6, shots.count / 10)
    }

    /// Cuts side branches: out to somewhere and back the same way, then on. Going there and ending there stays,
    /// as does anywhere much was photographed.
    private static func unbranch(_ line: [RouteVertex], scale: Double, shots: [RouteVertex]) -> [RouteVertex] {
        guard line.count > 2 else { return line }
        let spacing = max(4, 6 * scale), together = 14 * scale
        var points = dense(line, spacing: spacing)
        var tip = 1
        while tip < points.count - 1 {
            let back = direction(points[max(0, tip - 3)].at, points[tip].at)
            let on = direction(points[tip].at, points[min(points.count - 1, tip + 3)].at)
            guard simd_dot(back, on) < -0.7 else { tip += 1; continue }
            // Down both sides for as long as they stay together.
            var before = tip, after = tip, out = 0.0, home = 0.0
            while before > 0, after < points.count - 1 {
                if out <= home {
                    let next = points[before - 1].at
                    let step = simd_distance(next, points[before].at)
                    guard points[after...min(points.count - 1, after + 4)].contains(where: { simd_distance($0.at, next) < together + spacing }) else { break }
                    (before, out) = (before - 1, out + step)
                } else {
                    let next = points[after + 1].at
                    let step = simd_distance(next, points[after].at)
                    guard points[max(0, before - 4)...before].contains(where: { simd_distance($0.at, next) < together + spacing }) else { break }
                    (after, home) = (after + 1, home + step)
                }
            }
            let reach = min(out, home)
            // Next to an end of the day, only a short one, since what's past the end was still gone to.
            let atEnd = before == 0 || after == points.count - 1
            guard reach > 2 * together, !(before == 0 && after == points.count - 1) else {
                tip += 1
                continue
            }
            if reach <= (atEnd ? trip : branch) * scale,
               !destination(shots, from: points[before].along, to: points[after].along, beyond: points[before].at, scale: scale) {
                points[before].skip(to: points[after])
                points.removeSubrange((before + 1)..<after)
                tip = before + 1
            } else {
                // Worth going to, so it stays, drawn as one stroke out and back, all the way to the far end.
                let from = points[before].at
                let far = (tip..<after).max { simd_distance(points[$0].at, from) < simd_distance(points[$1].at, from) } ?? tip
                let there = Array(points[(before + 1)...far])
                let home = there.dropLast().reversed().enumerated().map { number, vertex in
                    let part = Double(number + 1) / Double(there.count)
                    return RouteVertex(vertex.at, points[far].along + (points[after].along - points[far].along) * part, curve: vertex.curve)
                }
                points.replaceSubrange((before + 1)..<after, with: there + home)
                tip = before + 1 + there.count + home.count
            }
        }
        return simplify(points, tolerance: 0.5)
    }

    /// The way most streets run near here, as an angle of less than a quarter turn.
    private static func grain(_ points: ArraySlice<RouteVertex>) -> Double {
        var sum = SIMD2<Double>.zero
        for (a, b) in zip(points, points.dropFirst()) {
            let way = b.at - a.at, angle = 4 * atan2(way.y, way.x)
            sum += SIMD2(cos(angle), sin(angle)) * simd_length(way)
        }
        return atan2(sum.y, sum.x) / 4
    }

    /// From one spot to another, around a corner if that keeps to streets and going straight wouldn't.
    private static func elbow(_ a: SIMD2<Double>, _ b: SIMD2<Double>, grain: Double, streets: RouteStreets) -> [SIMD2<Double>] {
        let u = SIMD2(cos(grain), sin(grain)), v = SIMD2(-u.y, u.x), way = b - a
        let first = simd_dot(way, u), second = simd_dot(way, v)
        // Nearly along the grid already.
        guard min(abs(first), abs(second)) > 0.3 * max(abs(first), abs(second)) else { return [b] }
        let corners = [a + u * first, a + v * second].map { ($0, streets.share([a, $0, b])) }
        let best = corners.max { $0.1 < $1.1 }!
        return best.1 > streets.share([a, b]) + 0.2 ? [best.0, b] : [b]
    }

    /// Where the line goes on and on within a small area, draws one way through: from where it comes in, past
    /// where most photos were taken, to where it leaves.
    private static func unknot(_ line: [RouteVertex], scale: Double, shots: [RouteVertex], streets: RouteStreets) -> [RouteVertex] {
        guard line.count > 2 else { return line }
        let reach = knot * scale
        let points = dense(line, spacing: max(4, 6 * scale))
        var run = [0.0]
        for i in points.indices.dropFirst() { run.append(run[i - 1] + simd_distance(points[i - 1].at, points[i].at)) }
        var out = [points[0]], i = 0
        while i < points.count - 1 {
            var end: Int?, j = i + 1
            while j < points.count, simd_distance(points[i].at, points[j].at) <= 2 * reach {
                if run[j] - run[i] > 2.5 * (simd_distance(points[i].at, points[j].at) + reach) { end = j }
                j += 1
            }
            // Somewhere and straight back is only two turns. A knot is wandering.
            guard let end, turns(Array(points[i...end])).count > 4 else {
                i += 1
                out.append(points[i])
                continue
            }
            let a = points[i], b = points[end]
            let inside = shots.filter { $0.along >= a.along && $0.along <= b.along }
            let thickest = inside.map { shot in (shot, inside.count { simd_distance($0.at, shot.at) < reach / 2 }) }
                .max { $0.1 < $1.1 }?.0
            let way = grain(points[i...end])
            var from = a.at
            // Only worth going by if it's well off the straight way.
            if let thickest, distance(thickest.at, a.at, b.at) > reach {
                for point in elbow(from, thickest.at, grain: way, streets: streets) { out.append(RouteVertex(point, thickest.along)) }
                from = thickest.at
            }
            for point in elbow(from, b.at, grain: way, streets: streets) { out.append(RouteVertex(point, b.along)) }
            i = end
        }
        return simplify(out, tolerance: 0.5)
    }

    /// Where streets wind, irons out the kinks so the line flows along them.
    private static func ease(_ line: [RouteVertex], scale: Double, streets: RouteStreets) -> [RouteVertex] {
        guard line.count > 1 else { return line }
        var points = dense(line, spacing: max(5, 4 * scale))
        for i in points.indices { points[i].curve = streets.winds(at: points[i].at) }
        var run = [0.0]
        for i in points.indices.dropFirst() { run.append(run[i - 1] + simd_distance(points[i - 1].at, points[i].at)) }
        let spread = min(110, 14 * scale)
        var out = points, first = 0
        while first < points.count {
            guard points[first].curve else { first += 1; continue }
            var last = first
            while last + 1 < points.count, points[last + 1].curve { last += 1 }
            for i in first...last {
                // Evenly to both sides, and less near the ends of the stretch, which stay put.
                let reach = min(2 * spread, run[i] - run[first], run[last] - run[i])
                var sum = points[i].at, weight = 1.0, away = 1
                while i - away >= first, i + away <= last {
                    let distance = max(run[i] - run[i - away], run[i + away] - run[i])
                    if distance > reach { break }
                    let share = exp(-distance * distance / (2 * spread * spread))
                    sum += (points[i - away].at + points[i + away].at) * share
                    weight += 2 * share
                    away += 1
                }
                out[i].at = sum / weight
            }
            first = last + 1
        }
        return simplify(out, tolerance: 2 * scale)
    }

    /// Ramer–Douglas–Peucker, which keeps the real bends and both ends.
    static func simplify(_ line: [RouteVertex], tolerance: Double) -> [RouteVertex] {
        guard line.count > 2 else { return line }
        var retained: Set<Int> = [0, line.count - 1]
        retained.formUnion(line.indices.filter { line[$0].cut })
        let fixed = retained.sorted()
        var pending = Array(zip(fixed, fixed.dropFirst()))
        while let (first, last) = pending.popLast() {
            var farthest = tolerance
            var split: Int?
            for i in (first + 1)..<max(first + 1, last) {
                let deviation = distance(line[i].at, line[first].at, line[last].at)
                if deviation > farthest {
                    farthest = deviation
                    split = i
                }
            }
            if let split {
                retained.insert(split)
                pending.append((first, split))
                pending.append((split, last))
            }
        }
        return retained.sorted().map { line[$0] }
    }

    /// The ends, and every place between where the line turns.
    static func turns(_ line: [RouteVertex]) -> [Int] {
        guard line.count > 1 else { return Array(line.indices) }
        return [0] + (1..<line.count - 1).filter {
            simd_dot(direction(line[$0 - 1].at, line[$0].at), direction(line[$0].at, line[$0 + 1].at)) < turn
        } + [line.count - 1]
    }

    /// A stairway of turns, one way and then the other, becomes one corner along the same streets.
    private static func unstair(_ line: [RouteVertex], scale: Double, route: [RouteVertex], shots: [RouteVertex],
                                streets: RouteStreets) -> [RouteVertex] {
        var line = line
        var changed = true
        while changed {
            changed = false
            let corners = turns(line)
            guard corners.count >= 4 else { break }
            let ways = zip(corners, corners.dropFirst()).map { direction(line[$0].at, line[$1].at) }
            search: for first in 0..<ways.count - 2 {
                var last = first + 1
                guard abs(simd_dot(ways[first], ways[last])) < 0.6 else { continue }
                while last + 1 < ways.count, simd_dot(ways[last + 1], ways[last - 1]) > 0.85 { last += 1 }
                for end in stride(from: last, to: first + 1, by: -1) {
                    let from = corners[first], to = corners[end + 1]
                    // The two ways it goes are what all its runs that way add up to, not what one short one points at.
                    var sums = [SIMD2<Double>.zero, .zero]
                    for k in first...end { sums[(k - first) % 2] += line[corners[k + 1]].at - line[corners[k]].at }
                    guard simd_length(sums[0]) > 0, simd_length(sums[1]) > 0 else { continue }
                    let a = line[from].at, b = line[to].at, u = simd_normalize(sums[0]), v = simd_normalize(sums[1])
                    let across = u.x * v.y - u.y * v.x
                    guard abs(across) > 0.5 else { continue }
                    // A bump out and back isn't a stairway. Squaring half of it would leave a spur.
                    if end + 1 < ways.count, simd_dot(ways[end + 1], (end - first) % 2 == 0 ? u : v) < -0.7 { continue }
                    if first > 0, simd_dot(ways[first - 1], v) < -0.7 { continue }
                    let along = ((b - a).x * v.y - (b - a).y * v.x) / across
                    let side = (u.x * (b - a).y - u.y * (b - a).x) / across
                    guard along > 0, side > 0 else { continue }
                    let old = line[from...to].map(\.at)
                    guard !line[from...to].dropFirst().dropLast().contains(where: \.curve) else { continue }
                    // Where photos show it went, it stays. One or two odd ones aside, those near the line stay near.
                    let seen = shots.filter { shot in
                        shot.along > line[from].along && shot.along < line[to].along && distance(shot.at, to: old) < 12 * scale
                    }
                    // Straight there, if it never went far from that.
                    if old.allSatisfy({ distance($0, a, b) <= 20 * scale }), streets.share([a, b]) >= min(0.85, streets.share(old)) {
                        var next = line
                        next.removeSubrange(from + 1..<to)
                        if !drifts(from: route, line, to: next, streets: streets, limit: 70 * scale) {
                            line = next
                            changed = true
                            break search
                        }
                    }
                    // Turning a corner is following a grid, which takes a map.
                    guard !streets.isEmpty else { continue }
                    let better = [a + u * along, a + v * side].compactMap { corner -> (SIMD2<Double>, Double)? in
                        let way = [a, corner, b]
                        // Neither far from where it went, nor cornering somewhere it never was.
                        guard old.allSatisfy({ distance($0, to: way) <= 90 * scale }), distance(corner, to: old) <= 70 * scale,
                              seen.count(where: { distance($0.at, to: way) > 30 * scale }) <= seen.count / 8 else { return nil }
                        let share = streets.share(way)
                        return share >= min(0.85, streets.share(old)) ? (corner, share) : nil
                    }.max { $0.1 < $1.1 }
                    guard let better else { continue }
                    let middle = RouteVertex(better.0, (line[from].along + line[to].along) / 2)
                    var next = line
                    next.replaceSubrange(from + 1..<to, with: [middle])
                    if drifts(from: route, line, to: next, streets: streets, limit: 90 * scale) { continue }
                    line = next
                    changed = true
                    break search
                }
            }
        }
        return line
    }

    /// Until no run between two turns is too short to read, takes out the shortest: a jog by moving one side over
    /// to line up with the other, a hook by leaving it off, and a clipped corner by squaring it.
    private static func lengthen(_ line: [RouteVertex], scale: Double, route: [RouteVertex], shots: [RouteVertex],
                                 streets: RouteStreets) -> [RouteVertex] {
        let shortest = leg * scale
        var line = line, stuck: Set<Double> = []
        for _ in 0..<line.count * 3 {
            let corners = turns(line)
            guard corners.count >= 4 else { break }
            var pick: Int?, least = shortest
            for k in 1..<corners.count - 2 where !stuck.contains(line[corners[k]].along)
                && !(line[corners[k]].curve && line[corners[k + 1]].curve) {
                let size = length(line[corners[k]...corners[k + 1]].map(\.at))
                if size < least { (pick, least) = (k, size) }
            }
            guard let k = pick else { break }
            let c0 = corners[k - 1], c1 = corners[k], c2 = corners[k + 1], c3 = corners[k + 2]
            if let next = shortened(line, c0, c1, c2, c3, scale: scale, streets: streets),
               !strands(shots, leaving: line[c0...c3], for: next, scale: scale),
               !drifts(from: route, line, to: next, streets: streets, limit: 70 * scale) { line = next }
            else { stuck.insert(line[c1].along) }
        }
        return line
    }

    /// Whether changing `line` into `next` would end up far from the line all this started from. Each step is
    /// small, but one after another they could eat their way anywhere.
    private static func drifts(from original: [RouteVertex], _ line: [RouteVertex], to next: [RouteVertex],
                               streets: RouteStreets, limit: Double) -> Bool {
        var same = 0, tail = 0
        while same < min(line.count, next.count), line[same].at == next[same].at { same += 1 }
        while tail < min(line.count, next.count) - same, line[line.count - 1 - tail].at == next[next.count - 1 - tail].at {
            tail += 1
        }
        let from = line[max(0, same - 1)], to = line[min(line.count - 1, line.count - tail)]
        // The part of the route between the two places, and a little on either side.
        let margin = 4 * limit
        let old = original.filter { $0.along >= from.along - margin && $0.along <= to.along + margin }.map(\.at), changed = next[max(0, same - 1)...min(next.count - 1, next.count - tail)].map(\.at)
        // A nearby parallel street can make a much cleaner drawing, even if its corner falls outside the
        // walk's bounds. Only allow that extra room where the replacement follows the street grid.
        let low = original.reduce(original[0].at) { simd_min($0, $1.at) }
        let high = original.reduce(original[0].at) { simd_max($0, $1.at) }
        let outside = next[same..<max(same, next.count - tail)].map {
            simd_max(low - $0.at, $0.at - high).max()
        }.max() ?? 0
        let nearEnd = same < 2 || tail < 2
        if outside > (nearEnd ? limit / 6 : 2 * limit / 3) { return true }
        if outside > limit / 6, streets.isEmpty || streets.share(changed) < 0.85 { return true }
        if changed.contains(where: { distance($0, to: old) > limit }) { return true }
        return original.contains { $0.along >= from.along && $0.along <= to.along && distance($0.at, to: changed) > limit }
    }

    /// Whether much that was photographed beside this stretch would be left away from the line without it.
    private static func strands(_ shots: [RouteVertex], leaving old: ArraySlice<RouteVertex>, for new: [RouteVertex],
                                scale: Double) -> Bool {
        let was = old.map(\.at), now = new.map(\.at)
        let left = shots.count { distance($0.at, to: was) < 20 * scale && distance($0.at, to: now) > 30 * scale }
        return left >= max(6, shots.count / 10)
    }

    private static func shortened(_ line: [RouteVertex], _ c0: Int, _ c1: Int, _ c2: Int, _ c3: Int,
                                  scale: Double, streets: RouteStreets) -> [RouteVertex]? {
        let a = line[c0].at, b = line[c1].at, c = line[c2].at, d = line[c3].at
        /// Which way a run goes at its end by `corner`, looking far enough along it not to be put off by a kink there.
        func way(from corner: Int, toward other: Int) -> SIMD2<Double> {
            var i = corner
            while i != other, simd_distance(line[i].at, line[corner].at) < leg * scale { i += other > corner ? 1 : -1 }
            return direction(line[corner].at, line[i].at)
        }
        let into = -way(from: c1, toward: c0), outof = way(from: c2, toward: c3)
        let alike = simd_dot(into, outof), shortest = leg * scale, last = line.count - 1
        /// Whether it's no worse for leaving the streets than what was there, when it's far enough to matter.
        func keeps(_ way: [SIMD2<Double>], instead old: ArraySlice<RouteVertex>) -> Bool {
            length(way) < 250 || streets.share(way) >= min(0.75, streets.share(old.map(\.at)) - 0.1)
        }
        if alike > turn {
            // A jog. One side or the other moves across to make a single run.
            let step = c - b, offset = step - into * simd_dot(step, into)
            var choices: [(line: [RouteVertex], score: Double)] = []
            let room = 3 * max(simd_length(offset), shortest / 3)
            if c3 < last, let corner = crossing(d - offset, outof, d, direction(d, line[c3 + 1].at)), simd_distance(corner, d) <= room {
                var next = Array(line[...c1])
                next += line[(c2 + 1)..<max(c2 + 1, c3)].map { RouteVertex($0.at - offset, $0.along) }
                next.append(RouteVertex(corner, line[c3].along))
                next += line[(c3 + 1)...]
                let way = [b, corner, line[c3 + 1].at]
                if keeps(way, instead: line[c1...(c3 + 1)]) {
                    choices.append((next, streets.share(way) - length(line[c2...c3].map(\.at)) / 100_000))
                }
            }
            if c0 > 0, let corner = crossing(a + offset, into, a, direction(line[c0 - 1].at, a)), simd_distance(corner, a) <= room {
                var next = Array(line[..<c0])
                next.append(RouteVertex(corner, line[c0].along))
                next += line[(c0 + 1)..<max(c0 + 1, c1)].map { RouteVertex($0.at + offset, $0.along) }
                next += line[c2...]
                let way = [line[c0 - 1].at, corner, c]
                if keeps(way, instead: line[(c0 - 1)...c2]) {
                    choices.append((next, streets.share(way) - length(line[c0...c1].map(\.at)) / 100_000))
                }
            }
            if let best = choices.max(by: { $0.score < $1.score }) { return best.line }
            guard c0 == 0, c3 == last, simd_length(offset) < shortest / 2 else { return nil }
            return [line[0], line[last]]
        }
        if alike < -turn {
            // A hook. Its shorter side goes, unless both go far enough to be worth seeing.
            let first = length(line[c0...c1].map(\.at)), second = length(line[c2...c3].map(\.at))
            guard min(first, second) <= trip / 2 * scale else { return nil }
            if first <= second {
                let foot = c + outof * max(0, simd_dot(a - c, outof))
                return Array(line[...c0]) + [RouteVertex(foot, line[c2].along)] + line[(c2 + 1)...]
            }
            let foot = b - into * max(0, simd_dot(b - d, into))
            return Array(line[..<c1]) + [RouteVertex(foot, line[c1].along)] + line[c3...]
        }
        // Two turns where one would do, keeping to the ways the runs on either side already go.
        let middle = (b + c) / 2, along = (line[c1].along + line[c2].along) / 2
        guard let corner = crossing(b, into, c, outof), simd_distance(corner, middle) <= 1.5 * shortest,
              keeps([a, corner, d], instead: line[c0...c3]) else { return nil }
        return Array(line[..<c1]) + [RouteVertex(corner, along)] + line[(c2 + 1)...]
    }

    /// Draws a later stretch on top of an earlier one that it keeps close beside, going either way, so the two
    /// read as one line.
    private static func merge(_ line: [RouteVertex], scale: Double) -> [RouteVertex] {
        guard line.count > 2 else { return line }
        let close = beside * scale
        let points = dense(line, spacing: max(3, close / 3))
        var out = [points[0]], run = [0.0]
        // Which pieces of what's drawn come near each square, so that only those are looked at.
        var nearby: [SIMD2<Int32>: [Int]] = [:]
        func square(_ p: SIMD2<Double>) -> SIMD2<Int32> {
            SIMD2(Int32((p.x / (2 * close)).rounded(.down)), Int32((p.y / (2 * close)).rounded(.down)))
        }
        func append(_ vertex: RouteVertex) {
            let a = out[out.count - 1].at, low = square(simd_min(a, vertex.at) - close), high = square(simd_max(a, vertex.at) + close)
            for x in low.x...high.x { for y in low.y...high.y { nearby[SIMD2(x, y), default: []].append(out.count - 1) } }
            run.append(run[run.count - 1] + simd_distance(a, vertex.at))
            out.append(vertex)
        }
        /// The nearest spot on what's drawn, apart from what was only just drawn.
        func earlier(_ i: Int) -> (at: SIMD2<Double>, piece: Int, run: Double)? {
            let p = points[i].at
            let way = direction(points[max(0, i - 2)].at, points[min(points.count - 1, i + 2)].at)
            var best: (at: SIMD2<Double>, piece: Int, run: Double)?, near = close
            for k in nearby[square(p)] ?? [] {
                guard run[k + 1] < run[run.count - 1] - 3 * close else { break }
                let a = out[k].at, ab = out[k + 1].at - a, size = simd_length_squared(ab)
                if size > 0 {
                    let t = min(1, max(0, simd_dot(p - a, ab) / size)), spot = a + ab * t
                    let distance = simd_distance(spot, p)
                    if distance < near, abs(simd_dot(way, ab / size.squareRoot())) > 0.75 {
                        (best, near) = ((spot, k, run[k] + size.squareRoot() * t), distance)
                    }
                }
            }
            return best
        }
        var i = 1
        while i < points.count {
            if let first = earlier(i) {
                var last = first, end = i
                while end + 1 < points.count, let next = earlier(end + 1),
                      abs(next.run - last.run) < 2 * simd_distance(points[end].at, points[end + 1].at) + close {
                    (last, end) = (next, end + 1)
                }
                // Long enough to be following it, and not only crossing.
                if abs(last.run - first.run) > 2.5 * close {
                    let between = first.run < last.run ? Array(out[(first.piece + 1)..<(last.piece + 1)])
                        : Array(out[(last.piece + 1)..<(first.piece + 1)].reversed())
                    let way = [first.at] + between.map(\.at) + [last.at]
                    let curves = [out[first.piece].curve] + between.map(\.curve) + [out[last.piece].curve]
                    let total = max(1, length(way)), from = points[i].along, to = points[end].along
                    var gone = 0.0
                    for (k, spot) in way.enumerated() {
                        if k > 0 { gone += simd_distance(way[k - 1], spot) }
                        append(RouteVertex(spot, from + (to - from) * min(1, gone / total), curve: curves[k]))
                    }
                    i = end + 1
                    // The very end stays where it is.
                    if i == points.count { append(points[points.count - 1]) }
                    continue
                }
            }
            append(points[i])
            i += 1
        }
        return simplify(out, tolerance: min(12, scale))
    }

    /// Don't move a limb that has its own photos, including a single distinct stop on an otherwise sparse day.
    private static func supportsSide(_ old: ArraySlice<RouteVertex>, instead way: [SIMD2<Double>],
                                     shots: [RouteVertex], scale: Double) -> Bool {
        let from = old.first!.along, to = old.last!.along
        let original = old.map(\.at)
        return shots.contains { shot in
            shot.along >= from && shot.along <= to && distance(shot.at, to: original) < 55 &&
                distance(shot.at, to: way) > max(45, 8 * scale)
        }
    }
}
