import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

/// The few photos that stand for a trip from far out.
struct TripPhotosTests {
    /// A window on the map, 50 m to a point, with a slider in its bottom right corner.
    private let middle = MKMapPoint(CLLocationCoordinate2D(latitude: 38, longitude: -120))
    private var scale: Double { 1 / (50 * MKMapPointsPerMeterAtLatitude(38)) }

    private func scene(names: [CGRect] = [], line: [CGPoint] = [], atmosphere: Atmosphere? = nil) -> TripPhotos.Scene {
        let size = CGSize(width: 1_200, height: 800)
        let rect = MKMapRect(x: middle.x - size.width / 2 / scale, y: middle.y - size.height / 2 / scale, width: size.width / scale, height: size.height / scale)
        return .init(rect: rect, scale: scale, sight: CGRect(x: 600, y: 0, width: 600, height: 800),
                     blocked: [CGRect(x: 1_100, y: 600, width: 100, height: 200)] + names, line: line, atmosphere: atmosphere)
    }

    /// Where a point of the window is.
    private func place(_ x: Double, _ y: Double) -> MKMapPoint { MKMapPoint(x: middle.x + (x - 600) / scale, y: middle.y + (y - 400) / scale) }

    private func shots(_ id: String, _ x: Double, _ y: Double, count: Int = 12, day: Int = 0, apart: Double = 600) -> [Photo] {
        let at = place(x, y).coordinate
        return (0..<count).map { i in
            photo("\(id)-\(i)", at.latitude + Double(i % 4) * 0.0004, at.longitude + Double(i / 4) * 0.0004, at: date(2024, 5, 2 + day).addingTimeInterval(Double(i) * apart))
        }
    }

    private func layout(_ clusters: [PhotoClusters.Cluster], in scene: TripPhotos.Scene) -> [(dot: CGPoint, card: CGRect)] {
        clusters.map { cluster in
            let card = scene.rect.point(of: cluster.center, scale: scene.scale), half = TripPhotos.card / 2
            return (scene.rect.point(of: cluster.spots[0], scale: scene.scale), CGRect(x: card.x - half, y: card.y - half, width: half * 2, height: half * 2))
        }
    }

