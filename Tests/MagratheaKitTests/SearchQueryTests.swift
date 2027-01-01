import Foundation
import Testing
@testable import MagratheaKit

struct SearchQueryTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        calendar.firstWeekday = 1
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    /// Sunday, December 27, 2026.
    private func parse(_ text: String, now: Date? = nil, known: Set<String> = []) -> SearchQuery? {
        SearchQuery.parse(text, now: now ?? date(2026, 12, 27), calendar: calendar) { known.contains($0) }
    }

    private func period(_ text: String, now: Date? = nil) -> [Int] {
        guard let p = parse(text, now: now)?.period else { return [] }
        return [p.first.year, p.first.month, p.first.day, p.end.year, p.end.month, p.end.day]
    }

    @Test func monthsSeasonsYearsAndDays() {
        #expect(period("October 2016") == [2016, 10, 1, 2016, 11, 1])
        #expect(period("oct 2016") == [2016, 10, 1, 2016, 11, 1])
        #expect(period("Sept. 2016") == [2016, 9, 1, 2016, 10, 1])
        #expect(period("December 2016") == [2016, 12, 1, 2017, 1, 1])
        #expect(period("summer 2016") == [2016, 6, 1, 2016, 9, 1])
        #expect(period("2016 autumn") == [2016, 9, 1, 2016, 12, 1])
        #expect(period("winter 2016") == [2016, 12, 1, 2017, 3, 1])
        #expect(parse("winter 2016")?.period?.title == "Winter 2016–17")
        #expect(period("2014") == [2014, 1, 1, 2015, 1, 1])
        #expect(period("photos from 2014") == [2014, 1, 1, 2015, 1, 1])
        #expect(period("October 31, 2016") == [2016, 10, 31, 2016, 11, 1])
        #expect(period("3rd March 2016") == [2016, 3, 3, 2016, 3, 4])
        #expect(period("February 30 2016") == [])
        #expect(period("July 4") == [2026, 7, 4, 2026, 7, 5])
        #expect(period("December 31") == [2025, 12, 31, 2026, 1, 1])
    }

    @Test func lastAndThis() {
        #expect(period("last December") == [2025, 12, 1, 2026, 1, 1])
        #expect(period("this December") == [2026, 12, 1, 2027, 1, 1])
        #expect(period("last May") == [2026, 5, 1, 2026, 6, 1])
        #expect(period("last summer") == [2026, 6, 1, 2026, 9, 1])
        #expect(period("last winter") == [2025, 12, 1, 2026, 3, 1])
        #expect(period("this winter", now: date(2027, 1, 5)) == [2026, 12, 1, 2027, 3, 1])
        #expect(period("last month", now: date(2027, 1, 5)) == [2026, 12, 1, 2027, 1, 1])
        #expect(period("last year") == [2025, 1, 1, 2026, 1, 1])
        #expect(period("last week") == [2026, 12, 20, 2026, 12, 27])
        // It's Sunday, so this weekend isn't over.
        #expect(period("last weekend") == [2026, 12, 19, 2026, 12, 21])
        #expect(period("this weekend") == [2026, 12, 26, 2026, 12, 28])
        #expect(period("last weekend", now: date(2026, 12, 26)) == [2026, 12, 19, 2026, 12, 21])
        #expect(period("yesterday", now: date(2027, 1, 1)) == [2026, 12, 31, 2027, 1, 1])
    }

    @Test func placeNamesAreNotDates() {
        for text in ["May", "March", "August", "Spring", "Fall River", "Cape May", "Summer Street", "101", "21st Street",
                     "2000 Market Street", "1984", "2080", "Last Chance", "Trip Hazard Cafe", "Tripoli"] {
            #expect(parse(text) == nil, "\(text) is somewhere")
        }
    }

    @Test func halfTypedDatesStayOnTheMac() {
        #expect(parse("oct 201") == SearchQuery(period: nil, isTrip: false, place: ""))
    }

    @Test func placesAndTripsWithDates() {
        let known: Set = ["tokyo", "japan", "cape may"]
        func check(_ text: String, _ place: String, _ title: String?, trip: Bool = false) {
            let query = parse(text, known: known)
            #expect(query?.place == place, "\(text)")
            #expect(query?.period?.title == title, "\(text)")
            #expect(query?.isTrip == trip, "\(text)")
        }
        check("Tokyo 2016", "tokyo", "2016")
        check("2016 Tokyo", "tokyo", "2016")
        check("tokyo in May 2016", "tokyo", "May 2016")
        check("Cape May 2016", "cape may", "2016")
        check("Yosemite summer 2016", "yosemite", "Summer 2016")
        check("Tokyo trip", "tokyo", nil, trip: true)
        check("trip to Japan 2016", "japan", "2016", trip: true)
        check("trips", "", nil, trip: true)
        check("2016 trips", "", "2016", trip: true)
    }

    @Test func intervalsFollowTheClockThroughDaylightSaving() {
        let march = parse("March 2026")!.period!.interval(in: calendar)
        #expect(march.duration == 31 * 86_400 - 3_600)
        #expect(calendar.component(.hour, from: march.end) == 0)
    }
}
