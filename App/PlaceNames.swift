#if os(macOS)
import Foundation
import MagratheaKit
import MapKit
import os

/// Names that can be worked out on the Mac, even out at sea. The map comes from Natural Earth.
enum PlaceNames {
    struct Name: Hashable, Sendable {
        enum Kind: UInt8, Sendable {
            case water, country, province, town, feature, city
        }
        let text: String
        let kind: Kind
        var isBroad: Bool { kind.rawValue < Kind.town.rawValue }
    }

    private static let cached = OSAllocatedUnfairLock<NameMap?>(initialState: nil)
    private static let map: NameMap = {
        let map = NameMap()
        cached.withLock { $0 = map }
        return map
    }()

    /// The library asks off the main thread. The viewer and panel can also wait without blocking the UI.
    static func load() { _ = map }

    static func name(at point: CLLocationCoordinate2D) -> Name { map.name(at: point) }

    static func readyName(at point: CLLocationCoordinate2D) -> Name? {
        cached.withLock { $0 }?.name(at: point)
    }

    struct Catalog: Sendable {
        let cities: [City]
        private let lookup: CityLookup

        init(_ cities: [City]) {
            self.cities = cities.sorted { ($0.area, $0.id) < ($1.area, $1.id) }
            lookup = CityLookup(self.cities, beside: true)
        }

        func city(at point: CLLocationCoordinate2D) -> City? {
            guard CLLocationCoordinate2DIsValid(point) else { return nil }
            return lookup.near(latitude: point.latitude, longitude: point.longitude).lazy
                .map { cities[$0] }.first { $0.containsForAdventure(point) }
        }

        /// Prefer the city you're actually in, then the nearest one whose neighboring towns reach the spot.
        func city(inOrBeside point: CLLocationCoordinate2D) -> City? {
            guard CLLocationCoordinate2DIsValid(point) else { return nil }
            let nearby = lookup.near(latitude: point.latitude, longitude: point.longitude).lazy.map { cities[$0] }
            if let inside = nearby.first(where: { $0.containsForAdventure(point) }) { return inside }
            let here = MKMapPoint(point)
            return nearby.filter { $0.isBeside(point) }.min {
                here.distance(to: MKMapPoint($0.region.center)) < here.distance(to: MKMapPoint($1.region.center))
            }
        }

        func name(at point: CLLocationCoordinate2D) -> Name {
            city(at: point).map { Name(text: $0.title, kind: .city) } ?? PlaceNames.name(at: point)
        }

        /// Most photos win. One distant connection shouldn't name a whole album.
        func name(in photos: some Sequence<Photo>) -> Name? {
            var counts: [Name: Int] = [:]
            for photo in photos { counts[name(at: photo.coordinate), default: 0] += 1 }
            return counts.max { ($0.value, $0.key.kind.rawValue, $1.key.text) < ($1.value, $1.key.kind.rawValue, $0.key.text) }?.key
        }
    }
}

private struct NameMap: Sendable {
    private static let rows = 18_000, columns = 36_000
    private let names: [PlaceNames.Name]
    private let start: [Int]
    private let positions: [UInt16]
    private let labels: [UInt16]
    private let enclaves: [Enclave]

    /// These outlines are smaller than the country grid, so a cell alone can't name them.
    private struct Enclave: Sendable {
        let name: PlaceNames.Name
        let rings: [[SIMD2<Double>]]
        let west, east, south, north: Double

        init(name: PlaceNames.Name, rings: [[SIMD2<Double>]]) {
            self.name = name
            self.rings = rings
            let all = rings.flatMap { $0 }
            (west, east) = (all.map(\.x).min()!, all.map(\.x).max()!)
            (south, north) = (all.map(\.y).min()!, all.map(\.y).max()!)
        }

        func contains(_ point: CLLocationCoordinate2D) -> Bool {
            let x = point.longitude, y = point.latitude
            guard (west...east).contains(x), (south...north).contains(y) else { return false }
            var inside = false
            for ring in rings {
                guard var last = ring.last else { continue }
                for next in ring {
                    if (last.y > y) != (next.y > y), x < (next.x - last.x) * (y - last.y) / (next.y - last.y) + last.x {
                        inside.toggle()
                    }
                    last = next
                }
            }
            return inside
        }
    }

