import Foundation
import Testing
import simd
@testable import MagratheaKit

struct AdventureTests {
    private func shot(_ seconds: Int, _ meters: Int) -> Photo {
        Photo(id: "\(seconds):\(meters)", date: Date(timeIntervalSince1970: Double(seconds)),
              latitude: 0, longitude: Double(meters) / 111_195, kind: .image)
    }

    private func walk(_ start: Int = 0, count: Int = 10, step: Int = 400) -> [Photo] {
        (0..<count).map { shot(start + $0 * step, $0 * 170) }
    }

    private func outings(_ photos: [Photo], timeZone: (Photo) -> TimeZone? = { _ in nil }) throws -> [Adventure] {
        try Adventures.outings(in: photos, timeZone: timeZone).days.reversed()
    }

    @Test func limitsAndOrder() throws {
        #expect(try outings(walk().reversed()).first?.photos == walk())
        #expect(try outings(walk(count: 4, step: 1300)).isEmpty)
        // Few photos have to cover a mile on foot.
        #expect(try outings(walk(count: 7, step: 600)).isEmpty)
        let mile = (0..<5).map { shot($0 * 1000, $0 * 420) }
        #expect(try outings(mile).first?.photos == mile)
        #expect(try outings(Array(mile.dropLast())).isEmpty)
        #expect(try outings(walk(step: 399)).isEmpty)
    }

    @Test func partiesRoomsConferenceCommuteAndTwoStopDrive() throws {
        for distance in [10, 80, 450, 8_000, 45_000] {
            let photos = (0..<30).map { shot($0 * 350, (10..<20).contains($0) ? distance : 0) }
            #expect(try outings(photos).isEmpty)
        }
        let conference = (0..<50).map { shot($0 * 300, $0 * 151 % 700) }
        #expect(try outings(conference).isEmpty)
        let commute = (0..<12).map { i in shot(i * 420, (i < 6 ? 0 : 8000) + (i % 6) * 80) }
        #expect(try outings(commute).isEmpty)
        let burst = (0..<4).flatMap { i in (0..<15).map { shot(i * 1800 + $0, i * 600) } }
        #expect(try outings(burst).isEmpty)
    }

    @Test func transportAndStrays() throws {
        let flight = (0..<16).map { shot($0 * 300, $0 * 60_000) }
        #expect(try outings(flight).isEmpty)
        for distance in [1500, 1_000_000] {
            let bad = shot(1650, distance)
            #expect(try outings(walk() + [bad]).first?.photos == walk())
            let party = (0..<20).map { shot($0 * 300, 0) }
            #expect(try outings(party + [bad]).isEmpty)
        }
        let stops = (0..<3).flatMap { i in (0..<4).map { shot(i * 3600 + $0 * 100, i * 9_000) } }
        #expect(try outings(stops).first?.photos == stops)
    }

    @Test func fartherThanFifteenMilesIsATripNotAnOuting() throws {
        let far = (0..<3).flatMap { i in (0..<4).map { shot(i * 3600 + $0 * 100, i * 13_000) } }
        #expect(try outings(far).isEmpty)
        // The drive out isn't part of the hike at the end of it.
        let home = [shot(0, 0), shot(300, 10)], hike = walk(4200, count: 12).map { shot(Int($0.date.timeIntervalSince1970), 40_000 + Int(($0.longitude * 111_195).rounded())) }
        let found = try outings(home + hike)
        #expect(found.map(\.photos) == [hike])
        // Nor is the walk's own length ever more than that.
        let long = (0..<40).map { shot($0 * 900, $0 * 800) }
        let day = try #require(outings(long).first)
        #expect(day.photos.last!.separation(from: day.photos[0]) <= 24_140)
    }

    @Test func transfersNeedAnOutingOfTheirOwnOrSeveralRealStops() throws {
        let start = [shot(0, 0), shot(300, 100), shot(600, 200), shot(900, 100), shot(1200, 0)]
        let end = [shot(3900, 6500), shot(4200, 6600), shot(4500, 6700), shot(4800, 6500)]
        for (meters, reason) in [(850, Adventures.LowSignal.oneTransfer), (2800, .mostlyTransfers)] {
            let brief = [shot(1275, meters), shot(1350, meters + 60)]
            let unconvincing = start + brief + end
            let day = try #require(outings(unconvincing).first)
            #expect(Adventures.lowSignal(day) == reason)
            #expect(try Adventures.find(in: unconvincing).isEmpty)
            let lingered = unconvincing + [shot(1550, meters)]
            #expect(try Adventures.find(in: lingered).map(\.id) == [day.id])
        }
        let trail = (0..<5).map { shot($0 * 1050, $0 * 440) }
        #expect(try Adventures.find(in: trail).first?.photos == trail)
    }

