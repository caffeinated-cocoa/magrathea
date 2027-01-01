import MapKit
import Testing
@testable import MagratheaAppLogic

struct TripNetworkTests {
    private func point(_ latitude: Double, _ longitude: Double) -> MKMapPoint { MKMapPoint(.init(latitude: latitude, longitude: longitude)) }

    private func trip(_ day: Int, from home: MKMapPoint? = nil, _ places: (String, MKMapPoint)...) -> TripJourney {
        TripJourney(id: DateInterval(start: date(2020) + Double(day) * 86_400, duration: 3 * 86_400), home: home ?? point(38, -122),
                    places: places.map { ($0.0, $0.1) }, title: places.map(\.0).joined(separator: " · "), days: "Jan 1 – 4",
                    dates: "Jan 1 – 4, 2020", year: 2020 + day / 366)
    }

    /// Points per map unit with so many degrees across a window 1,000 points wide.
    private func scale(across degrees: Double) -> Double { 1_000 / (degrees / 360 * MKMapSize.world.width) }

    @Test func everyTripBetweenTwoPlacesIsOneLineAndMoreOfThemMakeItWider() throws {
        let east = point(40, -100), south = point(32, -117)
        let trips = [trip(0, ("East", east)), trip(20, ("East", east)), trip(40, ("East", east)), trip(60, ("South", south)),
                     trip(80, from: east, ("West", point(38, -122)))]
        let network = TripNetwork(trips, scale: scale(across: 60))
        #expect(network.edges.count == 2, "One each way is still the same line")
        let busy = try #require(network.edges[.init(.init(point(38, -122)), .init(east))])
        let quiet = try #require(network.edges.values.first { $0.trips == [trips[3].id] })
        #expect(busy.trips.count == 4 && busy.width > quiet.width && quiet.width == 1.4 && busy.width <= 3)
    }

    @Test func neighborsShareALineUntilYoureCloseAndNothingFlickers() throws {
        let trips = [trip(0, ("City", point(34, -118))), trip(20, ("City", point(34, -118))), trip(40, ("Suburb", point(33.8, -117.6)))]
        let far = TripNetwork(trips, scale: scale(across: 80)), near = TripNetwork(trips, scale: scale(across: 5))
        #expect(far.nodes.count == 2 && far.edges.count == 1)
        #expect(far.hosts[.init(point(33.8, -117.6))] == .init(point(34, -118)))
        #expect(far.nodes[.init(point(34, -118))]?.trips.count == 3)
        #expect(near.nodes.count == 3)

        var zoom = ZoomStep(), changes = 0
        _ = zoom.update(1)
        let edge = exp2(0.5 * 0.55)
        for i in 0..<100 where zoom.update(edge * (i % 2 == 0 ? 1.02 : 0.98)) { changes += 1 }
        #expect(changes == 0, "Going back and forth over a step changes nothing")
        #expect(zoom.update(2) && zoom.scale == 2)
    }

    @Test func aLongLegShowsLikeAnyOtherLineAndShortOnesWaitForTheirTrip() throws {
        let home = point(38, -122), middle = point(46, -104), far = point(30, -90), beyond = point(42, -70)
        let trips = [trip(0, ("Far", far)), trip(20, ("Middle", middle)), trip(40, ("Middle", middle), ("Far", far)),
                     trip(60, ("Far", far), ("Beyond", beyond))]
        let network = TripNetwork(trips, scale: scale(across: 60))
        func line(_ a: MKMapPoint, _ b: MKMapPoint) -> TripNetwork.Edge? { network.edges[.init(.init(a), .init(b))] }
        #expect(line(home, far)?.isMain == true && line(home, far)?.trips == [trips[0].id, trips[3].id])
        #expect(line(home, middle)?.isMain == true)
        #expect(line(middle, far)?.isMain == true, "Though both ends have a line already, it's a long way between them")
        #expect(line(far, beyond)?.isMain == true, "The only way there")
        #expect(network.nodes[.init(middle)]?.trips == [trips[1].id, trips[2].id], "Nobody stopped there on the trip to Far")
        #expect(network.nodes[.init(beyond)] != nil)
    }

