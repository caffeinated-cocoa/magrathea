import Foundation
import MapKit

/// The time where each photo was taken, so it reads and groups by the clock on the wall there.
///
/// Time zone boundaries made from OpenStreetMap come with the app (`Zones.bin`, written by `Tools/zones.py`), so this
/// is all worked out on the device. At sea it's the nearest zone if that's close, or else the sun's.
enum PhotoZones {
    static func zone(at place: CLLocationCoordinate2D) -> TimeZone {
        map.zone(at: place) ?? .bySun(longitude: place.longitude)
    }

    /// Reads the boundaries, if they haven't been. Asking for a zone does too, but this can be done ahead, out of the way.
    static func load() { _ = map }

    private static let map = ZoneMap()
}

/// The world in rows of 0.01°, each cut where the zone changes.
private struct ZoneMap: Sendable {
    /// How far out to sea a zone still counts, past the territorial waters the boundaries already take in.
    static let close = 50_000.0
    static let height = 1_111.0, rows = 18_000, columns = 36_000

    private var zones: [TimeZone?] = [nil]
    /// Where each row's cuts start among all of them.
    private var first = [0]
    /// The column each cut is at, and the zone from there east: 0 for none.
    private var cuts: [UInt16] = [], values: [UInt16] = []

    init() {
#if SWIFT_PACKAGE
        let bundle = Bundle.module
#else
        let bundle = Bundle.main
#endif
        guard let url = bundle.url(forResource: "Zones", withExtension: "bin"), let packed = NSData(contentsOf: url),
              let data = try? packed.decompressed(using: .lzma) as Data else {
            assertionFailure("Zones.bin is missing")
            first += repeatElement(0, count: Self.rows)
            return
        }
        data.withUnsafeBytes { bytes in
            var offset = 0
            func next() -> UInt16 {
                defer { offset += 2 }
                return UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            }
            let length = Int(next())
            let names = String(decoding: bytes[offset..<offset + length], as: UTF8.self)
            zones += names.split(separator: "\n").map { TimeZone(identifier: String($0)) }
            offset += length
            for _ in 0..<Self.rows {
                let count = Int(next())
                var column: UInt16 = 0
                for _ in 0..<count {
                    column += next()
                    cuts.append(column)
                }
                for _ in 0..<count { values.append(next()) }
                first.append(cuts.count)
            }
        }
    }

    func zone(at place: CLLocationCoordinate2D) -> TimeZone? {
        guard CLLocationCoordinate2DIsValid(place) else { return nil }
        let row = min(Int((place.latitude + 90) * 100), Self.rows - 1)
        let column = min(Int((place.longitude + 180) * 100), Self.columns - 1)
        let cut = cut(row, column)
        if cut >= first[row], values[cut] > 0 { return zones[Int(values[cut])] }
        return nearest(row, column, width: Self.height * cos(place.latitude * .pi / 180))
    }

    /// The last cut in a row at or west of a column, or one before the row's first.
    private func cut(_ row: Int, _ column: Int) -> Int {
        var low = first[row], high = first[row + 1]
        while low < high {
            let middle = (low + high) / 2
            if cuts[middle] <= column { low = middle + 1 } else { high = middle }
        }
        return low - 1
    }

    /// The closest zone to a place that has none, looking both ways along the rows around it.
    private func nearest(_ row: Int, _ column: Int, width: Double) -> TimeZone? {
        var best = (gap: Self.close, zone: 0)
        let reach = Int(Self.close / Self.height)
        for other in max(0, row - reach)...min(Self.rows - 1, row + reach) where first[other] < first[other + 1] {
            let here = cut(other, column), start = first[other], end = first[other + 1]
            func offer(_ columns: Int, _ cut: Int) {
                let gap = hypot(Double(columns) * width, Double(other - row) * Self.height)
                if gap < best.gap { best = (gap, Int(values[cut])) }
            }
            if here >= start, values[here] > 0 {
                offer(0, here)
                continue
            }
            // In a gap: the zone it follows and the one that ends it, either of which may be across the date line.
            let gap = here >= start ? here : end - 1
            if values[gap] > 0 {
                offer(column, gap)
            } else {
                offer((column - Int(cuts[gap]) + Self.columns) % Self.columns, gap - 1)
            }
            let next = here + 1 < end ? here + 1 : start
            offer((Int(cuts[next]) - column + Self.columns) % Self.columns, next)
        }
        return zones[best.zone]
    }
}

extension TimeZone {
    /// Whole hours by the sun, which is never more than a few hours out. Adventures goes by the same.
    static func bySun(longitude: Double) -> TimeZone {
        TimeZone(secondsFromGMT: Int((longitude / 15).rounded()) * 3_600)!
    }
}

extension Calendar {
    static func gregorian(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}