    init() {
#if SWIFT_PACKAGE
        let bundle = Bundle.module
#else
        let bundle = Bundle.main
#endif
        let empty = PlaceNames.Name(text: "", kind: .water)
        guard let url = bundle.url(forResource: "PlaceNames", withExtension: "bin"),
              let packed = NSData(contentsOf: url), let data = try? packed.decompressed(using: .lzma) as Data,
              data.starts(with: [80, 78, 48, 50]) else {
            (names, start, positions, labels, enclaves) = ([empty], Array(repeating: 0, count: Self.rows + 1), [], [], [])
            return
        }
        (names, start, positions, labels, enclaves) = data.withUnsafeBytes { bytes in
            var offset = 4, names = [empty], start = [0], positions: [UInt16] = [], labels: [UInt16] = []
            func next() -> UInt16 {
                defer { offset += 2 }
                return UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            }
            for _ in 0..<Int(next()) {
                let kind = PlaceNames.Name.Kind(rawValue: bytes[offset]) ?? .country
                offset += 1
                let length = Int(next())
                names.append(.init(text: String(decoding: bytes[offset..<(offset + length)], as: UTF8.self), kind: kind))
                offset += length
            }
            func degree() -> Double {
                defer { offset += 4 }
                return Double(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self))) / 100_000
            }
            let enclaves = (0..<Int(next())).map { _ in
                let name = names[Int(next())]
                let rings = (0..<Int(next())).map { _ in
                    (0..<Int(next())).map { _ in SIMD2(degree(), degree()) }
                }
                return Enclave(name: name, rings: rings)
            }
            start.reserveCapacity(Self.rows + 1)
            positions.reserveCapacity((bytes.count - offset) / 4)
            labels.reserveCapacity((bytes.count - offset) / 4)
            for _ in 0..<Self.rows {
                var column: UInt16 = 0
                for _ in 0..<Int(next()) {
                    column += next()
                    positions.append(column)
                    labels.append(next())
                }
                start.append(positions.count)
            }
            return (names, start, positions, labels, enclaves)
        }
    }

    func name(at point: CLLocationCoordinate2D) -> PlaceNames.Name {
        guard CLLocationCoordinate2DIsValid(point) else { return .init(text: "Earth", kind: .water) }
        if let enclave = enclaves.first(where: { $0.contains(point) }) { return enclave.name }
        let latitude = point.latitude, longitude = point.longitude
        if latitude == -90 { return .init(text: "Antarctica", kind: .country) }
        let row = min(Self.rows - 1, Int((latitude + 90) * 100))
        let column = Int((longitude + 180) * 100) % Self.columns
        let i = cut(row, column)
        let here = i < start[row] ? names[0] : names[Int(labels[i])]
        if here.kind == .feature { return here }
        // A pier or a beach can sit beyond the mapped coast. Lakes and parks count just beside their outlines too.
        if here.kind == .water {
            if let land = nearby(point, row: row, column: column, within: 2_000, where: { $0.kind != .water }) { return land }
        } else {
            return nearby(point, row: row, column: column, within: 750, where: { $0.kind == .feature }) ?? here
        }
        if !here.text.isEmpty { return here }
        // The named sea polygons don't tile the whole ocean.
        let basin: String
        switch latitude {
        case 66...: basin = "Arctic Ocean"
        case ...(-60): basin = "Southern Ocean"
        default:
            if (20..<147).contains(longitude), latitude < 25 { basin = "Indian Ocean" }
            else if (-69..<20).contains(longitude) { basin = "Atlantic Ocean" }
            else { basin = "Pacific Ocean" }
        }
        return .init(text: basin, kind: .water)
    }

    private func cut(_ row: Int, _ column: Int) -> Int {
        var low = start[row], high = start[row + 1]
        while low < high {
            let middle = (low + high) / 2
            if positions[middle] <= column { low = middle + 1 }
            else { high = middle }
        }
        return low - 1
    }

    /// Compare nearby runs to the actual point, including runs wrapped across longitude 180°.
    private func nearby(_ point: CLLocationCoordinate2D, row: Int, column: Int, within reach: Double,
                        where accepts: (PlaceNames.Name) -> Bool) -> PlaceNames.Name? {
        let step = 1_111.95, x = ((point.longitude + 180) * 100).truncatingRemainder(dividingBy: Double(Self.columns))
        let y = (point.latitude + 90) * 100, width = step * max(0.0001, cos(point.latitude * .pi / 180))
        let rows = Int(ceil(reach / step))
        var best = reach * reach, name: PlaceNames.Name?
        for other in max(0, row - rows)...min(Self.rows - 1, row + rows) {
            let dy = max(0, max(Double(other) - y, y - Double(other + 1))) * step
            guard dy * dy < best else { continue }
            let first = start[other], end = start[other + 1], here = cut(other, column)
            func offer(_ i: Int, _ dx: Double) -> Bool {
                let distance = dx * dx + dy * dy
                guard distance < best else { return false }
                let candidate = names[Int(labels[i])]
                if accepts(candidate) { (best, name) = (distance, candidate) }
                return true
            }
            if here >= first { _ = offer(here, 0) }
            if here + 1 < end {
                for i in (here + 1)..<end {
                    if !offer(i, max(0, Double(positions[i]) - x) * width) { break }
                }
            }
            if here > first {
                for i in stride(from: here - 1, through: first, by: -1) {
                    if !offer(i, max(0, x - Double(positions[i + 1])) * width) { break }
                }
            }
            let world = Double(Self.columns)
            if x * width < reach, first < end {
                for i in (first..<end).reversed() {
                    let right = i + 1 < end ? Double(positions[i + 1]) : world
                    if !offer(i, (world + x - right) * width) { break }
                }
            }
            if (world - x) * width < reach {
                for i in first..<end {
                    if !offer(i, (world - x + Double(positions[i])) * width) { break }
                }
            }
        }
        return name
    }
}
#endif
