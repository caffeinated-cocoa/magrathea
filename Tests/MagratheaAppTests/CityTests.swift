import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

struct CityTests {
    @Test func catalogDecodesAndHasSaneGeometry() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "App/Cities.json"))
        let cities = try JSONDecoder().decode([City].self, from: data)
        #expect(!cities.isEmpty)
        #expect(Set(cities.map(\.id)).count == cities.count)
        for city in cities {
            let note = Comment(rawValue: city.id)
            #expect(!city.id.isEmpty && !city.title.isEmpty && !city.place.isEmpty, note)
            #expect(TimeZone(identifier: city.zone) != nil, note)
            #expect(city.area.isFinite && city.area > 0, note)
            #expect(CLLocationCoordinate2DIsValid(city.region.center), note)
            #expect(city.surrounds(city.region.center), note)
            let view = city.region(for: [])
            #expect(CLLocationCoordinate2DIsValid(view.center), note)
            #expect((0..<90).contains(view.span.latitudeDelta) && view.span.latitudeDelta > 0, note)
            #expect((0..<180).contains(view.span.longitudeDelta) && view.span.longitudeDelta > 0, note)
        }
    }

    @Test func malformedCityRecordsAreRejected() throws {
        let original = try JSONEncoder().encode(city())
        for (key, value) in [("zone", "Invalid/No_Zone" as Any), ("center", [38]), ("bounds", [-120, 38]),
                             ("outline", [[[38]]])] {
            var object = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
            object[key] = value
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(City.self, from: data) }
        }
    }

    @Test func cityWithoutPhotosStillShowsItsCore() throws {
        let destination = try city(core: [-119.97, 37.99, -119.94, 38.01])
        let view = destination.region(for: [])
        #expect(contains(view, .init(latitude: 37.99, longitude: -119.97)))
        #expect(contains(view, .init(latitude: 38.01, longitude: -119.94)))
    }

    @Test func theKeyPartsGetHardlyAnyRoomAroundThem() throws {
        // About 9 km each way.
        let view = try city(core: [-120.05, 37.96, -119.95, 38.04]).region(for: [])
        #expect((0.08...0.09).contains(view.span.latitudeDelta) && (0.10...0.115).contains(view.span.longitudeDelta))
    }

    /// The view's height and width in kilometers, around this latitude.
    private func size(_ view: MKCoordinateRegion) -> (width: Double, height: Double) {
        (view.span.longitudeDelta * 111.2 * cos(view.center.latitude * .pi / 180), view.span.latitudeDelta * 111.2)
    }

    /// How far off the middle a point is, as a share of the view: half is the edge.
    private func offCenter(_ view: MKCoordinateRegion, _ latitude: Double, _ longitude: Double) -> Double {
        max(abs(latitude - view.center.latitude) / view.span.latitudeDelta,
            abs(remainder(longitude - view.center.longitude, 360)) / view.span.longitudeDelta)
    }

    @Test func oneCornerOfAWideCityStaysNearTheMiddle() throws {
        // Key parts about 22 km each way, and a kilometer of stops in their southwest corner.
        let destination = try city(radius: 0.15, core: [-120.12, 37.9, -119.88, 38.1])
        let corner = (0..<30).map { photo("\($0)", 37.91 + Double($0 % 3) * 0.004, -120.11 + Double($0 % 2) * 0.008, at: date(2024, 1, 1 + $0)) }
        let view = destination.region(for: corner)
        #expect(corner.allSatisfy { contains(view, $0.coordinate) })
        #expect(size(view).height < 9)
        #expect(offCenter(view, 37.914, -120.106) < 0.2)
        // Leaning toward the rest.
        #expect(view.center.latitude > 37.917 && view.center.longitude > -120.103)
    }

    @Test func aCoupleOfStopsDowntownShowTheNeighborhoodsAroundThem() throws {
        let destination = try city(radius: 0.15, core: [-120.12, 37.9, -119.88, 38.1])
        let view = destination.region(for: [photo("a", 38, -120), photo("b", 38.002, -119.998, at: date(2024, 1, 2))])
        // Three kilometers every way, and not the whole city.
        for (latitude, longitude) in [(37.973, -120.0), (38.027, -120.0), (38, -120.034), (38, -119.966)] {
            #expect(contains(view, .init(latitude: latitude, longitude: longitude)))
        }
        #expect(size(view).height < 9)
    }

    @Test func theViewHasTheShapeOfTheMapItsFor() throws {
        let destination = try city(radius: 0.15, core: [-120.12, 37.9, -119.88, 38.1])
        let stops = (0..<30).map { photo("\($0)", 38 + Double($0 % 3) * 0.02, -120, at: date(2024, 1, 1 + $0)) }
        for shape in [0.67, 0.92, 1.6] {
            let view = destination.region(for: stops, shape: shape), shown = size(view)
            #expect(abs(shown.width / shown.height - shape) < 0.02 * shape)
            #expect(stops.allSatisfy { contains(view, $0.coordinate) })
        }
    }

    @Test func visitsAllOverStayInViewWithoutGoingFartherForTheKeyParts() throws {
        let destination = try city(radius: 0.3, core: [-120.2, 37.85, -119.8, 38.15])
        let stops = (0..<100).map { photo("\($0)", 37.9 + Double($0 / 10) * 0.02, -120.1 + Double($0 % 10) * 0.022, at: date().addingTimeInterval(Double($0) * 86_400)) }
        let view = destination.region(for: stops)
        #expect(stops.filter { contains(view, $0.coordinate) }.count == stops.count)
        #expect(size(view).height < 34)
    }

    @Test func visitsInTwoTownsKeepBothInView() throws {
        let destination = try city(radius: 0.2, core: [-120.02, 37.99, -119.98, 38.01])
        let towns = (0..<40).map { photo("\($0)", 38 + Double($0 % 2) * 0.12, -120 + Double($0 % 2) * 0.12, at: date().addingTimeInterval(Double($0) * 86_400)) }
        let view = destination.region(for: towns)
        #expect(towns.allSatisfy { contains(view, $0.coordinate) })
    }

    @Test func oneStopFarFromTheRestDoesNotZoomOut() throws {
        let destination = try city(radius: 0.3, core: [-120.02, 37.99, -119.98, 38.01])
        let home = (0..<30).map { photo("\($0)", 38, -120 + Double($0 % 2) * 0.005, at: date(2024, 1, 1 + $0)) }
        let near = destination.region(for: home), strayed = destination.region(for: home + [photo("far", 38.2, -119.8, at: date(2024, 2, 1))])
        #expect(near.span.latitudeDelta == strayed.span.latitudeDelta)
    }

    @Test func somewhereOnlyPassedThroughStillShowsItsKeyParts() throws {
        let destination = try city(radius: 0.15, core: [-120.12, 37.9, -119.88, 38.1])
        // Driving through, a couple of kilometers a minute.
        let drive = (0..<8).map { photo("\($0)", 37.9, -120.1 + Double($0) * 0.025, at: date().addingTimeInterval(Double($0) * 120)) }
        let view = destination.region(for: drive)
        #expect(contains(view, .init(latitude: 38.1, longitude: -119.88)) && contains(view, .init(latitude: 37.9, longitude: -120.12)))
    }

    @Test func aFewSpreadOutStopsOpenWiderThanOne() throws {
        let destination = try city()
        let stops = [photo("west", 38, -120.06), photo("middle", 38.02, -120, at: date(2024, 1, 2)),
                     photo("east", 38.05, -119.96, at: date(2024, 1, 3))]
        let full = destination.region(for: stops)
        #expect(stops.allSatisfy { contains(full, $0.coordinate) })
        #expect(full.span.longitudeDelta > destination.region(for: [stops[0]]).span.longitudeDelta)
    }

    @Test func manyStopsStillFrameAFarNorthernCity() throws {
        let destination = try city(lat: 72, lon: 25, radius: 0.25, core: [24.96, 71.99, 25.01, 72.01])
        let stops = (0..<42).map { i in
            let latitude = 72 + Double(i / 7 - 3) * 0.007
            let longitude = 25 + Double(i % 7 - 3) * 0.025
            let taken = date().addingTimeInterval(Double(i) * 86_400)
            return photo("\(i)", latitude, longitude, at: taken)
        }
        let view = destination.region(for: stops)
        let reversed = destination.region(for: Array(stops.reversed()))
        #expect(CLLocationCoordinate2DIsValid(view.center))
        #expect(abs(view.center.latitude - 72) < 0.2)
        #expect(abs(view.center.longitude - 25) < 0.2)
        #expect(stops.count { contains(view, $0.coordinate) } > stops.count * 4 / 5)
        #expect(stops.filter { contains(view, $0.coordinate) } == stops.filter { contains(reversed, $0.coordinate) })
    }

    @Test func islandOpensWholeEvenWithOneStop() throws {
        let island = try city("Maui", lat: 21, lon: -156, radius: 0.35)
        let whole = try #require(island.whole)
        let view = island.region(for: [photo("edge", 21.01, -156.25)])
        #expect(contains(view, MKMapPoint(x: whole.minX, y: whole.minY).coordinate))
        #expect(contains(view, MKMapPoint(x: whole.maxX, y: whole.maxY).coordinate))
    }

    @Test func stopsAcrossTheDateLineFitInOneLocalView() throws {
        let destination = try city(lat: -18, lon: 179.99, radius: 0.1)
        let stops = [photo("west", -18, 179.96), photo("east", -18, -179.97, at: date(2024, 1, 2))]
        let view = destination.region(for: stops)
        #expect(abs(view.center.longitude) > 179)
        #expect(view.span.longitudeDelta < 1)
        #expect(stops.allSatisfy { contains(view, $0.coordinate) })
        #expect(stops.allSatisfy { destination.contains($0.coordinate) })
    }

    @Test func keyPartsAcrossTheDateLineAreLeanedToward() throws {
        let destination = try city(lat: -18, lon: 179.99, radius: 0.2, core: [179.9, -18.1, -179.9, -17.9])
        let view = destination.region(for: [photo("west", -18, 179.93), photo("again", -18, 179.931, at: date(2024, 1, 2))])
        #expect(view.span.latitudeDelta < 0.09 && view.span.longitudeDelta < 0.09)
        #expect(remainder(view.center.longitude - 179.93, 360) > 0.005)
    }

    @Test func overviewFindsCitiesTogetherAcrossTheDateLine() throws {
        let west = try city("West", lon: 178)
        let east = try city("East", lon: -178)
        let far = try city("Far", lon: 0)
        let view = try #require(City.overview(of: [far, west, east], share: 0.8))
        #expect(contains(view, west.region.center) && contains(view, east.region.center))
        #expect(!contains(view, far.region.center))
        #expect(City.overview(of: [], share: 0.8) == nil)
    }

    @Test func overviewLeavesOnlySmallIsolatedFringesOut() throws {
        let cluster = try (0..<8).map { try city("C\($0)", lat: 35 + Double($0 % 3), lon: -100 + Double($0)) }
        let fringe = try [city("Far1", lat: 28, lon: -145), city("Far2", lat: 29, lon: -146)]
        let view = try #require(City.overview(of: cluster + fringe, share: 0.8))
        #expect(cluster.allSatisfy { contains(view, $0.region.center) })
        #expect(fringe.allSatisfy { !contains(view, $0.region.center) })
        let small = try #require(City.overview(of: Array(cluster.prefix(2)) + [fringe[0]], share: 0.8))
        #expect(contains(small, fringe[0].region.center))
        let balanced = Array(cluster.prefix(4)) + [fringe[0], fringe[1],
            try city("Far3", lat: 30, lon: -147), try city("Far4", lat: 31, lon: -148)]
        let wide = try #require(City.overview(of: balanced, share: 0.8))
        #expect(balanced.allSatisfy { contains(wide, $0.region.center) })
    }

    @Test func bayMarkerDoesNotMoveItsPage() throws {
        let bay = try #require(bundled()["BayArea"])
        #expect(bay.mapCenter.latitude == City.sanFrancisco.center.latitude)
        #expect(bay.mapCenter.longitude == City.sanFrancisco.center.longitude)
        #expect(bay.region(for: []).center.longitude == City.bayArea.center.longitude)
    }

    @Test func oneCityFarSouthDoesNotPullTheOverviewOffTheOthers() throws {
        let north = try [city("Seattle", lat: 47.6, lon: -122.3), city("San Francisco", lat: 37.8, lon: -122.4), city("Montréal", lat: 45.5, lon: -73.6),
                         city("Miami", lat: 25.8, lon: -80.2), city("San Juan", lat: 18.4, lon: -66.1)]
        let all = try #require(City.overview(of: north, share: 0.8))
        #expect(north.allSatisfy { contains(all, $0.region.center) })
        // Close enough to fit along with the rest.
        let lima = try city("Lima", lat: -12, lon: -77), wide = try #require(City.overview(of: north + [lima], share: 0.8))
        #expect((north + [lima]).allSatisfy { contains(wide, $0.region.center) })
        let far = try city("Buenos Aires", lat: -34.6, lon: -58.4), view = try #require(City.overview(of: [far] + north, share: 0.8))
        #expect(!contains(view, far.region.center))
        #expect(abs(view.center.latitude - all.center.latitude) < 0.01 && abs(view.center.longitude - all.center.longitude) < 0.01)
        #expect(abs(view.span.latitudeDelta - all.span.latitudeDelta) < 0.01)
    }

    @Test func photosJustAcrossTheDateLineAreStillNearby() throws {
        let destination = try city(lat: -18, lon: 179.97, radius: 0.02)
        let justAcross = photo("neighbor", -18, -179.99)
        let fartherAcross = photo("outing", -18, -179.6)
        let nowhereNear = photo("far", -18, 0)
        #expect(destination.isBeside(justAcross.coordinate))
        #expect(destination.surroundings.contains(fartherAcross))
        #expect(!destination.surroundings.contains(nowhereNear))
    }

    /// The real cities, with visits of a few kinds.
    private func bundled() throws -> [String: City] {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let cities = try JSONDecoder().decode([City].self, from: Data(contentsOf: root.appending(path: "App/Cities.json")))
        return Dictionary(uniqueKeysWithValues: cities.map { ($0.id, $0) })
    }

    private func visits(_ spots: [(Double, Double)]) -> [Photo] {
        spots.enumerated().map { photo("\($0)", $1.0, $1.1, at: date().addingTimeInterval(Double($0) * 86_400)) }
    }

    @Test func everyCityOpensOnItsKeyPartsUntilYouVisit() throws {
        for city in try bundled().values where !["SanFrancisco", "BayArea"].contains(city.id) && !city.isWhole {
            let note = Comment(rawValue: city.id), core = try #require(city.core, note), center = city.region.center
            let unvisited = city.region(for: [])
            #expect(contains(unvisited, .init(latitude: core[1], longitude: core[0])), note)
            #expect(contains(unvisited, .init(latitude: core[3], longitude: core[2])), note)
            // One stop is the subject: a few kilometers around it, never off in a corner.
            let view = city.region(for: visits([(center.latitude, center.longitude)]))
            guard city.contains(center) else { continue }
            #expect(size(view).height < 8, note)
            // Within the middle half, give or take the 400 m squares stops are counted in.
            #expect(offCenter(view, center.latitude, center.longitude) < 0.25, note)
        }
    }

    @Test func aFewDaysInOldSanJuanShowTheTownNextDoor() throws {
        let view = try #require(bundled()["SanJuan"]).region(for: visits([(18.466, -66.116), (18.465, -66.110), (18.468, -66.121)]))
        // The old town and Condado, leaning toward the rest, and no farther than a few kilometers.
        #expect(contains(view, .init(latitude: 18.466, longitude: -66.116)) && contains(view, .init(latitude: 18.457, longitude: -66.082)))
        #expect(view.center.longitude > -66.11 && size(view).height < 8)
    }

    @Test func spreadOutAndWellExploredVisitsAllStayInView() throws {
        let cities = try bundled()
        // Hollywood and Santa Monica.
        let apart = [(34.101, -118.327), (34.010, -118.496)]
        let angeles = try #require(cities["LosAngeles"]).region(for: visits(apart))
        #expect(apart.allSatisfy { contains(angeles, .init(latitude: $0.0, longitude: $0.1)) })
        let everywhere: [(Double, Double)] = (0..<400).map { (i: Int) in (41.70 + Double(i / 20) * 0.015, -87.80 + Double(i % 20) * 0.01) }
        let chicago = try #require(cities["Chicago"]).region(for: visits(everywhere))
        #expect(contains(chicago, .init(latitude: 41.73, longitude: -87.77)) && contains(chicago, .init(latitude: 41.96, longitude: -87.63)))
        #expect(chicago.span.latitudeDelta < 0.6)
    }

    @Test func aStrayPhotoFarAwayDoesNotZoomOutASmallTown() throws {
        let boonville = try #require(bundled()["Boonville"]), middle = boonville.region.center
        let home = (0..<30).map { (middle.latitude + Double($0 % 3) * 0.0005, middle.longitude) }
        let near = boonville.region(for: visits(home)), strayed = boonville.region(for: visits(home + [(middle.latitude + 0.4, middle.longitude)]))
        #expect(near.span.latitudeDelta == strayed.span.latitudeDelta)
        // Close enough for photos.
        #expect(near.span.latitudeDelta < 0.027)
    }

    @Test func sanFranciscoAndTheBayAreaKeepTheirOwnViews() throws {
        let cities = try bundled()
        let stop = visits([(37.76, -122.42)])
        #expect(try #require(cities["SanFrancisco"]).region(for: stop).span.latitudeDelta == City.sanFrancisco.span.latitudeDelta)
        #expect(try #require(cities["BayArea"]).region(for: stop).span.latitudeDelta == City.bayArea.span.latitudeDelta)
    }
}
