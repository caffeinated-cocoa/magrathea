import Foundation
import MapKit
import Testing
@testable import MagratheaAppLogic

struct PlaceNamesTests {
    @Test(arguments: [
        (12.520, -70.035, "Aruba"), (12.550, -70.056, "Aruba"), (12.573, -70.047, "Aruba"),
        (12.107, -68.933, "Curaçao"), (12.350, -69.151, "Curaçao"), (12.136, -68.985, "Curaçao"),
        (12.150, -68.270, "Bonaire"), (12.158, -68.310, "Bonaire"),
        (19.295, -81.381, "Grand Cayman"), (19.338, -81.383, "Grand Cayman"),
        (18.029, -63.046, "Sint Maarten"), (18.019, -63.046, "Sint Maarten"), (18.067, -63.084, "Saint Martin"),
        (18.200, -63.070, "Anguilla"), (17.895, -62.848, "Saint Barthélemy"),
        (17.116, -61.845, "Antigua"), (17.007, -61.766, "Antigua"), (17.638, -61.800, "Barbuda"),
        (17.299, -62.720, "Saint Kitts"), (17.143, -62.622, "Nevis"),
        (16.241, -61.538, "Guadeloupe"), (15.418, -61.358, "Dominica"), (14.608, -61.075, "Martinique"),
        (14.010, -60.989, "Saint Lucia"), (13.825, -61.067, "Saint Lucia"),
        (13.100, -59.616, "Barbados"), (13.177, -59.640, "Barbados"),
        (18.171, -66.400, "Puerto Rico"), (18.113, -65.444, "Vieques"),
        (39.100, -120.050, "Lake Tahoe"), (39.080, -120.143, "Lake Tahoe"),
        (47.700, -87.500, "Lake Superior"), (46.450, 6.550, "Lake Geneva"),
        (-15.830, -69.380, "Lake Titicaca"), (53.500, 108.000, "Lake Baikal"), (-1, 32, "Lake Victoria"),
        (44.660, -110.430, "Yellowstone National Park"), (37.740, -119.580, "Yosemite National Park"),
        (37.270, -113.030, "Zion National Park"), (47.810, -123.620, "Olympic National Park"),
        (63.120, -150.300, "Denali National Park"), (36.080, -112.130, "Grand Canyon National Park"),
        (48.700, -113.660, "Glacier National Park"), (40.350, -105.690, "Rocky Mountain National Park"),
        (25.410, -80.840, "Everglades National Park"),
        (34.008, -118.500, "California"), (33.978, -118.468, "California"),
        (30, -43, "Atlantic Ocean"), (2, -148, "Pacific Ocean"), (-20, -120, "Pacific Ocean"), (-25, 85, "Indian Ocean"),
        (90, 0, "Arctic Ocean"), (-90, 0, "Antarctica"), (10, 179.999, "Pacific Ocean"), (10, -179.999, "Pacific Ocean"),
        (25, -90, "Gulf of America"), (36.128, -5.346, "Gibraltar"), (43.733, 7.420, "Monaco"),
        (41.9033, 12.4534, "Vatican City"), (43.940, 12.466, "San Marino"), (42.580, 1.600, "Andorra"),
        (-29.560, 28.270, "Lesotho"), (35.400, -118.710, "California"), (39.100, -116.490, "Nevada"),
        (38.900, -111.670, "Utah"), (39.090, -106.590, "Colorado"), (52.620, -113.100, "Alberta"),
        (49.060, -72.800, "Quebec"), (71, -43, "Greenland"), (23.800, 120.960, "Taiwan"),
    ])
    func widelyKnownPlaces(latitude: Double, longitude: Double, expected: String) {
        let name = PlaceNames.name(at: .init(latitude: latitude, longitude: longitude))
        #expect(name.text == expected)
    }

    @Test func everyPartOfTheWorldHasANameAndLookupsAreFast() {
        PlaceNames.load()
        var sites: [CLLocationCoordinate2D] = []
        for y in -90...90 {
            for x in stride(from: -180, through: 180, by: 5) { sites.append(.init(latitude: Double(y), longitude: Double(x))) }
        }
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            var named = 0
            for i in 0..<85_000 {
                let place = PlaceNames.name(at: sites[i % sites.count])
                if !place.text.isEmpty { named += 1 }
            }
            #expect(named == 85_000)
        }
        #expect(elapsed < .seconds(5), "85,000 names took \(elapsed)")
    }

    @Test func aCatalogCityWinsAndAGroupUsesTheNameMostPhotosHaveInCommon() throws {
        let catalogCity = try city("Port", lat: 12.52, lon: -70.035, radius: 0.02)
        let catalog = PlaceNames.Catalog([catalogCity])
        let harbor = photo("harbor", 12.52, -70.035)
        #expect(catalog.name(at: harbor.coordinate) == .init(text: "Port", kind: .city))
        #expect(catalog.name(in: [harbor, photo("beach", 12.55, -70.056), photo("north", 12.573, -70.047)])?.text == "Aruba")
    }
}
