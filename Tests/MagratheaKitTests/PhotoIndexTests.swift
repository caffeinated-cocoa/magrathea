import Foundation
import GRDB
import Testing
@testable import MagratheaKit

@Suite final class PhotoIndexTests {
    private let directory: URL
    private var path: String { directory.appendingPathComponent("index.sqlite").path }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func photo(
        _ id: String, at seconds: TimeInterval = 0, lat: Double = 0, lon: Double = 0,
        kind: Photo.Kind = .image
    ) -> Photo {
        Photo(id: id, date: Date(timeIntervalSinceReferenceDate: seconds),
              latitude: lat, longitude: lon, kind: kind)
    }

    private func ids(
        _ index: PhotoIndex, in bounds: Bounds = .world, during interval: Range<Date>? = nil
    ) async throws -> [String] {
        try await index.photos(in: bounds, during: interval).map(\.id)
    }

    @Test func persistsAndRoundTripsAcrossInstances() async throws {
        let original = photo("a", at: 123.456789, lat: 51.50735091, lon: -0.12775829, kind: .live)
        try await PhotoIndex(path: path).reconcile([original])

        let reopened = try PhotoIndex(path: path)
        #expect(try await reopened.photos(in: .world, during: nil) == [original])
    }

    @Test func replacesAndRemoves() async throws {
        let index = try PhotoIndex(path: path)
        try await index.reconcile([photo("keep"), photo("move", lat: 10, lon: 10), photo("drop")])

        let moved = photo("move", at: 5, lat: -30, lon: 100, kind: .video)
        try await index.reconcile([photo("keep"), moved, photo("new")])

        #expect(try await ids(index) == ["move", "keep", "new"])
        let old = Bounds(south: 9, north: 11, west: 9, east: 11)
        #expect(try await ids(index, in: old).isEmpty)
        let new = Bounds(south: -31, north: -29, west: 99, east: 101)
        #expect(try await index.photos(in: new, during: nil) == [moved])

        try await index.reconcile([])
        #expect(try await ids(index).isEmpty)
        let orphans = try await DatabaseQueue(path: path).read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM photo_rtree")
        }
        #expect(orphans == 0)
    }

    @Test func unchangedSnapshotWritesNothing() async throws {
        let index = try PhotoIndex(path: path)
        let photos = [photo("a", at: 1.1, lat: 1.23456789, lon: 2), photo("b")]
        try await index.reconcile(photos)

        // data_version changes when another connection commits a modification.
        let observer = try DatabaseQueue(path: path)
        func version() throws -> Int? {
            try observer.writeWithoutTransaction { try Int.fetchOne($0, sql: "PRAGMA data_version") }
        }
        let before = try version()
        try await index.reconcile(photos.reversed())
        #expect(try version() == before)

        try await index.reconcile([photos[0]])
        #expect(try version() != before)
    }

    @Test func ordersNewestFirstThenByID() async throws {
        let index = try PhotoIndex(path: path)
        try await index.reconcile([photo("c", at: 1), photo("b", at: 2), photo("a", at: 1)])
        #expect(try await ids(index) == ["b", "a", "c"])
    }

    @Test func dateIntervalIsHalfOpen() async throws {
        let index = try PhotoIndex(path: path)
        try await index.reconcile([
            photo("before", at: 9.999), photo("start", at: 10),
            photo("inside", at: 15), photo("end", at: 20),
        ])
        let interval = Date(timeIntervalSinceReferenceDate: 10)..<Date(timeIntervalSinceReferenceDate: 20)
        #expect(try await ids(index, during: interval) == ["inside", "start"])
    }

    @Test func includesExactEdgesAndExcludesJustOutside() async throws {
        let index = try PhotoIndex(path: path)
        // Offsets far below the R*Tree's 32-bit precision.
        let bounds = Bounds(south: 10.1, north: 20.2, west: 30.3, east: 40.4)
        try await index.reconcile([
            photo("sw", lat: 10.1, lon: 30.3),
            photo("ne", lat: 20.2, lon: 40.4),
            photo("south", lat: 10.1.nextDown, lon: 35),
            photo("north", lat: 20.2.nextUp, lon: 35),
            photo("west", lat: 15, lon: 30.3.nextDown),
            photo("east", lat: 15, lon: 40.4.nextUp),
        ])
        #expect(try await ids(index, in: bounds) == ["ne", "sw"])
    }

    @Test func queriesAcrossTheDateline() async throws {
        let index = try PhotoIndex(path: path)
        try await index.reconcile([
            photo("fiji", lon: 178), photo("samoa", lon: -172), photo("greenwich"),
            photo("plus180", lon: 180), photo("minus180", lon: -180),
        ])
        let crossing = Bounds(south: -10, north: 10, west: 170, east: -170)
        #expect(try await ids(index, in: crossing) == ["fiji", "minus180", "plus180", "samoa"])

        let eastSide = Bounds(south: -10, north: 10, west: 179, east: 180)
        #expect(try await ids(index, in: eastSide) == ["minus180", "plus180"])
        let westSide = Bounds(south: -10, north: 10, west: -180, east: -179)
        #expect(try await ids(index, in: westSide) == ["minus180", "plus180"])

        #expect(try await ids(index).count == 5)
    }

    @Test func nearbyAcrossYearsAndDateline() async throws {
        let index = try PhotoIndex(path: path)
        #expect(try await !index.hasPhotos())
        let origin = photo("today", at: 500_000_000, lon: 179.9999)
        let old = photo("old", lon: -179.9999)
        let sameSpot = photo("same", at: 12, lon: 179.9999)
        try await index.reconcile([origin, old, sameSpot, photo("outside", lat: 0.0004, lon: -179.9998)])
        #expect(try await index.hasPhotos())
        #expect(try await index.neighbors(of: origin, meters: 50) == [sameSpot, old])
    }

    @Test func skipsInvalidPhotosAndKeepsLastDuplicate() async throws {
        let index = try PhotoIndex(path: path)
        try await index.reconcile([photo("a"), photo("bad")])
        try await index.reconcile([
            photo("a", at: 1), photo("a", at: 2), photo("bad", lat: .nan),
            photo("far", lon: 181), photo("never", at: .infinity),
        ])
        #expect(try await index.photos(in: .world, during: nil) == [photo("a", at: 2)])
    }
}
