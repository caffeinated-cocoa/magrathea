import Foundation
import Testing
@testable import MagratheaKit

struct TownsTests {
    /// A town some squares across, each half a kilometer.
    private func town(at x: Int, _ y: Int, side: Int = 6, weight: Double = 10) -> [SIMD2<Int>: Double] {
        Dictionary(uniqueKeysWithValues: (0..<side * side).map { (SIMD2(x + $0 % side, y + $0 / side), weight) })
    }

    @Test func anotherTownAcrossARealGapIsLeftOut() {
        // 20 km apart with a quiet road between them. The other one is bigger.
        var weights = town(at: 0, 0).merging(town(at: 46, 0, side: 8)) { $1 }
        for x in 6..<46 { weights[SIMD2(x, 2)] = 0.1 }
        let dropped = Set(otherTowns(weights, around: SIMD2(3, 3)))
        #expect(town(at: 46, 0, side: 8).keys.allSatisfy { dropped.contains($0) })
        #expect(town(at: 0, 0).keys.allSatisfy { !dropped.contains($0) })
        // The road goes with whichever end is nearer.
        #expect(!dropped.contains(SIMD2(8, 2)) && dropped.contains(SIMD2(43, 2)))
    }

    @Test func centersAcrossAParkOrARiverStayTogether() {
        // Three kilometers apart.
        let weights = town(at: 0, 0).merging(town(at: 12, 0)) { $1 }.merging(town(at: 0, 12)) { $1 }
        #expect(otherTowns(weights, around: SIMD2(3, 3)).isEmpty)
    }
}
