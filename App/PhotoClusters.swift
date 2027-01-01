import MagratheaKit
import MapKit

/// Which photos go behind which thumbnail on the map. It's all worked out from the photos and how far in you are,
/// never from what was on screen before, so the same place looks the same however you got there.
struct PhotoClusters: Sendable {
    /// Photos taken as nearly one shot, which stay together. Built once for a library.
    struct Shots: Sendable {
        fileprivate struct Frame: Sendable {
            let photo: Photo
            /// Its place in the library, which lists the best first.
            let rank: Int
        }
        /// Best frame first.
        fileprivate let shots: [[Frame]]

        init(_ photos: [Photo]) {
            let valid = photos.filter { CLLocationCoordinate2DIsValid($0.coordinate) }
            let ranks = Dictionary(valid.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
            shots = Moments.bursts(valid).map { burst in
                burst.map { Frame(photo: $0, rank: ranks[$0.id]!) }.sorted { $0.rank < $1.rank }
            }
        }
    }

    struct Cluster: Sendable {
        /// The best shot here, and the next best if that one can't be used.
        let cover: Photo
        let second: Photo?
        /// Where the thumbnail goes: where the most photos are, which needn't be where the cover was taken.
        let center: MKMapPoint
        let photos: [Photo]
        /// How far they reach, in meters.
        let radius: Double
        /// The cover's place in the library.
        let rank: Int
        /// Where it is on an adventure's route, once for each drawing of the line.
        var spots: [MKMapPoint] = []
        #if os(macOS)
        /// The zoom of the first of those drawings, in meters per point.
        var finest = RouteShape.closest
        /// A crowded stop stays on the route as a dot instead of taking up room beside it.
        var isRouteDot = false
        var routePlace: Double?
        #endif
    }

    /// Zoom comes in steps, a quarter of a doubling apart, so a hair's difference doesn't regroup anything.
    static func level(scale: Double) -> Int { Int((log2(scale) * 4 - 1e-6).rounded(.up)) }

    /// How far a photo can be from its thumbnail at a level, in map units. On screen it's never more than `points`,
    /// and no less than five sixths of that.
    static func reach(level: Int, points: Double) -> Double { points * pow(2, Double(level - 1) / 4) }

    private struct Cell: Hashable { let x, y: Int }
    /// Squares around the world, at least `side` across, that meet exactly at the date line.
    private struct Grid {
        let columns: Int
        let side: Double
        init(atLeast side: Double) {
            columns = max(1, Int(MKMapSize.world.width / side))
            self.side = MKMapSize.world.width / Double(columns)
        }
        func cell(_ point: MKMapPoint) -> Cell {
            Cell(x: min(columns - 1, Int(wrappedX(point.x) / side)), y: Int(point.y / side))
        }
        /// The square and the eight next to it. It's asked for every photo, so without making a list of them.
        func around(_ cell: Cell, _ each: (Cell) -> Void) {
            for x in -1...1 {
                for y in -1...1 { each(Cell(x: (cell.x + x + columns) % columns, y: cell.y + y)) }
            }
        }
    }

    private static func distance(_ a: MKMapPoint, _ b: MKMapPoint) -> Double {
        max(abs(remainder(a.x - b.x, MKMapSize.world.width)), abs(a.y - b.y))
    }

    /// Thumbnails go where photos are thickest first, and no two closer than nearly `reach`, so each photo taken since
    /// `cutoff` is within `reach` of one. It joins the nearest.
    static func make(_ shots: Shots, reach: Double, since cutoff: Date?) -> [Cluster] {
        let since = cutoff ?? .distantPast
        let members = shots.shots.compactMap { shot -> [Shots.Frame]? in
            let kept = cutoff == nil ? shot : shot.filter { $0.photo.date >= since }
            return kept.isEmpty ? nil : kept
        }
        let points = members.map { MKMapPoint($0[0].photo.coordinate) }
        guard !Task.isCancelled else { return [] }

        // Tiny squares stand for the spots, and bigger ones say how busy it is around each.
        let fine = Grid(atLeast: reach / 16)
        var spots: [Cell: (count: Int, best: Int)] = [:]
        for (i, point) in points.enumerated() {
            if i.isMultiple(of: 1024), Task.isCancelled { return [] }
            let cell = fine.cell(point)
            guard let spot = spots[cell] else { spots[cell] = (1, i); continue }
            spots[cell] = (spot.count + 1, members[i][0].rank < members[spot.best][0].rank ? i : spot.best)
        }
        let coarse = Grid(atLeast: reach / 4)
        var busy: [Cell: Int] = [:]
        // Whole numbers, so the order of adding can't change the sum. A square root keeps one long shoot from
        // outweighing everywhere else.
        func weight(_ count: Int) -> Int { Int(Double(count).squareRoot() * 1_000) }
        for spot in spots.values { busy[coarse.cell(points[spot.best]), default: 0] += weight(spot.count) }
        let ordered = spots.values.map { spot in
            var around = 0
            coarse.around(coarse.cell(points[spot.best])) { around += busy[$0] ?? 0 }
            return (around: around, spot: spot)
        }.sorted {
            ($0.around, $0.spot.count, -members[$0.spot.best][0].rank) > ($1.around, $1.spot.count, -members[$1.spot.best][0].rank)
        }

        let near = Grid(atLeast: reach)
        var centers: [MKMapPoint] = []
        var placed: [Cell: [Int]] = [:]
        // A spot's photos can be a tiny square from the point that stands for it.
        let apart = reach - fine.side
        for (i, entry) in ordered.enumerated() {
            if i.isMultiple(of: 1024), Task.isCancelled { return [] }
            let point = points[entry.spot.best], cell = near.cell(point)
            var clear = true
            near.around(cell) { clear = clear && (placed[$0]?.allSatisfy { distance(centers[$0], point) >= apart } ?? true) }
            guard clear else { continue }
            placed[cell, default: []].append(centers.count)
            centers.append(point)
        }

        var groups = [[Int]](repeating: [], count: centers.count)
        var farthest = [Double](repeating: 0, count: centers.count)
        for (i, point) in points.enumerated() {
            if i.isMultiple(of: 1024), Task.isCancelled { return [] }
            var nearest = -1, best = Double.infinity
            near.around(near.cell(point)) { cell in
                for center in placed[cell] ?? [] {
                    let gap = distance(centers[center], point)
                    if gap < best || gap == best && center < nearest { (nearest, best) = (center, gap) }
                }
            }
            groups[nearest].append(i)
            farthest[nearest] = max(farthest[nearest], best)
        }

        return centers.indices.compactMap { c in
            var first: Shots.Frame?, second: Shots.Frame?
            var photos: [Photo] = []
            for i in groups[c] {
                photos.append(contentsOf: members[i].lazy.map(\.photo))
                let frame = members[i][0]
                if frame.rank < first?.rank ?? .max { (first, second) = (frame, first) }
                else if frame.rank < second?.rank ?? .max { second = frame }
            }
            guard let first else { return nil }
            return Cluster(cover: first.photo, second: second?.photo, center: centers[c], photos: photos,
                           radius: farthest[c] * MKMetersPerMapPointAtLatitude(centers[c].coordinate.latitude), rank: first.rank)
        }
    }
}

func wrappedX(_ x: Double) -> Double {
    let width = MKMapSize.world.width
    let value = x.truncatingRemainder(dividingBy: width)
    return value < 0 ? value + width : value
}
