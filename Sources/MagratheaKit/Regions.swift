import Foundation

/// Sorts places into a few sections with names people use, depending on what there is to sort.
/// Someone in California gets a section for it. Someone who went there once finds it in the West.
public enum Regions {
    public struct Section<Item> {
        public let name: String
        public let items: [Item]

        public init(name: String, items: [Item]) {
            self.name = name
            self.items = items
        }
    }

    /// More than this many in a section and it's split up, if that leaves sections of at least a few.
    private static let most = 7, least = 3

    /// `place` is a US state or a country. Goes from the broadest part of the world to the narrowest.
    public static func path(to place: String) -> [String] {
        if let region = states[place] { return ["United States", region, place] }
        for (path, countries) in world where countries.contains(place) { return path.last == place ? path : path + [place] }
        return [place]
    }

    /// Keeps items in order, and sections in the order of their first items. Nothing is split if there's little to sort.
    public static func sections<Item>(_ items: [Item], path: (Item) -> [String]) -> [Section<Item>] {
        guard items.count > 6 else { return items.isEmpty ? [] : [Section(name: "Cities", items: items)] }
        let all = items.enumerated().map { Entry(order: $0, path: path($1)) }
        var sections: [[Entry]] = [], names: [String] = [], strays: [Entry] = []
        for (_, group) in Dictionary(grouping: all, by: { $0.path.first ?? "" }) {
            if group.count == 1 { strays += group; continue }
            for part in divide(group.sorted { $0.order < $1.order }, depth: 1) {
                sections.append(part.entries)
                names.append(part.name)
            }
        }
        if !strays.isEmpty {
            strays.sort { $0.order < $1.order }
            sections.append(strays)
            names.append(strays.count == 1 ? name(for: strays) : "Elsewhere")
        }
        return sections.indices.sorted { sections[$0][0].order < sections[$1][0].order }
            .map { i in Section(name: names[i], items: sections[i].map { items[$0.order] }) }
    }

    /// Puts sections that are mostly in view first, then ones partly in view. Otherwise keeps the order.
    public static func arrange<Item>(_ sections: [Section<Item>], inView: (Item) -> Bool) -> [Section<Item>] {
        let ranks = sections.map { section in
            let seen = section.items.count(where: inView)
            return seen * 2 >= section.items.count ? 0 : seen > 0 ? 1 : 2
        }
        return sections.indices.sorted { (ranks[$0], $0) < (ranks[$1], $1) }.map { sections[$0] }
    }

    private struct Entry {
        let order: Int
        let path: [String]
    }

    /// Entries that share the first `depth` steps.
    private static func divide(_ entries: [Entry], depth: Int) -> [(name: String, entries: [Entry])] {
        guard entries.count > most, entries.contains(where: { $0.path.count > depth }) else { return [(name(for: entries), entries)] }
        let groups = Dictionary(grouping: entries) { $0.path.count > depth ? $0.path[depth] : "" }
        if groups.count == 1 { return divide(entries, depth: depth + 1) }
        var result: [(name: String, entries: [Entry])] = [], rest: [Entry] = []
        for (key, group) in groups {
            if group.count >= least, !key.isEmpty { result += divide(group, depth: depth + 1) } else { rest += group }
        }
        guard !result.isEmpty else { return [(name(for: entries), entries)] }
        if !rest.isEmpty {
            rest.sort { $0.order < $1.order }
            // With the busiest part gone, what's left still goes by the name of the whole, like "West" without California.
            let whole = entries[0].path[depth - 1]
            result.append((whole == "United States" ? name(for: rest) : whole, rest))
        }
        return result
    }

    /// The narrowest name that fits everything: Japan rather than East Asia, if that's all there is.
    private static func name(for entries: [Entry]) -> String {
        var shared = entries[0].path
        for entry in entries.dropFirst() { shared = Array(zip(shared, entry.path).prefix { $0 == $1 }.map(\.0)) }
        if shared.first == "United States" {
            // A state is too narrow for one or two cities.
            if entries.count < least { shared = Array(shared.prefix(2)) }
            if shared.count == 1 {
                let parts = Set(entries.compactMap { $0.path.count > 1 ? $0.path[1] : nil })
                if !parts.contains("West") { return parts.contains("Midwest") ? "Midwest & East" : "East" }
            }
        }
        return shared.last ?? "Elsewhere"
    }

    private static let states: [String: String] = {
        let regions = [
            "West": "Alaska,Arizona,California,Colorado,Hawaii,Idaho,Montana,Nevada,New Mexico,Oregon,Utah,Washington,Wyoming",
            "Midwest": "Illinois,Indiana,Iowa,Kansas,Michigan,Minnesota,Missouri,Nebraska,North Dakota,Ohio,South Dakota,Wisconsin",
            "South": "Alabama,Arkansas,Florida,Georgia,Kentucky,Louisiana,Mississippi,North Carolina,Oklahoma,South Carolina,Tennessee,Texas,Virginia,West Virginia",
            "Northeast": "Connecticut,Delaware,District of Columbia,Maine,Maryland,Massachusetts,New Hampshire,New Jersey,New York,Pennsylvania,Rhode Island,Vermont"
        ]
        return Dictionary(uniqueKeysWithValues: regions.flatMap { region, names in names.split(separator: ",").map { (String($0), region) } })
    }()

    private static let world: [([String], Set<String>)] = [
        (["Canada"], ["Canada"]),
        (["Latin America", "Mexico"], ["Mexico"]),
        (["Latin America", "Caribbean"], ["Aruba", "Bahamas", "Barbados", "Cayman Islands", "Cuba", "Curaçao", "Dominican Republic", "Jamaica", "Puerto Rico", "U.S. Virgin Islands"]),
        (["Latin America", "Central America"], ["Belize", "Costa Rica", "El Salvador", "Guatemala", "Honduras", "Nicaragua", "Panama"]),
        (["Latin America", "South America"], ["Argentina", "Bolivia", "Brazil", "Chile", "Colombia", "Ecuador", "Paraguay", "Peru", "Uruguay", "Venezuela"]),
        (["Europe", "United Kingdom"], ["England", "Northern Ireland", "Scotland", "Wales"]),
        (["Europe"], ["Austria", "Belgium", "Bulgaria", "Croatia", "Czech Republic", "Denmark", "Estonia", "Finland", "France", "Germany", "Greece", "Hungary", "Iceland", "Ireland", "Italy", "Latvia", "Lithuania", "Luxembourg", "Malta", "Monaco", "Netherlands", "Norway", "Poland", "Portugal", "Romania", "Serbia", "Slovakia", "Slovenia", "Spain", "Sweden", "Switzerland", "Ukraine"]),
        (["Middle East & Africa", "Middle East"], ["Israel", "Jordan", "Lebanon", "Oman", "Qatar", "Saudi Arabia", "Turkey", "United Arab Emirates"]),
        (["Middle East & Africa", "Africa"], ["Egypt", "Ghana", "Kenya", "Morocco", "Namibia", "Nigeria", "Rwanda", "Senegal", "South Africa", "Tanzania", "Tunisia"]),
        (["Asia", "East Asia"], ["China", "Hong Kong", "Japan", "Macau", "Mongolia", "South Korea", "Taiwan"]),
        (["Asia", "Southeast Asia"], ["Cambodia", "Indonesia", "Laos", "Malaysia", "Myanmar", "Philippines", "Singapore", "Thailand", "Vietnam"]),
        (["Asia", "South Asia"], ["Bangladesh", "India", "Maldives", "Nepal", "Pakistan", "Sri Lanka"]),
        (["Australia & New Zealand"], ["Australia", "New Zealand"])
    ]
}
