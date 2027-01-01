import Foundation

public struct Adventure: Identifiable, Sendable {
    public let id: String
    public let day: Date
    public let timeZone: TimeZone
    public let photos: [Photo]
    /// Independent moments supporting this estimate, not a probability.
    public let moments: Int
    /// One representative per distinct place supported by another moment, in visit order.
    public let stops: [Photo]
    /// Meters covered on foot, going straight from one moment to the next.
    public let walked: Double
}

extension Photo {
    func separation(from other: Photo) -> Double {
        let scale = cos((latitude + other.latitude) * .pi / 360)
        return hypot(latitude - other.latitude, remainder(longitude - other.longitude, 360) * scale) * 111_195
    }
}

public enum Adventures {
    /// An outing needs this many photos.
    public static let fewestPhotos = 5
    /// The most ground it covers, in meters. That's 15 miles: a walk, with short rides on the way. Farther is a trip.
    static let farthest = 24_140.0
    private static let shortest = 3600.0

    /// Pass the time zone of a containing city when known. Away from maps, approximate local
    /// time by longitude. Don't let an arbitrary change of zone split a continuous outing.
    public static func find(in photos: [Photo], timeZone: (Photo) -> TimeZone? = { _ in nil }) throws -> [Adventure] {
        try selection(in: photos, timeZone: timeZone).days
    }

    /// Pass all matching city indices, once each, including overlapping maps. Use the
    /// same lookup for the list. Only stops, not every photo, place a day in a city.
    /// When filling gaps, pass the whole library so that Trips can follow changes of home.
    public static func find(in photos: [Photo], cities: (Photo) -> [Int], fillingGaps: Bool = false,
                            timeZone: (Photo) -> TimeZone? = { _ in nil }) throws -> [Adventure] {
        guard fillingGaps else { return try selection(in: photos, cities: cities, timeZone: timeZone).days }
        var runs: [Run] = []
        let (sorted, found) = try outings(in: photos, timeZone: timeZone) { runs.append($0) }
        let chosen = try select(found, sorted: sorted, cities: cities, minimum: libraryMinimum).days
        return try supplement(chosen, from: runs, sorted: sorted, timeZone: timeZone)
    }

    /// How many a city with enough photos gets, if it has them: as many as its panel shows.
    static let perCity = 5
    private static let libraryMinimum = 10

    /// Two days with all of one's stops near the other's.
    private static func repeats(_ day: Adventure, _ other: Adventure) -> Bool {
        day.stops.allSatisfy { place in other.stops.contains { place.separation(from: $0) < 300 } }
    }

    /// Keep every day that stands on its own. Each missing spot takes just one more outing, so one new
    /// highlight can displace at most one older choice. Rank before sorting for display.
    static func selection(in photos: [Photo], cities: (Photo) -> [Int] = { _ in [] },
                          timeZone: (Photo) -> TimeZone? = { _ in nil },
                          minimum: Int = libraryMinimum) throws -> (days: [Adventure], step: Int) {
        let (sorted, found) = try outings(in: photos, timeZone: timeZone)
        return try select(found, sorted: sorted, cities: cities, minimum: minimum)
    }

