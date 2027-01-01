import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

struct LightTests {
    @Test func citiesAreLitByDaysThereNotPhotos() throws {
        let often = try city("Often")
        let once = try city("Once", lon: -119)
        let days = (1...12).map { date(2024, 1, $0) }
        let lights = NightLights([(often, days), (once, Array(repeating: date(), count: 500))], since: nil, until: date(2024, 2))
        let few = try #require(lights.dots.items.first { $0.id == "Once" }), many = try #require(lights.dots.items.first { $0.id == "Often" })
        #expect(few.power == 0 && few.light < 0.4)
        #expect(try #require(many.power) > 0.5 && many.light > few.light)
        var field = NeonDots.Field()
        for _ in 0..<3 { _ = field.ease(toward: lights.dots, hovering: nil, scale: 0.01, by: 2) }
        let alone = field.visible(in: .world, scale: 0.01, strength: 1, clearing: 10...100, lonely: 1, faintOnly: true).sorted { $0.power < $1.power }
        // The faint one grows the most, to be found.
        #expect(try #require(alone.first).grow > 2 && alone.first!.grow > alone.last!.grow)
    }

    @Test func busierCitiesHaveMorePowerAndClearMoreFog() throws {
        let home = try city("Home")
        let away = try city("Away", lon: -119)
        let forgotten = try city("Old", lon: -118)
        let future = try city("Future", lon: -117)
        let visits = [(home, (1...20).map { date(2024, 1, $0) }), (away, [date()]),
                      (forgotten, [date(2023)]), (future, [date(2025)])]
        let lights = NightLights(visits, since: date(2024, 1, 1, 0), until: date(2024, 2))
        #expect(try #require(lights.dots.items[0].power) > #require(lights.dots.items[1].power))
        #expect(lights.dots.items[2].power == nil)
        #expect(lights.dots.items[3].power == nil)
        let world = MKMapRect.world
        var field = NeonDots.Field()
        for _ in 0..<3 { _ = field.ease(toward: lights.dots, hovering: nil, scale: 0.01, by: 2) }
        let dots = field.visible(in: world, scale: 0.01, strength: 1, clearing: 10...100).sorted { $0.power < $1.power }
        #expect(dots.count == 2)
        #expect(try #require(dots.first).clearing < #require(dots.last).clearing)
    }

    /// The shape of the fog opening around a dot comes from its seed. If that followed the dot's size, every step of
    /// the time slider would stir the fog around every city.
    @Test func aDotsPatchOfFogStaysPutWhileItGrows() throws {
        let place = MKMapPoint(x: 10_000, y: 10_000)
        var field = NeonDots.Field()
        var seeds: Set<Float> = [], sizes: Set<Float> = []
        for power: Float in [0.2, 0.9, 0.4] {
            let dots = NeonDots([.init(id: "city", place: place, power: power)])
            for _ in 0..<5 {
                _ = field.ease(toward: dots, hovering: nil, scale: 0.1, by: 0.05)
                let dot = try #require(field.visible(in: .world, scale: 0.1, strength: 1, clearing: 1...10).first)
                seeds.insert(dot.seed)
                sizes.insert(dot.power)
            }
        }
        #expect(seeds.count == 1 && sizes.count > 5)
    }

    /// A slider step during a fade starts from what's showing, not from where the last step was headed.
    @Test func clearingsBlendFromWhereTheyAre() {
        let fog = Atmosphere.blend(Data([0, 200, 255]), Data([255, 0, 255]), 0.25)
        #expect(Array(fog) == [63, 150, 255])
    }

