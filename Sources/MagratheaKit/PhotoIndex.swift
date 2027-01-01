import Foundation
import GRDB
import CoreLocation

/// Persistent spatial index of geotagged photos.
public actor PhotoIndex {
    private let database: DatabaseQueue

    public init(path: String) throws {
        database = try DatabaseQueue(path: path)

        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            // Dates are stored as seconds since the reference date, which round-trips `Date` exactly.
            try db.execute(sql: """
                CREATE TABLE photo (
                    rowid INTEGER PRIMARY KEY,
                    id TEXT NOT NULL UNIQUE,
                    date DOUBLE NOT NULL,
                    latitude DOUBLE NOT NULL,
                    longitude DOUBLE NOT NULL,
                    kind INTEGER NOT NULL
                );
                CREATE INDEX photo_date ON photo(date);
                CREATE VIRTUAL TABLE photo_rtree USING rtree(rowid, minLat, maxLat, minLon, maxLon);

                CREATE TRIGGER photo_insert AFTER INSERT ON photo BEGIN
                    INSERT INTO photo_rtree VALUES
                        (new.rowid, new.latitude, new.latitude, new.longitude, new.longitude);
                END;
                CREATE TRIGGER photo_move AFTER UPDATE OF latitude, longitude ON photo
                WHEN old.latitude != new.latitude OR old.longitude != new.longitude BEGIN
                    UPDATE photo_rtree SET
                        minLat = new.latitude, maxLat = new.latitude,
                        minLon = new.longitude, maxLon = new.longitude
                    WHERE rowid = new.rowid;
                END;
                CREATE TRIGGER photo_delete AFTER DELETE ON photo BEGIN
                    DELETE FROM photo_rtree WHERE rowid = old.rowid;
                END;
                """)
        }
        try migrator.migrate(database)
    }

    public func hasPhotos() throws -> Bool {
        try database.read { db in try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM photo)") == true }
    }

    /// Find other visits, even across years, without losing the original camera coordinates.
    public func neighbors(of photo: Photo, meters: Double) throws -> [Photo] {
        guard meters.isFinite, meters > 0, Self.isIndexable(photo) else { return [] }
        let origin = CLLocation(latitude: photo.latitude, longitude: photo.longitude)
        // A conservative bounding box limits exact distance calculations to nearby candidates.
        let dy = meters / 110_000
        let maxLatitude = min(90, abs(photo.latitude) + dy)
        let dx = maxLatitude >= 90 ? 180 : min(180, dy / cos(maxLatitude * .pi / 180))
        let left = photo.longitude - dx
        let right = photo.longitude + dx
        let bounds = Bounds(south: max(-90, photo.latitude - dy), north: min(90, photo.latitude + dy),
                            west: dx == 180 ? -180 : (left < -180 ? left + 360 : left),
                            east: dx == 180 ? 180 : (right > 180 ? right - 360 : right))
        return try photos(in: bounds, during: nil).filter { candidate in
            candidate.id != photo.id &&
            origin.distance(from: CLLocation(latitude: candidate.latitude, longitude: candidate.longitude)) <= meters
        }
    }

    /// Makes the index match `photos`, the complete current snapshot, in one transaction. Returns whether anything changed.
    ///
    /// Photos with coordinates outside the valid latitude/longitude ranges, or with a
    /// non-finite date, are not indexed. If an id repeats, the last occurrence wins.
    @discardableResult
    public func reconcile(_ photos: [Photo]) throws -> Bool {
        var snapshot: [String: Photo] = [:]
        snapshot.reserveCapacity(photos.count)
        for photo in photos {
            snapshot[photo.id] = Self.isIndexable(photo) ? photo : nil
        }

        return try database.write { db in
            var added = snapshot
            var changed: [Photo] = []
            var removed: [String] = []

            let rows = try Row.fetchCursor(db, sql: "SELECT id, date, latitude, longitude, kind FROM photo")
            while let row = try rows.next() {
                let stored = Self.photo(from: row)
                if let current = added.removeValue(forKey: stored.id) {
                    if current != stored { changed.append(current) }
                } else {
                    removed.append(stored.id)
                }
            }

            if !removed.isEmpty {
                let delete = try db.makeStatement(sql: "DELETE FROM photo WHERE id = ?")
                for id in removed {
                    try delete.execute(arguments: [id])
                }
            }
            if !changed.isEmpty {
                let update = try db.makeStatement(sql: """
                    UPDATE photo SET date = ?, latitude = ?, longitude = ?, kind = ? WHERE id = ?
                    """)
                for photo in changed {
                    try update.execute(arguments: [
                        photo.date.timeIntervalSinceReferenceDate,
                        photo.latitude, photo.longitude, photo.kind.rawValue, photo.id,
                    ])
                }
            }
            if !added.isEmpty {
                let insert = try db.makeStatement(sql: """
                    INSERT INTO photo (id, date, latitude, longitude, kind) VALUES (?, ?, ?, ?, ?)
                    """)
                for photo in added.values {
                    try insert.execute(arguments: [
                        photo.id, photo.date.timeIntervalSinceReferenceDate,
                        photo.latitude, photo.longitude, photo.kind.rawValue,
                    ])
                }
            }
            return !(added.isEmpty && changed.isEmpty && removed.isEmpty)
        }
    }

    /// Photos inside `bounds` (edges included) and, if given, within the half-open `interval`,
    /// newest first; photos with equal dates are ordered by id.
    public func photos(in bounds: Bounds, during interval: Range<Date>?) throws -> [Photo] {
        var arguments: StatementArguments = []
        var conditions: [String] = []
        // All of the world needs no looking up, and going through the R*Tree for it only takes longer.
        if bounds != .world {
            var longitudes: [(Double, Double)] = bounds.west <= bounds.east
                ? [(bounds.west, bounds.east)]
                : [(bounds.west, 180), (-180, bounds.east)]
            // -180 and 180 are the same meridian, so touching one side also matches the other.
            if longitudes.contains(where: { $0.0 <= -180 }) { longitudes.append((180, 180)) }
            if longitudes.contains(where: { $0.1 >= 180 }) { longitudes.append((-180, -180)) }

            // The R*Tree stores rounded 32-bit floats, so it only narrows the candidates.
            let candidates = longitudes.map { west, east in
                arguments += [bounds.south, bounds.north, west, east]
                return """
                    SELECT rowid FROM photo_rtree
                    WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ?
                    """
            }.joined(separator: " UNION ALL ")

            arguments += [bounds.south, bounds.north]
            let exactLongitude = longitudes.map { west, east in
                arguments += [west, east]
                return "longitude BETWEEN ? AND ?"
            }.joined(separator: " OR ")
            conditions = ["rowid IN (\(candidates))", "latitude BETWEEN ? AND ?", "(\(exactLongitude))"]
        }
        if let interval {
            conditions.append("date >= ? AND date < ?")
            arguments += [
                interval.lowerBound.timeIntervalSinceReferenceDate,
                interval.upperBound.timeIntervalSinceReferenceDate,
            ]
        }
        var sql = "SELECT id, date, latitude, longitude, kind FROM photo"
        if !conditions.isEmpty { sql += " WHERE " + conditions.joined(separator: " AND ") }
        sql += " ORDER BY date DESC, id"

        return try database.read { [sql, arguments] db in
            let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
            var photos: [Photo] = []
            while let row = try rows.next() { photos.append(Self.photo(from: row)) }
            return photos
        }
    }

    private static func isIndexable(_ photo: Photo) -> Bool {
        (-90...90).contains(photo.latitude)
            && (-180...180).contains(photo.longitude)
            && photo.date.timeIntervalSinceReferenceDate.isFinite
    }

    private static func photo(from row: Row) -> Photo {
        Photo(
            id: row["id"],
            date: Date(timeIntervalSinceReferenceDate: row["date"]),
            latitude: row["latitude"],
            longitude: row["longitude"],
            kind: Photo.Kind(rawValue: row["kind"]) ?? .image
        )
    }
}
