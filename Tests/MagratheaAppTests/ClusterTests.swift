import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

struct ClusterTests {
    /// Map units a point of screen covers, about a street's worth of zoom.
    private let scale = 12.0

    private func reach(_ scale: Double) -> Double {
        PhotoClusters.reach(level: PhotoClusters.level(scale: scale), points: 208)
    }

    private func clusters(_ photos: [Photo], scale: Double? = nil, since: Date? = nil) -> [PhotoClusters.Cluster] {
        PhotoClusters.make(PhotoClusters.Shots(photos), reach: reach(scale ?? self.scale), since: since)
    }

    /// A town's worth: a few busy spots and stragglers, the same every time.
    private func town(_ count: Int) -> [Photo] {
        var seed: UInt64 = 7
        func random() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 33) / Double(1 << 31)
        }
        let spots = (0..<40).map { _ in (38 + random() * 0.05, -122 + random() * 0.05) }
        return (0..<count).map { i in
            let spot = spots[Int(random() * 40)], wide = i.isMultiple(of: 10) ? 0.02 : 0.001
            return photo("\(i)", spot.0 + (random() - 0.5) * wide, spot.1 + (random() - 0.5) * wide, at: date() + Double(i) * 400)
        }
    }

    private func gap(_ a: MKMapPoint, _ b: MKMapPoint) -> Double {
        max(abs(remainder(a.x - b.x, MKMapSize.world.width)), abs(a.y - b.y))
    }

    private func summary(_ clusters: [PhotoClusters.Cluster]) -> [String] {
        clusters.map { "\($0.cover.id) \($0.photos.count) \(Int($0.center.x)) \(Int($0.center.y))" }.sorted()
    }

    @Test func everyPhotoIsCountedOnceWithinReachAndThumbnailsKeepApart() {
        let photos = town(5_000)
        for scale in [2.0, scale, 45] {
            let found = clusters(photos, scale: scale)
            #expect(found.reduce(0) { $0 + $1.photos.count } == photos.count)
            #expect(Set(found.flatMap(\.photos).map(\.id)).count == photos.count)
            #expect(found.allSatisfy { cluster in cluster.photos.allSatisfy { gap(MKMapPoint($0.coordinate), cluster.center) <= 208 * scale } })
            for (i, a) in found.enumerated() {
                // Far enough apart on screen that they can't touch, with room to spare.
                #expect(found[..<i].allSatisfy { gap($0.center, a.center) / scale >= 160 })
            }
        }
    }

    /// The clear space, in points, between the closest two of these thumbnails as drawn, badges and all, up to 100.
    private func clearance(_ thumbnails: [(center: MKMapPoint, count: Int)], scale: Double) -> Double {
        let frames = thumbnails.map { thumbnail in
            PhotoBadge.footprint(count: thumbnail.count)
                .offsetBy(dx: thumbnail.center.x / scale, dy: -thumbnail.center.y / scale)
        }.sorted { $0.minX < $1.minX }
        var least = 100.0
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...].prefix(while: { $0.minX - a.maxX < least }) {
                least = min(least, max(b.minX - a.maxX, max(a.minY - b.maxY, b.minY - a.maxY)))
            }
        }
        return least
    }

    @Test func drawnThumbnailsAndBadgesNeverTouch() {
        #expect(PhotoBadge.footprint(count: 12_000).width < 96)
        // Spread like a town, and packed like the middle of a big city.
        let dense = (0..<1_500).map { i in
            photo("dense\(i)", 48.85 + Double(i % 83) * 0.00007, 2.35 + Double(i % 71) * 0.0001, at: date() + Double(i) * 90)
        }
        for photos in [town(1_500), dense] {
            let shots = PhotoClusters.Shots(photos)
            var scale = 0.6
            while scale < 80 {
                let found = PhotoClusters.make(shots, reach: reach(scale), since: nil)
                #expect(clearance(found.map { ($0.center, $0.photos.count) }, scale: scale) > 50, "Settled at \(scale)")
                // Those still up from before, while the map is zoomed out under them.
                let old = found.sorted { $0.rank < $1.rank }
                var shown = old.map { _ in true }
                for factor in stride(from: 1.03, through: 2.5, by: 0.13) {
                    shown = PhotoMap.Coordinator.fitting(zip(old, shown).map { ($0.center, $1) }, scale: scale * factor)
                    let visible = zip(old, shown).filter(\.1).map { ($0.0.center, $0.0.photos.count) }
                    #expect(clearance(visible, scale: scale * factor) > 8, "Zooming out from \(scale) by \(factor)")
                }
                scale *= 1.17
            }
        }
    }

    @Test func theSameZoomAlwaysGivesTheSameGroups() {
        let photos = town(3_000)
        let first = summary(clusters(photos))
        for other in [scale * 4, scale / 3, scale * 1.01, scale] {
            _ = clusters(photos, scale: other)
            #expect(summary(clusters(photos)) == first)
        }
        // A hair's difference in zoom is the same step, and dictionaries don't change their minds.
        #expect(summary(clusters(photos, scale: scale * 1.001)) == first)
        #expect(PhotoClusters.level(scale: scale) == PhotoClusters.level(scale: scale * 1.001))
    }

    @Test func theCoverIsTheBestPhotoAndTheThumbnailIsWhereThePlaceIs() {
        // Best first, as the library lists them: a fine one off to the side, then a crowd.
        let fine = photo("fine", 38, -120.0012, at: date())
        let crowd = (0..<50).map { photo("crowd\($0)", 38, -120, at: date() + Double($0 + 1) * 1_000) }
        let found = clusters([fine] + crowd)
        #expect(found.count == 1)
        #expect(found.first?.cover == fine)
        #expect(found.first?.second == crowd[0])
        #expect(gap(found[0].center, MKMapPoint(crowd[0].coordinate)) < 1)
    }

    @Test func aBurstIsNeverSplitSoALesserFrameIsNeverACover() {
        // Two places a little way apart, and a burst reaching from one toward the other.
        let burst = (0..<6).map { photo("burst\($0)", 38, -120 + Double($0) * 0.00004, at: date() + Double($0)) }
        let others = [photo("left", 38, -120.001, at: date(2024, 2)), photo("right", 38, -119.997, at: date(2024, 3))]
        // The third frame is the best of the burst.
        let library = [burst[2]] + others + burst.filter { $0 != burst[2] }
        for scale in [1.0, 2, 4, 8, 16] {
            let found = clusters(library, scale: scale)
            let home = found.filter { $0.photos.contains { $0.id.hasPrefix("burst") } }
            #expect(home.count == 1)
            #expect(home[0].photos.filter { $0.id.hasPrefix("burst") }.count == 6)
            #expect(found.allSatisfy { !$0.cover.id.hasPrefix("burst") || $0.cover == burst[2] })
        }
    }

    @Test func theSliderLeavesOutOlderPhotos() {
        let old = photo("old favorite", at: date(2020)), new = photo("new", at: date(2024))
        let elsewhere = photo("old elsewhere", 38.01, at: date(2020))
        let all = clusters([old, new, elsewhere])
        #expect(all.map(\.photos.count).sorted() == [1, 2])
        let recent = clusters([old, new, elsewhere], since: date(2023))
        #expect(recent.map(\.cover) == [new])
        #expect(recent.first?.photos == [new])
    }

    @Test func thousandsAtOneSpotAreOneThumbnail() {
        let photos = (0..<2_000).map { photo("\($0)", at: date() + Double($0 / 3) * 100) }
        let found = clusters(photos)
        #expect(found.count == 1)
        #expect(found.first?.photos.count == 2_000)
        #expect(found.first?.radius == 0)
        #expect(found.first?.cover == photos[0])
    }

    @Test func theDateLineIsNoDifferent() {
        let photos = [photo("west", 38, 179.9999), photo("east", 38, -179.9999, at: date(2024, 2)), photo("invalid", 95, 0)]
        let found = clusters(photos)
        #expect(found.count == 1)
        #expect(Set(found[0].photos.map(\.id)) == ["west", "east"])
    }

    @Test func aWholeLibraryIsQuick() {
        let photos = town(85_000)
        var shots: PhotoClusters.Shots?
        let prepared = ContinuousClock().measure { shots = PhotoClusters.Shots(photos) }
        var found: [PhotoClusters.Cluster] = []
        let grouped = ContinuousClock().measure { found = PhotoClusters.make(shots!, reach: reach(scale), since: nil) }
        #expect(found.reduce(0) { $0 + $1.photos.count } == photos.count)
        print("85,000 photos: shots in \(prepared), grouped in \(grouped)")
        // Generous, for an unoptimized build on a busy Mac.
        #expect(prepared < .seconds(6))
        #expect(grouped < .seconds(8))
    }
}
