#if os(macOS)
import MagratheaKit
import MapKit

/// A few photos that stand for a trip while the map's too far out for the rest: one from each part of a city, or each
/// place on a journey. They wait out in the fog, clear of the neon, each with a line to where it was taken.
enum TripPhotos {
    static let card = AdventurePhotos.card, gap = 14.0
    private static let most = 6
    /// From where it was taken to the middle of its thumbnail, in points: far enough for the line to show.
    private static let near = 60.0, farthest = 270.0

    /// Somewhere the trip was to, and its photos, the best first.
    struct Stop: Sendable {
        let point: MKMapPoint
        let photos: [Photo]
    }

    /// The map as it came to rest, in points from its top left corner.
    struct Scene: Sendable {
        let rect: MKMapRect
        /// Points per map unit.
        let scale: Double
        /// What nothing covers.
        let sight: CGRect
        /// The time slider, a journey's names and the like, inside that.
        let blocked: [CGRect]
        /// Along a journey's line, every few points.
        var line: [CGPoint] = []
        /// Where a city's streets have cleared the fog.
        var atmosphere: Atmosphere?

        fileprivate func point(_ place: MKMapPoint) -> CGPoint { rect.point(of: place, scale: scale) }
        fileprivate func place(_ point: CGPoint) -> MKMapPoint {
            MKMapPoint(x: wrappedX(rect.minX + point.x / scale), y: rect.minY + point.y / scale)
        }
        /// Whether a place is in sight.
        func shows(_ place: MKMapPoint) -> Bool {
            let point = point(place)
            return sight.insetBy(dx: 8, dy: 8).contains(point) && !blocked.contains { $0.contains(point) }
        }
    }

    private struct Pick {
        let photo: Photo
        let place: MKMapPoint
        let dot: CGPoint
        /// One more at a place that has one already. It's left out if it would be in the way.
        var isExtra = false
        var card: CGPoint?
    }

    /// One city's photos, the best first.
    static func make(_ photos: [Photo], in scene: Scene) -> [PhotoClusters.Cluster] {
        let seen = photos.filter { CLLocationCoordinate2DIsValid($0.coordinate) && scene.shows(MKMapPoint($0.coordinate)) }
        // Where you stopped, not from the car on the way there.
        let stops = Set(Places.stops(photos).map(\.id))
        let still = seen.filter { stops.contains($0.id) }
        let picks = representatives(of: still.isEmpty ? seen : still, count: most, scene: scene).map { photo in
            let place = MKMapPoint(photo.coordinate)
            return Pick(photo: photo, place: place, dot: scene.point(place))
        }
        return arrange(picks, lit: seen.map { scene.point(MKMapPoint($0.coordinate)) }, in: scene)
    }

    /// A trip to several places, with each one's photos at its dot.
    static func make(_ stops: [Stop], in scene: Scene) -> [PhotoClusters.Cluster] {
        let seen = stops.filter { scene.shows($0.point) && !$0.photos.isEmpty }
        let each = max(1, min(3, most / max(1, seen.count))), dots = seen.map { scene.point($0.point) }
        let picks = seen.indices.map { i in
            // Only one for places close together, or there's no telling whose they are.
            let isCrowded = dots.indices.contains { $0 != i && hypot(dots[$0].x - dots[i].x, dots[$0].y - dots[i].y) < 70 }
            return representatives(of: seen[i].photos, count: isCrowded ? 1 : each, scene: nil).enumerated().map { n, photo in
                Pick(photo: photo, place: seen[i].point, dot: dots[i], isExtra: n > 0)
            }
        }
        // Every place gets one before any gets another.
        return arrange((0..<each).flatMap { n in picks.compactMap { $0.indices.contains(n) ? $0[n] : nil } }, lit: scene.line, in: scene)
    }

    /// The best photo from each of the places with the most of them, as far apart as they come. `scene` is nil for photos
    /// that are all in one spot on the map, which are told apart by neighborhood instead.
    private static func representatives(of photos: [Photo], count: Int, scene: Scene?) -> [Photo] {
        guard let first = photos.first else { return [] }
        let shots = PhotoClusters.Shots(photos)
        let unit = scene.map { 1 / $0.scale } ?? 25 * MKMapPointsPerMeterAtLatitude(first.latitude)
        var groups: [PhotoClusters.Cluster] = []
        // Closer together only if there'd be hardly any otherwise.
        for reach in [96.0, 66, 46, 32, 22, 14, 8] {
            let next = PhotoClusters.make(shots, reach: reach * unit, since: nil)
            if next.count > groups.count { groups = next }
            if groups.count >= count { break }
        }
        var chosen: [PhotoClusters.Cluster] = []
        // A place on a journey is known by its best photo of all.
        if scene == nil, let best = groups.firstIndex(where: { $0.cover == first }) { chosen.append(groups.remove(at: best)) }
        while chosen.count < count, !groups.isEmpty {
            func worth(_ group: PhotoClusters.Cluster) -> Double {
                let away = chosen.map { hypot(remainder($0.center.x - group.center.x, MKMapSize.world.width), $0.center.y - group.center.y) / unit }.min() ?? 0
                return log2(1 + Double(group.photos.count)) + min(away, 240) / 60
            }
            let best = groups.indices.max { (worth(groups[$0]), -groups[$0].rank) < (worth(groups[$1]), -groups[$1].rank) }!
            chosen.append(groups.remove(at: best))
        }
        var found = chosen.map(\.cover)
        // All in one spot, other moments there do.
        for photo in photos where found.count < min(3, count) {
            if found.allSatisfy({ abs($0.date.timeIntervalSince(photo.date)) > 1_800 }) { found.append(photo) }
        }
        return found
    }