    @Test func aRealDestinationIsKeptHoweverItWasReached() throws {
        let start = [shot(0, 0), shot(300, 100), shot(600, 200), shot(900, 100), shot(1200, 0)]
        let there = [shot(1275, 2800), shot(1350, 2860)]
        // Two long transfers, then bursts of photos at one far place over half an hour or more.
        func stay(_ bursts: Int, of photos: Int) -> [Photo] {
            (0..<bursts).flatMap { burst in (0..<photos).map { shot(3900 + burst * 700 + $0, 7400 + burst * 40) } }
        }
        for (end, kept) in [(stay(4, of: 6), true), (stay(4, of: 2), false), (stay(2, of: 12), false)] {
            let day = try #require(outings(start + there + end).first)
            #expect((Adventures.lowSignal(day) == nil) == kept, "\(end.count) photos")
            #expect(Adventures.isSparseTransfer(day) != kept, "\(end.count) photos")
        }
    }

    @Test func localMidnightAndOnePerDay() throws {
        let week = (0..<7).flatMap { walk($0 * 86400 + 15 * 3600 + 1800) }
        let days = try outings(week) { _ in TimeZone(secondsFromGMT: 8 * 3600) }
        #expect(days.count == 7)
        #expect(days.last?.id == "1970-01-01")
        #expect(days.first?.photos.count == 10)
        #expect(try outings(walk() + walk(36000, count: 12)).map(\.photos.count) == [12])
    }

    private func day(_ number: Int, from meters: Int, count: Int = 16, stride: Int = 240) -> [Photo] {
        (0..<count).map { shot(number * 86400 + 36000 + $0 * 600, meters + $0 * stride) }
    }

    @Test func firstWalkSurvivesYearsOfRepeats() throws {
        let first = day(0, from: 0)
        let later = (1...30).flatMap { day($0 * 30, from: 40) }
        #expect(try Adventures.find(in: first).map(\.photos) == [first])
        #expect(try Adventures.find(in: later + first).map(\.photos) == [first])
        #expect(try Adventures.find(in: first + later + [shot(4000 * 86400, 0)]).map(\.photos) == [first])
    }

    @Test func familiarCityNeedsMoreGroundButNewNeighborhoodCounts() throws {
        let home = (0..<30).map { shot($0 * 86400, 0) }
        let short = day(32, from: 6000, count: 10)
        let long = day(34, from: 12000)
        #expect(try Adventures.find(in: short).count == 1)
        #expect(try Adventures.selection(in: home + short + long, minimum: 0).days.map(\.photos) == [long])
        #expect(try Adventures.find(in: home + short + long).map(\.photos) == [long, short])
        // Old photos on ordinary days count too, even if they weren't adventures.
        let errands = (0..<8).flatMap { i in
            [shot(i * 7 * 86400, i * 480), shot((i * 7 + 1) * 86400, i * 480)]
        }
        let loop = day(60, from: 0) + day(60, from: 0).reversed().enumerated().map { i, photo in
            shot(60 * 86400 + 46000 + i * 600, Int(photo.longitude * 111_195))
        }
        #expect(try outings(loop).count == 1)
        // A long walk stands on its own even where you've been, but not the same one every week.
        let again = (1...6).flatMap { week in loop.map { shot(Int($0.date.timeIntervalSince1970) + week * 7 * 86400, Int(($0.longitude * 111_195).rounded())) } }
        #expect(try Adventures.selection(in: errands + loop + again, minimum: 0).days.map(\.photos) == [loop])
    }

    @Test func aWeekAwayKeepsTheTwoStandoutDays() throws {
        let week = (0..<7).map { i in
            i == 1 || i == 5 ? day(i, from: 200_000 + i * 5000) : day(i, from: 200_000, count: 10, stride: 120)
        }
        let photos = week.flatMap { $0 }
        #expect(try outings(photos).count == 7)
        #expect(try Adventures.selection(in: photos, minimum: 0).days.map(\.photos) == [week[5], week[1]])
        #expect(try Adventures.find(in: photos).map(\.photos) == [week[5], week[1], week[0]])
    }