    @Test func linesThatRunTogetherShowTheOneYouTakeMostUntilYoureClose() throws {
        let home = point(38, -122), busy = point(22, -105), quiet = point(20, -104)
        let trips = [trip(0, ("Busy", busy)), trip(20, ("Busy", busy)), trip(40, ("Quiet", quiet))]
        func line(_ network: TripNetwork, _ place: MKMapPoint) -> TripNetwork.Edge? { network.edges[.init(.init(home), .init(place))] }
        let far = TripNetwork(trips, scale: scale(across: 90)), near = TripNetwork(trips, scale: scale(across: 12))
        #expect(line(far, busy)?.isMain == true && line(far, quiet)?.isMain == false)
        #expect(far.nodes[.init(quiet)] != nil, "Its dot and name stay")
        #expect(line(near, busy)?.isMain == true && line(near, quiet)?.isMain == true, "Closer in there's room for both")
    }

    @Test func aLineAcrossEverythingFromAnotherHomeWaitsForItsTrip() throws {
        let home = point(38, -122), second = point(42, -71), south = point(8, -124)
        let places = [point(50, -100), point(42, -95), point(34, -90), point(26, -92), point(18, -100)]
        var trips = places.enumerated().map { i, place in trip(i * 20, from: home, ("P\(i)", place)) }
        trips += places.map { _ in trip(200 + trips.count, from: home, ("P0", places[0])) }
        trips += [trip(400, from: second, ("South", south)), trip(420, from: second, ("South", south))]
        let network = TripNetwork(trips, scale: scale(across: 90))
        #expect(network.edges[.init(.init(second), .init(south))]?.isMain == false)
        #expect(network.edges[.init(.init(home), .init(places[0]))]?.isMain == true)
    }

