import Testing
import MagratheaKit

private typealias Place = (title: String, place: String)

private func sort(_ places: [Place]) -> [(String, [String])] {
    Regions.sections(places) { Regions.path(to: $0.place) }.map { ($0.name, $0.items.map(\.title)) }
}

@Test func followsWhereYouHaveBeen() {
    let sections = sort([
        ("San Francisco", "California"), ("Bay Area", "California"), ("Los Angeles", "California"), ("Puerto Vallarta", "Mexico"),
        ("Cabo San Lucas", "Mexico"), ("Palm Springs", "California"), ("Sacramento", "California"), ("Mexico City", "Mexico"),
        ("Las Vegas", "Nevada"), ("Denver", "Colorado"), ("Portland", "Oregon"), ("Chicago", "Illinois"), ("Kyoto", "Japan"),
        ("Tokyo", "Japan"), ("Boston", "Massachusetts"), ("New York City", "New York"), ("Miami", "Florida"), ("San Juan", "Puerto Rico"),
        ("Paris", "France"), ("Berlin", "Germany"), ("Amsterdam", "Netherlands")
    ])
    #expect(sections.map(\.0) == ["California", "Latin America", "West", "Midwest & East", "Japan", "Europe"])
    #expect(sections[0].1 == ["San Francisco", "Bay Area", "Los Angeles", "Palm Springs", "Sacramento"])
    #expect(sections[2].1 == ["Las Vegas", "Denver", "Portland"])
    #expect(sections[3].1 == ["Chicago", "Boston", "New York City", "Miami"])
}

@Test func keepsAStateTogether() {
    #expect(sort((0..<12).map { ("Town \($0)", "California") }).map(\.0) == ["California"])
}

@Test func putsWhatYouSeeFirst() {
    let sections = Regions.sections((0..<4).flatMap { [("California", $0), ("France", $0), ("Japan", $0)] }) { Regions.path(to: $0.0) }
    #expect(sections.map(\.name) == ["California", "France", "Japan"])
    #expect(Regions.arrange(sections) { $0.0 == "Japan" }.map(\.name) == ["Japan", "California", "France"])
    #expect(Regions.arrange(sections) { $0.0 == "France" || ($0.0 == "California" && $0.1 == 0) }.map(\.name) == ["France", "California", "Japan"])
    #expect(Regions.arrange(sections) { _ in true }.map(\.name) == sections.map(\.name))
    #expect(Regions.arrange(sections) { _ in false }.map(\.name) == sections.map(\.name))
}

@Test func leavesShortListsAlone() {
    let few: [Place] = [("Boston", "Massachusetts"), ("Paris", "France"), ("Tokyo", "Japan")]
    #expect(sort(few).map(\.0) == ["Cities"])
    #expect(sort([]).isEmpty)
}

@Test func gathersStrays() {
    let home = (0..<6).map { ("Home \($0)", "Ohio") }
    #expect(sort(home + [("Sydney", "Australia")]).map(\.0) == ["Ohio", "Australia"])
    #expect(sort(home + [("Sydney", "Australia"), ("Toronto", "Canada")]).map(\.0) == ["Ohio", "Elsewhere"])
    // Somewhere new still has a place to go.
    #expect(sort(home + [("Atlantis", "Atlantis")]).map(\.0) == ["Ohio", "Atlantis"])
}

@Test func losesNothing() {
    let places = ["California", "Texas", "Ohio", "New York", "Mexico", "Peru", "Bahamas", "England", "Scotland", "Italy", "Israel", "Morocco", "India", "Vietnam", "Japan", "Australia"]
    let items: [Place] = (0..<300).map { ("\($0)", places[($0 * $0 + $0 / 7) % places.count]) }
    let sections = sort(items)
    #expect(sections.flatMap(\.1).sorted() == items.map(\.title).sorted())
    #expect(Set(sections.map(\.0)).count == sections.count)
}