    @Test func fewPhotosStillNeedAnOuting() throws {
        #expect(try Adventures.find(in: []).isEmpty)
        let atHome = (0..<400).map { shot($0 * 3600, $0 % 30) }
        #expect(try Adventures.find(in: atHome).isEmpty)
        #expect(try Adventures.find(in: walk(step: 399)).isEmpty)
        #expect(try Adventures.find(in: walk(count: 4, step: 1300)).isEmpty)
        let only = (0..<3).flatMap { i in (0..<4).map { shot(i * 3600 + $0 * 100, i * 9_000) } }
        let result = try Adventures.selection(in: only)
        #expect(result.step == 2)
        #expect(result.days.map(\.photos) == [only])
    }

    @Test func picksStrongestSparseDaysAndRelaxesNoveltyLast() throws {
        let trips = (Array(repeating: 12, count: 9) + [11, 10, 10]).enumerated().map { i, count in
            day(i, from: i * 100_000, count: count, stride: 120)
        }
        let photos = trips.flatMap { $0 }
        let result = try Adventures.selection(in: photos)
        #expect(result.step == 1)
        #expect(result.days.map(\.photos) == Array(trips.prefix(10).reversed()))
        let familiar = (0..<3).map { shot($0 * 86400, $0 * 360) }
        let revisit = day(5, from: 0, count: 10, stride: 120)
        #expect(try Adventures.selection(in: familiar + revisit).step == 3)
    }

    @Test func crossingTenReplacesOneDayAtATime() throws {
        var photos = (0..<12).flatMap { day($0, from: $0 * 100_000, count: 10, stride: 120) }
        var previous = Set(try Adventures.find(in: photos).map(\.id))
        #expect(previous.count == 10)
        var seed: UInt64 = 431
        for i in 1...12 {
            var additions = day(12 + i, from: (12 + i) * 100_000)
            for j in additions.indices.reversed() {
                seed = seed &* 6364136223846793005 &+ 1
                additions.swapAt(j, Int(seed % UInt64(j + 1)))
            }
            // Out-of-order batches, including a partial day that improves enough to qualify.
            for batch in stride(from: 0, to: additions.count, by: 4) {
                photos += additions[batch..<(batch + 4)]
                let current = Set(try Adventures.find(in: photos).map(\.id))
                let strict = Set(try Adventures.selection(in: photos, minimum: 0).days.map(\.id))
                #expect(strict.isSubset(of: current))
                #expect(previous.subtracting(current).count <= 1)
                #expect(current.count == max(10, strict.count))
                previous = current
            }
            #expect(previous.count == max(10, i))
        }
        #expect(try Adventures.find(in: photos.reversed()).map(\.id) == Adventures.find(in: photos).map(\.id))
    }

    /// Ten unrelated strict days leave only the city rule in play.
    private var full: [Photo] { (0..<10).flatMap { day($0, from: 100_000 + $0 * 100_000) } }
    private func nearby(_ photo: Photo) -> [Int] { photo.longitude < 0.5 ? [0] : [] }

    @Test func cityThresholdAndOnePossibleDay() throws {
        let quiet = (0..<40).map { shot(40 * 86400 + $0 * 60, 25_000) }
        let a = day(20, from: 0, count: 10, stride: 120)
        let b = day(21, from: 5000, count: 10, stride: 120)
        let base = full + a + b
        #expect(try Adventures.find(in: base + quiet.prefix(29), cities: nearby).count == 10)
        #expect(try Adventures.find(in: base + quiet.prefix(30), cities: nearby).count == 12)
        #expect(try Adventures.find(in: full + a + quiet, cities: nearby).count == 11)
        #expect(try Adventures.find(in: full + quiet + day(23, from: 25000, count: 10, stride: 1), cities: nearby).count == 10)
    }

