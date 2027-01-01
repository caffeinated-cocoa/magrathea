import MapKit
import Metal
import Testing
@testable import MagratheaAppLogic

struct RemoteFogTests {
    private func frame(around point: MKMapPoint, height: Double) -> (MKMapRect, Double) {
        let units = height * MKMapPointsPerMeterAtLatitude(point.coordinate.latitude)
        return (MKMapRect(x: point.x - units / 2, y: point.y - units / 2, width: units, height: units), 800 / units)
    }

    @Test func clearingsFollowTheBeachAndStayWhenThumbnailsArrive() throws {
        let photos = stride(from: 0, through: 6, by: 1).map { i in photo("beach \(i)", 19.28, -81.38 + Double(i) * 0.0008) }
        let places = RemotePlace.find(outside: photos, among: photos), place = try #require(places.first)
        try #require(places.count == 1)
        let lights = RemoteLights(places, since: nil, until: date(2025))
        var field = RemoteLights.Field()
        for height in [1_000.0, 2_500, 5_000] {
            let (rect, scale) = frame(around: place.center, height: height)
            let before = field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, height: height)
            let after = field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, photographed: [place.id], height: height)
            #expect(before.share == 1 && after.share == 1)
            #expect(before.ground.count >= 3 && before.ground.count == after.ground.count)
            for (light, thumbnail) in zip(before.ground, after.ground) {
                #expect(abs(Double(light.reach) * height / 800 - 200) < 1)
                #expect(light.clear > 3.8 && thumbnail.clear == 4)
                #expect(light.x == thumbnail.x && light.y == thumbnail.y)
            }
            let ends = photos.map { rect.point(of: RemotePlace.mapPoint($0), scale: scale) }
            #expect(ends.allSatisfy { p in after.ground.contains { abs(Double($0.x) - p.x) < Double($0.reach) } })
            #expect(after.ground.allSatisfy { hypot($0.x - 400, $0.y + 200) > $0.reach }, "No clearing away from the beach")
        }
    }

    @Test func distanceMixesTheTwoKindsOfClearingAndDoesntAffectCityOnlyViews() throws {
        let photos = [photo("dock", 19.28, -81.38)]
        let places = RemotePlace.find(outside: photos, among: photos)
        let lights = RemoteLights(places, since: nil, until: date(2025))
        let point = try #require(places.first).center
        var field = RemoteLights.Field()
        var last: Float = 1
        for height in stride(from: 5_000.0, through: 16_000, by: 100) {
            let (rect, scale) = frame(around: point, height: height)
            let frame = field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, height: height)
            #expect(frame.share <= last && abs(frame.share - last) < 0.03)
            #expect(!frame.ground.isEmpty)
            #expect(frame.dots.count == 1)
            last = frame.share
        }
        #expect(last == 0)
        let (rect, scale) = frame(around: point, height: 1_000)
        var city = RemoteLights.Field()
        let cityOnly = city.draw(nil, in: rect, sight: rect, scale: scale, by: 1, height: 1_000)
        #expect(cityOnly.ground.isEmpty && cityOnly.dots.isEmpty && city.hidden.isEmpty)
    }

    /// From a whole continent to the ground, there's no height where a place fogs over again.
    @Test func aRemotePlaceStaysClearAllTheWayDown() throws {
        let photos = (0..<40).map { i in photo("park \(i)", 44.5 + Double(i % 7) * 0.006, -110.5 + Double(i / 7) * 0.006, at: date() + Double(i) * 9_000) }
        let places = RemotePlace.find(outside: photos, among: photos)
        let lights = RemoteLights(places, since: nil, until: date(2025))
        let point = try #require(places.max { $0.photoCount < $1.photoCount }).center
        var field = RemoteLights.Field()
        for step in 0...60 {
            let height = 4_000_000 * pow(0.0004, Double(step) / 60)
            let (rect, scale) = frame(around: point, height: height)
            var drawn = field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, height: height)
            for _ in 0..<4 { drawn = field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, height: height) }
            // The light's own clearing gives way to the ones around each photo, as in the shader.
            let soft = drawn.dots.map { $0.light * $0.clears * 1.6 * (1 - drawn.share) }.max() ?? 0
            let ground = drawn.ground.filter { hypot($0.x - 400, $0.y - 400) < $0.reach }.map(\.clear).max() ?? 0
            #expect(max(soft, ground) > 0.9, "Fogged over from \(Int(height)) m")
            #expect(drawn.ground.count < 200)
        }
    }

    @Test func farAwayTheyreFaintUntilAStateFillsTheMap() throws {
        let photos = (0..<40).map { i in photo("park \(i)", 44.5 + Double(i % 7) * 0.006, -110.5 + Double(i / 7) * 0.006, at: date() + Double(i) * 9_000) }
        let places = RemotePlace.find(outside: photos, among: photos)
        let lights = RemoteLights(places, since: nil, until: date(2025)), own = RemoteLights(places, since: nil, until: date(2025), dims: false)
        // The one that shows from farthest away.
        let place = try #require(places.first { $0.id == lights.dots.items.first?.id })
        func light(_ lights: RemoteLights, height: Double, hovering: String? = nil) throws -> NeonDots.Dot {
            var field = RemoteLights.Field()
            let (rect, scale) = frame(around: place.center, height: height)
            for _ in 0..<5 { _ = field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, hovering: hovering, height: height) }
            return try #require(field.draw(lights, in: rect, sight: rect, scale: scale, by: 1, hovering: hovering, height: height).dots.max { $0.light < $1.light })
        }
        let near = try light(lights, height: 800_000), far = try light(lights, height: 4_000_000)
        #expect(far.light < near.light * 0.35)
        #expect(abs(far.light * far.clears - near.light * near.clears) < 0.05, "The fog stays as open")
        #expect(try light(lights, height: 4_000_000, hovering: place.id).light > near.light * 0.95)
        #expect(try light(own, height: 4_000_000).light > near.light * 0.95, "A trip's own stops don't dim")
        var last: Float = 0
        for height in stride(from: 4_000_000.0, through: 500_000, by: -100_000) {
            let now = try light(lights, height: height).light
            #expect(now >= last - 0.001)
            last = now
        }
    }

    @MainActor @Test func groundAndCityFogShadersCompileWithoutAWindow() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try AtmosphereView.shaderLibrary(in: device)
        #expect(library.makeFunction(name: "beaconVertex") != nil)
        #expect(library.makeFunction(name: "beaconFragment") != nil)
        #expect(library.makeFunction(name: "finalFragment") != nil)
        let lines = try device.makeLibrary(source: TripLinesView.shader, options: nil)
        #expect(lines.functionNames.count == 4)
    }
}
