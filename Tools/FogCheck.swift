// Clear fog always has a visible reason. Builds the fog for made-up photos, and looks around every clear spot for a lit
// street, a dot or a photo, at several zooms. Part of the smoke test; `MagratheaSmoke --fog` runs it alone, without a window.
import Foundation
import MagratheaKit
import MapKit

enum FogCheck {
    @MainActor static func run() throws {
        final class Tally: @unchecked Sendable {
            let lock = NSLock()
            var failures = 0, errors: [String] = []
        }
        let catalog = CityCatalog(), tally = Tally(), queue = OperationQueue()
        // A few at a time: each builds a whole city.
        queue.maxConcurrentOperationCount = 8
        for id in ["SanFrancisco", "Boston", "MexicoCity", "BayArea"] {
            guard let city = catalog.cities.first(where: { $0.id == id }), let url = city.fileURL else { continue }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let network = try StreetNetwork(data: data)
            for (name, photos) in cases(in: city, network.segments) {
                queue.addOperation {
                    do {
                        let history = try StreetHistory(city: city, network: network, photos: photos)
                        let overlay = StreetOverlay(segments: history.segments, visits: history.visits, cutoff: nil, referenceDate: .now, selected: [],
                                                    geometry: history.geometry, places: history.places, explored: history.explored)
                        let failed = check(overlay.atmosphere, photos, "\(city.title), \(name)", explored: history.explored)
                        tally.lock.withLock { tally.failures += failed }
                    } catch {
                        tally.lock.withLock { tally.errors.append("\(city.title), \(name): \(error)") }
                    }
                }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        // Said this way, because an optimized build keeps a precondition's message to itself.
        if tally.failures > 0 || !tally.errors.isEmpty {
            for error in tally.errors { print("FAILED. \(error)") }
            print("FAILED. Clear fog with nothing to see, in \(tally.failures) views")
            exit(1)
        }
    }

    /// Made-up trips. The same ones every time.
    private static func cases(in city: City, _ segments: StreetSegments) -> [(String, [Photo])] {
        var seed: UInt64 = 0x2545_F491_4F6C_DD1D
        func random() -> Double {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(seed % 1_000_000) / 1_000_000
        }
        let middle = city.region.center
        let north = 1 / 111_000.0, east = north / cos(middle.latitude * .pi / 180)
        var count = 0
        func photo(_ latitude: Double, _ longitude: Double, _ time: Double) -> Photo {
            count += 1
            return Photo(id: "\(count)", date: Date(timeIntervalSince1970: 1_500_000_000 + time), latitude: latitude, longitude: longitude, kind: .image)
        }
        let inside = segments.filter { !$0.outside && !$0.points.isEmpty }
        func onStreet(near place: CLLocationCoordinate2D, within meters: Double) -> [SIMD2<Double>] {
            inside.compactMap { segment in
                let point = segment.points[0]
                return hypot((point[1] - place.latitude) / north, (point[0] - place.longitude) / east) < meters ? point : nil
            }
        }
        /// Somewhere a way from any street, if there is one.
        func offStreet() -> CLLocationCoordinate2D {
            var best = middle, gap = 0.0
            for _ in 0..<60 {
                let box = city.bounds
                let latitude = box.south + (box.north - box.south) * random(), longitude = box.west + (box.east - box.west) * random()
                let place = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                var closest = 3_000.0
                for (i, segment) in inside.enumerated() where i % 3 == 0 {
                    closest = min(closest, hypot((segment.points[0][1] - place.latitude) / north, (segment.points[0][0] - place.longitude) / east))
                }
                if closest > gap, closest < 2_900 { (best, gap) = (place, closest) }
            }
            return best
        }
        /// An outing on foot: photos a few minutes apart along nearby streets.
        func outing(_ place: CLLocationCoordinate2D, within meters: Double, photos: Int, day: Int) -> [Photo] {
            let near = onStreet(near: place, within: meters).sorted { $0[0] < $1[0] }
            guard !near.isEmpty else { return [] }
            return (0..<photos).map { i in
                let point = near[i * near.count / photos]
                return photo(point[1], point[0], Double(day) * 86_400 + Double(i) * 200)
            }
        }
        /// Photos around a spot with no streets, over a few hours.
        func gathering(_ place: CLLocationCoordinate2D, spread meters: Double, photos: Int, day: Int, apart: Double) -> [Photo] {
            (0..<photos).map { i in
                photo(place.latitude + (random() - 0.5) * meters * north, place.longitude + (random() - 0.5) * meters * east, Double(day) * 86_400 + Double(i) * apart)
            }
        }
        let wild = offStreet(), other = offStreet()
        // Ten photos, a few seconds apart, going 8 meters a second.
        var ferry: [Photo] = []
        for i in 0..<10 {
            let step = Double(i)
            ferry.append(photo(wild.latitude + step * 80 * north, wild.longitude, step * 10))
        }
        var train: [Photo] = []
        for i in 0..<7 {
            let step = Double(i)
            let latitude: Double = middle.latitude - 0.05 + step * 0.016
            let longitude: Double = middle.longitude - 0.06 + step * 0.02
            train.append(photo(latitude, longitude, step * 3_000))
        }
        var walked: [Photo] = []
        for day in 0..<40 {
            let place = CLLocationCoordinate2D(latitude: middle.latitude + (random() - 0.5) * 0.06, longitude: middle.longitude + (random() - 0.5) * 0.07)
            walked += outing(place, within: 900, photos: 60, day: day * 3)
        }
        var trip: [Photo] = outing(middle, within: 700, photos: 40, day: 1)
        trip += outing(middle, within: 1_800, photos: 30, day: 2)
        trip += gathering(wild, spread: 1_600, photos: 25, day: 2, apart: 500)
        trip += gathering(other, spread: 150, photos: 2, day: 3, apart: 60)
        let aside = CLLocationCoordinate2D(latitude: middle.latitude + 0.03, longitude: middle.longitude + 0.03)
        trip += gathering(aside, spread: 60, photos: 1, day: 3, apart: 1)
        walked += gathering(wild, spread: 900, photos: 20, day: 7, apart: 300)
        let cases: [(String, [Photo])] = [
            ("one photo", outing(middle, within: 500, photos: 1, day: 0)),
            ("one photo off the streets", gathering(wild, spread: 10, photos: 1, day: 0, apart: 1)),
            ("three photos", gathering(wild, spread: 100, photos: 3, day: 0, apart: 4_000)),
            ("a train", train),
            ("a ferry", ferry),
            ("a day in a neighborhood", outing(middle, within: 700, photos: 80, day: 0)),
            ("an afternoon off the streets", gathering(wild, spread: 2_400, photos: 60, day: 0, apart: 240)),
            ("a short trip", trip),
            ("a well-walked city", walked),
        ]
        return cases
    }

    /// How many zooms have somewhere clear with nothing to explain it.
    static func check(_ fog: Atmosphere, _ photos: [Photo], _ name: String, explored: Double) -> Int {
        guard fog.width > 1 else { return 0 }
        let cell = fog.size.width / Double(fog.width)
        let meter = 1 / MKMetersPerMapPointAtLatitude(MKMapPoint(x: fog.origin.x, y: fog.origin.y + fog.size.height / 2).coordinate.latitude)
        // Everything in squares of `bin`, to find what's near.
        let bin = 500 * meter
        struct Square: Hashable { let x, y: Int }
        func square(_ p: MKMapPoint) -> Square { Square(x: Int((p.x / bin).rounded(.down)), y: Int((p.y / bin).rounded(.down))) }
        func binned(_ points: [MKMapPoint]) -> [Square: [MKMapPoint]] { Dictionary(grouping: points, by: square) }
        func near(_ point: MKMapPoint, _ reach: Double, _ bins: [Square: [MKMapPoint]]) -> Bool {
            let span = Int((reach / bin).rounded(.up)), at = square(point)
            for x in at.x - span...at.x + span {
                for y in at.y - span...at.y + span {
                    for other in bins[Square(x: x, y: y)] ?? [] where hypot(other.x - point.x, other.y - point.y) < reach { return true }
                }
            }
            return false
        }
        var lit: [MKMapPoint] = []
        for strand in fog.strands where strand.warmth > 0 {
            let a = MKMapPoint(x: fog.origin.x + Double(strand.ax), y: fog.origin.y + Double(strand.ay))
            let b = MKMapPoint(x: fog.origin.x + Double(strand.bx), y: fog.origin.y + Double(strand.by))
            let steps = max(1, Int(hypot(b.x - a.x, b.y - a.y) / (100 * meter)))
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                lit.append(MKMapPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        let streets = binned(lit), taken = binned(photos.map { MKMapPoint($0.coordinate) })

        // Where the fog is mostly clear: by the grid, or by a light of its own out of town.
        var clear: [MKMapPoint] = []
        fog.pixels.withUnsafeBytes { bytes in
            for y in stride(from: 0, to: fog.height, by: 2) {
                for x in stride(from: 0, to: fog.width, by: 2) where bytes[(y * fog.width + x) * 2] > 127 {
                    clear.append(MKMapPoint(x: fog.origin.x + (Double(x) + 0.5) * cell, y: fog.origin.y + (Double(y) + 0.5) * cell))
                }
            }
        }
        for beacon in fog.beacons where beacon.clear > 0.62 {
            let spread = Double(beacon.reach) * 0.6, reach = spread * sqrt(2 * log(Double(beacon.clear) / 0.62))
            let center = MKMapPoint(x: fog.origin.x + Double(beacon.x), y: fog.origin.y + Double(beacon.y))
            for x in -4...4 {
                for y in -4...4 where x * x + y * y <= 16 {
                    clear.append(MKMapPoint(x: center.x + Double(x) / 4 * reach, y: center.y + Double(y) / 4 * reach))
                }
            }
        }

        var failures = 0, report: [String] = []
        // Kilometers from top to bottom of an 800-point view.
        for height in [0.5, 1.2, 2.3, 4.0, 8.0, 20.0, 45.0] {
            let scale = 800 / (height * 1_000 * meter)
            // What's close enough to be what a clearing is for: in the same neighborhood, or farther out, on screen from the
            // middle of the view.
            let reach = max(850, height * 500) * meter
            let dots = height > 1.5 ? (fog.dots?.items ?? []).filter { $0.power != nil && scale > $0.from }.map(\.place) : []
            let marks = binned(dots)
            let unexplained = clear.filter { point in
                !near(point, reach, streets) && !near(point, reach, marks)
                    && !(height < 3 && near(point, reach, taken))
                    // The spot itself, where you only took a photo or two.
                    && !near(point, 250 * meter, taken)
            }
            if !unexplained.isEmpty {
                failures += 1
                report.append("\(height) km: \(unexplained.count) of \(clear.count)")
            }
        }
        print("Fog, \(name) (\(Int(explored * 100))% explored, \(clear.count) clear): \(report.isEmpty ? "fine" : report.joined(separator: ", "))")
        return failures
    }
}