    @Test func overlappingMapsAndCrossCityDaysCountOnce() throws {
        let broad = (0..<5).flatMap { day(20 + $0, from: $0 * 1400, count: 12, stride: 120) }
        let shared = (0..<5).flatMap { day(25 + $0, from: 10000 + $0 * 3000, count: 10, stride: 120) }
        let quiet = (0..<100).map { shot(40 * 86400 + $0, 25_000 + ($0 % 2) * 1000) }
        let photos = full + broad + shared + quiet
        let nested = try Adventures.find(in: photos, cities: { p in
            guard p.longitude < 0.5 else { return [] }
            return p.longitude < 0.08 ? [0] : [0, 1]
        })
        #expect(nested.count == 15)
        #expect(Set(nested.prefix(5).flatMap(\.photos)) == Set(shared))
        let across = try Adventures.find(in: full + shared + quiet, cities: { p in
            guard p.longitude < 0.5 else { return [] }
            let meters = Int((p.longitude * 111_195).rounded())
            return [(meters - 10000) % 3000 < 600 ? 0 : 1]
        })
        #expect(across.count == 15)
        #expect(Set(across.prefix(5).flatMap(\.photos)) == Set(shared))
    }

    @Test func sharedStrictDayReplacesOneChoiceInEachCity() throws {
        let a = (0..<5).flatMap { day(20 + $0, from: $0 * 2000, count: 10, stride: 120) }
        let b = (0..<5).flatMap { day(25 + $0, from: 15000 + $0 * 2000, count: 10, stride: 120) }
        func matches(_ p: Photo) -> [Int] {
            guard p.longitude < 0.5 else { return [] }
            if p.longitude > 0.25 { return [0, 1] }
            return p.longitude < 0.1 ? [0] : [1]
        }
        let original = full + a + b
        let before = try Adventures.find(in: original, cities: matches)
        let after = try Adventures.find(in: original + day(31, from: 32000), cities: matches)
        #expect(before.count == 20)
        #expect(after.count == 19)
        for city in [0, 1] {
            func ids(_ days: [Adventure]) -> Set<String> {
                Set(days.filter { $0.stops.flatMap(matches).contains(city) }.map(\.id))
            }
            #expect(ids(before).subtracting(ids(after)).count == 1)
            #expect(ids(after).count == 5)
        }
        let legacy = try Adventures.find(in: original) { _ in TimeZone.gmt }
        #expect(legacy.count == 10)
    }

    @Test func cityPicksCountTowardTenAndSurviveBatches() throws {
        let sparse = (0..<12).flatMap { day($0, from: 100_000 + $0 * 100_000, count: 12, stride: 120) }
        let local = (0..<5).flatMap { day(20 + $0, from: $0 * 3000, count: 10, stride: 120) }
        let mixed = try Adventures.find(in: sparse + local, cities: nearby)
        #expect(mixed.count == 10)
        #expect(mixed.filter { !nearby($0.stops[0]).isEmpty }.count == 5)

        var photos = full + local
        var seed: UInt64 = 117
        func both(_ p: Photo) -> [Int] { nearby(p).isEmpty ? [] : [0, 1] }
        var previous = Set(try Adventures.find(in: photos, cities: both).map(\.id))
        #expect(previous.count == 15)
        for i in 0..<3 {
            var batch = day(30 + i, from: 20000 + i * 5000)
            for j in batch.indices.reversed() {
                seed = seed &* 6364136223846793005 &+ 1
                batch.swapAt(j, Int(seed % UInt64(j + 1)))
            }
            while !batch.isEmpty {
                photos += batch.prefix(4)
                batch.removeFirst(4)
                let now = Set(try Adventures.find(in: photos, cities: both).map(\.id))
                #expect(previous.subtracting(now).count <= 1)
                #expect(now.count >= 15)
                previous = now
            }
        }
        #expect(previous.count == 15)
    }

    @Test func passingPhotoDoesNotMakeAStop() throws {
        let passing = shot(45600, 8000)
        let found = try #require(Adventures.find(in: day(0, from: 0) + [passing, shot(46200, 13000)]).first)
        #expect(found.photos.contains(passing))
        #expect(!found.stops.contains(passing))
        #expect(found.stops.count >= 7)
        #expect(found.stops == found.stops.sorted { $0.date < $1.date })
    }

    private func filled(_ photos: [Photo]) throws -> [Adventure] {
        try Adventures.find(in: photos, cities: nearby, fillingGaps: true) { _ in .gmt }
    }

