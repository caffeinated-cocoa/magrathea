import Foundation
import MapKit
import Testing
@testable import MagratheaAppLogic

/// A city's light and its streets never show together.
struct HandoverTests {
    /// How much of a light shows, and of the open city's streets, over every zoom from a few blocks to the world.
    private func check(_ open: City, leeway: Float = 0) throws {
        var last: (light: Float, streets: Float)?
        for step in 0...300 {
            let scale = pow(2, -(4 + Double(step) / 20))
            let streets = NightLights.streets(of: open, scale: scale, leeway: leeway)
            let far = NightLights.distance(at: scale, leeway: leeway)
            // As the fog draws them: a light fades with the distance, and gives way while the city's still a shape.
            let light = far * (1 - NightLights.shape(of: open, scale: scale)), points = open.extent * scale
            // Nothing missing or doubled partway: what the streets lose, the light gains.
            #expect(abs(streets + light - 1) < 0.001)
            // Nothing doubled: no light by a city that's still a shape, and none of its streets once it's a speck.
            if points >= 48 { #expect(streets == 1 && light == 0) }
            if points <= 24, far == 1 { #expect(streets == 0 && light == 1) }
            if let last { #expect(abs(light - last.light) < 0.1 && abs(streets - last.streets) < 0.1) }
            last = (light, streets)
        }
        #expect(last?.streets == 0 && last?.light == 1)
    }

    /// A city about so many degrees across.
    private func town(_ id: String, across: Double, lat: Double = 37, lon: Double = -122) throws -> City {
        try city(id, lat: lat, lon: lon, radius: across / 2)
    }

    @Test func oneTurnsIntoTheOther() throws {
        try check(town("SmallTown", across: 0.03))
        try check(town("SanFrancisco", across: 0.12))
        try check(town("BayArea", across: 2))
        // An island's streets show from farther out.
        try check(town("BigIsland", across: 1.3), leeway: 2.7)
    }

    @Test func aCityCoversTheLightsOfCitiesInIt() throws {
        let area = try town("Area", across: 2), inside = try town("Inside", across: 0.1, lat: 37.3)
        let outside = try town("Outside", across: 0.1, lat: 40)
        let lights = NightLights([(area, [date()]), (inside, [date()]), (outside, [date()])], since: nil, until: date(2025))
        #expect(lights.covered(by: area) == ["Area", "Inside"])
        #expect(lights.covered(by: inside) == ["Inside"])
    }

    @Test func aHiddenLightCantBeClicked() throws {
        let one = try town("One", across: 0.1)
        let lights = NightLights([(one, [date()])], since: nil, until: date(2025))
        let place = MKMapPoint(one.region.center), scale = 1.0 / 4_000
        #expect(lights.city(at: place, scale: scale)?.city.id == "One")
        #expect(lights.city(at: place, scale: scale, without: ["One"]) == nil)
    }
}
