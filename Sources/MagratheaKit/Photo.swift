import Foundation

public struct Photo: Identifiable, Hashable, Sendable {
    public enum Kind: Int, Sendable { case image, live, video }

    public let id: String
    public let date: Date
    public let latitude: Double
    public let longitude: Double
    public let kind: Kind

    public init(id: String, date: Date, latitude: Double, longitude: Double, kind: Kind) {
        self.id = id
        self.date = date
        self.latitude = latitude
        self.longitude = longitude
        self.kind = kind
    }
}

public struct Bounds: Sendable, Equatable {
    public let south: Double
    public let north: Double
    public let west: Double
    public let east: Double

    /// West greater than east means the viewport crosses the antimeridian.
    public init(south: Double, north: Double, west: Double, east: Double) {
        self.south = south
        self.north = north
        self.west = west
        self.east = east
    }

    public static let world = Bounds(south: -90, north: 90, west: -180, east: 180)

    public func contains(_ photo: Photo) -> Bool { contains(latitude: photo.latitude, longitude: photo.longitude) }

    public func contains(latitude: Double, longitude x: Double) -> Bool {
        guard latitude >= south, latitude <= north else { return false }
        if west > east { return x >= west || x <= east }
        return (x >= west && x <= east) || (west == -180 && x == 180) || (east == 180 && x == -180)
    }
}