    @Test func shorterWalksFillEachTripAndSpreadOut() throws {
        let home = (0..<50).map { shot($0 * 86400, 0) }
        func away(_ start: Int, _ count: Int, _ meters: Int) -> [[Photo]] {
            (0..<count).map { day(start + $0, from: meters + $0 * 2500, count: 5, stride: 420) }
        }
        let short = away(52, 3, 300_000), long = away(62, 10, 600_000)
        let photos = home + short.flatMap { $0 } + [shot(58 * 86400, 0)] + long.flatMap { $0 }
        #expect(Trips.all(in: photos).count == 2)
        #expect(try Adventures.find(in: photos).isEmpty)
        let found = try filled(photos)
        #expect(found.filter { short.contains($0.photos) }.map(\.photos) == [short[2], short[0]])
        #expect(found.filter { long.contains($0.photos) }.count == 4)
        #expect(try filled(photos.reversed()).map(\.photos) == found.map(\.photos))
    }

    @Test func homeYearsFollowAMoveAndRewardStrongerWalks() throws {
        let old = (0..<60).map { shot($0 * 86400, 0) }
        let new = (370..<430).map { shot($0 * 86400, 500_000) }
        let first = (0..<12).flatMap { day(60 + $0 * 10, from: $0 * 2500, count: 5, stride: 180) }
        let second = (0..<12).flatMap { day(430 + $0 * 10, from: 500_000 + $0 * 2500, count: 5, stride: 420) }
        let photos = old + first + new + second
        #expect(Trips.all(in: photos).isEmpty)
        let found = try filled(photos)
        #expect(found.count { nearby($0.stops[0]) == [0] } == 5)
        #expect(found.count { nearby($0.stops[0]).isEmpty } == 10)
        #expect(Set(found.map(\.id)).count == found.count)
        #expect(try filled(old + first).map(\.id) == Array(found.suffix(5)).map(\.id))
    }

    @Test func fillingNeverReplacesAnExistingChoice() throws {
        let sparse = (0..<8).flatMap { day(20 + $0, from: $0 * 2500, count: 10, stride: 120) }
        let photos = full + sparse + day(40, from: 25000, count: 5, stride: 400)
        let chosen = try Adventures.find(in: photos, cities: nearby)
        let found = try filled(photos)
        #expect(chosen.count == 15)
        for original in chosen {
            let kept = try #require(found.first { $0.id == original.id })
            #expect(kept.photos == original.photos && kept.stops == original.stops)
        }
        let repeated = (0..<12).flatMap { day($0, from: 0, count: 5, stride: 400) }
        #expect(try filled(repeated).count == 1)
        // A different route can link the ends of two familiar ones.
        let west = day(0, from: 0, count: 5, stride: 400)
        let east = day(1, from: 2000, count: 5, stride: 400)
        let across = day(2, from: 800, count: 5, stride: 400)
        #expect(try filled(west + east + across).map(\.photos) == [across, east, west])
    }

    /// A photo on a day far from home: the clock in hours, and meters from the first place.
    private func away(_ hour: Double, _ meters: Int, day: Int = 60) -> Photo {
        shot(day * 86400 + Int(hour * 3600), 600_000 + meters)
    }
    private let home = (0..<50).map {
        Photo(id: "home \($0)", date: Date(timeIntervalSince1970: Double($0 * 86400)), latitude: 0, longitude: 0, kind: .image)
    }

    /// A museum, a lunch and a lookout, with rides and hours between them.
    private func outing(_ day: Int = 60) -> [Photo] {
        [away(10, 0, day: day), away(10.1, 10, day: day), away(13, 3000, day: day),
         away(16, 9000, day: day), away(16.1, 9010, day: day)]
    }

    @Test func aDayOutTakesInRidesAndLongBreaks() throws {
        let day = outing()
        #expect(try Adventures.find(in: home + day).isEmpty)
        let found = try filled(home + day)
        #expect(found.map(\.photos) == [day])
        #expect(found[0].stops == [day[0], day[2], day[3]])
        #expect(try filled((home + day).reversed()).map(\.photos) == [day])
        // Past midnight it's still the same day.
        let late = [away(19, 0), away(19.1, 10), away(22, 3000), away(25, 9000), away(25.1, 9010)]
        #expect(try filled(home + late).map(\.photos) == [late])
        // Over 15 miles with the drive there, so the drive is cut off, and where it began isn't a place.
        let driven = [away(7, -20_000)] + day
        #expect(try filled(home + driven).map(\.photos) == [day])
        // Where someone lives, it's errands.
        #expect(try filled(home + day.map { shot(Int($0.date.timeIntervalSince1970), Int(($0.longitude * 111_195).rounded()) - 600_000) }).isEmpty)
    }