    private static func select(_ found: [Adventure], sorted: [Photo], cities: (Photo) -> [Int],
                               minimum: Int) throws -> (days: [Adventure], step: Int) {
        let candidates = try found.filter { day in
            try Task.checkCancellation()
            return lowSignal(day) == nil
        }
        guard !candidates.isEmpty else { return ([], 0) }
        var counts: [Int: Int] = [:]
        for (i, photo) in sorted.enumerated() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            for city in cities(photo) { counts[city, default: 0] += 1 }
        }
        var needed = counts.filter { $0.value >= 50 }.mapValues { _ in perCity }
        func memberships(_ day: Adventure) -> Set<Int> {
            guard !needed.isEmpty else { return [] }
            return Set(day.stops.flatMap(cities)).filter { needed[$0] != nil }
        }
        var history = AdventureHistory()
        var next = 0
        var days: [Adventure] = []
        var alternatives: [(day: Adventure, rank: AdventureHistory.Rank)] = []
        for day in candidates {
            try Task.checkCancellation()
            while next < sorted.count, sorted[next].date < day.day {
                history.add(sorted[next])
                next += 1
            }
            let (rank, walk) = history.rank(day)
            // A long walk is worth keeping wherever it was, but not the same one every week.
            if rank.step == 0 || walk && !days.contains(where: { repeats(day, $0) }) {
                days.append(day)
                for city in memberships(day) { needed[city]! -= 1 }
            } else {
                alternatives.append((day, rank))
            }
        }
        needed = needed.filter { $0.value > 0 }
        guard days.count < minimum || !needed.isEmpty else { return (days.reversed(), 0) }
        alternatives.sort { $0.rank < $1.rank }
        var selected: [Int: Set<Int>] = [:]
        var library: [Int] = []
        for (i, choice) in alternatives.enumerated() {
            try Task.checkCancellation()
            let places = memberships(choice.day)
            let forCity = places.contains { needed[$0]! > 0 }
            let forLibrary = days.count + library.count < minimum
            guard forCity || forLibrary else { continue }
            // Don't fill the list with the same familiar loop.
            if choice.rank.step == 4,
               candidates.prefix(while: { $0.day < choice.day.day }).contains(where: { repeats(choice.day, $0) }) { continue }
            if forCity {
                selected[i] = places
                for city in places { needed[city]! -= 1 }
            }
            if forLibrary { library.append(i) }
            if days.count + library.count >= minimum && !needed.values.contains(where: { $0 > 0 }) { break }
        }
        // A day needed by a smaller city may also cover the larger one. Give back
        // redundant choices, weakest first, before topping up the library as a whole.
        for i in selected.keys.sorted(by: >) {
            let places = selected[i]!
            if places.allSatisfy({ needed[$0]! < 0 }) {
                selected[i] = nil
                for city in places { needed[city]! += 1 }
            }
        }
        for i in library where days.count + selected.count < minimum { selected[i] = [] }
        days += selected.keys.map { alternatives[$0].day }
        let step = selected.keys.max().map { alternatives[$0].rank.step } ?? 0
        return (days.sorted { ($0.day, $0.id) > ($1.day, $1.id) }, step)
    }

    struct Run {
        let photos: [Photo]
        let zone: TimeZone
        let before, after: Photo?
    }

    /// Keep every usual choice, and add more only where a trip or a year at home is short: five to ten
    /// for a year, two for a trip, more for a long one. First, walks: three places linked on foot, with
    /// any rides at either end cut off. A trip still under two can then add a day out, a whole day
    /// until four in the morning, across hours and rides: at least three places you stopped at, going
    /// no more than 15 miles between them. You stopped if you took pictures there for two minutes, or
    /// had ten minutes to spare getting there and going on. Airports, stations, where you stayed and
    /// pictures taken on the move don't count. Pick by ground on foot, places, moments, time out and
    /// new ground, spread over the year or trip. Walks are picked first, so one always beats a day out.
    private static func supplement(_ chosen: [Adventure], from runs: [Run], sorted: [Photo],
                                   timeZone: (Photo) -> TimeZone?) throws -> [Adventure] {
        guard sorted.count >= fewestPhotos else { return chosen }
        let trips = Trips.all(in: sorted)
        try Task.checkCancellation()
        enum Goal: Hashable {
            case trip(Int), home(Int)
        }
        var calendar = Calendar(identifier: .gregorian)
        func goal(_ place: Photo, on day: Date? = nil) -> Goal {
            // Trips follows moves, so a return to a former home can itself be a trip.
            if let i = trips.firstIndex(where: { $0.dates.contains(place.date) }) { return .trip(i) }
            return .home(calendar.component(.year, from: day ?? place.date))
        }
        func goal(of day: Adventure) -> Goal {
            calendar.timeZone = day.timeZone
            return goal(day.stops[day.stops.count / 2], on: day.day)
        }
        func limits(_ goal: Goal) -> (minimum: Int, maximum: Int, spacing: Double) {
            switch goal {
            case .home: return (5, 10, 28 * 86400)
            case .trip(let i):
                let duration = trips[i].dates.duration
                return (2, max(2, Int(ceil(duration / (3 * 86400)))), max(2 * 86400, duration / 3))
            }
        }
        var placed: [Goal: [Adventure]] = [:]
        var used = Set(chosen.map(\.id))
        var seen = AdventureHistory()
        for day in chosen {
            placed[goal(of: day), default: []].append(day)
            for stop in day.stops { seen.add(stop) }
        }
        var history = AdventureHistory()
        var next = 0
        typealias Choice = (day: Adventure, score: Int)
        func choice(_ day: Adventure, fresh: Int) -> Choice {
            let minutes = day.photos.last!.date.timeIntervalSince(day.photos[0].date) / 60
            let score = min(10, Int(day.walked / 200)) + min(8, day.stops.count) + min(6, day.moments / 2)
                + min(5, Int(minutes / 15)) + min(5, fresh)
            return (day, score)
        }
        var pool: [Goal: [Choice]] = [:]
        for run in runs {
            try Task.checkCancellation()
            calendar.timeZone = run.zone
            let key = goal(run.photos[0])
            guard placed[key, default: []].count < limits(key).maximum || goal(run.photos.last!) != key else { continue }
            for day in walks(in: run, calendar: calendar) where !used.contains(day.id) {
                while next < sorted.count, sorted[next].date < day.day {
                    history.add(sorted[next])
                    next += 1
                }
                let fresh = day.stops.count { history.visits($0) == 0 }
                pool[goal(of: day), default: []].append(choice(day, fresh: fresh))
            }
        }

        var result = chosen
        func fill(_ key: Goal, from choices: [Choice], onlyMinimum: Bool = false) throws {
            let (minimum, maximum, spacing) = limits(key)
            var picks = placed[key, default: []]
            while picks.count < (onlyMinimum ? minimum : maximum) {
                try Task.checkCancellation()
                var best: (day: Adventure, score: Int)?
                for (day, score) in choices where !used.contains(day.id) && (picks.count < minimum || score >= 20) {
                    let gap = picks.map { abs($0.day.timeIntervalSince(day.day)) }.min() ?? spacing
                    let overlap = day.stops.count { seen.visits($0) > 0 }
                    // Familiar stops can make a new walk together, but don't repeat a whole day.
                    if overlap == day.stops.count, picks.count >= minimum || result.contains(where: { repeats(day, $0) }) {
                        continue
                    }
                    let adjusted = score + Int(10 * min(1, gap / spacing)) - 12 * overlap / day.stops.count
                    if adjusted > best?.score ?? Int.min { best = (day, adjusted) }
                }
                guard let best else { break }
                picks.append(best.day)
                result.append(best.day)
                for stop in best.day.stops { seen.add(stop) }
                used.insert(best.day.id)
            }
            placed[key] = picks
        }
        // Resolve repeats in the order of the first candidate for each trip or year.
        for (key, choices) in pool.sorted(by: { $0.value[0].day.photos[0].date < $1.value[0].day.photos[0].date }) {
            try fill(key, from: choices)
        }

        var start = 0
        for (i, trip) in trips.enumerated() where placed[.trip(i), default: []].count < 2 {
            try Task.checkCancellation()
            while start < sorted.count, sorted[start].date < trip.dates.start { start += 1 }
            var end = start
            while end < sorted.count, sorted[end].date <= trip.dates.end { end += 1 }
            // Not the same photos as one already chosen, as when it began after midnight.
            let outings = try daysOut(in: sorted, range: start..<end, timeZone: timeZone).filter { day in
                !result.contains { $0.photos[0].date <= day.photos.last!.date && day.photos[0].date <= $0.photos.last!.date }
            }
            let choices = outings.map { day in choice(day, fresh: day.stops.count { seen.visits($0) == 0 }) }
            try fill(.trip(i), from: choices, onlyMinimum: true)
            start = end
        }
        return result.sorted { ($0.day, $0.id) > ($1.day, $1.id) }
    }

    private static func flight(_ edge: Photo, _ other: Photo?) -> Bool {
        guard let other else { return false }
        let seconds = abs(edge.date.timeIntervalSince(other.date))
        return seconds < 12 * 3600 && edge.separation(from: other) > max(150_000, seconds * 35)
    }

    /// One day out at most for each day of a trip, even across long breaks.
    private static func daysOut(in photos: [Photo], range: Range<Int>,
                                timeZone: (Photo) -> TimeZone?) throws -> [Adventure] {
        var calendar = Calendar(identifier: .gregorian)
        var days: [(range: Range<Int>, zone: TimeZone)] = []
        var start = range.lowerBound
        while start < range.upperBound {
            guard let morning = morning(after: photos[start], in: &calendar, timeZone: timeZone) else { break }
            var end = start + 1
            while end < range.upperBound, photos[end].date < morning { end += 1 }
            days.append((start..<end, calendar.timeZone))
            start = end
        }
        // Where a day began and ended, or one night and the next morning, is where you stayed.
        let beds = days.compactMap { day -> Photo? in
            let first = photos[day.range.lowerBound], last = photos[day.range.upperBound - 1]
            if first.separation(from: last) < 200 { return first }
            if day.range.upperBound < range.upperBound, last.separation(from: photos[day.range.upperBound]) < 200 { return last }
            return nil
        }
        var found: [Adventure] = []
        for (range, zone) in days where range.count >= fewestPhotos {
            try Task.checkCancellation()
            calendar.timeZone = zone
            // An airport beside a flight, or a station at either end of a fast ride to another city.
            var transfers: [(photo: Photo, reach: Double)] = []
            for i in range {
                for j in [i - 1, i + 1] where photos.indices.contains(j) {
                    let a = photos[i], b = photos[j]
                    let meters = a.separation(from: b)
                    guard meters > farthest else { continue }
                    if flight(a, b) { transfers.append((a, 2500)) }
                    else if meters > abs(a.date.timeIntervalSince(b.date)) * 10 { transfers.append((a, 500)) }
                }
            }
            let local = photos[range].filter { photo in
                !beds.contains { photo.separation(from: $0) < 200 } &&
                !transfers.contains { photo.separation(from: $0.photo) < $0.reach }
            }
            var visits: [[Photo]] = []
            for burst in Moments.bursts(local) {
                if let previous = visits.last?.first, previous.separation(from: burst[0]) < 200 {
                    visits[visits.count - 1] += burst
                } else {
                    visits.append(burst)
                }
            }
            // Each side of a journey to another city stands on its own, if most of the day was there.
            var best: Adventure?, start = 0
            for i in visits.indices {
                if i + 1 < visits.count, visits[i].last!.separation(from: visits[i + 1][0]) <= farthest { continue }
                if (i + 1 - start) * 2 >= visits.count {
                    dayOut(stopped(visits[start...i])[...], calendar: calendar, best: &best)
                }
                start = i + 1
            }
            if let best { found.append(best) }
        }
        return found
    }

    /// The visits where you stopped, not what was shot in passing.
    private static func stopped(_ visits: ArraySlice<[Photo]>) -> [[Photo]] {
        // Ten minutes more than the way takes at a slow drive. Frames seconds apart say
        // no more than one from a moving car.
        func spare(_ a: Photo, _ b: Photo) -> Bool {
            b.date.timeIntervalSince(a.date) >= 600 + a.separation(from: b) / 6
        }
        return visits.indices.filter { i in
            let first = visits[i][0], last = visits[i].last!
            return last.date.timeIntervalSince(first.date) >= 120
                || (i == visits.startIndex || spare(visits[i - 1].last!, first))
                && (i == visits.endIndex - 1 || spare(last, visits[i + 1][0]))
        }.map { visits[$0] }
    }

    /// Over 15 miles, the longest leg was the way there, so look at each side of it. Keep the most places.
    private static func dayOut(_ visits: ArraySlice<[Photo]>, calendar: Calendar, best: inout Adventure?) {
        guard visits.count >= 3 else { return }
        var total = 0.0, longest = 0.0, cut = visits.startIndex
        for i in visits.indices.dropFirst() {
            let leg = visits[i - 1].last!.separation(from: visits[i][0])
            total += leg
            if leg > longest { (longest, cut) = (leg, i) }
        }
        if total > farthest {
            dayOut(visits[..<cut], calendar: calendar, best: &best)
            return dayOut(visits[cut...], calendar: calendar, best: &best)
        }
        var stops: [Photo] = []
        for visit in visits where stops.allSatisfy({ $0.separation(from: visit[0]) >= 300 }) { stops.append(visit[0]) }
        let photos = visits.flatMap { $0 }
        guard stops.count >= 3, stops.count > best?.stops.count ?? 0, photos.count >= fewestPhotos,
              photos.last!.date.timeIntervalSince(photos[0].date) >= shortest else { return }
        let evidence = Moments.bursts(photos).compactMap(\.first)
        best = outing(photos, calendar: calendar, moments: evidence.count, stops: stops, walked: walked(evidence))
    }

    /// One continuous walk can stand on its own between rides. Don't count the transfers
    /// as ground covered or the wait at either end as time out walking.
    private static func walks(in run: Run, calendar: Calendar) -> [Adventure] {
        let bursts = Moments.bursts(run.photos)
        var walks: [Adventure] = []
        var start = 0
        func consider(until end: Int) {
            guard end - start >= 3, bursts[start..<end].reduce(0, { $0 + $1.count }) >= fewestPhotos else { return }
            let shots = bursts[start..<end].compactMap(\.first)
            let first = shots[0]
            guard shots.last!.date.timeIntervalSince(first.date) >= 1200,
                  start > 0 || !flight(first, run.before),
                  end < bursts.count || !flight(shots.last!, run.after) else { return }
            let distance = walked(shots)
            guard (500...farthest).contains(distance) else { return }
            var stops = [first], span = 0.0
            for shot in shots.dropFirst() where stops.allSatisfy({ shot.separation(from: $0) >= 120 }) {
                span = max(span, shot.separation(from: first))
                stops.append(shot)
            }
            // Neither circling one building nor a single long leap is a route.
            guard stops.count >= 3, span >= 400, distance <= 3.5 * span,
                  stops.last!.date.timeIntervalSince(first.date) >= 600,
                  !zip(shots, shots.dropFirst()).contains(where: { $0.separation(from: $1) > distance * 0.8 }) else { return }
            let candidate = outing(bursts[start..<end].flatMap { $0 }, calendar: calendar, moments: shots.count,
                                   stops: stops, walked: distance)
            if lowSignal(candidate) == nil, !isSparseTransfer(candidate) { walks.append(candidate) }
        }
        for i in bursts.indices.dropFirst() {
            let a = bursts[i - 1].last!, b = bursts[i][0]
            let meters = a.separation(from: b), seconds = b.date.timeIntervalSince(a.date)
            // A meal can interrupt a walk; a long gap can't explain a long leg too.
            if meters > (seconds >= 3600 ? 1500 : 2800) || meters > max(60, seconds * 1.9 + 40) {
                consider(until: i)
                start = i
            }
        }
        consider(until: bursts.count)
        return walks
    }

    private static func outing(_ photos: [Photo], calendar: Calendar, moments: Int, stops: [Photo], walked: Double) -> Adventure {
        let day = calendar.startOfDay(for: photos[0].date)
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        let id = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        return Adventure(id: id, day: day, timeZone: calendar.timeZone, photos: photos,
                         moments: moments, stops: stops, walked: walked)
    }

    /// First pass: convincing outings, regardless of how familiar the places are.
    static func outings(in photos: [Photo], timeZone: (Photo) -> TimeZone?,
                        collect: ((Run) -> Void)? = nil) throws -> (photos: [Photo], days: [Adventure]) {
        try Task.checkCancellation()
        let sorted = photos.filter {
            Bounds.world.contains($0) && $0.date.timeIntervalSinceReferenceDate.isFinite
        }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        var calendar = Calendar(identifier: .gregorian)
        var end = Date.distantPast
        var run: [Photo] = []
        var best: [String: Adventure] = [:]

        var before: Photo?
        func finish(after: Photo? = nil) {
            judge(run[...])
            if let collect, run.count >= fewestPhotos, run.last!.date.timeIntervalSince(run[0].date) >= 1200 {
                collect(Run(photos: run, zone: calendar.timeZone, before: before, after: after))
            }
            before = run.last
            run.removeAll(keepingCapacity: true)
        }

        func judge(_ run: ArraySlice<Photo>) {
            guard run.count >= fewestPhotos, let first = run.first, let last = run.last,
                  last.date.timeIntervalSince(first.date) >= shortest else { return }
            var total = 0.0, longest = 0.0, cut = run.startIndex
            for i in run.indices.dropFirst() {
                let leg = run[i].separation(from: run[i - 1])
                total += leg
                if leg > longest { (longest, cut) = (leg, i) }
            }
            // The drive out isn't part of the hike, so each side of the longest leg stands on its own.
            if total > farthest {
                judge(run[..<cut])
                return judge(run[cut...])
            }
            let evidence = Moments.bursts(Array(run)).compactMap(\.first)
            let walked = walked(evidence)
            guard let places = stops(evidence, walked: walked) else { return }
            let day = outing(Array(run), calendar: calendar, moments: evidence.count, stops: places, walked: walked)
            if evidence.count > best[day.id]?.moments ?? 0 { best[day.id] = day }
        }

        for (i, photo) in sorted.enumerated() {
            try Task.checkCancellation()
            if let previous = run.last {
                let gap = photo.date.timeIntervalSince(previous.date)
                let meters = photo.separation(from: previous)
                // Ignore an isolated excursion and immediate return, e.g. a saved photo or bad fix.
                if meters > 400, i + 1 < sorted.count {
                    let next = sorted[i + 1]
                    if next.date.timeIntervalSince(previous.date) < 1800,
                       next.separation(from: previous) < meters * 0.35,
                       meters > gap * 4 + 100 { continue }
                }
                // Leave room for a meal between walks.
                if gap > 9000 || meters > min(80_000, gap * 45 + 100) || photo.date >= end { finish(after: photo) }
            }
            if run.isEmpty {
                // Extend only an evening already in progress, not the start of a new day.
                guard let morning = morning(after: photo, in: &calendar, timeZone: timeZone) else { continue }
                end = morning
            }
            run.append(photo)
        }
        finish()
        return (sorted, best.values.sorted { ($0.day, $0.id) < ($1.day, $1.id) })
    }

    /// Four the morning after, by the clock where the photo was taken, which the calendar is left on.
    private static func morning(after photo: Photo, in calendar: inout Calendar,
                                timeZone: (Photo) -> TimeZone?) -> Date? {
        calendar.timeZone = timeZone(photo) ?? TimeZone(secondsFromGMT: Int((photo.longitude / 15).rounded()) * 3600)!
        guard let midnight = calendar.dateInterval(of: .day, for: photo.date)?.end else { return nil }
        return calendar.date(bySettingHour: 4, minute: 0, second: 0, of: midnight) ?? midnight
    }

    /// Whether someone could have walked from one to the other in the time between.
    private static func onFoot(_ a: Photo, _ b: Photo) -> Bool {
        let seconds = abs(b.date.timeIntervalSince(a.date))
        return a.separation(from: b) <= min(4_000, seconds * 1.9 + 40)
    }

    enum LowSignal: String {
        case oneTransfer, mostlyTransfers
    }

    /// New ground alone can't make a route: photos on either side of a long transfer can be two unrelated stops.
    /// Keep a small outing with real movement, or a day with several sustained stops, even if it included rides.
    static func lowSignal(_ day: Adventure) -> LowSignal? {
        let shots = Moments.bursts(day.photos).compactMap(\.first)
        guard let first = shots.first else { return nil }
        var start = first, mark = first, places = 1, reach = 0.0
        var total = 0.0, unobserved = 0.0, longest = 0.0, walk = 0.0
        for (a, b) in zip(shots, shots.dropFirst()) {
            let meters = a.separation(from: b), time = b.date.timeIntervalSince(a.date)
            guard meters >= 60 else { continue }
            total += meters
            if isTransfer(meters: meters, seconds: time) {
                unobserved += meters
                longest = max(longest, meters)
                (start, mark, places, walk, reach) = (b, b, 1, 0, 0)
            } else if onFoot(a, b) {
                walk += meters
                if mark.separation(from: b) >= 160 {
                    places += 1
                    mark = b
                }
                reach = max(reach, start.separation(from: b))
                if walk >= 900, places >= 3, reach >= 600 { return nil }
            }
        }
        guard unobserved >= 2500, unobserved >= 0.62 * total, !destination(day) else { return nil }
        let visited = day.stops.count { stop in
            shots.contains { shot in
                let time = abs(shot.date.timeIntervalSince(stop.date))
                return time >= 120 && time <= 1500 && stop.separation(from: shot) < 150
            }
        }
        guard visited < 3 else { return nil }
        if longest >= 0.55 * total { return .oneTransfer }
        return unobserved >= 0.72 * total ? .mostlyTransfers : nil
    }

    private static func isTransfer(meters: Double, seconds: Double) -> Bool {
        meters >= 450 && (meters > seconds * 2.1 + 50 || meters >= 1500 && seconds > 2700 || meters > 3500)
    }

    /// A few moments around long gaps may still be worth opening. Give more continuous outings the first spots.
    public static func isSparseTransfer(_ day: Adventure) -> Bool {
        guard day.moments <= 12, day.walked < 3500 else { return false }
        let shots = Moments.bursts(day.photos).compactMap(\.first)
        guard var previous = shots.first else { return false }
        var total = 0.0, transfers = 0.0
        for shot in shots.dropFirst() {
            let meters = previous.separation(from: shot)
            guard meters >= 60 else { continue }
            total += meters
            if isTransfer(meters: meters, seconds: shot.date.timeIntervalSince(previous.date)) { transfers += meters }
            previous = shot
        }
        return transfers >= 2500 && transfers >= total * 0.7 && !destination(day)
    }

    /// Somewhere really seen is worth keeping however it was reached: a great deal photographed, or a long stay with
    /// many photos somewhere other than where the day began.
    private static func destination(_ day: Adventure) -> Bool {
        if day.moments >= 30 { return true }
        guard let start = day.photos.first else { return false }
        var arrival = start, count = 0
        for photo in day.photos {
            if photo.separation(from: arrival) >= 200 { (arrival, count) = (photo, 0) }
            count += 1
            if count >= 20, photo.date.timeIntervalSince(arrival.date) >= 1800, arrival.separation(from: start) >= 500 { return true }
        }
        return false
    }

    private static func walked(_ shots: [Photo]) -> Double {
        guard var from = shots.first else { return 0 }
        var total = 0.0
        for shot in shots.dropFirst() {
            let meters = shot.separation(from: from)
            // Wandering around one spot, or a location that wavers, isn't getting anywhere.
            guard meters >= 60 else { continue }
            if onFoot(from, shot) { total += meters }
            from = shot
        }
        return total
    }

    private static func stops(_ shots: [Photo], walked: Double) -> [Photo]? {
        guard shots.count >= fewestPhotos else { return nil }
        // Require independent support for several places. A single distant shot shouldn't turn
        // a party into a walk, nor should pictures through the window of a moving vehicle.
        var places: [Photo] = []
        for (i, shot) in shots.enumerated() {
            guard places.allSatisfy({ shot.separation(from: $0) >= 320 }) else { continue }
            let supported = [i - 1, i + 1].contains { j in
                guard shots.indices.contains(j) else { return false }
                let seconds = abs(shot.date.timeIntervalSince(shots[j].date))
                guard seconds >= 15, seconds <= 5400 else { return false }
                return onFoot(shot, shots[j]) || seconds <= 2700 && shot.separation(from: shots[j]) <= min(950, seconds * 2.4 + 35)
            }
            if supported { places.append(shot) }
        }
        guard places.count >= 3, let first = places.first, let last = places.last,
              last.date.timeIntervalSince(first.date) >= 1800 else { return nil }
        var span = 0.0
        var ends = (first, last)
        for (i, a) in places.enumerated() {
            for b in places.dropFirst(i + 1) {
                let meters = a.separation(from: b)
                if meters > span { span = meters; ends = (a, b) }
            }
        }
        // A mile on foot through several places is an outing, however few photos there are.
        if walked >= 1600, span >= 800 { return places }
        // With less walking, the photos have to make the case.
        guard shots.count >= 8 else { return nil }
        // With just three stops, require clear separation and time spent at each one.
        if places.count == 3 {
            for a in places {
                guard places.allSatisfy({ $0.id == a.id || a.separation(from: $0) >= 600 }),
                      shots.contains(where: {
                          abs($0.date.timeIntervalSince(a.date)) >= 60 && $0.separation(from: a) < 150
                      }) else { return nil }
            }
        }
        // Don't count a commute just because there was a little walking at either end.
        if span > 3000 {
            guard places.contains(where: { $0.separation(from: ends.0) >= 600 && $0.separation(from: ends.1) >= 600 }) else { return nil }
        }
        return span >= 1000 ? places : nil
    }
}

