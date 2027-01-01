import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

struct MapPhotosTests {
    @Test func nearbyLandmarkGetsAChanceEvenWhenOutranked() throws {
        let destination = try city()
        let ordinary = (0..<30).map { photo("ordinary-\($0)") }
        let landmark = photo("landmark", 38, -119.96)
        let video = photo("video", 38, -119.96, kind: .video)
        let distant = photo("unrelated", 38, -119.5)
        let picks = try #require(Covers.candidates(for: destination, best: [video] + ordinary + [landmark, distant],
                                                  near: [[38, -119.96, 100]], keeping: nil))
        let scenic = try #require(picks.first { $0.id == landmark.id })
        let favorite = try #require(picks.first { $0.id == ordinary[0].id })
        #expect(scenic.fame > favorite.fame)
        #expect(scenic.standing < favorite.standing)
        #expect(!picks.contains { $0.id == video.id || $0.id == distant.id })
        #expect(Set(picks.map(\.id)).count == picks.count)
    }

    @Test func validCoverStaysAndMissingCoverCanBeReplaced() throws {
        let destination = try city()
        let original = photo("original")
        let other = photo("other")
        #expect(Covers.candidates(for: destination, best: [other, original], near: [], keeping: original.id) == nil)
        #expect(Covers.candidates(for: destination, best: [other], near: [], keeping: original.id)?.map(\.id) == [other.id])
    }
}