    /// Quick steps along the time slider, faster than a fade, must carry on from what's showing.
    @Test func quickStepsBlendFromWhereThingsAre() {
        func halfway(_ under: Data, _ last: Data, _ shown: Float) -> Data { Atmosphere.blend(under, last, shown) }
        var fade = Fade<Data>()
        func showing(_ time: Double) -> [Int] {
            Atmosphere.blend(fade.under!, fade.newest!, fade.mix(at: time)).map(Int.init)
        }
        fade.add(Data([0, 255]), at: 0, halfway: halfway)
        var before = showing(0), worst = 0, jump = 0
        // Sixty frames a second, with a step every few, back and forth between very different clearings.
        let steps = [Data([255, 0]), Data([0, 255]), Data([200, 40]), Data([10, 250]), Data([255, 0])]
        for frame in 1...150 {
            let time = Double(frame) / 60
            if frame % 7 == 0, frame / 7 <= steps.count {
                let was = showing(time)
                fade.add(steps[frame / 7 - 1], at: time, halfway: halfway)
                jump = max(jump, zip(was, showing(time)).map { abs($0 - $1) }.max()!)
            }
            let now = showing(time)
            worst = max(worst, zip(before, now).map { abs($0 - $1) }.max()!)
            before = now
            // Lights in both never dim, and ones that add up never pile up.
            let mix = fade.mix(at: time)
            #expect(fade.parts.indices.map { fade.share($0, mix: mix, brightest: true) }.max()! > 0.45)
            #expect(fade.parts.indices.map { fade.share($0, mix: mix, brightest: false) }.reduce(0, +) < 1.001)
        }
        #expect(jump <= 1)
        #expect(worst <= 8)
        #expect(before == [255, 0])
    }

    @Test func fogDriftsOnByTimeAlone() {
        var drift = Drift(time: 100)
        drift.resume(at: 10)
        var last = drift.time
        // Smooth frames, with one long stall, as when the slider keeps the app busy.
        for (frame, time) in [10.02, 10.04, 10.06, 12.5, 12.52].enumerated() {
            let elapsed = drift.advance(to: time)
            #expect(drift.time > last && drift.time - last <= 0.085 + 1e-9)
            #expect(frame == 3 ? elapsed == 0.1 : abs(elapsed - 0.02) < 1e-9)
            last = drift.time
        }
        _ = drift.advance(to: 12.54, still: true)
        #expect(drift.time == last)
    }

    /// A dot that grew and changed color on its way in looked odd. Only its light fades.
    @Test func aNewDotOnlyFadesIn() throws {
        let place = MKMapPoint(x: 10_000, y: 10_000)
        var field = NeonDots.Field()
        func look(_ power: Float?, light: Float = 1, share: Float = 1) -> NeonDots.Dot? {
            let dots = NeonDots([.init(id: "stop", place: place, power: power, light: light)])
            _ = field.ease(toward: dots, hovering: nil, scale: 0.1, by: 0.02, share: { _ in share })
            return field.visible(in: .world, scale: 0.1, strength: 1, clearing: 1...10).first
        }
        // Nothing until the streets come, then as it'll stay, only fainter.
        #expect(look(0.8, share: 0) == nil)
        var last: Float = 0
        for _ in 0..<5 {
            let dot = try #require(look(0.8))
            #expect(dot.power == 0.8 && dot.body == 1 && dot.grow == 1 && dot.light > last && dot.light < 1)
            last = dot.light
        }
        // One that's already there still eases, as when the time range changes.
        let dot = try #require(look(0.3, light: 0.6))
        #expect(dot.power < 0.8 && dot.power > 0.3 && dot.body < 1 && dot.body > 0.6)
    }

    @Test func dotsInACityShrinkWithItsStreets() {
        #expect(NeonDots.proportion(at: 1.0 / 4) == 1)
        #expect(abs(NeonDots.proportion(at: 1.0 / 1_260) - 1.5 / 4.6) < 0.001)
        #expect(NeonDots.proportion(at: 1.0 / 32) < 1 && NeonDots.proportion(at: 1.0 / 32) > 1.5 / 4.6)
    }

    @Test func aLightPutOutBehindTheCurtainStaysOut() {
        var field = NeonDots.Field()
        let dots = NeonDots([.init(id: "town", place: MKMapPoint(x: 10_000, y: 10_000), power: 0.8)])
        func look(share: Float) -> [NeonDots.Dot] {
            _ = field.ease(toward: dots, hovering: nil, scale: 0.1, by: 1, share: { _ in share })
            return field.visible(in: .world, scale: 0.1, strength: 1, clearing: 1...10)
        }
        #expect(!look(share: 1).isEmpty)
        field.putOut(["town"])
        #expect(look(share: 0).isEmpty)
    }

