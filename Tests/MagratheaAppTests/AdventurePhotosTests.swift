import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

struct AdventurePhotosTests {
    /// A tenth of a mile to the point or so, near the middle of the map.
    private let scale = 1_000.0, start = MKMapPoint(.init(latitude: 38, longitude: -120))

    private func at(_ x: Double, _ y: Double) -> MKMapPoint { MKMapPoint(x: start.x + x * scale, y: start.y + y * scale) }

    private func cluster(_ rank: Int, _ point: MKMapPoint, count: Int = 2) -> PhotoClusters.Cluster {
        let photos = (0..<count).map { photo("\(rank)-\($0)", point.coordinate.latitude, point.coordinate.longitude, at: date()) }
        return .init(cover: photos[0], second: nil, center: point, photos: photos, radius: 10, rank: rank)
    }

    /// Points on screen from the start of the route.
    private func place(_ cluster: PhotoClusters.Cluster) -> CGPoint {
        CGPoint(x: remainder(cluster.center.x - start.x, MKMapSize.world.width) / scale, y: (cluster.center.y - start.y) / scale)
    }

    private func check(_ placed: [PhotoClusters.Cluster], beside line: [CGPoint]) {
        let half = AdventurePhotos.card / 2, cards = placed.map { CGRect(origin: place($0), size: .zero).insetBy(dx: -half, dy: -half) }
        for (i, card) in cards.enumerated() {
            #expect(!cards.dropFirst(i + 1).contains { $0.intersects(card) }, "Thumbnails don't overlap")
            for (a, b) in zip(line, line.dropFirst()) {
                for step in 0...200 {
                    let t = Double(step) / 200, p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                    #expect(!card.contains(p), "None are on the route")
                }
            }
        }
    }

    @Test func thumbnailsGoAroundTheRouteCloseToWhereTheyWereTaken() {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 680, y: 0), CGPoint(x: 680, y: 425)]
        let clusters = (0..<8).map { cluster($0, at(Double($0) * 80, 0)) } + (1...5).map { cluster(10 + $0, at(680, Double($0) * 80)) }
        let placed = AdventurePhotos.place(clusters, beside: line.map { at($0.x, $0.y) }, scale: scale)
        check(placed, beside: line)
        #expect(placed.count >= 10, "Most have room: \(placed.count)")
        #expect(placed.flatMap(\.photos).count == clusters.flatMap(\.photos).count, "No photo is left out")
        for item in placed {
            let from = clusters.first { $0.rank == item.rank }!, a = place(from), b = place(item)
            #expect(hypot(a.x - b.x, a.y - b.y) <= 131)
        }
        // The same however they're listed.
        let again = AdventurePhotos.place(clusters.reversed(), beside: line.map { at($0.x, $0.y) }, scale: scale)
        #expect(placed.map(\.rank) == again.map(\.rank) && placed.map(place) == again.map(place))
    }

    @Test func eachIsTiedToWhereItWasTakenAtEveryZoom() throws {
        let line = [at(0, 0), at(400, 0), at(400, 300)]
        // Farther out, the line cuts the corner.
        let farther = [at(0, 0), at(360, 40), at(400, 300)]
        let placed = AdventurePhotos.place([cluster(0, at(100, 12)), cluster(1, at(390, 150)), cluster(2, at(-30, 5))], beside: line,
                                           drawings: [line, farther], scale: scale)
        func spots(_ rank: Int) throws -> [CGPoint] {
            try #require(placed.first { $0.rank == rank }).spots.map { CGPoint(x: (($0.x - start.x) / scale).rounded(), y: (($0.y - start.y) / scale).rounded()) }
        }
        #expect(try spots(0) == [CGPoint(x: 100, y: 0), CGPoint(x: 90, y: 10)])
        #expect(try spots(1) == [CGPoint(x: 400, y: 150), CGPoint(x: 380, y: 170)])
        #expect(try spots(2) == [.zero, .zero])
    }

    @Test func crowdedOnesBecomeDotsAndNoneAreLost() {
        let clusters = (0..<60).map { cluster($0, at(Double($0 % 6) * 9, Double($0 / 6) * 9)) }
        let line = [CGPoint(x: -20, y: 40), CGPoint(x: 90, y: 40)]
        let placed = AdventurePhotos.place(clusters, beside: line.map { at($0.x, $0.y) }, scale: scale)
        let cards = placed.filter { !$0.isRouteDot }
        let dots = placed.filter(\.isRouteDot)
        check(cards, beside: line)
        #expect(cards.map(\.rank) == [0, 41], "The best photos that have room")
        #expect(dots.count > 1 && dots.count < 10)
        #expect(dots.allSatisfy { abs(place($0).y - 40) < 0.01 })
        #expect(Set(placed.flatMap(\.photos)).count == 120)
    }

    @Test func aRouteAcrossTheDateLineKeepsItsPhotosBeside() {
        let edge = MKMapPoint(x: MKMapSize.world.width - 50 * scale, y: start.y)
        let line = [edge, MKMapPoint(x: edge.x + 200 * scale, y: edge.y)]
        let past = cluster(0, MKMapPoint(x: 100 * scale, y: start.y))
        let placed = AdventurePhotos.place([past], beside: line, scale: scale)
        #expect(placed.count == 1)
        #expect(placed[0].center.x >= 0 && placed[0].center.x < MKMapSize.world.width)
        #expect(abs(placed[0].center.y - start.y) / scale > AdventurePhotos.card / 2)
    }
}