    private func expectClear(_ clusters: [PhotoClusters.Cluster], in scene: TripPhotos.Scene, of lit: [CGPoint]) {
        let layout = layout(clusters, in: scene)
        for (i, one) in layout.enumerated() {
            #expect(scene.sight.contains(one.card), "In sight")
            #expect(!scene.blocked.contains { $0.intersects(one.card) }, "Not behind the slider or over a name")
            #expect(!lit.contains(where: one.card.contains), "Off the neon")
            #expect(!one.card.insetBy(dx: -8, dy: -8).contains(one.dot), "Its line shows")
            for other in layout[(i + 1)...] { #expect(!other.card.insetBy(dx: -8, dy: -8).intersects(one.card), "Apart from each other") }
        }
    }

    @Test func eachNeighborhoodGetsAPhotoOutInTheFog() {
        let places = [(700.0, 300.0), (860, 200), (1_000, 420), (820, 560)], scene = scene()
        let photos = places.enumerated().flatMap { i, at in shots("part\(i)", at.0, at.1, day: i) }
        let found = TripPhotos.make(photos, in: scene)
        #expect(Set(found.prefix(4).map { $0.cover.id.prefix(5) }).count == 4, "One from each before any other")
        #expect(found.count <= 6 && found.allSatisfy { $0.photos == [$0.cover] })
        for cluster in found { #expect(cluster.spots[0].distance(to: MKMapPoint(cluster.cover.coordinate)) < 1, "The dot's where it was taken") }
        expectClear(found, in: scene, of: photos.map { scene.rect.point(of: MKMapPoint($0.coordinate), scale: scene.scale) })
        #expect(found.map(\.cover) == TripPhotos.make(photos, in: scene).map(\.cover) && layout(found, in: scene).map(\.card) == layout(TripPhotos.make(photos, in: scene), in: scene).map(\.card))
    }

    @Test func theyKeepToTheSideThatIsFoggedOver() {
        // The streets have cleared everything east of the photos, or west.
        for east in [true, false] {
            let corner = place(600, 0), end = place(1_200, 800)
            var pixels = Data(count: 64 * 64 * 2)
            for y in 0..<64 { for x in 0..<64 where (x >= 32) == east { pixels[(y * 64 + x) * 2] = 255 } }
            let cleared = Atmosphere(pixels: pixels, width: 64, height: 64, origin: corner, size: .init(width: end.x - corner.x, height: end.y - corner.y), strands: [], beacons: [])
            #expect(cleared.clearing(at: place(1_000, 300)) == (east ? 1 : 0) && cleared.clearing(at: place(700, 300)) == (east ? 0 : 1) && cleared.clearing(at: place(400, 300)) == 0)
            let scene = scene(atmosphere: cleared), found = TripPhotos.make(shots("a", 900, 400, count: 1), in: scene)
            #expect(found.count == 1)
            for (dot, card) in layout(found, in: scene) { #expect(east ? card.midX < dot.x : card.midX > dot.x) }
        }
    }

    @Test func aTripToOneSpotShowsAFewMoments() {
        let scene = scene(), at = place(850, 400).coordinate
        func there(_ count: Int, apart: Double) -> [Photo] {
            (0..<count).map { photo("spot-\($0)", at.latitude, at.longitude, at: date(2024, 5, 2).addingTimeInterval(Double($0) * apart)) }
        }
        #expect(TripPhotos.make(there(8, apart: 7_200), in: scene).count == 3)
        #expect(TripPhotos.make(there(8, apart: 20), in: scene).count == 1, "They'd all be the same picture")
        #expect(TripPhotos.make([Photo](), in: scene).isEmpty)
        #expect(TripPhotos.make(shots("under", 300, 400), in: scene).isEmpty, "Not for somewhere behind the panel")
    }

    @Test func photosFromTheRoadArePassedOver() {
        // A photo a minute at highway speed, then an afternoon in town.
        let start = date(2024, 5, 2)
        let road = (0..<10).map { i in
            let at = place(650 + Double(i) * 36, 200).coordinate
            return photo("road-\(i)", at.latitude, at.longitude, at: start.addingTimeInterval(Double(i) * 95))
        }
        let found = TripPhotos.make(road + shots("town", 1_000, 450), in: scene())
        #expect(!found.isEmpty && found.allSatisfy { $0.cover.id.hasPrefix("town") })
        #expect(!TripPhotos.make(road, in: scene()).isEmpty, "Unless that's all there is")
    }

    @Test func aJourneyShowsEachPlace() {
        func stops(_ places: [(Double, Double)]) -> [TripPhotos.Stop] {
            places.enumerated().map { i, at in .init(point: place(at.0, at.1), photos: shots("stop\(i)", at.0, at.1, day: i, apart: 3_600)) }
        }
        func each(_ clusters: [PhotoClusters.Cluster]) -> [Int] {
            Dictionary(grouping: clusters) { $0.cover.id.prefix(5) }.sorted { $0.key < $1.key }.map(\.value.count)
        }
        let line = (0...30).map { CGPoint(x: 700 + Double($0) * 10, y: 200 + Double($0) * 8) }
        let names = [CGRect(x: 710, y: 192, width: 70, height: 16), CGRect(x: 1_010, y: 432, width: 70, height: 16)]
        let two = scene(names: names, line: line), pair = TripPhotos.make(stops([(700, 200), (1_000, 440)]), in: two)
        #expect(each(pair).count == 2 && pair.count >= 4, "A few at each")
        expectClear(pair, in: two, of: line)
        #expect(pair.allSatisfy { cluster in [place(700, 200), place(1_000, 440)].contains { $0.distance(to: cluster.spots[0]) < 1 } }, "From the place's own dot")

        let many = TripPhotos.make(stops([(680, 120), (800, 260), (930, 380), (760, 520), (1_050, 180), (880, 700), (1_000, 560)]), in: scene())
        #expect(each(many) == [Int](repeating: 1, count: 7))
        #expect(each(TripPhotos.make(stops([(700, 200), (1_000, 400), (1_020, 412)]), in: scene())).suffix(2) == [1, 1], "One for each of two side by side")
        #expect(TripPhotos.make(stops([(300, 200), (1_000, 400)]), in: scene()).allSatisfy { $0.cover.id.hasPrefix("stop1") }, "Only what's in sight")
    }

    @Test func aJourneyShowsTheBestPhotoOfAPlaceFirst() {
        // The best one's on its own, across town from where most of them were taken.
        let many = shots("many", 700, 200, count: 40), best = shots("best", 700, 280, count: 1)
        let stop = TripPhotos.Stop(point: place(700, 200), photos: best + many)
        #expect(TripPhotos.make([stop], in: scene()).first?.cover == best[0])
        let near = TripPhotos.Stop(point: place(720, 212), photos: shots("near", 720, 212))
        #expect(TripPhotos.make([stop, near], in: scene()).contains { $0.cover == best[0] }, "Also when there's only room for one")
    }
}