    @Test func closeDotsYieldToTheBusierOneUntilThereIsRoom() {
        let busy = MKMapPoint(x: 10_000, y: 1_000)
        let quieter = MKMapPoint(x: 11_000, y: 1_000)
        let dots = NeonDots([.init(id: "quiet", place: quieter, power: 0.1),
                             .init(id: "busy", place: busy, power: 0.9)])
        #expect(dots.nearest(to: quieter, scale: 0.01)?.index == 1)
        #expect(dots.nearest(to: quieter, scale: 0.1)?.index == 0)
        #expect(dots.nearest(to: .init(x: 14_000, y: 1_000), scale: 0.1) == nil)
    }

    @Test func lightCanBePickedAcrossTheDateLine() throws {
        let place = MKMapPoint(x: 5, y: 10)
        let dots = NeonDots([.init(id: "island", place: place, power: 0.4)])
        let right = MKMapPoint(x: MKMapSize.world.width + 5, y: 10)
        let picked = try #require(dots.nearest(to: right, scale: 0.01))
        #expect(picked.index == 0)
        #expect(picked.place.x == right.x && picked.place.y == right.y)
    }

    @Test func lonelyLightSwellsAndRemovingItClearsItsGlow() throws {
        let point = MKMapPoint(x: 10_000, y: 10_000)
        let dots = NeonDots([.init(id: "stop", place: point, power: 0.4, light: 0.4)])
        let view = MKMapRect(x: 5_000, y: 5_000, width: 10_000, height: 10_000)
        var field = NeonDots.Field()
        for _ in 0..<3 { _ = field.ease(toward: dots, hovering: nil, scale: 0.1, by: 2) }
        let busy = try #require(field.visible(in: view, scale: 0.1, strength: 1, clearing: 1...10).first)
        let alone = try #require(field.visible(in: view, scale: 0.1, strength: 1, clearing: 1...10, lonely: 1).first)
        #expect(alone.grow > busy.grow)
        #expect(alone.light >= busy.light && alone.light <= 1)
        for _ in 0..<3 { _ = field.ease(toward: nil, hovering: nil, scale: 0.1, by: 2) }
        #expect(field.visible(in: view, scale: 0.1, strength: 1, clearing: 1...10).isEmpty)
    }

    @Test func briefStopsAreFainterAndOnlyVisibleUpClose() throws {
        let destination = try city(radius: 0.03)
        let brief = photo("brief", 38.08, -120)
        let usual = (0..<12).map { photo("regular-\($0)", 37.9, -120, at: date(2024, 1, 2)) }
        let screen = [street(0)]
        let geometry = StreetIndex(screen)
        let places = Places([brief] + usual, in: destination, streets: geometry)
        let result = StreetOverlay(segments: screen, visits: [], cutoff: nil, referenceDate: date(2024, 1, 3),
                                   selected: [], geometry: geometry, places: places)
        let dots = try #require(result.atmosphere.dots)
        let single = try #require(dots.items.first { $0.place.distance(to: MKMapPoint(brief.coordinate)) < 10 })
        let regular = try #require(dots.items.first { $0.place.distance(to: MKMapPoint(usual[0].coordinate)) < 10 })
        #expect(single.light < regular.light)
        #expect(single.from > regular.from)
        #expect(dots.nearest(to: single.place, scale: single.from / 2) == nil)
        #expect(dots.nearest(to: single.place, scale: single.from * 2) != nil)
    }

