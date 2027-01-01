import CoreLocation
import MagratheaKit
import Testing
@testable import MagratheaAppLogic

@Test func theLookupMissesNoCityThatSurroundsAPoint() {
    func made(_ id: Int, south: Double, north: Double, west: Double, east: Double) -> City {
        City(id: "\(id)", title: "\(id)", place: "", zone: "UTC", center: [(south + north) / 2, west],
             bounds: Bounds(south: south, north: north, west: west, east: east), fileURL: URL(filePath: "/none"))
    }
    var seed: UInt64 = 7
    func random(_ range: ClosedRange<Double>) -> Double {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        return range.lowerBound + Double(seed % 100_000) / 100_000 * (range.upperBound - range.lowerBound)
    }
    var cities = (0..<60).map { i -> City in
        let south = random(-3...2), west = random(-3...2)
        return made(i, south: south, north: south + random(0.01...1.4), west: west, east: west + random(0.01...1.4))
    }
    // Across the date line, up against it, and on either side of it.
    cities.append(made(60, south: -1, north: 1, west: 179.4, east: -179.4))
    cities.append(made(61, south: -1, north: 1, west: 179, east: 179.998))
    cities.append(made(62, south: -1, north: 1, west: -179.998, east: -179))
    let lookup = CityLookup(cities)
    var points = (0..<20_000).map { _ in (random(-4...4), random(-4...4)) }
    points += (0..<2_000).map { _ in (random(-1.5...1.5), remainder(random(178...182), 360)) }
    points += [(0, 180), (0, -180)]
    // Right on the edges.
    for city in cities {
        let box = city.bounds
        points += [(box.south, box.west), (box.north, box.east)]
    }
    for (latitude, longitude) in points {
        let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let all = cities.indices.filter { cities[$0].surrounds(point) }
        let near = lookup.near(latitude: latitude, longitude: longitude)
        #expect(near == near.sorted() && Set(near).count == near.count)
        #expect(near.filter { cities[$0].surrounds(point) } == all, "\(latitude), \(longitude)")
    }
}
