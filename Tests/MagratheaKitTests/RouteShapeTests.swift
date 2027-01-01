import Foundation
import Testing
import simd
@testable import MagratheaKit

struct RouteShapeTests {
    /// Meters east and north of a spot on the equator, as longitude and latitude.
    private func at(_ x: Double, _ y: Double) -> SIMD2<Double> { SIMD2(x, y) / 111_320 }
    private func meters(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] { points.map { $0 * 111_320 } }
    private func walk(_ points: [(Double, Double)]) -> RouteShape {
        RouteShape([AdventureLeg(ride: false, points: points.map { at($0.0, $0.1) })])
    }
    private func distance(_ point: SIMD2<Double>, toLine line: [SIMD2<Double>]) -> Double {
        zip(line, line.dropFirst()).map { a, b in
            let ab = b - a, length = simd_length_squared(ab)
            let t = length > 0 ? min(1, max(0, simd_dot(point - a, ab) / length)) : 0
            return simd_distance(point, a + ab * t)
        }.min() ?? simd_distance(point, line[0])
    }

    /// A long walk with a block-sized jog and a big one.
    private let path: [(Double, Double)] = [(0, 0), (600, 0), (600, 60), (660, 60), (660, 0), (1500, 0),
                                            (1500, 700), (2200, 700), (2200, 0), (4000, 0), (4000, 2500)]

    @Test func closestStaysNearTheStreetsWithoutTheirCorners() {
        let shape = walk(path)
        let line = meters(shape.points(metersPerPoint: 0.3))
        let streets = path.map { SIMD2($0.0, $0.1) }
        // The block-sized jog is mostly evened out. Otherwise it's never more than half a street's width off.
        #expect(streets.filter { $0.y != 60 }.allSatisfy { distance($0, toLine: line) < 12 })
        #expect(line.filter { $0.x < 500 || $0.x > 760 }.allSatisfy { distance($0, toLine: streets) < 12 })
        let pieces = zip(line, line.dropFirst()).map { $1 - $0 }.filter { simd_length($0) > 0.5 }
        #expect(zip(pieces, pieces.dropFirst()).allSatisfy { abs(atan2($0.x * $1.y - $0.y * $1.x, simd_dot($0, $1))) < 0.5 }, "No corners")
    }

    /// Two sets of dashes on top of each other would look like a solid line.
    @Test func aRideOverItselfIsDrawnOnce() {
        let out: [(Double, Double)] = [(0, 0), (1500, 0), (1500, 900), (4000, 900)]
        func leg(_ ride: Bool, _ points: [(Double, Double)]) -> AdventureLeg { AdventureLeg(ride: ride, points: points.map { at($0.0, $0.1) }) }
        /// How much of each half of the route isn't drawn, in every drawing.
        func hidden(_ legs: [AdventureLeg]) -> [SIMD2<Double>] {
            let shape = RouteShape(legs)
            return zip(shape.levels, shape.doubled).map { line, doubled in
                let lengths = zip(line, line.dropFirst()).map { simd_distance($0, $1) }, half = lengths.reduce(0, +) / 2
                var along = 0.0, sums = SIMD2<Double>.zero
                for (length, hides) in zip(lengths, doubled) {
                    if hides { sums[along < half ? 0 : 1] += length / half }
                    along += length
                }
                return sums
            }
        }
        #expect(hidden([leg(true, out), leg(true, out.reversed())]).allSatisfy { $0.x < 0.01 && $0.y > 0.98 }, "There and back")
        #expect(hidden([leg(false, out), leg(true, out.reversed())]).allSatisfy { $0.x < 0.01 && $0.y > 0.95 }, "The walk there stays")
        #expect(hidden([leg(true, out), leg(false, out.reversed())]).allSatisfy { $0.x > 0.95 && $0.y < 0.01 }, "The walk back does too")
        #expect(hidden([leg(false, out), leg(false, out.reversed())]).allSatisfy { $0 == .zero }, "Walks have no dashes")
        let around = hidden([leg(true, out), leg(true, [(4000, 900), (4000, 300), (1900, 300), (1900, -500), (0, -500), (0, 0)])])
        #expect(around.prefix(5).allSatisfy { $0 == .zero }, "Another way back is drawn: \(around)")
        #expect(hidden([leg(true, [(0, 0), (2000, 0), (2000, 1000), (1000, 1000), (1000, -1000)])]).allSatisfy { $0 == .zero }, "So is a crossing")
    }

    @Test func aTurnaroundIsReachedAtEveryZoom() {
        let shape = walk([(0, 0), (3000, 0), (3000, 40), (0, 40)])
        for zoom in [0.75, 3, 12] {
            #expect(distance(SIMD2(3000, 20), toLine: meters(shape.points(metersPerPoint: zoom))) < zoom * 25, "\(distance(SIMD2(3000, 20), toLine: meters(shape.points(metersPerPoint: zoom)))) at \(zoom)")
        }
    }

    @Test func smallDetourGoesFarOutButALargeOneStays() {
        let line = meters(walk(path).points(metersPerPoint: 12))
        // The jog is gone.
        #expect(line.filter { $0.x > 300 && $0.x < 1100 }.allSatisfy { abs($0.y) < 20 })
        #expect(distance(SIMD2(1850, 700), toLine: line) < 60)
    }