/// Only earlier photos count. A favorite walk can still be an adventure the first time.
private struct AdventureHistory {
    private var rows: [Int: [Photo]] = [:]
    private var photos: [Photo] = []

    mutating func add(_ photo: Photo) {
        rows[Int(floor(photo.latitude * 300)), default: []].append(photo)
        photos.append(photo)
    }

    // Each latitude band is about 370 m tall. Check actual distance across its edges.
    func visits(_ stop: Photo) -> Int {
        let row = Int(floor(stop.latitude * 300))
        var days = Set<Double>()
        for y in row - 1...row + 1 {
            for photo in rows[y] ?? [] where photo.separation(from: stop) < 300 {
                days.insert(floor((photo.date.timeIntervalSince1970 + stop.longitude * 240) / 86400))
                if days.count == 2 { return 2 }
            }
        }
        return days.count
    }

    /// A region photographed on twenty days in the previous six months is familiar,
    /// even after a move or when there's more than one home.
    private func local(_ day: Adventure) -> Bool {
        let middle = day.stops[day.stops.count / 2]
        var days = Set<Double>()
        for photo in photos.reversed() {
            if day.day.timeIntervalSince(photo.date) > 180 * 86400 { break }
            if photo.separation(from: middle) < 40_000 {
                days.insert(floor((photo.date.timeIntervalSince1970 + middle.longitude * 240) / 86400))
                if days.count >= 20 { return true }
            }
        }
        return false
    }

