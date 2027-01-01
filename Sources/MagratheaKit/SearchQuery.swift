import Foundation

/// A stretch of days as the calendar on the wall has them, wherever that was.
public struct Period: Equatable, Sendable {
    public struct Day: Equatable, Sendable {
        public let year, month, day: Int
        public init(_ year: Int, _ month: Int, _ day: Int) { (self.year, self.month, self.day) = (year, month, day) }
    }
    /// The way you'd say it, as in "October 2016" or "Summer 2016".
    public let title: String
    public let first: Day
    /// The day after the last one.
    public let end: Day

    public func interval(in calendar: Calendar) -> DateInterval {
        func date(_ day: Day) -> Date { calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day))! }
        return DateInterval(start: date(first), end: date(end))
    }
}

/// What was typed, when it asks for a time or a trip. All of it is worked out here, so dates are never sent anywhere.
public struct SearchQuery: Equatable, Sendable {
    public let period: Period?
    public let isTrip: Bool
    /// Whatever else was typed, as in "tokyo" for "tokyo 2016". Empty if that was all.
    public let place: String

    /// Nil if it's an ordinary search for a place. `isPlace` says whether some words name somewhere you've been,
    /// which settles things like "2016 Tokyo". A month or season alone is taken for a place, as it can be one.
    public static func parse(_ text: String, now: Date, calendar: Calendar, isPlace: (String) -> Bool = { _ in false }) -> SearchQuery? {
        var words = text.lowercased().replacingOccurrences(of: ",", with: " ").split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = words.first, ["photos", "pictures", "from", "in", "my"].contains(first) { words.removeFirst() }
        var isTrip = false
        if let i = words.firstIndex(where: { $0 == "trip" || $0 == "trips" }) {
            isTrip = true
            words.remove(at: i)
        }
        func trimmed(_ words: ArraySlice<String>) -> String {
            var words = words
            while let first = words.first, ["to", "in", "from", "my", "the"].contains(first) { words.removeFirst() }
            while let last = words.last, ["to", "in", "from"].contains(last) { words.removeLast() }
            return words.joined(separator: " ")
        }
        let today = calendar.dateComponents([.year, .month, .day, .weekday], from: now)
        func period(_ words: ArraySlice<String>) -> Period? {
            Self.period(Array(words), today: today, now: now, calendar: calendar)
        }
        if let all = period(words[...]) { return SearchQuery(period: all, isTrip: isTrip, place: "") }
        // Half-typed, as in "oct 201": not a date yet, and not a place either.
        if words.count == 2, month(words[0]) != nil || seasons[words[0]] != nil, words[1].allSatisfy(\.isNumber) {
            return SearchQuery(period: nil, isTrip: isTrip, place: "")
        }
        // A date at either end. The place it leaves is best if it's one you know, and otherwise the longer date is meant.
        var fallback: SearchQuery?
        for count in stride(from: words.count - 1, to: 0, by: -1) {
            for leading in [false, true] {
                guard let found = period(leading ? words.prefix(count) : words.suffix(count)) else { continue }
                let place = trimmed(leading ? words.dropFirst(count) : words.dropLast(count))
                if place.isEmpty { return SearchQuery(period: found, isTrip: isTrip, place: "") }
                let query = SearchQuery(period: found, isTrip: isTrip, place: place)
                if isPlace(place) { return query }
                // What's left of "February 30 2016" isn't a place.
                if place.split(separator: " ").allSatisfy({ month(String($0)) != nil || Int($0) != nil }) { continue }
                // "2000 Market Street" is an address.
                if fallback == nil, !leading { fallback = query }
            }
        }
        if let fallback { return fallback }
        guard isTrip else { return nil }
        let place = trimmed(words[...])
        return place.isEmpty || isPlace(place) ? SearchQuery(period: nil, isTrip: true, place: place) : nil
    }

    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                                 "october", "november", "december"]
    private static let seasons = ["spring": 3, "summer": 6, "fall": 9, "autumn": 9, "winter": 12]

    private static func month(_ word: String) -> Int? {
        var word = word.hasSuffix(".") ? String(word.dropLast()) : word
        if word == "sept" { word = "sep" }
        return months.firstIndex { $0 == word || (word.count == 3 && $0.hasPrefix(word)) }.map { $0 + 1 }
    }

    private static func period(_ words: [String], today: DateComponents, now: Date, calendar: Calendar) -> Period? {
        let thisYear = today.year!, thisMonth = today.month!
        func year(_ word: String) -> Int? {
            guard word.count == 4, let year = Int(word), (1990...thisYear).contains(year) else { return nil }
            return year
        }
        func number(_ word: String) -> Int? {
            let digits = word.replacing(#/(st|nd|rd|th)$/#, with: "")
            guard digits.count <= 2, let day = Int(digits), (1...31).contains(day) else { return nil }
            return day
        }
        func day(_ date: Date) -> Period.Day {
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            return .init(c.year!, c.month!, c.day!)
        }
        func after(_ date: Date, _ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: date)! }
        func oneMonth(_ month: Int, _ year: Int) -> Period {
            Period(title: "\(months[month - 1].capitalized) \(year)", first: .init(year, month, 1),
                   end: month == 12 ? .init(year + 1, 1, 1) : .init(year, month + 1, 1))
        }
        func season(_ name: String, _ year: Int) -> Period {
            let start = seasons[name]!
            let title = start == 12 ? "Winter \(year)–\(String(format: "%02d", (year + 1) % 100))" : "\(name.capitalized) \(year)"
            return Period(title: title, first: .init(year, start, 1), end: start == 12 ? .init(year + 1, 3, 1) : .init(year, start + 3, 1))
        }
        func oneDay(_ day: Int, _ month: Int, _ year: Int) -> Period? {
            guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  calendar.component(.month, from: date) == month else { return nil }
            let next = calendar.dateComponents([.year, .month, .day], from: after(date, 1))
            return Period(title: "\(months[month - 1].capitalized) \(day), \(year)", first: .init(year, month, day),
                          end: .init(next.year!, next.month!, next.day!))
        }
        func wholeYear(_ year: Int) -> Period { Period(title: String(year), first: .init(year, 1, 1), end: .init(year + 1, 1, 1)) }
        let start = calendar.startOfDay(for: now)

        switch words.count {
        case 1:
            if let year = year(words[0]) { return wholeYear(year) }
            if words[0] == "today" { return Period(title: "Today", first: day(start), end: day(after(start, 1))) }
            if words[0] == "yesterday" { return Period(title: "Yesterday", first: day(after(start, -1)), end: day(start)) }
        case 2:
            let (a, b) = (words[0], words[1])
            if let month = month(a), let year = year(b) { return oneMonth(month, year) }
            if let year = year(a), let month = month(b) { return oneMonth(month, year) }
            if seasons[a] != nil, let year = year(b) { return season(a, year) }
            if let year = year(a), seasons[b] != nil { return season(b, year) }
            // The latest one that's begun.
            if let month = month(a), let number = number(b) {
                return oneDay(number, month, (month, number) <= (thisMonth, today.day!) ? thisYear : thisYear - 1)
            }
            guard a == "last" || a == "this" else { return nil }
            let last = a == "last"
            if b == "year" { return wholeYear(last ? thisYear - 1 : thisYear) }
            if b == "month" {
                return !last ? oneMonth(thisMonth, thisYear) : thisMonth == 1 ? oneMonth(12, thisYear - 1) : oneMonth(thisMonth - 1, thisYear)
            }
            if b == "week" {
                guard let week = calendar.dateInterval(of: .weekOfYear, for: now) else { return nil }
                let first = after(week.start, last ? -7 : 0)
                return Period(title: last ? "Last Week" : "This Week", first: day(first), end: day(after(first, 7)))
            }
            if b == "weekend" {
                // Saturday and Sunday: the last one that's over, or the one this week leads to.
                let since = today.weekday! % 7
                let saturday = after(start, last ? -(today.weekday! == 1 ? 8 : since == 0 ? 7 : since) : today.weekday! == 1 ? -1 : 7 - today.weekday!)
                return Period(title: last ? "Last Weekend" : "This Weekend", first: day(saturday), end: day(after(saturday, 2)))
            }
            // "Last December" is the latest one that's over.
            if let month = month(b) { return oneMonth(month, !last || month < thisMonth ? thisYear : thisYear - 1) }
            if let first = seasons[b] {
                let ending = first == 12 ? 2 : first + 2
                if !last { return season(b, first == 12 && thisMonth <= 2 ? thisYear - 1 : thisYear) }
                let endYear = ending < thisMonth ? thisYear : thisYear - 1
                return season(b, first == 12 ? endYear - 1 : endYear)
            }
        case 3:
            guard let year = year(words[2]) else { return nil }
            if let month = month(words[0]), let number = number(words[1]) { return oneDay(number, month, year) }
            if let number = number(words[0]), let month = month(words[1]) { return oneDay(number, month, year) }
        default:
            break
        }
        return nil
    }
}