    @Test func offshorePhotosDoNotMakeADotAndBusyBlocksDo() throws {
        let destination = try city()
        let shore = (0..<80).map { photo("shore-\($0)") }
        let water = (0..<12).map { photo("water-\($0)", 38.05, -119.96, at: date(2024, 1, 2)) }
        let segments = [street(0)]
        let geometry = StreetIndex(segments)
        let result = StreetOverlay(segments: segments, visits: [], cutoff: nil, referenceDate: date(2024, 2),
                                   selected: [], geometry: geometry, places: Places(shore + water, in: destination, streets: geometry))
        let dots = try #require(result.atmosphere.dots)
        #expect(dots.items.contains { $0.place.distance(to: MKMapPoint(shore[0].coordinate)) < 50 })
        #expect(!dots.items.contains { $0.place.distance(to: MKMapPoint(water[0].coordinate)) < 500 })
    }

    @Test func fogClearsNearLitStreetsAndReturnsWhenTheyFade() {
        let recent = date(2024, 4, 20), old = date(2024, 1, 1)
        let past = date(2024, 4, 1), reference = date(2024, 4, 25)
        let segments = [street(0), street(1, from: -119.94, to: -119.939), street(2, from: -119.89, to: -119.889)]
        let visits = [StreetVisit(segment: 0, date: recent, inferred: false, photoID: "recent"),
                      StreetVisit(segment: 1, date: old, inferred: false, photoID: "old"),
                      StreetVisit(segment: 2, date: date(2024, 5), inferred: false, photoID: "future")]
        let all = StreetOverlay(segments: segments, visits: visits, cutoff: nil, referenceDate: reference, selected: []).atmosphere
        let range = StreetOverlay(segments: segments, visits: visits, cutoff: past, referenceDate: reference, selected: []).atmosphere
        let newest = MKMapPoint(photo("new").coordinate)
        let older = MKMapPoint(photo("old", 38, -119.94).coordinate)
        let future = MKMapPoint(photo("future", 38, -119.89).coordinate)
        #expect(clearing(range, near: newest) > clearing(range, near: older))
        #expect(clearing(all, near: older) > clearing(range, near: older))
        #expect(clearing(all, near: newest) > clearing(all, near: future))
        #expect(range.strands.contains { $0.warmth > 0 })
        #expect(range.strands.contains { $0.warmth < 0 })
    }

    @Test func streetBoundsIncludeInteriorAndLongSectionExtrema() {
        let points = (0..<260).map { i -> SIMD2<Double> in
            let longitude = -120.0 + Double(i) * 0.000001
            let latitude = 38.0 + Double(i % 8) * 0.00001
            return SIMD2(longitude, latitude)
        }
        let long = StreetSegment(a: 1, b: 2, name: "", district: "", meters: 50, points: points)
        let geometry = StreetIndex([street(0, from: -119.8, to: -119.799), long])
        let last = MKMapPoint(CLLocationCoordinate2D(latitude: points.last!.y, longitude: points.last!.x))
        let edge = MKMapRect(x: last.x, y: last.y, width: 10, height: 10)
        var found: [Int] = []
        geometry.visit(edge) { found.append($0) }
        #expect(found == [1])
        #expect(geometry.nearest(to: last, tolerance: 0.01) == 1)
        let north = MKMapPoint(CLLocationCoordinate2D(latitude: points.map(\.y).max()!, longitude: -120))
        #expect(geometry.corners?.low.y == north.y)
    }