    @Test func nothingShowsThatIsNotJoinedToHome() throws {
        // The line to the first stop runs alongside one taken more, so it can't be put in: the leg on from it goes too.
        let home = point(38, -122), busy = point(25, -80), first = point(28, -87), second = point(19, -68)
        let trips = [trip(0, ("Busy", busy)), trip(20, ("Busy", busy)), trip(40, ("First", first), ("Second", second))]
        let network = TripNetwork(trips, scale: scale(across: 110))
        func line(_ a: MKMapPoint, _ b: MKMapPoint) throws -> TripNetwork.Edge { try #require(network.edges[.init(.init(a), .init(b))]) }
        let shown = network.edges.values.filter(\.isMain)
        var reached: Set<TripNetwork.Spot> = [.init(home)]
        for _ in shown { for edge in shown where reached.contains(edge.from) || reached.contains(edge.to) { reached.formUnion([edge.from, edge.to]) } }
        #expect(shown.allSatisfy { reached.contains($0.from) })
        #expect(try line(home, busy).isMain && !line(home, first).isMain && !line(first, second).isMain)
        #expect(network.nodes[.init(second)] != nil, "Its dot and name stay")
    }

    @Test func whatIsShowingStaysThroughASmallZoomInAndBack() {
        let places = [point(34, -118), point(33.8, -117.3), point(45.5, -122.7), point(21, -105), point(23, -110), point(19, -99),
                      point(26, -80), point(18, -66), point(40.7, -74), point(42, -88), point(40, -105), point(36, -115)]
        let trips = places.enumerated().flatMap { i, place in (0...(i % 3)).map { trip(i * 30 + $0 * 4, ("P\(i)", place)) } }
        func showing(_ network: TripNetwork) -> [String] {
            network.edges.values.filter(\.isMain).map { "\($0.from.x) \($0.to.x) \($0.to.y) \($0.arch)" }.sorted()
        }
        for degrees in [150.0, 120, 90, 60, 45, 30] {
            let first = TripNetwork(trips, scale: scale(across: degrees))
            for factor in [1.3, 0.77] {
                let zoomed = TripNetwork(trips, scale: scale(across: degrees / factor), after: first)
                let back = TripNetwork(trips, scale: scale(across: degrees), after: zoomed)
                for later in [zoomed, back] {
                    #expect(Set(showing(first)).subtracting(showing(later)).isEmpty, "Nothing that was there is gone, or bent anew")
                    #expect(later.nodes.count == first.nodes.count)
                }
            }
        }
    }

    @Test func twoThatSetOffTogetherComeApartCloserIn() {
        let home = point(38, -122), first = point(51.5, 0), second = point(48.9, 2.4)
        let trips = [trip(0, ("First", first)), trip(20, ("First", first)), trip(40, ("Second", second))]
        func asUsual(_ degrees: Double) -> Bool {
            let line = TripNetwork(trips, scale: scale(across: degrees)).edges[.init(.init(home), .init(second))]
            return line?.isMain == true && line?.arch == 0.2
        }
        #expect(!asUsual(120), "Far out they'd lie along each other, so one arches differently or waits")
        #expect(asUsual(20))
    }

    @Test func aJourneyOnItsOwnKeepsPlacesThatWouldOtherwiseShareADot() {
        let far = point(59, 18), port = point(32.08, 34.78), inland = point(31.77, 35.22)
        let journey = TripJourney(id: DateInterval(start: date(2020), duration: 9 * 86_400), home: far,
                                  places: [("Far", far), ("Port", port), ("Inland", inland)], fromHome: false)
        let network = TripNetwork([journey], scale: scale(across: 60))
        #expect(Set(network.nodes.values.compactMap(\.name)) == ["Far", "Port", "Inland"])
        #expect(network.edges.count == 2 && network.edges.values.allSatisfy(\.isMain))
        let several = TripNetwork([trip(0, from: far, ("Port", port)), trip(20, from: far, ("Inland", inland))], scale: scale(across: 60))
        #expect(several.nodes.count == 2, "Among other trips they're one")
    }

    @Test func aJourneyOnItsOwnShowsAllOfItInTheOrderYouWent() {
        let first = point(40, -100), second = point(40.5, -96), third = point(39, -98)
        let journey = TripJourney(id: DateInterval(start: date(2020), duration: 5 * 86_400), home: first,
                                  places: [("A", first), ("B", second), ("C", third)], fromHome: false)
        let network = TripNetwork([journey], scale: scale(across: 8))
        let shown = network.edges.values.filter(\.isMain).count, homes = network.nodes.values.filter(\.isHome).count
        #expect(network.edges.count == 2 && shown == 2)
        #expect(homes == 0)
        let out = network.edges[.init(.init(first), .init(second))], on = network.edges[.init(.init(second), .init(third))]
        #expect(out?.begins == 0 && (on?.begins ?? 0) >= (out?.lasts ?? 1) - 0.001)
    }

    @Test func linesGrowFromHomeOneAfterAnotherAndAreSoonDone() throws {
        let stops = (1...9).map { ("Stop \($0)", point(38 + Double($0 % 3), -122 + Double($0) * 6)) }
        let network = TripNetwork(stops.enumerated().map { trip($0.offset * 10, $0.element) }, scale: scale(across: 70))
        for edge in network.edges.values {
            #expect(edge.begins + edge.lasts <= TripNetwork.longest + 0.001 && edge.lasts > 0.03)
            let from = try #require(network.nodes[edge.from])
            #expect(from.isHome || from.arrives <= edge.begins + 0.001, "Not before the line gets there")
        }
    }

    @Test func laterLegsDrawBackFirstAndGrowingWaitsForTheLegBefore() {
        let home = TripNetwork.Spot(point(38, -122)), middle = TripNetwork.Spot(point(40, -90)), end = TripNetwork.Spot(point(42, -70))
        let legs = [TripNetwork.Leg(from: home, to: middle, delay: 0, lasts: 0.4), TripNetwork.Leg(from: middle, to: end, delay: 0, lasts: 0.3)]
        let out = TripNetwork.order(legs, backwards: false), back = TripNetwork.order(legs, backwards: true)
        #expect(out.starts == [0, 0.4] && out.hurry == 1)
        #expect(back.starts == [0.3, 0] && back.hurry == 1)
        let long = TripNetwork.order([TripNetwork.Leg(from: home, to: middle, delay: 1.8, lasts: 0.6)], backwards: false)
        #expect(abs(long.starts[0] + 0.6 * long.hurry - TripNetwork.longest) < 0.001, "All out by the longest time there is")
    }

    @Test func aLineAcrossTheDateLineTakesTheShortWay() throws {
        let home = point(38, 175), island = point(30, -170)
        let network = TripNetwork([trip(0, from: home, ("Island", island))], scale: scale(across: 60))
        let edge = try #require(network.edges.values.first)
        #expect(edge.from.gap(edge.to) < MKMapSize.world.width * 0.06)
        #expect(network.edges.count == 1)
    }

    @Test func aTownHasOnePlaceOnEveryTrip() {
        let trips = [trip(0, ("Town", point(38.50, -123.0))), trip(20, ("Town", point(38.51, -123.02))), trip(40, ("Town", point(38.50, -123.0))),
                     trip(60, ("Town", point(45, -80)))]
        let gathered = TripJourney.gather(Dictionary(uniqueKeysWithValues: trips.map { ($0.id, $0) }))
        #expect(gathered[trips[1].id]?.places[0].point.x == trips[0].places[0].point.x)
        #expect(gathered[trips[3].id]?.places[0].point.x == trips[3].places[0].point.x, "Another town with its name")
        #expect(gathered[trips[1].id]?.title == "Town" && gathered[trips[1].id]?.dates == "Jan 1 – 4, 2020")
    }

    @Test func countsJoinWhereTheyWouldOverlapAndComeApartUpClose() throws {
        let counts = [OverviewMap.Count(city: try city("Big", lat: 37.7, lon: -122.4), entries: 90),
                      OverviewMap.Count(city: try city("Near", lat: 37.8, lon: -122.2), entries: 12),
                      OverviewMap.Count(city: try city("Far", lat: 40, lon: -100), entries: 3)]
        let far = CountGroup.make(counts, scale: scale(across: 60)), near = CountGroup.make(counts, scale: scale(across: 3))
        #expect(far.map(\.total).sorted() == [3, 102] && far.first { $0.total == 102 }?.city == "Big")
        #expect(far.first { $0.total == 102 }?.cities.map(\.city.id) == ["Big", "Near"])
        #expect(near.count == 3)
        for (i, a) in far.enumerated() {
            for b in far.dropFirst(i + 1) {
                let gap = hypot(a.point.x - b.point.x, a.point.y - b.point.y) * scale(across: 60)
                #expect(gap >= CountGroup.radius(a.total) + CountGroup.radius(b.total))
            }
        }
    }

    @Test func countDestinationChoosesDominantOrNearbyCities() throws {
        let big = try city("Big", lat: 40, lon: -100)
        let near = try city("Near", lat: 40, lon: -99)
        let other = try city("Other", lat: 41, lon: -100)
        let far = try city("Far", lat: 40, lon: -90)
        func count(_ city: City, _ entries: Int) -> OverviewMap.Count { .init(city: city, entries: entries) }
        #expect(CountGroup.destination([count(big, 1)]) == big)
        #expect(CountGroup.destination([count(big, 8), count(near, 1), count(other, 1)]) == big)
        #expect(CountGroup.destination([count(big, 2), count(near, 2)]) == big)
        #expect(CountGroup.destination([count(big, 2), count(far, 2)]) == nil)
        #expect(CountGroup.destination([count(big, 2), count(far, 1)]) == big)
    }

    @MainActor @Test func labelsSayWhereAndWhen() {
        let east = point(40, -100), trips = [trip(400, ("East", east)), trip(20, ("East", east)), trip(0, ("South", point(32, -117)))]
        #expect(OverviewMapView.title(of: [trips[2]]) == "South" && OverviewMapView.detail(of: [trips[2]]) == "Jan 1 – 4, 2020")
        #expect(OverviewMapView.title(of: Array(trips.prefix(2))) == "East" && OverviewMapView.detail(of: Array(trips.prefix(2))) == "2 trips · 2020 – 2021")
        #expect(OverviewMapView.title(of: trips) == "East and South")
        #expect(OverviewMapView.list(["A", "B", "C"]) == "A and 2 more")
    }
}
