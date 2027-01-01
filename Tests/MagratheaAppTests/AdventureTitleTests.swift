import Foundation
import MagratheaKit
import Testing
@testable import MagratheaAppLogic

private func stop(_ name: String, town: String = "Testville", minutes: Int = 60, lon: Double = -120) -> AdventureStop {
    AdventureStop(name: name, town: town, minutes: minutes, latitude: 38, longitude: lon)
}

private let park = stop("Alder Park"), harbor = stop("Old Harbor", minutes: 30, lon: -119.95)

struct AdventureTitleTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "AdventureTitleTests.\(UUID())")

    @Test func theTitleGoesFromTheStartToTheFarthestPlace() {
        let near = stop("Mill Street", lon: -119.99)
        #expect(AdventureTitles.title([park, harbor, near]) == "Alder Park to Old Harbor")
        #expect(AdventureTitles.title([park]) == "Alder Park")
        #expect(AdventureTitles.title([]) == nil)
        // Not from a city to somewhere in it, or back.
        #expect(AdventureTitles.title([stop("Testville"), harbor]) == "Old Harbor")
        #expect(AdventureTitles.title([park, stop("Testville", lon: -119.95)]) == "Alder Park")
        #expect(AdventureTitles.title([stop("Next Town", town: "Next Town", lon: -119.95), stop("Testville")]) == "Next Town to Testville")
        #expect(AdventureTitles.title([stop("The Very Long Botanical Garden"), harbor]) == "The Very Long Botanical Garden")
    }

    @Test func namesComeFromTheCityMapAndItsLandmarks() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "town.streets")
        try pack([street(1, from: -120, to: -119.999, district: "Orchard"),
                  street(2, from: -119.97, to: -119.969, district: "Sunset/Parkside"),
                  street(3, from: -119.94, to: -119.939, district: "Ward 3"),
                  street(4, from: -119.91, to: -119.909, district: "Next Town", outside: true)]).write(to: url)
        let map = try AreaMap(data: Data(contentsOf: url))
        #expect(map.area(latitude: 38, longitude: -120)?.name == "Orchard")
        #expect(map.area(latitude: 38, longitude: -119.97)?.name == "Sunset")
        #expect(map.area(latitude: 38, longitude: -119.94) == nil)
        #expect(map.area(latitude: 38, longitude: -119.91)?.outside == true)

        let town = try city(title: "Testville", file: url)
        let sights = AdventureTitles.sights(spots: [town.id: [[38, -119.97, 3000]]], names: [town.id: ["Clock Tower"]])
        #expect(sights.first?.meters == 220, "A building is only where you are when you're next to it")
        #expect(AdventureTitles.sights(spots: [town.id: [[38, -119.97, 3000]]], names: [town.id: ["Alder Park"]]).first?.meters == 450)
        // Out along the street, stopping long enough in each place.
        let photos = [-120.0, -119.97, -119.91].enumerated().flatMap { place, longitude in
            (0..<4).map { shot in
                photo("\(place)-\(shot)", 38, longitude + Double(shot) * 0.0012, at: date().addingTimeInterval(Double(place * 2400 + shot * 500)))
            }
        }
        let day = try #require(try Adventures.find(in: photos).first)
        let names = AdventureTitles(cities: [town], sights: sights).stops(for: day).map(\.name)
        #expect(names == ["Orchard", "Clock Tower", "Next Town"])
    }

    @Test func aNameThatsBeenUsedGivesWayToAnother() {
        #expect(AdventureTitles.choose([["Statue", "Palm Drive"], ["Statue", "Palm Drive", "Testville"], ["Statue"], []])
                == ["Statue", "Palm Drive", "Statue", nil])
        // The earliest day keeps the best one, whatever comes later.
        #expect(AdventureTitles.choose([["Statue", "Palm Drive"]]) == ["Statue"])
    }

    @Test func offlineNamesSayWhereADayWentWhenNothingElseCan() {
        // Made-up places, named for what each photo is called. "Shire" is what's between the towns.
        func titles(_ places: [String]) -> [String] {
            let photos = places.enumerated().map { photo("\($1) \($0)", 38, -120 + Double($0) * 0.01) }
            return AdventureTitles.offline(photos, passing: []) {
                let text = String($0.id.prefix { $0 != " " })
                return PlaceNames.Name(text: text, kind: text == "Shire" ? .province : .town)
            }
        }
        #expect(titles(["Alder", "Alder", "Birch"]) == ["Alder to Birch", "Alder", "Birch"])
        #expect(titles(["Alder", "Alder", "Shire"]) == ["Alder", "Shire"])
        #expect(titles(["Alder", "Shire", "Shire"]) == ["Shire", "Alder"])
    }

    @Test func offlineNamesNeverChangeAnotherDaysTitle() {
        let titled = [["Alder"], [], ["Alder", "Harbor"], []]
        let offline = [[], ["Alder", "Shire"], [], ["Alder", "Shire"]]
        #expect(AdventureTitles.choose(titled) == ["Alder", nil, "Harbor", nil])
        // A taken name gives way, and the days with names of their own keep them.
        #expect(AdventureTitles.choose(titled, last: offline) == ["Alder", "Shire", "Harbor", "Alder"])
    }

    @Test func aDayFarFromEveryMapStillHasATitle() throws {
        let day = try #require(try Adventures.find(in: outing()).first)
        let titles = AdventureTitles(cities: [], sights: [])
        let expected = try #require(AdventureTitles.offline(day.stops, passing: []).first)
        #expect(titles.titles(for: [day]) == [expected])
        // Not while there may still be a street to name it for.
        #expect(titles.titles(for: [day], streets: false) == [nil])
    }

    @Test func otherWaysToPutItAreAllTrue() {
        let near = stop("Mill Street", minutes: 90, lon: -119.99)
        #expect(AdventureTitles.titles([park, harbor, near]) == ["Alder Park to Old Harbor", "Alder Park to Mill Street", "Alder Park", "Mill Street", "Old Harbor"]
                || AdventureTitles.titles([park, harbor, near]).first == "Alder Park to Old Harbor")
        #expect(!AdventureTitles.titles([park, harbor, near]).contains("Testville"))
    }

    @Test func streetsHaveNamesPeopleSay() {
        let all: Set = ["North Palm Drive", "South Palm Drive", "West Point Road", "Route 9 Freeway"]
        #expect(AdventureStreets.plain("North Palm Drive", among: all) == "Palm Drive")
        #expect(AdventureStreets.plain("West Point Road", among: all) == "West Point Road")
        #expect(AdventureStreets.plain("Mill Street South Sidewalk", among: all) == "Mill Street")
        for vague in ["San Salvador", "Route 9 Freeway", "Garage Entrance Road"] { #expect(AdventureStreets.plain(vague, among: all) == nil, "\(vague)") }
    }
}
