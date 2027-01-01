import Foundation
import MagratheaKit
import MapKit
import Testing
@testable import MagratheaAppLogic

@MainActor
struct CoverTests {
    private func photos(in city: City) -> [Photo] {
        let center = city.region.center
        return ["a", "b", "c"].enumerated().map {
            photo($1, center.latitude, center.longitude, at: date(2024, 1, $0 + 1))
        }
    }

    @Test func aCityHasItsLikeliestPhotoUntilTheOthersAreLookedAt() async throws {
        let fixture = try AtlasFixture()
        let covers = Covers(defaults: fixture.defaults)
        let home = try city("Home"), taken = photos(in: home)
        await covers.find(for: [home], best: taken) { candidate in
            #expect(covers.photos["Home"] == "a", "There before the first one's been looked at")
            return candidate.id == "b" ? 2 : 1
        }
        #expect(covers.photos["Home"] == "b" && Covers(defaults: fixture.defaults).photos["Home"] == "b")
    }

    @Test func aCityIsLookedAtAgainOnceItsPhotosAreHere() async throws {
        let fixture = try AtlasFixture()
        let covers = Covers(defaults: fixture.defaults)
        let home = try city("Home"), taken = photos(in: home)
        await covers.find(for: [home], best: taken) { _ in nil }
        #expect(covers.photos["Home"] == "a" && Covers(defaults: fixture.defaults).photos.isEmpty, "Still in iCloud")
        await covers.find(for: [home], best: taken) { $0.id == "c" ? 2 : 1 }
        #expect(covers.photos["Home"] == "c" && Covers(defaults: fixture.defaults).photos["Home"] == "c")
    }

    @Test func anAbandonedSearchOnlyLeavesAGuess() async throws {
        let fixture = try AtlasFixture()
        let covers = Covers(defaults: fixture.defaults)
        let home = try city("Home")
        let taken = photos(in: home)
        await Task {
            // Cancelled while looking at the last one.
            await covers.find(for: [home], best: taken) { candidate in
                if candidate.id == "c" { withUnsafeCurrentTask { $0?.cancel() } }
                return 1
            }
        }.value
        #expect(covers.photos["Home"] == "a" && Covers(defaults: fixture.defaults).photos.isEmpty, "It isn't saved")
        await covers.find(for: [home], best: taken) { $0.id == "b" ? 2 : 1 }
        #expect(covers.photos["Home"] == "b")
    }

    @Test func aBurstIsOneCandidate() throws {
        let home = try city("Home")
        let center = home.region.center
        let burst = (0..<30).map { photo("burst\($0)", center.latitude, center.longitude, at: date() + Double($0)) }
        let other = photo("other", center.latitude, center.longitude, at: date(2024, 2))
        let candidates = try #require(Covers.candidates(for: home, best: burst + [other], near: [], keeping: nil))
        #expect(candidates.map(\.id) == ["burst0", "other"])
        // One that's already chosen stays, even from the middle of a burst.
        #expect(Covers.candidates(for: home, best: burst, near: [], keeping: "burst7") == nil)
    }

    @Test func peopleOnlyStandForACityWithNothingElse() throws {
        let home = try city("Home")
        let taken = photos(in: home)
        func picks(_ people: Set<Photo.ID>, keeping current: Photo.ID? = nil) -> [Photo.ID]? {
            Covers.candidates(for: home, best: taken, near: [], keeping: current) { people.intersection($0) }?.map(\.id)
        }
        #expect(picks([]) == ["a", "b", "c"])
        #expect(picks(["a", "c"]) == ["b"])
        #expect(picks(["a", "b", "c"]) == ["a", "b", "c"])
        // One picked before is looked at again, unless there's nothing better.
        #expect(picks(["a"], keeping: "a") == ["b", "c"])
        #expect(picks(["a"], keeping: "b") == nil)
        #expect(picks(["a", "b", "c"], keeping: "a") == nil)
    }

    @Test func aPlaceFollowsTheTimeRangeButKeepsItsPicture() {
        let old = (0..<3).map { photo("old\($0)", at: date(2020, 5, 1) + Double($0) * 600) }
        let new = (0..<2).map { photo("new\($0)", at: date(2024, 5, 1) + Double($0) * 600) }
        let spot = Vicinity(of: old + new, around: MKMapPoint(old[0].coordinate), radius: 100, history: nil, scores: ["old1": 1])
        #expect(spot.days == 2 && spot.since(nil).photos == spot.photos)
        let recent = spot.since(date(2024, 1, 1))
        #expect(recent.id == spot.id && Set(recent.photos) == Set(new) && recent.years.map(\.year) == [2024] && recent.days == 1)
        #expect(recent.cover?.id == "old1" && recent.album?.first?.id == "old1", "Its picture still opens")
        let none = spot.since(date(2025, 1, 1))
        #expect(none.photos.isEmpty && none.years.isEmpty && none.days == 0 && none.lastVisit == nil && none.cover?.id == "old1")
    }

    @Test func iconsForReplacedPhotosAreDropped() async {
        await CityIcon.load(["old", "kept"]) { _ in PlatformImage() }
        #expect(CityIcon.cached("old") != nil)
        // The new one can't be had. Nothing should stand in for it.
        await CityIcon.load(["new", "kept"]) { _ in nil }
        #expect(CityIcon.cached("old") == nil)
        #expect(CityIcon.cached("new") == nil)
        #expect(CityIcon.cached("kept") != nil)
    }

    @Test func aPlaceStartsWithItsBestAndKeepsEveryPhoto() {
        let burst = (0..<3).map { photo("burst\($0)", at: date() + Double($0)) }
        let good = photo("good", at: date() + 600)
        let spot = Vicinity(of: burst + [good], around: MKMapPoint(good.coordinate), radius: 100, history: nil,
                            scores: ["good": 0.5, "burst1": 0.2])
        #expect(spot.photos.map(\.id) == ["good", "burst1", "burst2", "burst0"])
        #expect(spot.cover?.id == "good")
        #expect(spot.lastVisit == good.date)
    }
}