    @Test func aDayOutNeedsPlacesYouStoppedAt() throws {
        // Through the window: a pair of frames seconds apart, a few minutes from the last pair.
        let car = [away(10, 0), away(10.1, 10)] + (1...3).flatMap { i in
            [away(10.2 + Double(i) / 30, i * 4000), away(10.201 + Double(i) / 30, i * 4000 + 100)]
        } + [away(11.5, 12_100)]
        // One place all day.
        let party = (0..<30).map { away(10 + Double($0) / 4, $0 * 37 % 150) }
        // Three cities, or as good as: each leg is a journey.
        let journey = [0, 100_000, 200_000].enumerated().flatMap { i, meters in
            [away(9 + Double(i) * 3, meters), away(9.1 + Double(i) * 3, meters + 10)]
        }
        // Where you stayed, morning and night, isn't a third place.
        let stayed = [away(8, 0), away(8.1, 10), away(11, 3000), away(11.1, 3010), away(15, 9000), away(15.1, 9010),
                      away(21, 20)]
        let twoPlaces = [away(10, 0), away(10.1, 10), away(14, 3000), away(14.1, 3010), away(18, 3260)]
        // Three places at the end of a day mostly on the road.
        let road = (0..<4).map { away(1 + Double($0) * 2, ($0 - 4) * 40_000) } + outing()
        for photos in [car, party, journey, stayed, twoPlaces, road] {
            #expect(try filled(home + photos).isEmpty)
        }
    }

    @Test func airportsAndStationsAreNotPlacesVisited() throws {
        let visits = [away(12, 6000), away(12.1, 6010), away(15, 12_000), away(15.1, 12_010)]
        // Off a flight from home, and off a fast train from the next city.
        let landed = [shot(60 * 86400 + 6 * 3600, 0), away(8, 0), away(8.1, 10)] + visits
        let train = [away(9, -40_000), away(9.6, 0), away(9.7, 10)] + visits
        for photos in [landed, train] {
            #expect(try filled(home + photos).isEmpty)
        }
        // The same morning somewhere reached on foot or by a slow ride counts.
        let slow = [away(8, 0), away(8.1, 10)] + visits
        #expect(try filled(home + slow).map(\.photos) == [slow])
    }

    @Test func aWalkComesBeforeADayOutAndNoneRepeats() throws {
        func walk(_ day: Int, _ meters: Int) -> [Photo] {
            (0..<5).map { away(10 + Double($0) / 8, meters + $0 * 420, day: day) }
        }
        let first = walk(60, 0), second = walk(61, 20_000), day = outing(62)
        // Two walks are enough for a trip. With one, a day out makes it two.
        #expect(try filled(home + first + second + day).map(\.photos) == [second, first])
        #expect(try filled(home + first + day).map(\.photos) == [day, first])
        // The same three places again aren't another day out.
        #expect(try filled(home + outing(60) + outing(61)).count == 1)
        // A walk after midnight isn't also part of the day before.
        let late = (0..<3).flatMap { i in
            [away(24.5 + Double(i) / 4, i * 600, day: 62), away(24.55 + Double(i) / 4, i * 600 + 10, day: 62)]
        }
        #expect(try filled(home + day + late).map(\.photos) == [late])
        // However long the trip, days out only make up the two.
        let week = (0..<5).flatMap { i in outing(60 + i * 3).map { shot(Int($0.date.timeIntervalSince1970), Int(($0.longitude * 111_195).rounded()) + i * 30_000) } }
        #expect(try filled(home + week).count == 2)
    }

    @Test func aWalkCanStartAfterADrive() throws {
        let trail = day(1, from: 40_000, count: 5, stride: 400)
        let photos = [shot(86400 + 33000, 0)] + trail
        #expect(try filled(photos).map(\.photos) == [trail])
    }

