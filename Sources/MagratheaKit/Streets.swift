import Foundation

/// Geometry is ordered from `a` to `b`, each point (longitude, latitude). A city has millions of them,
/// so they sit side by side rather than each in an array of its own.
public struct StreetSegment: Codable, Sendable {
    public let a: Int
    public let b: Int
    public let name: String
    public let district: String
    public let meters: Double
    public let points: [SIMD2<Double>]
    /// In a neighboring town, which doesn't count toward how much of the city you've seen.
    public var outside = false
    /// How many places people go are within about 250 m: restaurants, shops, sights, parks, beaches. Nil if the map doesn't say.
    public var places: Int?

    /// How much it counts toward exploring a city. A street with a hundred places nearby counts ten times as much as one
    /// with a single place, and a street with none still counts a little.
    public var weight: Double { meters * (places.map { (Double($0) + 0.01).squareRoot() } ?? 1) }

    private enum CodingKeys: String, CodingKey { case a, b, name, district, meters, points }

    public init(a: Int, b: Int, name: String, district: String, meters: Double, points: [SIMD2<Double>], outside: Bool = false, places: Int? = nil) {
        self.a = a
        self.b = b
        self.name = name
        self.district = district
        self.meters = meters
        self.points = points
        self.outside = outside
        self.places = places
    }

    /// Everything but the geometry, which takes most of the memory.
    public var outlined: StreetSegment {
        StreetSegment(a: a, b: b, name: name, district: district, meters: meters, points: [], outside: outside, places: places)
    }
}

/// A section read from the city network, without allocating an array for its coordinates.
public struct StreetSection: Sendable {
    public let a, b: Int
    public let name, district: String
    public let meters: Double
    public let points: Coordinates
    public let outside: Bool
    public let places: Int?

    public var weight: Double { meters * (places.map { (Double($0) + 0.01).squareRoot() } ?? 1) }

    public struct Coordinates: RandomAccessCollection, Sendable {
        fileprivate enum Storage: Sendable {
            case plain([SIMD2<Double>])
            case packed(ArraySlice<SIMD2<Int32>>)
        }
        fileprivate let storage: Storage

        public var startIndex: Int { 0 }
        public var endIndex: Int {
            switch storage {
            case .plain(let points): points.count
            case .packed(let points): points.count
            }
        }

        public subscript(index: Int) -> SIMD2<Double> {
            switch storage {
            case .plain(let points): return points[index]
            case .packed(let points):
                let point = points[points.startIndex + index]
                return SIMD2(Double(point.x) / 1e6, Double(point.y) / 1e6)
            }
        }
    }
}

/// MAG1 stores lengths in decimeters and coordinates in millionths of a degree. Keep those integers
/// in flat arrays, with the original section numbers and exact decoded values.
public struct StreetSegments: RandomAccessCollection, Sendable {
    struct Row: Sendable {
        let a, b: Int32
        let name, district, length, end: UInt32
        var places = UInt32.max
    }

    struct Pack: Sendable {
        let names: [String]
        var districts: [(name: String, outside: Bool)]
        let rows: [Row]
        var points: [SIMD2<Int32>]
    }

    private enum Storage: Sendable {
        case pack(Pack)
        case plain([StreetSegment])
    }
    private var storage: Storage

    public init(_ plain: [StreetSegment]) { storage = .plain(plain) }
    init(_ pack: Pack) { storage = .pack(pack) }

    public var startIndex: Int { 0 }
    public var endIndex: Int {
        switch storage {
        case .pack(let pack): pack.rows.count
        case .plain(let array): array.count
        }
    }

    public var pointCount: Int {
        switch storage {
        case .pack(let pack): pack.points.count
        case .plain(let array): array.reduce(0) { $0 + $1.points.count }
        }
    }

    public subscript(index: Int) -> StreetSection {
        switch storage {
        case .plain(let array):
            let row = array[index]
            return StreetSection(a: row.a, b: row.b, name: row.name, district: row.district, meters: row.meters,
                                 points: .init(storage: .plain(row.points)), outside: row.outside, places: row.places)
        case .pack(let pack):
            let row = pack.rows[index], area = pack.districts[Int(row.district)]
            let start = index == 0 ? 0 : Int(pack.rows[index - 1].end)
            let points = pack.points.isEmpty ? [] : pack.points[start..<Int(row.end)]
            return StreetSection(a: Int(row.a), b: Int(row.b), name: pack.names[Int(row.name)], district: area.name,
                                 meters: Double(row.length) / 10, points: .init(storage: .packed(points)), outside: area.outside,
                                 places: row.places == .max ? nil : Int(row.places))
        }
    }

    public mutating func renameDistricts(_ name: (String) -> String) {
        switch storage {
        case .pack(var pack):
            var seen = Set<UInt32>()
            for row in pack.rows where seen.insert(row.district).inserted {
                let i = Int(row.district)
                pack.districts[i].name = name(pack.districts[i].name)
            }
            storage = .pack(pack)
        case .plain(let array):
            storage = .plain(array.map {
                StreetSegment(a: $0.a, b: $0.b, name: $0.name, district: name($0.district), meters: $0.meters,
                              points: $0.points, outside: $0.outside, places: $0.places)
            })
        }
    }

    /// Once projected geometry is ready, only keep the section attributes.
    public mutating func removePoints() {
        switch storage {
        case .pack(var pack):
            pack.points = []
            storage = .pack(pack)
        case .plain(let array):
            storage = .plain(array.map(\.outlined))
        }
    }
}

/// One entry per segment per local day. A direct match takes precedence over an inference.
public struct StreetVisit: Sendable {
    public let segment: Int
    public let date: Date
    public let inferred: Bool
    public let photoID: String

    public init(segment: Int, date: Date, inferred: Bool, photoID: String) {
        self.segment = segment
        self.date = date
        self.inferred = inferred
        self.photoID = photoID
    }
}

public struct WalkHistory: Sendable {
    public let visits: [StreetVisit]
    /// Photos by the segment they were taken on, oldest first.
    public let photos: [Int: [Photo]]
}
