import Foundation
import MagratheaKit
import MapKit
import Photos
import Testing
@testable import MagratheaAppLogic

let utc = TimeZone(secondsFromGMT: 0)!

func date(_ year: Int = 2024, _ month: Int = 1, _ day: Int = 1, _ hour: Int = 12,
          _ minute: Int = 0, zone: TimeZone = utc) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

func photo(_ id: String, _ lat: Double = 38, _ lon: Double = -120, at time: Date = date(),
           kind: Photo.Kind = .image) -> Photo {
    Photo(id: id, date: time, latitude: lat, longitude: lon, kind: kind)
}

func city(_ id: String = "TestCity", title: String? = nil, place: String = "California",
          zone: String = "UTC", lat: Double = 38, lon: Double = -120,
          radius: Double = 0.1, core: [Double]? = nil, file: URL? = nil) throws -> City {
    let west = lon - radius, east = lon + radius, south = lat - radius, north = lat + radius
    func ring(_ x: Double, _ y: Double) -> [[Double]] {
        [[x, south], [y, south], [y, north], [x, north]]
    }
    let wrappedWest = remainder(west, 360), wrappedEast = remainder(east, 360)
    let outline = wrappedWest > wrappedEast ? [ring(wrappedWest, 180), ring(-180, wrappedEast)] : [ring(west, east)]
    var object: [String: Any] = [
        "id": id, "title": title ?? id, "region": place, "zone": zone,
        "center": [lat, lon], "bounds": [wrappedWest, south, wrappedEast, north],
        "outline": outline
    ]
    if let core { object["core"] = core }
    var decoded = try JSONDecoder().decode(City.self, from: JSONSerialization.data(withJSONObject: object))
    decoded.fileURL = file
    return decoded
}

func street(_ id: Int, from lon: Double = -120, to end: Double = -119.999,
            lat: Double = 38, name: String = "Main Street", district: String = "Center",
            outside: Bool = false, places: Int? = nil) -> StreetSegment {
    let a = CLLocationCoordinate2D(latitude: lat, longitude: lon)
    let b = CLLocationCoordinate2D(latitude: lat, longitude: end)
    return StreetSegment(a: id * 2, b: id * 2 + 1, name: name, district: district,
                         meters: MKMapPoint(a).distance(to: MKMapPoint(b)), points: [.init(lon, lat), .init(end, lat)],
                         outside: outside, places: places)
}

/// Plain JSON packs don't preserve the neighboring-town or place-count fields.
func pack(_ segments: [StreetSegment]) throws -> Data {
    var body = Data()
    func value(_ n: Int) {
        var left = n
        while left >= 128 {
            body.append(UInt8(left & 127) | 128)
            left >>= 7
        }
        body.append(UInt8(left))
    }
    func signed(_ n: Int) { value(n >= 0 ? n * 2 : -n * 2 - 1) }
    let names = segments.map(\.name)
    let districts = segments.map { ($0.outside ? "+" : "") + $0.district }
    let strings = Array(Set(names + districts)).sorted()
    value(strings.count)
    for string in strings {
        value(string.utf8.count)
        body.append(contentsOf: string.utf8)
    }
    value(segments.count)
    var last = 0
    for segment in segments {
        signed(segment.a - last)
        signed(segment.b - segment.a)
        last = segment.b
    }
    for name in names { value(strings.firstIndex(of: name)!) }
    for district in districts { value(strings.firstIndex(of: district)!) }
    for segment in segments { value(Int((segment.meters * 10).rounded())) }
    for segment in segments { value(segment.points.count) }
    var x = 0, y = 0
    for point in segments.flatMap(\.points) {
        let nextX = Int((point.x * 1e6).rounded()), nextY = Int((point.y * 1e6).rounded())
        signed(nextX - x)
        signed(nextY - y)
        (x, y) = (nextX, nextY)
    }
    if segments.contains(where: { $0.places != nil }) {
        for segment in segments { value(segment.places ?? 0) }
    }
    return Data("MAG1".utf8) + (try (body as NSData).compressed(using: .zlib) as Data)
}

func contains(_ region: MKCoordinateRegion, _ point: CLLocationCoordinate2D) -> Bool {
    abs(region.center.latitude - point.latitude) <= region.span.latitudeDelta / 2 &&
        abs(remainder(region.center.longitude - point.longitude, 360)) <= region.span.longitudeDelta / 2
}

@MainActor
final class LibraryFixture: PhotoSourceLibrary {
    var status = PHAuthorizationStatus.authorized
    var photos: [Photo]
    var scores: [Photo.ID: Float] = [:]
    var scanError: (any Error)?

    init(_ photos: [Photo]) { self.photos = photos }
    func requestAccess() async -> PHAuthorizationStatus { status }
    func observeChanges(_ changed: @escaping @MainActor () -> Void) {}
    func scan(progress: @escaping @MainActor (Int, Int, ArraySlice<Photo>) -> Void) async throws -> ([Photo], [Photo.ID: Float]) {
        if let scanError { throw scanError }
        progress(photos.count, photos.count, photos[...])
        return (photos, scores)
    }
}

@MainActor
final class AtlasFixture {
    let folder: URL
    let suite: String
    let defaults: UserDefaults
    let library: LibraryFixture

    init(_ photos: [Photo] = []) throws {
        suite = "MagratheaAppTests.\(UUID())"
        folder = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defaults = try #require(UserDefaults(suiteName: suite))
        library = LibraryFixture(photos)
    }

    func makeAtlas(_ cities: [City] = []) throws -> Atlas {
        Atlas(index: try PhotoIndex(path: ":memory:"), library: library,
              catalog: CityCatalog(bundled: cities, directory: folder), defaults: defaults)
    }

    deinit {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Atlas publishes snapshots asynchronously. Wait only for the state each scenario actually needs.
/// Counts turns, not seconds: other tests can hold the main thread for seconds, and that isn't the app being slow.
@MainActor
func eventually(_ predicate: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    var turns = 0
    while !predicate(), turns < 1000 {
        try await Task.sleep(for: .milliseconds(2))
        turns += 1
    }
    try #require(predicate(), "Expected Atlas to publish the change", sourceLocation: sourceLocation)
}