    /// Finds each a place in the fog, as near as it can be. `lit` is what they shouldn't be in front of.
    private static func arrange(_ picks: [Pick], lit: [CGPoint], in scene: Scene) -> [PhotoClusters.Cluster] {
        guard !picks.isEmpty else { return [] }
        struct Cell: Hashable { let x, y: Int }
        // One point stands for all those within a few of it.
        let light = Array(Dictionary(lit.map { (Cell(x: Int(($0.x / 8).rounded(.down)), y: Int(($0.y / 8).rounded(.down))), $0) }, uniquingKeysWith: { first, _ in first })
            .sorted { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }.map(\.value))
        let middle = light.isEmpty ? CGPoint(x: scene.sight.midX, y: scene.sight.midY)
            : CGPoint(x: light.reduce(0) { $0 + $1.x } / Double(light.count), y: light.reduce(0) { $0 + $1.y } / Double(light.count))
        let half = card / 2, room = scene.sight.insetBy(dx: half + 12, dy: half + 12)
        func box(_ center: CGPoint, _ more: Double = 0) -> CGRect {
            CGRect(x: center.x, y: center.y, width: 0, height: 0).insetBy(dx: -half - more, dy: -half - more)
        }
        let given = picks
        var picks = given

        func cost(of center: CGPoint, for i: Int, away: Double) -> Double {
            let dot = picks[i].dot, frame = box(center)
            var cost = away / 110
            // In the fog, not only off the neon.
            var covered = 0, clear = Double.infinity
            for point in light {
                let x = max(0, abs(point.x - center.x) - half), y = max(0, abs(point.y - center.y) - half)
                if x == 0, y == 0 { covered += 1 } else { clear = min(clear, hypot(x, y)) }
            }
            if covered > 0 { cost += 1.6 + 0.25 * Double(covered) } else { cost += 0.7 * max(0, 1 - clear / 34) }
            if let atmosphere = scene.atmosphere {
                let corners = [(-0.8, -0.8), (0.8, -0.8), (0, 0), (-0.8, 0.8), (0.8, 0.8)]
                cost += 1.4 * corners.reduce(0) { $0 + atmosphere.clearing(at: scene.place(CGPoint(x: center.x + $1.0 * half, y: center.y + $1.1 * half))) } / 5
            }
            for box in scene.blocked where !box.contains(dot) && crosses(dot, center, box) { cost += 2.5 }
            // Out, away from the rest.
            let out = CGPoint(x: dot.x - middle.x, y: dot.y - middle.y), far = hypot(out.x, out.y)
            if far > 6 { cost -= 0.4 * ((center.x - dot.x) * out.x + (center.y - dot.y) * out.y) / (far * away) }
            for (j, other) in picks.enumerated() where j != i {
                if frame.insetBy(dx: -9, dy: -9).contains(other.dot) { cost += 6 }
                guard let place = other.card else { continue }
                if abs(place.x - center.x) < card + gap, abs(place.y - center.y) < card + gap { return .infinity }
                if crosses(dot, center, box(place, 3)) || crosses(other.dot, place, box(center, 3)) { cost += 6 }
                if meet(dot, center, other.dot, place) { cost += 3 }
            }
            return cost
        }

        /// Each takes the best there is, then they all look again with the others in place. Returns how good it is all together.
        func settle(_ order: [Int]) -> Double {
            picks = given
            var costs = [Double](repeating: 0, count: picks.count)
            for pass in 0..<4 {
                var moved = false
                for i in order {
                    let dot = picks[i].dot, most = picks[i].isExtra ? 2.7 : 6
                    var best: (center: CGPoint, cost: Double)?
                    for away in stride(from: near, through: farthest, by: 14) {
                        for turn in 0..<36 {
                            let angle = Double(turn) * .pi / 18, center = CGPoint(x: dot.x + cos(angle) * away, y: dot.y + sin(angle) * away)
                            guard room.contains(center), !scene.blocked.contains(where: { $0.intersects(box(center, 5)) }) else { continue }
                            let cost = cost(of: center, for: i, away: away)
                            if cost < best?.cost ?? most { best = (center, cost) }
                        }
                    }
                    costs[i] = best?.cost ?? most
                    if best?.center != picks[i].card { (picks[i].card, moved) = (best?.center, true) }
                }
                if pass > 0, !moved { break }
            }
            return costs.reduce(0, +)
        }

        // The first can take the only spot that suits the last.
        let forward = settle(Array(picks.indices)), first = picks
        if settle(picks.indices.reversed()) >= forward - 0.01 { picks = first }
        return picks.enumerated().compactMap { i, pick in
            pick.card.map { .init(cover: pick.photo, second: nil, center: scene.place($0), photos: [pick.photo], radius: 0, rank: i, spots: [pick.place]) }
        }
    }

    /// Whether two lines cross. Ones from the same dot don't.
    private static func meet(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> Double { (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) }
        return side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0
    }

    private static func crosses(_ a: CGPoint, _ b: CGPoint, _ box: CGRect) -> Bool {
        if box.contains(a) || box.contains(b) { return true }
        let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
        return meet(a, b, corners[0], corners[2]) || meet(a, b, corners[1], corners[3])
    }
}
#endif