    @Test func nearbyZoomsGiveNearlyTheSameLine() {
        let shape = walk(path)
        var zoom = 0.5
        while zoom < 64 {
            let next = zoom * 1.03
            let moved = zip(meters(shape.points(metersPerPoint: zoom)), meters(shape.points(metersPerPoint: next)))
                .map(simd_distance).max()!
            // Never more than about a point on screen.
            #expect(moved < zoom * 3, "at \(zoom)")
            zoom = next
        }
    }

    @Test func endsStayAtEveryZoom() {
        let shape = walk(path)
        for level in shape.levels {
            #expect(level.count == shape.ridden.count + 1)
            #expect(simd_distance(level.first! * 111_320, SIMD2(0, 0)) < 0.01)
            #expect(simd_distance(level.last! * 111_320, SIMD2(4000, 2500)) < 0.01)
        }
    }

    @Test func aSharedDashedReturnStillDrawsTheEndDot() {
        let start = at(0, 0), turn = at(0, 4500), end = at(20, 120)
        let shape = RouteShape([
            .init(ride: true, points: [start, at(0, 2000), turn]),
            .init(ride: true, points: [turn, at(4, 2000), end]),
            .init(ride: false, points: [end, end]),
        ])
        for (level, drawing) in shape.levels.enumerated() {
            let scale = shape.finest * pow(2, Double(level))
            #expect(simd_distance(drawing.last!, end) < 1e-9)
            for dot in [start, end] {
                let visible = shape.doubled[level].indices.filter {
                    !shape.doubled[level][$0] && simd_distance(drawing[$0], drawing[$0 + 1]) * 111_320 > 0.01
                }
                let gap = visible.map { distance(dot, toLine: Array(drawing[$0...($0 + 1)])) * 111_320 }.min()
                #expect((gap ?? .infinity) <= 2 * scale)
            }
        }
    }

    @Test func anIsolatedShortStrokeMatchesItsSurroundings() {
        func leg(_ from: Double, _ to: Double, ride: Bool) -> AdventureLeg {
            .init(ride: ride, points: [at(from, 0), at((from + to) / 2, 0), at(to, 0)])
        }
        for ride in [false, true] {
            let surrounding = [leg(0, 2000, ride: ride), leg(2000, 2080, ride: !ride), leg(2080, 4000, ride: ride)]
            #expect(RouteShape(surrounding).ridden.allSatisfy { $0 == ride })
            let ends = [leg(0, 80, ride: !ride), leg(80, 2000, ride: ride), leg(2000, 2080, ride: !ride)]
            let strokes = RouteShape(ends).ridden
            #expect(strokes.first == !ride && strokes.last == !ride && strokes.contains(ride))
        }
    }

    @Test func straightStaysStraight() {
        let shape = walk([(0, 0), (130, 0), (900, 0), (3000, 0)])
        for level in shape.levels {
            #expect(meters(level).allSatisfy { abs($0.y) < 0.01 })
            #expect(zip(level, level.dropFirst()).allSatisfy { $1.x >= $0.x - 1e-12 })
        }
    }

    @Test func cornersLeaveLongStreetRunsWhereTheyWere() {
        let shape = walk([(0, 0), (500, 0), (500, 500), (1200, 500), (1200, 1000)])
        for line in shape.levels.map(meters) {
            #expect(distance(SIMD2(500, 250), toLine: line) < 0.01)
            #expect(distance(SIMD2(850, 500), toLine: line) < 0.01)
            #expect(distance(SIMD2(500, 500), toLine: line) < 24, "The corner stays by its junction")
        }
    }

    @Test func photoPlacesFollowTheOutingEvenWhenItCrossesItself() {
        let legs = [[at(0, 0), at(500, 0)], [at(500, 0), at(0, 0)], [at(0, 0), at(0, 0)],
                    [at(0, 0), at(0, 500)]].map { AdventureLeg(ride: false, points: $0) }
        let shape = RouteShape(legs)
        #expect(shape.photoPlaces.count == 5)
        #expect(shape.photoPlaces[1] < shape.photoPlaces[2])
        #expect(shape.photoPlaces[2] == shape.photoPlaces[3])
        #expect(shape.photoPlaces[4] == Double(shape.levels[0].count - 1))
    }

    @Test func traceUsesDifferentPacesAndStaysWithinItsTimeLimits() throws {
        let matched = AdventureLeg(ride: false, points: [at(0, 0), at(500, 0), at(1000, 0)])
        let gap = AdventureLeg(ride: false, points: [at(1000, 0), at(2000, 0)])
        let trace = RouteShape([matched, gap])
        #expect(trace.traceTimes.contains { abs($0 - 1000 / 2800.0) < 0.01 })
        let whole = 1000 / 2800.0 + 1000 / 4200.0
        #expect(abs((try #require(trace.traceTimes.last)) - whole) < 0.01)
        let longer = RouteShape([matched, gap, .init(ride: true, points: [at(2000, 0), at(20_000, 0)])])
        #expect(abs((try #require(longer.traceTimes.last)) - 3) < 0.01)
        let brief = walk([(0, 0), (100, 0)])
        #expect(brief.traceTimes.last == 0.55)
    }