    /// The edge of a clearing is torn, like the rest of the fog. It mustn't run at one distance from what it clears
    /// around, which reads as an arc or a ruled line.
    @Test func clearingsHaveTornEdgesAndReachNoFarther() throws {
        // Two kilometers of blocks, walked every which way, and afternoons of three photos here and there.
        let north = 1 / 111_000.0, east = north / cos(38 * Double.pi / 180)
        var segments: [StreetSegment] = []
        for row in 0...20 {
            for column in 0..<20 {
                let lat = 38 + Double(row) * 100 * north, lon = -120 + Double(column) * 100 * east
                segments.append(street(segments.count, from: lon, to: lon + 100 * east, lat: lat))
            }
        }
        let visits = segments.indices.map { StreetVisit(segment: $0, date: date(), inferred: false, photoID: "\($0)") }
        let spots = (0..<12).map { n -> CLLocationCoordinate2D in
            let across = Double(n % 4 * 3_000), up = Double([-3_500, 4_500, 7_500][n / 4])
            return CLLocationCoordinate2D(latitude: 38 + up * north, longitude: -120 + across * east)
        }
        let photos: [Photo] = spots.enumerated().flatMap { n, spot in
            (0..<3).map { photo("\(n)-\($0)", spot.latitude, spot.longitude, at: date(2024, 1, 1 + n, 9 + 4 * $0)) }
        }
        let geometry = StreetIndex(segments)
        // A small city, so the photos are outside it. Inside, somewhere far from any street is taken for a boat.
        let places = Places(photos, in: try city(radius: 0.02), streets: geometry)
        let fog = StreetOverlay(segments: segments, visits: visits, cutoff: nil, referenceDate: date(2024, 2), selected: [],
                                geometry: geometry, places: places, explored: 0.05).atmosphere

        // Distances to anywhere along the streets, not just their ends.
        let along = geometry.points.indices.dropLast().flatMap { i in
            let a = geometry.points[i], b = geometry.points[i + 1]
            return a.distance(to: b) > 150 ? [a] : (0...4).map { MKMapPoint(x: a.x + (b.x - a.x) * Double($0) / 4, y: a.y + (b.y - a.y) * Double($0) / 4) }
        }
        let blocks = try edge(of: fog, around: along, within: 1_500)
        #expect(blocks.atOneDistance < 0.45, "The edge should wander in and out: \(blocks)")
        #expect(blocks.least > 150 && blocks.most < 900, "Neighborhood-sized, and no farther: \(blocks)")
        // One photo's clearing is faint, so its edge is where that ends. It's small, so measure in shares of its size.
        // Some are too faint to have much of an edge.
        let lone = spots.compactMap { try? edge(of: fog, around: [MKMapPoint($0)], within: 500, above: 16, band: 0.15) }
        try #require(lone.count >= 4)
        #expect(lone.allSatisfy { $0.most < 400 }, "They only clear the spot: \(lone)")
    }

    private struct TooFaint: Error {}

    /// How far, in meters, the edge of where it's clearer than `level` is from the nearest of some points, and how much
    /// of the edge is within 50 meters of its most usual distance, or within `band` of it as a share.
    private func edge(of fog: Atmosphere, around points: [MKMapPoint], within reach: Double, above level: UInt8 = 127, band: Double? = nil) throws -> (atOneDistance: Double, least: Double, most: Double) {
        let cell = fog.size.width / Double(fog.width), meters = MKMetersPerMapPointAtLatitude(38)
        func clear(_ x: Int, _ y: Int) -> Bool { fog.pixels[2 * (y * fog.width + x)] > level }
        var distances: [Double] = []
        for y in 1..<fog.height - 1 {
            for x in 1..<fog.width - 1 where clear(x, y) && !(clear(x - 1, y) && clear(x + 1, y) && clear(x, y - 1) && clear(x, y + 1)) {
                let at = MKMapPoint(x: fog.origin.x + (Double(x) + 0.5) * cell, y: fog.origin.y + (Double(y) + 0.5) * cell)
                let distance = points.map { hypot($0.x - at.x, $0.y - at.y) }.min()! * meters
                if distance < reach { distances.append(distance) }
            }
        }
        guard distances.count > 8 else { throw TooFaint() }
        let usual = distances.map { middle in distances.filter { abs($0 - middle) <= band.map { $0 * middle } ?? 50 }.count }.max()!
        return (Double(usual) / Double(distances.count), distances.min()!, distances.max()!)
    }

    /// Compare a few nearby grid cells instead of pinning an image or an opacity.
    private func clearing(_ fog: Atmosphere, near point: MKMapPoint) -> UInt8 {
        let x = Int((point.x - fog.origin.x) / fog.size.width * Double(fog.width))
        let y = Int((point.y - fog.origin.y) / fog.size.height * Double(fog.height))
        let rows = max(0, y - 1)..<min(fog.height, y + 2)
        let columns = max(0, x - 1)..<min(fog.width, x + 2)
        return rows.flatMap { row in columns.map { fog.pixels[2 * (row * fog.width + $0)] } }.max() ?? 0
    }
}
