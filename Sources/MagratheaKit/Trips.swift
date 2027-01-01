import Foundation

/// Finds the times you were well away from where you were living then.
public enum Trips {
    public struct Trip: Hashable, Sendable {
        public let dates: DateInterval
        /// Where you were living at your last photo before it.
        public let latitude, longitude: Double
    }

    private static let away = 80.0, far = 250.0, move = 5, month = 30

    public static func find(in photos: [Photo]) -> [DateInterval] { all(in: photos).map(\.dates) }

    public static func all(in photos: [Photo]) -> [Trip] {
        guard !photos.isEmpty, !Task.isCancelled else { return [] }
        let photos = photos.filter(Bounds.world.contains).sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        guard !photos.isEmpty else { return [] }
        let days = photos.map { day($0, by: $0.longitude) }
        let residence = homes(for: photos, days: days)
        guard !residence.homes.isEmpty, !Task.isCancelled else { return [] }
        func home(_ i: Int) -> Point { residence.homes[residence.path[days[i]] ?? 0] }

        var trips: [Trip] = [], start: Int?, end = 0, count = 0, farthest = 0.0, nights = false, began = 0
        func finish() {
            if let start, count > 2, nights || farthest > far {
                let origin = home(max(0, start - 1))
                trips.append(Trip(dates: DateInterval(start: photos[start].date, end: photos[end].date),
                                  latitude: origin.latitude, longitude: origin.longitude))
            }
            start = nil
            count = 0
            farthest = 0
            nights = false
        }
        var i = 0
        while i < photos.count {
            guard !Task.isCancelled else { return [] }
            // Group by the clock at home so crossing UTC midnight doesn't turn a day out into a night away.
            let current = home(i), today = day(photos[i], by: current.longitude)
            var j = i, went = false
            repeat {
                let photo = photos[j], distance = home(j).distance(to: Point(photo))
                if distance > away {
                    if start != nil, photo.date.timeIntervalSince(photos[end].date) >= 7 * 86_400 { finish() }
                    if start == nil { start = j; began = today }
                    end = j
                    count += 1
                    farthest = max(farthest, distance)
                    nights = nights || today != began
                    went = true
                }
                j += 1
            } while j < photos.count && day(photos[j], by: current.longitude) == today
            if !went { finish() }
            i = j
        }
        finish()
        return Task.isCancelled ? [] : trips
    }

    private struct Point {
        let latitude, longitude: Double
        init(_ photo: Photo) { (latitude, longitude) = (photo.latitude, photo.longitude) }
        init(_ latitude: Double, _ longitude: Double) { (self.latitude, self.longitude) = (latitude, longitude) }

        func distance(to other: Point) -> Double {
            let dy = latitude - other.latitude, dx = remainder(longitude - other.longitude, 360)
            if max(abs(latitude), abs(other.latitude)) < 80 {
                return hypot(dy, dx * cos((latitude + other.latitude) * .pi / 360)) * 111.2
            }
            let a = sin(dy * .pi / 360), b = sin(dx * .pi / 360)
            return 12_742 * asin(min(1, sqrt(max(0, a * a + b * b * cos(latitude * .pi / 180) * cos(other.latitude * .pi / 180)))))
        }

        func isNear(_ other: Point) -> Bool {
            abs(latitude - other.latitude) < 0.73 && distance(to: other) <= Trips.away
        }
    }

    private struct Cell: Hashable {
        let x, y: Int
        init(_ p: Point) {
            y = Int(floor(p.latitude * 2))
            let columns = max(1, Int((720 * cos((Double(y) + 0.5) * .pi / 360)).rounded()))
            // A cell is centered on the date line, so neighboring photos on opposite sides count together.
            x = Int(((p.longitude + 180) / 360 * Double(columns)).rounded()) % columns
        }
    }

    private struct Evidence {
        let reference: Double
        var days: Set<Int> = []
        var latitude = 0.0, longitude = 0.0, count = 0

        mutating func add(_ point: Point, day: Int) {
            days.insert(day)
            latitude += point.latitude
            longitude += remainder(point.longitude - reference, 360)
            count += 1
        }

