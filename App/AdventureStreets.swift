#if os(macOS)
import Foundation
import MagratheaKit
import os

/// The street or trail nearest to each of some places, from the city maps. A town that isn't divided into parts has
/// nothing else to tell one walk there from another.
enum AdventureStreets {
    struct Spot: Hashable, Sendable {
        let latitude, longitude: Double
        init(_ photo: Photo) { (latitude, longitude) = (photo.latitude, photo.longitude) }
    }

    /// How far from a street still counts as on it, in meters.
    private static let reach = 45.0
    private static let known = OSAllocatedUnfairLock(initialState: [Spot: String?]())

    /// Reads each city's map at most once for the same places. `spots` go with the city whose map they're on.
    static func names(for spots: [(city: City, spots: Set<Spot>)]) -> [Spot: String] {
        let new = known.withLock { known in
            spots.map { (city: $0.city, spots: $0.spots.filter { known[$0] == nil }) }.filter { !$0.spots.isEmpty }
        }
        DispatchQueue.concurrentPerform(iterations: new.count) { i in
            let found = autoreleasepool {
                new[i].city.fileURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
                    .flatMap { try? find(new[i].spots, in: $0) } ?? [:]
            }
            known.withLock { for spot in new[i].spots { $0[spot] = .some(found[spot]) } }
        }
        return known.withLock { known in
            var names: [Spot: String] = [:]
            for spot in spots.flatMap(\.spots) { if let name = known[spot] ?? nil { names[spot] = name } }
            return names
        }
    }

    /// Degrees across a square, a little more than `reach`.
    private static let size = 0.0006
    private static func square(_ degrees: Double) -> Int { Int((degrees / size).rounded(.down)) }
    private static func key(_ x: Int, _ y: Int) -> Int { x &* 1_000_003 &+ y }

    static func find(_ spots: Set<Spot>, in data: Data) throws -> [Spot: String] {
        let spots = Array(spots)
        var squares: [Int: [Int]] = [:], bounds = (low: SIMD2(180.0, 90), high: SIMD2(-180.0, -90))
        for (i, spot) in spots.enumerated() {
            let at = SIMD2(spot.longitude, spot.latitude), x = square(at.x), y = square(at.y)
            bounds = (pointwiseMin(bounds.low, at - 2 * size), pointwiseMax(bounds.high, at + 2 * size))
            // In its neighbors too, so that a street only has to look at the ones it passes through.
            for x in x - 1...x + 1 { for y in y - 1...y + 1 { squares[key(x, y), default: []].append(i) } }
        }
        var names: [String] = [], all = Set<String>()
        // Worked out only for the few names that are near any of them.
        var said: [Int: String?] = [:]
        var best = [(name: Int, meters: Double)](repeating: (-1, reach), count: spots.count)
        try StreetPack.lines(from: data) { names = $0; all = Set($0) } visit: { name, a, b in
            guard max(a.x, b.x) > bounds.low.x, min(a.x, b.x) < bounds.high.x,
                  max(a.y, b.y) > bounds.low.y, min(a.y, b.y) < bounds.high.y else { return }
            let steps = max(1, Int((max(abs(b.x - a.x), abs(b.y - a.y)) / size).rounded(.up)))
            var last: Int?
            for step in 0...steps {
                let p = a + (b - a) * (Double(step) / Double(steps)), here = key(square(p.x), square(p.y))
                guard here != last else { continue }
                last = here
                guard let near = squares[here] else { continue }
                if said[name] == nil { said[name] = .some(plain(names[name], among: all)) }
                guard said[name] != .some(nil) else { return }
                for i in near {
                    let spot = spots[i], scale = SIMD2(cos(spot.latitude * .pi / 180), 1) * 111_195
                    let from = (a - SIMD2(spot.longitude, spot.latitude)) * scale, along = (b - a) * scale
                    let length = (along * along).sum()
                    let t = length > 0 ? min(1, max(0, -(from * along).sum() / length)) : 0
                    let off = from + along * t, meters = (off * off).sum().squareRoot()
                    if meters < best[i].meters { best[i] = (name, meters) }
                }
            }
        }
        var found: [Spot: String] = [:]
        for (spot, best) in zip(spots, best) where best.name >= 0 { found[spot] = said[best.name] ?? nil }
        return found
    }

    // Kept, because making one takes far longer than using it.
    nonisolated(unsafe) private static let sidewalk = #/ (East |West |North |South )?Sidewalk$|\.\.\.$/#
    /// Without a word that says it's a street, "San Salvador" would be somewhere else.
    nonisolated(unsafe) private static let street = #/ (Street|Avenue|Boulevard|Drive|Road|Way|Lane|Place|Row|Terrace|Parkway|Circle|Court|Trail|Path|Greenway|Boardwalk|Promenade|Loop|Walk|Mall|Dunes|Pier|Alley)\b|^(The Embarcadero|Broadway|Bridgeway|Boardwalk|Malecón|Pier \d+)|^(North |South |East |West )?(Calle|Avenida|Paseo|Mirador|Puente|Rua|Rue|Via|Viale|Boulevard|Quai|Plaza|Place|Piazza) |(straße|gatan|gracht|straat|allee|kai|platz)$/#
    nonisolated(unsafe) private static let odd = #/Freeway|Expressway|Highway|Skyway|Interstate|Bikeway|Bike Path|Parking|Entrance|Exit|Ramp|Departures|Arrivals|Terminal|Zone |Taxi|Overpass|Lower Level|Driveway|Garage|Gate |Transit|["\/]|^[A-Z]{1,3}[- ]?\d/#
    nonisolated(unsafe) private static let end = #/(North|South|East|West) (.+ .+)/#
    nonisolated(unsafe) private static let trail = #/Trail|Greenway|Boardwalk|Promenade|Loop|Canyon|Malecón/#

    static func isTrail(_ name: String) -> Bool { name.contains(trail) }

    /// What you'd call a street, or nil if it has no real name. `all` are the names on its map.
    static func plain(_ name: String, among all: Set<String>) -> String? {
        let short = name.replacing(sidewalk, with: "")
        guard short.count <= 28, short.contains(street), !short.contains(odd) else { return nil }
        // One street with two ends, like North and South Palm Canyon Drive.
        if let match = short.wholeMatch(of: end) {
            let rest = String(match.2)
            if all.contains(rest) || ["North", "South", "East", "West"].contains(where: { $0 != match.1 && all.contains("\($0) \(rest)") }) { return rest }
        }
        return short
    }
}
#endif
