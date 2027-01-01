import Compression
import Foundation

/// Reads the compact street networks written by Tools/cities.py.
public enum StreetPack {
    public enum Failure: Error { case malformed }
    private enum StorageLimit: Error { case wideValue }

    public static func compactSegments(from data: Data) throws -> StreetSegments {
        guard data.prefix(4) == Data("MAG1".utf8) else {
            return StreetSegments(try segments(from: data))
        }
        return try autoreleasepool {
            try Task.checkCancellation()
            let body = try (Data(data.dropFirst(4)) as NSData).decompressed(using: .zlib) as Data
            return try body.withUnsafeBytes { bytes in
                var reader = Reader(bytes: bytes)
                do {
                    return StreetSegments(try reader.compact())
                } catch StorageLimit.wideValue {
                    reader = Reader(bytes: bytes)
                    return StreetSegments(try reader.segments())
                }
            }
        }
    }

    /// Whether a pack is under a size once it's unpacked, without keeping it. A damaged or hostile one can be
    /// a thousand times bigger than its file.
    public static func unpacks(_ data: Data, within limit: Int) throws -> Bool {
        guard data.prefix(4) == Data("MAG1".utf8) else { return data.count <= limit }
        let body = Data(data.dropFirst(4))
        var position = 0, size = 0
        let filter = try InputFilter(.decompress, using: .zlib) { (count: Int) -> Data? in
            let piece = body[position..<min(position + count, body.count)]
            position += piece.count
            return piece
        }
        while size <= limit, let piece = try filter.readData(ofLength: 1 << 20), !piece.isEmpty { size += piece.count }
        return size <= limit
    }

    /// Accepts a compact pack, or the plain JSON array of segments that Tools/streets.py writes.
    public static func segments(from data: Data) throws -> [StreetSegment] {
        let magic = Data("MAG1".utf8)
        guard data.prefix(4) == magic else {
            return try JSONDecoder().decode([StreetSegment].self, from: data)
        }
        let body = try (Data(data.dropFirst(4)) as NSData).decompressed(using: .zlib) as Data
        return try body.withUnsafeBytes { bytes in
            var reader = Reader(bytes: bytes)
            return try reader.segments()
        }
    }

    /// Only where each section starts and what part of town it's in, without keeping the streets. Big maps
    /// would otherwise take hundreds of megabytes to ask for a few names.
    public static func areas(from data: Data, visit: (_ longitude: Double, _ latitude: Double, _ district: String, _ outside: Bool) -> Void) throws {
        guard data.prefix(4) == Data("MAG1".utf8) else {
            for segment in try segments(from: data) where !segment.points.isEmpty {
                visit(segment.points[0].x, segment.points[0].y, segment.district, segment.outside)
            }
            return
        }
        let body = try (Data(data.dropFirst(4)) as NSData).decompressed(using: .zlib) as Data
        try body.withUnsafeBytes { bytes in
            var reader = Reader(bytes: bytes)
            try reader.areas(visit)
        }
    }

    /// Every straight piece of every named street, by its place in the names, without keeping any of them.
    public static func lines(from data: Data, names: ([String]) -> Void,
                             visit: (_ name: Int, _ from: SIMD2<Double>, _ to: SIMD2<Double>) -> Void) throws {
        guard data.prefix(4) == Data("MAG1".utf8) else {
            let segments = try segments(from: data)
            names(segments.map(\.name))
            for (i, segment) in segments.enumerated() {
                for (a, b) in zip(segment.points, segment.points.dropFirst()) { visit(i, a, b) }
            }
            return
        }
        let body = try (Data(data.dropFirst(4)) as NSData).decompressed(using: .zlib) as Data
        try body.withUnsafeBytes { bytes in
            var reader = Reader(bytes: bytes)
            try reader.lines(names, visit)
        }
    }

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var position = 0

