import MapKit
import Testing
@testable import MagratheaAppLogic

/// A dot gives way where the streets around it already glow.
struct CalmTests {
    /// A grid of streets around a dot, a block apart, all as warm.
    func around(_ warmth: Float, block: Double = 800) -> NeonDots.Around {
        var around = NeonDots.Around(nearest: 200)
        for line in stride(from: -16_000.0, through: 16_000, by: block) {
            for step in stride(from: -16_000.0, through: 16_000, by: 100) {
                let distance = hypot(line, step)
                around.add(length: 100, at: distance, warmth: warmth)
                around.add(length: 100, at: distance, warmth: warmth)
            }
        }
        return around
    }

    @Test func busyStreetsCalmADotAndQuietOnesDoNot() {
        let scale = 0.05
        #expect(around(0.9).glow(scale: scale).amount > 0.9)
        #expect(abs(around(0.9).glow(scale: scale).warmth - 0.9) < 0.01)
        #expect(around(0.2).glow(scale: scale).amount == 0)
        #expect(NeonDots.Around(nearest: 200).glow(scale: scale).amount == 0)
        let middling = around(0.5, block: 500).glow(scale: scale).amount
        #expect(middling > 0.1 && middling < 0.9)
    }

    @Test func zoomingNeverMakesADotJump() {
        for warmth: Float in [0.5, 0.9] {
            let around = around(warmth)
            var last = around.glow(scale: 0.002).amount
            // In steps of a hundredth of a doubling, from a whole city to a few blocks.
            for step in 1...1_000 {
                let next = around.glow(scale: 0.002 * pow(2, Double(step) / 100)).amount
                #expect(abs(next - last) < 0.03)
                last = next
            }
        }
    }

    @Test func aDotEasesAsTheStreetsChange() throws {
        let place = MKMapPoint(x: 10_000, y: 10_000)
        var field = NeonDots.Field()
        func calm(_ warmth: Float, after seconds: Double) throws -> Float {
            let dots = NeonDots([.init(id: "stop", place: place, power: 0.5, around: around(warmth))])
            _ = field.ease(toward: dots, hovering: nil, scale: 0.05, by: seconds)
            return try #require(field.visible(in: .world, scale: 0.05, strength: 1, clearing: 1...10).first).calm
        }
        // New among busy streets, it's calm from the start.
        _ = try calm(0.9, after: 1)
        #expect(try calm(0.9, after: 1) > 0.9)
        // A shorter time range leaves only quiet ones.
        let next = try calm(0.2, after: 0.02)
        #expect(next > 0.7)
        for _ in 0..<5 { _ = try calm(0.2, after: 1) }
        #expect(try calm(0.2, after: 1) == 0)
    }
}