    @Test func aMealCanSeparateWalksWithoutMakingADriveAnOuting() throws {
        let walk = [shot(0, 0), shot(1, 0), shot(1200, 650), shot(4500, 2250), shot(5100, 2600)]
        #expect(try filled(walk).map(\.photos) == [walk])
        let transfers = [shot(0, 0), shot(1, 0), shot(3300, 1800), shot(6600, 3400), shot(6601, 3400)]
        #expect(try filled(transfers).isEmpty)
        let leap = [shot(0, 0), shot(1, 0), shot(400, 150), shot(1800, 1600), shot(1801, 1600)]
        #expect(try filled(leap).isEmpty)
        let sparse = [shot(0, 0), shot(1, 0), shot(600, 400), shot(1200, 800), shot(1201, 800)]
        #expect(try filled(sparse).first?.moments == 3)
        #expect(try filled(Array(sparse.dropLast())).isEmpty)
    }

    @Test func gapsNeverJustifyAnImplausibleWalk() throws {
        let terminal = day(0, from: 0, count: 5, stride: 350)
        let flight = terminal + [shot(44000, 900_000)]
        let train = (0..<10).map { shot($0 * 250, $0 * 9000) }
        let errands = [shot(0, 0), shot(300, 3000), shot(1200, 3070), shot(1800, 7200), shot(2100, 7250)]
        let dinner = (0..<12).map { shot($0 * 600, $0 * 21 % 80) }
        let saved = dinner + [shot(2420, 4000)]
        let burst = (0..<30).map { shot($0, $0 * 90) }
        let conference = (0..<50).map { shot($0 * 300, $0 * 151 % 700) }
        for photos in [flight, train, errands, dinner, saved, burst, conference, Array(terminal.prefix(2))] {
            #expect(try filled(photos).isEmpty)
        }
    }

    @Test func sparseWalkWithLunch() throws {
        let photos = (0..<101).map { shot($0 * 55 + ($0 < 50 ? 0 : 7000), $0 * 45) }
        for step in [1, 2, 5, 10] {
            let subset = stride(from: 0, through: 100, by: step).map { photos[$0] }
            let day = try #require(Adventures.find(in: subset).first)
            #expect(day.photos == subset)
            #expect(day.moments == subset.count)
            let legs = try day.route()
            #expect(legs.count == subset.count - 1)
            #expect(legs.allSatisfy { !$0.ride })
            let distance = legs.reduce(0.0) { $0 + ($1.points.last!.x - $1.points.first!.x) * 111_195 }
            #expect(abs(distance - 4500) < 1)
        }
    }

    private func route(_ photos: [Photo], _ packs: [[StreetSegment]]) throws -> [AdventureLeg] {
        try Adventure(id: "day", day: photos[0].date, timeZone: .gmt, photos: photos, moments: photos.count, stops: photos, walked: 0).route(in: packs)
    }

    private func street(_ a: Int, _ b: Int, _ points: [SIMD2<Double>]) -> StreetSegment {
        StreetSegment(a: a, b: b, name: "Path", district: "", meters: 0, points: points)
    }

    @Test func followsBendsAndReversedEdgesInEitherDirection() throws {
        let bend = SIMD2(0.001, 0.0005)
        let corner = SIMD2(0.003, 0.0005)
        let pack = [
            street(0, 1, [[0, 0], [0.001, 0], bend]),
            street(2, 1, [corner, bend]),
            street(2, 3, [corner, [0.003, 0], [0.004, 0]])
        ]
        let photos = [shot(0, 50), shot(600, 390), shot(1200, 50)]
        let legs = try route(photos, [Array(pack.prefix(1)), pack])
        #expect(legs.count == 2)
        #expect(legs[0].points.contains(bend))
        #expect(legs[0].points.firstIndex(of: bend)! < legs[0].points.firstIndex(of: corner)!)
        #expect(legs[1].points.firstIndex(of: corner)! < legs[1].points.firstIndex(of: bend)!)
        #expect(legs[0].points.last == legs[1].points.first)
        #expect(legs[0].points.allSatisfy { $0.x > 0 && $0.x < 0.004 })
        let broken = try route(photos, [[pack[0]], [pack[2]]])
        #expect(broken.allSatisfy { !$0.ride && $0.points.count == 2 })
    }

    @Test func clippedSameStreetAndSharedJunction() throws {
        let bend = SIMD2(0.001, 0.0004)
        let pack = [street(0, 1, [[0, 0], bend, [0.002, 0]]), street(1, 2, [[0.002, 0], [0.003, 0]])]
        let legs = try route([shot(0, 200), shot(300, 30), shot(700, 310)], [pack])
        #expect(legs[0].points.contains(bend))
        #expect(legs[1].points.contains(bend))
        #expect(!legs[0].points.contains([0, 0]))
    }