        mutating func value() throws -> Int {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                guard position < bytes.count, shift < 56 else { throw Failure.malformed }
                let byte = bytes[position]
                position += 1
                result |= UInt64(byte & 127) << shift
                if byte < 128 { return Int(result) }
                shift += 7
            }
        }

        mutating func next(after previous: Int) throws -> Int {
            let n = try value()
            let delta = n & 1 == 0 ? n >> 1 : -((n + 1) >> 1)
            let (result, overflow) = previous.addingReportingOverflow(delta)
            guard !overflow else { throw Failure.malformed }
            return result
        }

        /// Every counted item takes at least one byte, so a larger count is corrupt.
        mutating func count() throws -> Int {
            let n = try value()
            guard n <= bytes.count - position else { throw Failure.malformed }
            return n
        }

        mutating func strings() throws -> [String] {
            try (0..<count()).map { _ in
                let length = try count()
                defer { position += length }
                return String(decoding: bytes[position..<position + length], as: UTF8.self)
            }
        }

        /// Walk to the next column and leave a reader at the start of this one.
        mutating func column(_ count: Int) throws -> Reader {
            let start = self
            guard count <= bytes.count - position else { throw Failure.malformed }
            for i in 0..<count {
                if i.isMultiple(of: 16_384) { try Task.checkCancellation() }
                _ = try value()
            }
            return start
        }

        mutating func compact() throws -> StreetSegments.Pack {
            let names = try strings()
            let districts = names.map { $0.first == "+" ? (String($0.dropFirst()), true) : ($0, false) }
            let total = try count()
            guard total <= (bytes.count - position) / 6 else { throw Failure.malformed }
            var ends = try column(total * 2)
            var namesByRow = try column(total)
            var areas = try column(total)
            var lengths = try column(total)
            var sizes = try column(total)
            var sizesForCapacity = sizes
            var capacity = 0
            for _ in 0..<total {
                let size = try sizesForCapacity.count()
                guard size <= (bytes.count - position) / 2 - capacity else { throw Failure.malformed }
                capacity += size
            }
            guard UInt32(exactly: capacity) != nil else { throw StorageLimit.wideValue }
            var points: [SIMD2<Int32>] = []
            points.reserveCapacity(capacity)
            var rows: [StreetSegments.Row] = []
            rows.reserveCapacity(total)
            var last = 0, x = 0, y = 0
            for i in 0..<total {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                let a = try ends.next(after: last), b = try ends.next(after: a)
                last = b
                let name = try namesByRow.value(), area = try areas.value(), length = try lengths.value()
                guard names.indices.contains(name), districts.indices.contains(area) else { throw Failure.malformed }
                guard let a = Int32(exactly: a), let b = Int32(exactly: b), let name = UInt32(exactly: name),
                      let area = UInt32(exactly: area), let length = UInt32(exactly: length) else { throw StorageLimit.wideValue }
                for _ in 0..<(try sizes.count()) {
                    x = try next(after: x)
                    y = try next(after: y)
                    guard let px = Int32(exactly: x), let py = Int32(exactly: y) else { throw StorageLimit.wideValue }
                    points.append(SIMD2(px, py))
                }
                rows.append(.init(a: a, b: b, name: name, district: area, length: length, end: UInt32(points.count)))
            }
            if position < bytes.count {
                for i in rows.indices {
                    guard let places = UInt32(exactly: try value()), places != .max else { throw StorageLimit.wideValue }
                    rows[i].places = places
                }
            }
            return .init(names: names, districts: districts, rows: rows, points: points)
        }

        mutating func areas(_ visit: (Double, Double, String, Bool) -> Void) throws {
            let strings = try strings()
            let total = try count()
            for _ in 0..<total * 3 { _ = try value() }
            let districts = try (0..<total).map { _ in try value() }
            for _ in 0..<total { _ = try value() }
            let sizes = try (0..<total).map { _ in try count() }
            // A plus marks a neighboring town. Once for each name, not for each of a million sections.
            let named = strings.map { $0.first == "+" ? (String($0.dropFirst()), true) : ($0, false) }
            var x = 0, y = 0
            for i in 0..<total {
                guard named.indices.contains(districts[i]) else { throw Failure.malformed }
                for point in 0..<sizes[i] {
                    x = try next(after: x)
                    y = try next(after: y)
                    if point == 0 { visit(Double(x) / 1e6, Double(y) / 1e6, named[districts[i]].0, named[districts[i]].1) }
                }
            }
        }

        mutating func lines(_ list: ([String]) -> Void, _ visit: (Int, SIMD2<Double>, SIMD2<Double>) -> Void) throws {
            let strings = try strings()
            list(strings)
            let total = try count()
            for _ in 0..<total * 2 { _ = try value() }
            let names = try (0..<total).map { _ in try value() }
            for _ in 0..<total * 2 { _ = try value() }
            let sizes = try (0..<total).map { _ in try count() }
            var x = 0, y = 0
            for i in 0..<total {
                guard strings.indices.contains(names[i]) else { throw Failure.malformed }
                var last = SIMD2<Double>.zero
                for point in 0..<sizes[i] {
                    x = try next(after: x)
                    y = try next(after: y)
                    let here = SIMD2(Double(x) / 1e6, Double(y) / 1e6)
                    if point > 0 { visit(names[i], last, here) }
                    last = here
                }
            }
        }

        mutating func segments() throws -> [StreetSegment] {
            let strings = try strings()
            let total = try count()
            var ends: [(Int, Int)] = []
            ends.reserveCapacity(total)
            var last = 0
            for _ in 0..<total {
                let a = try next(after: last)
                let b = try next(after: a)
                ends.append((a, b))
                last = b
            }
            let names = try (0..<total).map { _ in try value() }
            let districts = try (0..<total).map { _ in try value() }
            let lengths = try (0..<total).map { _ in try value() }
            let sizes = try (0..<total).map { _ in try count() }
            var x = 0, y = 0
            var segments = try (0..<total).map { i in
                guard strings.indices.contains(names[i]), strings.indices.contains(districts[i]) else {
                    throw Failure.malformed
                }
                let points = try (0..<sizes[i]).map { _ in
                    x = try next(after: x)
                    y = try next(after: y)
                    return SIMD2(Double(x) / 1e6, Double(y) / 1e6)
                }
                // A plus marks a neighboring town.
                let district = strings[districts[i]], outside = district.first == "+"
                return StreetSegment(a: ends[i].0, b: ends[i].1, name: strings[names[i]], district: outside ? String(district.dropFirst()) : district,
                                     meters: Double(lengths[i]) / 10, points: points, outside: outside)
            }
            // Packs made before places were counted end here.
            if position < bytes.count {
                for i in segments.indices { segments[i].places = try value() }
            }
            return segments
        }
    }
}