    @Test func zigzagFlattensFarOut() {
        let zigzag = (0...100).map { (Double($0) * 30, $0 % 2 == 0 ? 0.0 : 30) }
        let line = meters(walk(zigzag).points(metersPerPoint: 12))
        #expect(line.filter { $0.x > 300 && $0.x < 2700 }.allSatisfy { abs($0.y - 15) <= 16 })
        let turns = zip(line, line.dropFirst()).reduce(0) { $0 + abs($1.1.y - $1.0.y) }
        #expect(turns < 100)
    }

    /// The drawing that shows the whole route, and its turns sharp enough to notice.
    private func fitted(_ shape: RouteShape) -> (line: [SIMD2<Double>], scale: Double, corners: [SIMD2<Double>]) {
        let line = meters(shape.levels.last!), scale = shape.finest * pow(2, Double(shape.levels.count - 1))
        let simple = RouteCalm.simplify(line.map { RouteVertex($0, 0) }, tolerance: 6 * scale)
        return (line, scale, RouteCalm.turns(simple).map { simple[$0].at })
    }

    @Test func aSideTripGoesFarOutAndShowsUpClose() {
        let shape = walk([(0, 0), (2000, 0), (2000, 300), (2000, 0), (5000, 0)])
        #expect(fitted(shape).line.allSatisfy { abs($0.y) < 10 })
        #expect(meters(shape.levels[0]).contains { $0.y > 280 })
    }

    @Test func wanderingInOneSpotIsOnePassThrough() {
        let around: [(Double, Double)] = [(3000, 0), (3150, 0), (3150, 150), (3000, 150), (3000, 40), (3200, 40),
                                          (3200, 200), (3060, 200), (3060, -40), (3300, -40), (3300, 0)]
        let drawn = fitted(walk([(0, 0)] + around + [(7000, 0)]))
        #expect(drawn.corners.count == 2, "\(drawn.corners)")
    }

    @Test func noRunBetweenTurnsIsTooShortToRead() {
        let jogs: [(Double, Double)] = [(0, 0), (900, 0), (900, 80), (1000, 80), (1000, 0), (2000, 0), (2000, 900),
                                        (2090, 900), (2090, 1000), (4000, 1000), (4000, 3000), (3900, 3000), (3900, 3600)]
        let drawn = fitted(walk(jogs))
        let runs = zip(drawn.corners.dropFirst(), drawn.corners.dropFirst(2)).dropLast().map { simd_distance($0, $1) / drawn.scale }
        #expect(runs.allSatisfy { $0 >= 24 }, "\(runs)")
    }

    @Test func loopStaysALoop() {
        let circle = (0...120).map { i -> (Double, Double) in
            let turn = Double(i) / 120 * 2 * .pi
            return (750 - 750 * cos(turn), 750 * sin(turn))
        }
        let line = meters(walk(circle).points(metersPerPoint: 12))
        #expect(line.allSatisfy { abs(simd_distance($0, SIMD2(750, 0)) - 750) < 90 })
        #expect(line.contains { $0.x > 1400 })
    }

    @Test func dashedPartsJoinWithoutAKink() {
        let legs = [AdventureLeg(ride: false, points: [at(0, 0), at(1000, 0)]),
                    AdventureLeg(ride: true, points: [at(1000, 0), at(5000, 3000)]),
                    AdventureLeg(ride: false, points: [at(5000, 3000), at(5600, 3000)])]
        let shape = RouteShape(legs)
        #expect(shape.ridden.first == false && shape.ridden.last == false && shape.ridden.contains(true))
        for zoom in [1.0, 6, 24] {
            let line = meters(shape.points(metersPerPoint: zoom))
            let pieces = zip(line, line.dropFirst()).map { $1 - $0 }.filter { simd_length($0) > 0.5 }
            let turns = zip(pieces, pieces.dropFirst()).map { a, b in
                abs(atan2(a.x * b.y - a.y * b.x, simd_dot(a, b)))
            }
            #expect(turns.max()! < 0.45, "at \(zoom)")
        }
    }

    @Test func crossesTheDateLine() {
        let shape = RouteShape([AdventureLeg(ride: false, points: [SIMD2(179.995, 0), SIMD2(-179.995, 0)])])
        for level in shape.levels {
            #expect(zip(level, level.dropFirst()).allSatisfy { $1.x >= $0.x && $1.x - $0.x < 0.02 })
            #expect(abs(level.last!.x - 180.005) < 1e-9)
        }
    }

    @Test func twoPointsOrOne() {
        let two = walk([(0, 0), (10, 0)])
        #expect(two.levels[0].count == 2 && two.ridden == [false])
        #expect(walk([(5, 5)]).levels[0].count == 1)
        #expect(walk([(5, 5), (5, 5)]).levels[0].count == 1)
        #expect(RouteShape([]).levels.isEmpty && RouteShape([]).doubled.isEmpty)
    }
}