    @Test func rideUsesDepartureAndArrivalInsteadOfTimeAtStops() throws {
        let photos = [shot(0, 0), shot(3600, 5), shot(3900, 1900), shot(7200, 1920), shot(9900, 6100)]
        let legs = try route(photos, [])
        #expect(legs.map(\.ride) == [false, true, false, true])
        for i in legs.indices {
            #expect(legs[i].points.first?.x == photos[i].longitude)
            #expect(legs[i].points.last?.x == photos[i + 1].longitude)
        }
    }

    @Test func aLongWalkNoStreetExplainsIsDashedWhereThereAreStreets() throws {
        let photos = [shot(0, 0), shot(600, 600)]
        // Streets at both ends, and no way between them.
        let apart = [street(0, 1, [[-0.0005, 0], [0.0005, 0]]), street(2, 3, [[0.0049, 0], [0.0059, 0]])]
        #expect(try route(photos, [apart]).map(\.ride) == [true])
        #expect(try route(photos, []).map(\.ride) == [false], "With no map, it's anyone's guess")
    }

    /// Two ways from one end to the other: straight on through side streets, or a block over along a main one.
    @Test func aRideTakesTheMainStreets() throws {
        func road(_ a: Int, _ b: Int, _ name: String, _ from: SIMD2<Double>, _ to: SIMD2<Double>) -> StreetSegment {
            StreetSegment(a: a, b: b, name: name, district: "", meters: simd_distance(from, to) * 111_195, points: [from, to])
        }
        func at(_ x: Double, _ y: Double) -> SIMD2<Double> { SIMD2(x, y) / 111_195 }
        var pack: [StreetSegment] = []
        for i in 0..<12 {
            let x = Double(i) * 400
            pack.append(road(i, i + 1, "Side \(i)", at(x, 0), at(x + 400, 0)))
            pack.append(road(100 + i, 101 + i, "Main Street", at(x, 200), at(x + 400, 200)))
        }
        // Main Street goes on past both ends, which is how it's known to be one.
        pack.append(road(112, 113, "Main Street", at(4800, 200), at(9600, 200)))
        for i in 0...12 { pack.append(road(i, 100 + i, "Cross \(i)", at(Double(i) * 400, 0), at(Double(i) * 400, 200))) }
        let photos = [shot(0, 0), shot(900, 4800)]
        let ride = try #require(try route(photos, [pack]).first)
        #expect(ride.ride && ride.points.count > 10)
        #expect(ride.points.first == SIMD2(photos[0].longitude, photos[0].latitude) && ride.points.last == SIMD2(photos[1].longitude, photos[1].latitude))
        #expect(ride.points.count { abs($0.y * 111_195 - 200) < 1 } >= 10)
        // It's still one dashed line, from end to end.
        let shape = RouteShape([ride])
        #expect(shape.ridden.allSatisfy { $0 })
        // With no way across, as over water, it's a plain line for the curve.
        let gap = pack.filter { !($0.points[0].x * 111_195 > 1500 && $0.points[0].x * 111_195 < 2500) }
        let across = try #require(try route(photos, [gap]).first)
        #expect(across.ride && across.points.count == 2)
        // Going far around isn't likelier than a boat.
        let around = gap + [road(0, 900, "Loop", at(0, 0), at(0, 9000)), road(900, 901, "Loop", at(0, 9000), at(4800, 9000)), road(901, 12, "Loop", at(4800, 9000), at(4800, 0))]
        #expect(try route(photos, [around]).first?.points.count == 2)
    }

    @Test func arrivalsKeepTheDay() throws {
        let full = walk(count: 61, step: 120)
        var seed: UInt64 = 42
        var arrivals = full
        for i in arrivals.indices.reversed() {
            seed = seed &* 6364136223846793005 &+ 1
            arrivals.swapAt(i, Int(seed % UInt64(i + 1)))
        }
        let final = try #require(Adventures.find(in: full).first)
        #expect(try Adventures.find(in: Array(arrivals.prefix(4))).isEmpty)
        for count in [20, 30, 40, 50, 61] {
            let batch = Array(arrivals.prefix(count))
            let current = try #require(Adventures.find(in: batch).first)
            #expect(current.id == final.id)
            #expect(current.photos == batch.sorted { $0.date < $1.date })
        }
    }
}
