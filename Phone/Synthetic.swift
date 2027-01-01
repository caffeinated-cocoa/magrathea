#if DEBUG
import Foundation
import MagratheaKit
#if os(iOS)
import Photos
#endif

/// A made-up library standing in for Photos, only in debug builds:
///
///     -synthetic 75000        as big as a real one, for measuring
///     -synthetic 0            an empty one
///     -synthetic 40 -nowhere  one where no photo says where it was taken
///     -synthetic 75000 -keep  and its index on disk, to see a later launch
///
/// Two thirds are walks around San Francisco. The rest are around the bay and on trips. The pictures are borrowed
/// from the simulator's own library, so that loading them costs what it would.
enum SyntheticLibrary {
    static let count = argument("-synthetic").flatMap(Int.init)

    private static func argument(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
    }

    /// The photos with places, oldest first, and Photos' opinion of each.
    static func scan() -> ([Photo], [Photo.ID: Float]) {
        let photos = ProcessInfo.processInfo.arguments.contains("-nowhere") ? [] : photos(count ?? 0)
        return (photos, Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1.id, Float($0 * 7919 % 1000) / 1000) }))
    }

    /// Where you might walk from, and how often.
    private struct Place {
        let latitude, longitude: Double
        let zone: String
        let share: Double
    }

    static func photos(_ count: Int) -> [Photo] {
        var random = Seeded(state: 2007)
        func pacific(_ latitude: Double, _ longitude: Double, _ share: Double) -> Place {
            Place(latitude: latitude, longitude: longitude, zone: "America/Los_Angeles", share: share)
        }
        // Home first.
        let city = [pacific(37.776, -122.425, 5), pacific(37.760, -122.420, 3), pacific(37.800, -122.437, 1), pacific(37.780, -122.482, 1),
                    pacific(37.755, -122.488, 1), pacific(37.790, -122.403, 2), pacific(37.769, -122.470, 1.5), pacific(37.750, -122.433, 1.5)]
        let around = [pacific(37.808, -122.270, 3), pacific(37.869, -122.268, 2), pacific(37.445, -122.162, 1), pacific(37.857, -122.486, 1),
                      pacific(37.338, -121.886, 1)]
        let trips: [(Place, share: Double)] = [
            (Place(latitude: 40.735, longitude: -73.990, zone: "America/New_York", share: 1), 5),
            (Place(latitude: 34.060, longitude: -118.300, zone: "America/Los_Angeles", share: 1), 3),
            (Place(latitude: 41.885, longitude: -87.630, zone: "America/Chicago", share: 1), 2),
            (Place(latitude: 47.610, longitude: -122.335, zone: "America/Los_Angeles", share: 1), 2),
            (Place(latitude: 45.520, longitude: -122.678, zone: "America/Los_Angeles", share: 1), 1),
            (Place(latitude: 19.420, longitude: -99.165, zone: "America/Mexico_City", share: 1), 2),
            (Place(latitude: 48.860, longitude: 2.345, zone: "Europe/Paris", share: 1), 2),
            (Place(latitude: 35.680, longitude: 139.740, zone: "Asia/Tokyo", share: 1), 1)
        ]
        func pick<T>(_ all: [T], _ share: (T) -> Double) -> T {
            var left = Double.random(in: 0..<all.reduce(0) { $0 + share($1) }, using: &random)
            for one in all {
                left -= share(one)
                if left < 0 { return one }
            }
            return all[all.count - 1]
        }

        // The eighteen years before the end of 2026.
        let first = 1_230_800_000.0, days = 6_500
        var result: [Photo] = []
        result.reserveCapacity(count)
        /// A day out: a stroll from somewhere, stopping to take a few.
        func walk(_ start: Place, day: Int, photos: Int) {
            var latitude = start.latitude + .random(in: -0.004...0.004, using: &random)
            var longitude = start.longitude + .random(in: -0.005...0.005, using: &random)
            var heading = Double.random(in: 0..<(2 * .pi), using: &random)
            // Late morning, wherever that is.
            let noon = Double(TimeZone(identifier: start.zone)?.secondsFromGMT() ?? 0)
            var time = first + Double(day) * 86_400 - noon + .random(in: 9...14, using: &random) * 3_600
            var taken = 0
            while taken < photos, result.count < count {
                for _ in 0..<min(Int.random(in: 1...4, using: &random), photos - taken) where result.count < count {
                    let n = result.count
                    let kind: Photo.Kind = n % 37 == 0 ? .video : n % 5 == 0 ? .live : .image
                    result.append(Photo(id: String(format: "00000000-0000-4000-8000-%012d/L0/001", n), date: Date(timeIntervalSince1970: time),
                                        latitude: latitude + .random(in: -0.00008...0.00008, using: &random),
                                        longitude: longitude + .random(in: -0.0001...0.0001, using: &random), kind: kind))
                    taken += 1
                    time += .random(in: 3...40, using: &random)
                }
                heading += .random(in: -0.9...0.9, using: &random)
                let meters = Double.random(in: 70...390, using: &random)
                latitude += meters * cos(heading) / 111_195
                longitude += meters * sin(heading) / (111_195 * cos(start.latitude * .pi / 180))
                // Back toward where you set out, before wandering into the sea.
                if abs(latitude - start.latitude) > 0.016 || abs(longitude - start.longitude) > 0.022 {
                    heading = atan2((start.longitude - longitude) * cos(start.latitude * .pi / 180), start.latitude - latitude)
                }
                time += meters / .random(in: 0.8...1.4, using: &random)
            }
        }

        let inCity = count * 2 / 3, nearby = count / 10
        // Trips first, so home days don't land on them.
        var away = Set<Int>()
        while result.count < count - inCity - nearby {
            let place = pick(trips) { $0.share }.0
            let start = Int.random(in: 0..<(days - 10), using: &random)
            for day in start..<(start + Int.random(in: 3...8, using: &random)) where away.insert(day).inserted {
                walk(place, day: day, photos: min(Int.random(in: 20...110, using: &random), count - inCity - nearby - result.count))
            }
        }
        let home = (0..<days).filter { !away.contains($0) }.shuffled(using: &random)
        var next = 0
        func fill(_ places: [Place], to total: Int, each: ClosedRange<Int>) {
            while result.count < total {
                walk(pick(places) { $0.share }, day: home[next % home.count], photos: min(Int.random(in: each, using: &random), total - result.count))
                next += 1
            }
        }
        fill(around, to: count - inCity, each: 4...40)
        fill(city, to: count, each: 4...30)
        return result.sorted { $0.date < $1.date }
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

#if os(iOS)
    private static let borrowed: (pictures: [PHAsset], videos: [PHAsset]) = {
        func all(_ type: PHAssetMediaType) -> [PHAsset] {
            let found = PHAsset.fetchAssets(with: type, options: nil)
            return (0..<found.count).map { found.object(at: $0) }
        }
        return (all(.image), all(.video))
    }()

    /// The picture or video that stands in for a made-up one.
    static func asset(for id: String) -> PHAsset? {
        guard let number = Int(id.dropFirst(24).prefix(12)) else { return nil }
        let pool = number % 37 == 0 && !borrowed.videos.isEmpty ? borrowed.videos : borrowed.pictures
        return pool.isEmpty ? nil : pool[number % pool.count]
    }
#endif
}
#endif