        var center: Point { Point(latitude / Double(count), remainder(reference + longitude / Double(count), 360)) }
        var couldLiveHere: Bool {
            guard days.count >= 6 else { return false }
            let ordered = days.sorted()
            return (5..<ordered.count).contains { ordered[$0] - ordered[$0 - 5] <= 42 }
        }
    }

    private static func day(_ photo: Photo, by longitude: Double) -> Int {
        Int(floor((photo.date.timeIntervalSince1970 + longitude * 240) / 86_400))
    }

    private static func homes(for photos: [Photo], days: [Int]) -> (homes: [Point], path: [Int: Int]) {
        let points = photos.map(Point.init)
        var cells: [Cell: Evidence] = [:], byDay: [Int: [Int]] = [:]
        for i in photos.indices {
            if i.isMultiple(of: 4_096), Task.isCancelled { return ([], [:]) }
            let point = points[i]
            cells[Cell(point), default: Evidence(reference: point.longitude)].add(point, day: days[i])
            byDay[days[i], default: []].append(i)
        }
        let ranked = cells.sorted { ($1.value.days.count, $0.key.y, $0.key.x) < ($0.value.days.count, $1.key.y, $1.key.x) }
        var candidates: [Point] = []
        for (_, evidence) in ranked where evidence.couldLiveHere {
            let point = evidence.center
            if candidates.allSatisfy({ !$0.isNear(point) }) { candidates.append(point) }
        }
        guard let fallback = ranked.first?.value.center, !Task.isCancelled else { return ([], [:]) }
        guard candidates.count > 1 else { return (candidates.isEmpty ? [fallback] : candidates, [:]) }
        let ordered = byDay.keys.sorted()
        let path = path(ordered, byDay: byDay, points: points, candidates: candidates)
        guard !path.isEmpty else { return ([], [:]) }
        return (candidates, Dictionary(uniqueKeysWithValues: zip(ordered, lasting(path, days: ordered))))
    }

    /// The fewest days without a nearby photo, plus five days for every move. Work back from the best ending.
    private static func path(_ days: [Int], byDay: [Int: [Int]], points: [Point], candidates: [Point]) -> [Int] {
        let width = candidates.count
        var cost = [Int](repeating: 0, count: width)
        var previous = [Int](repeating: 0, count: days.count)
        var switched = [Bool](repeating: false, count: days.count * width)
        for (row, day) in days.enumerated() {
            guard !Task.isCancelled else { return [] }
            let best = cost.indices.min { cost[$0] < cost[$1] }!
            let moving = cost[best] + move, taken = byDay[day]!
            previous[row] = best
            for i in candidates.indices {
                if moving < cost[i] {
                    cost[i] = moving
                    switched[row * width + i] = true
                }
                if !taken.contains(where: { candidates[i].isNear(points[$0]) }) { cost[i] += 1 }
            }
        }
        var i = cost.indices.min { cost[$0] < cost[$1] }!, result = [Int](repeating: 0, count: days.count)
        for row in days.indices.reversed() {
            result[row] = i
            if switched[row * width + i] { i = previous[row] }
        }
        return result
    }

    /// Short stays are trips unless you'd already lived there. Before the first lasting home, use that home.
    private static func lasting(_ path: [Int], days: [Int]) -> [Int] {
        var stretches: [Range<Int>] = []
        var start = 0
        for i in 1..<path.count where path[i] != path[start] {
            stretches.append(start..<i)
            start = i
        }
        stretches.append(start..<path.count)
        func long(_ span: Range<Int>) -> Bool { days[span.upperBound - 1] - days[span.lowerBound] > month }
        let first = stretches.firstIndex(where: long) ?? 0
        var lived: Set<Int> = [], home = path[stretches[first].lowerBound]
        var result: [Int] = []
        result.reserveCapacity(path.count)
        for (i, span) in stretches.enumerated() {
            let candidate = path[span.lowerBound]
            if i >= first {
                if long(span) { lived.insert(candidate) }
                if lived.contains(candidate) { home = candidate }
            }
            result.append(contentsOf: repeatElement(home, count: span.count))
        }
        return result
    }
}