    // Lower step first. Within a step favor variety, new ground and a clearer sequence.
    // Keep the earlier day on a tie so a later equally good outing won't replace it.
    typealias Rank = (step: Int, stops: Int, new: Int, times: Int, moments: Int, date: Date)

    func rank(_ day: Adventure) -> (Rank, Bool) {
        let stops = day.stops
        let span = stops.last!.date.timeIntervalSince(stops.first!.date)
        // Give a burst no more weight than a single photo. A single long gap doesn't
        // earn extra credit either.
        func spaced(_ photos: [Photo]) -> Int {
            var previous: Date?
            var count = 0
            for photo in photos {
                if let previous, photo.date.timeIntervalSince(previous) < 600 { continue }
                previous = photo.date
                count += 1
            }
            return count
        }
        let home = local(day)
        let prior = stops.map(visits)
        let new = prior.count { $0 == 0 }
        let distinct = spaced(stops), times = spaced(day.photos)
        let step: Int
        if new >= 2 && prior.count(where: { $0 <= 1 }) >= (home ? 4 : 3) {
            if stops.count >= (home ? 7 : 5), span >= 3600, distinct >= 4, times >= 6 {
                step = 0
            } else if stops.count >= (home ? 5 : 4), span >= 2700, distinct >= 3, times >= 5 {
                step = 1
            } else {
                step = 2
            }
        } else {
            step = new >= 1 ? 3 : 4
        }
        // On foot far enough to have set out on purpose. That takes more where you live.
        let walk = home ? day.walked >= 3200 && stops.count >= 5 : day.walked >= 1600
        return ((step, -stops.count, -new, -times, -day.moments, day.day), walk)
    }
}
