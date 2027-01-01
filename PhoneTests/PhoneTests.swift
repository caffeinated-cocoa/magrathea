import XCTest

/// Uses the iPhone app as you would, on a simulator full of made-up photos, and takes pictures on the way.
/// Run it with `zsh Tools/phone.sh`, which gets the simulator ready and says where the pictures went.
final class PhoneTests: XCTestCase {
    fileprivate var app: XCUIApplication!
    private let shots = ProcessInfo.processInfo.environment["SHOTS"].map { URL(filePath: $0, directoryHint: .isDirectory) }

    override func setUpWithError() throws {
        continueAfterFailure = false
        // A test that failed while turned leaves the phone that way.
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: - Helpers

    fileprivate func launch(_ arguments: [String] = []) {
        app = XCUIApplication()
        // All Time, whatever was chosen last.
        app.launchArguments = ["-uitest", "-fogRange", "<integer>0</integer>"] + arguments
        app.launch()
        XCTAssertTrue(row.waitForExistence(timeout: 90), "The sheet never came up")
    }

    fileprivate var row: XCUIElement { app.descendants(matching: .any)["Panel row"].firstMatch }
    private var time: XCUIElement { app.descendants(matching: .any)["Time range"].firstMatch }
    /// What the collapsed sheet says. Read all at once, since it can change while you look.
    fileprivate var rowText: String {
        func labels(_ element: any XCUIElementSnapshot) -> [String] {
            (element.elementType == .staticText ? [element.label] : []) + element.children.flatMap(labels)
        }
        return (try? row.snapshot()).map { labels($0).joined(separator: " | ") } ?? ""
    }
    private var thumbnails: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "Photo") }

    /// Where on the screen the map is: south, west, north, east.
    fileprivate var view: [Double] {
        let marker = app.descendants(matching: .any)["Map bounds"].firstMatch
        return (marker.value as? String)?.split(separator: ",").compactMap { Double($0) } ?? []
    }

    fileprivate func wait(_ what: String, _ seconds: Double = 30, until done: () -> Bool) {
        let end = Date.now + seconds
        while !done() {
            if .now > end { return XCTFail("Timed out waiting for \(what). The row says “\(rowText)”") }
            RunLoop.current.run(until: .now + 0.25)
        }
    }

    fileprivate func pause(_ seconds: Double = 1) { RunLoop.current.run(until: .now + seconds) }

    /// Waits for the city in the row to be ready, with its ring filled in.
    fileprivate func arrive(_ city: String) {
        wait(city, 90) { rowText.contains(city) && rowText.contains("%") }
        pause(3)
    }

    fileprivate func shot(_ name: String) {
        let picture = XCUIScreen.main.screenshot()
        if let shots { try? picture.pngRepresentation.write(to: shots.appending(path: "\(name).png")) }
        let attachment = XCTAttachment(screenshot: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Has Tools/phone.sh take a picture from outside, for while a finger's down, or measure memory.
    fileprivate func ask(_ request: String) {
        guard let shots else { return }
        try? request.write(to: shots.appending(path: ".ask"), atomically: true, encoding: .utf8)
    }

    fileprivate func point(_ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    private var grabber: XCUIElement { app.buttons["Sheet Grabber"].firstMatch }

    /// Pulls the sheet by its grabber until it rests about this far down the screen.
    private func pull(to y: Double) {
        XCTAssertTrue(grabber.waitForExistence(timeout: 5), "No sheet grabber")
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: point(app.frame.midX, y), withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(1.2)
    }

    fileprivate func medium() { pull(to: app.frame.height * 0.5) }
    fileprivate func large() { pull(to: 70) }
    fileprivate func collapse() { pull(to: app.frame.height - 60) }

    private func dot(_ city: String) -> XCUIElement { app.descendants(matching: .any)["Dot \(city)"].firstMatch }

    /// The pictures of the photos on the map, not counting the clear margin around each.
    private var cards: [CGRect] {
        func frames(_ element: any XCUIElementSnapshot) -> [CGRect] {
            (element.identifier == "Photo" ? [element.frame.insetBy(dx: 12, dy: 12)] : []) + element.children.flatMap(frames)
        }
        // MapKit lists some of them twice.
        var found: [CGRect] = []
        for frame in (try? app.snapshot()).map(frames) ?? [] where !found.contains(frame) { found.append(frame) }
        return found
    }

    private func checkCards(_ where_: String, atLeast: Int) {
        wait("thumbnails \(where_)", 30) { thumbnails.count >= atLeast }
        pause(2)
        let cards = cards
        XCTAssertGreaterThanOrEqual(cards.count, atLeast, where_)
        for (i, a) in cards.enumerated() {
            for b in cards[(i + 1)...] { XCTAssertFalse(a.intersects(b), "Thumbnails overlap \(where_): \(a) and \(b)") }
        }
    }

    /// How many photos the thumbnails on the map stand for.
    private var shown: Int {
        func counts(_ element: any XCUIElementSnapshot) -> [(CGRect, Int)] {
            (element.identifier == "Photo" ? [(element.frame, Int((element.value as? String ?? "").filter(\.isNumber)) ?? 1)] : []) + element.children.flatMap(counts)
        }
        var found: [CGRect: Int] = [:]
        for (frame, count) in (try? app.snapshot()).map(counts) ?? [] { found[frame] = count }
        return found.values.reduce(0, +)
    }

    /// Drags the time control down this many stops from All Time.
    private func lookBack(stopsDown stops: Int) {
        let start = point(time.frame.midX, time.frame.midY)
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: Double(stops) * 17 + 2)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(2)
    }

    // MARK: - Tests

    func test1Home() {
        launch()
        arrive("San Francisco")
        XCTAssertTrue(time.exists)
        XCTAssertTrue(app.buttons["Search"].exists)
        XCTAssertGreaterThanOrEqual(app.buttons["Search"].frame.height, 44)
        XCTAssertGreaterThanOrEqual(time.frame.height, 44)
        // The time control and Apple's legal link stay clear of the sheet.
        XCTAssertLessThanOrEqual(time.frame.maxY, row.frame.minY)
        let legal = app.descendants(matching: .any)["Legal"].firstMatch
        if legal.exists { XCTAssertLessThanOrEqual(legal.frame.maxY, row.frame.minY) }
        shot("home-collapsed")
        ask("memory home, San Francisco")
        pause(2)

        XCTAssertFalse(rowText.contains("20"), "Home shows no dates: \(rowText)")

        let atRest = view
        medium()
        XCTAssertTrue(app.staticTexts["All Cities"].waitForExistence(timeout: 5))
        pause(2)
        // The map slides up with the sheet, without zooming.
        XCTAssertLessThan(view[0], atRest[0] - (atRest[2] - atRest[0]) * 0.1, "The map should slide up with the sheet")
        XCTAssertEqual(view[2] - view[0], atRest[2] - atRest[0], accuracy: (atRest[2] - atRest[0]) * 0.01, "It shouldn't zoom")
        XCTAssertGreaterThanOrEqual(showing(cities: ["San Francisco", "Seattle", "Los Angeles", "Portland", "New York"]), 3,
                                    "At least three should show with the sheet halfway")
        shot("home-medium")
        XCTAssertLessThan(time.frame.maxY, app.frame.height * 0.5, "The time control should ride above the sheet")
        large()
        shot("home-large")
        XCTAssertFalse(time.isHittable, "The time control should be gone with the sheet all the way up")
        app.swipeUp()
        pause()
        shot("home-large-scrolled")
        app.swipeDown(velocity: .fast)
        pause()
        collapse()
        wait("the sheet to come back down") { app.buttons["Search"].isHittable }
        pause(2)
        XCTAssertTrue(rowText.contains("San Francisco"), "Pulling up the sheet changed the city: \(rowText)")
        XCTAssertTrue(close(view, atRest), "Pulling the sheet back down should put the map back: \(view) \(atRest)")

        // Moved while the sheet's up, the map stays where you put it.
        medium()
        point(app.frame.midX, 250).press(forDuration: 0.05, thenDragTo: point(app.frame.midX + 100, 250), withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(2)
        let moved = view
        collapse()
        pause(3)
        XCTAssertTrue(close(view, moved), "After moving the map, it shouldn't jump back: \(view) \(moved)")
        row.buttons.firstMatch.tap()
        pause(4)

        // Looking around, then tapping the name to see the whole city again.
        point(app.frame.midX, app.frame.midY).doubleTap()
        point(app.frame.midX, app.frame.midY).doubleTap()
        pause(3)
        XCTAssertNotEqual(view, atRest)
        row.buttons.firstMatch.tap()
        pause(4)
        XCTAssertEqual(view[2] - view[0], atRest[2] - atRest[0], accuracy: (atRest[2] - atRest[0]) * 0.1)
    }

    /// Whether two views of the map are all but the same.
    fileprivate func close(_ a: [Double], _ b: [Double]) -> Bool {
        a.count == 4 && b.count == 4 && zip(a, b).allSatisfy { abs($0 - $1) < max(0.0003, (b[2] - b[0]) * 0.02) }
    }

    /// How many of these rows are all on the screen.
    private func showing(cities: [String]) -> Int {
        cities.count { let row = found($0); return row.exists && row.frame.maxY < app.frame.height - 20 }
    }

    func test2AllCities() {
        launch(["-all"])
        wait("the counts", 60) { rowText.contains("Cities") }
        pause(5)
        for city in ["SanFrancisco", "NewYork", "Chicago", "MexicoCity"] {
            XCTAssertTrue(dot(city).waitForExistence(timeout: 10), "\(city) isn't on the screen")
            let frame = dot(city).frame
            XCTAssertTrue(frame.midX > 24 && frame.midX < app.frame.width - 24, "\(city) is too close to the side: \(frame.midX)")
            XCTAssertTrue(frame.midY > 80 && frame.midY < row.frame.minY - 24, "\(city) is hidden: \(frame.midY)")
        }
        shot("all-cities-collapsed")
        ask("memory All Cities")
        pause(2)
        medium()
        shot("all-cities-medium")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All Cities'")).firstMatch.isSelected)
        XCTAssertGreaterThanOrEqual(showing(cities: ["San Francisco", "Seattle", "Los Angeles", "Portland", "New York"]), 3)
        large()
        shot("all-cities-large")
    }

    func test3CitiesByTapping() {
        launch(["-all"])
        wait("the counts", 60) { rowText.contains("Cities") }
        XCTAssertTrue(dot("NewYork").waitForExistence(timeout: 20))
        pause(4)
        dot("NewYork").tap()
        arrive("New York")
        shot("new-york")
        medium()
        shot("new-york-medium")
        // The city on the map is marked in the list.
        large()
        let current = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New York'")).firstMatch
        for _ in 0..<6 where !current.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(current.isSelected, "The city on the map isn't marked")
        shot("new-york-large")
        // From the list to another city, and back out to all of them.
        let chicago = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Chicago'")).firstMatch
        for _ in 0..<6 where !chicago.isHittable { app.swipeUp(velocity: .slow) }
        chicago.tap()
        arrive("Chicago")
        XCTAssertTrue(app.buttons["Search"].isHittable, "Picking a city should drop the sheet")
        shot("chicago")
        medium()
        let all = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All Cities'")).firstMatch
        for _ in 0..<6 where !all.isHittable { app.swipeDown(velocity: .slow) }
        all.tap()
        pause(5)
        XCTAssertTrue(app.buttons["Search"].isHittable, "All Cities should drop the sheet")
        wait("the counts again", 30) { rowText.contains("Cities") }
        shot("all-cities-again")
    }

    func test4Thumbnails() {
        launch(["-at", "37.7762,-122.4262,1100"])
        arrive("San Francisco")
        checkCards("on a few blocks", atLeast: 2)
        shot("close-up")
        ask("memory close up")
        pause(2)
        // Zooming out, the lesser ones leave rather than bunch up.
        app.pinch(withScale: 0.55, velocity: -1)
        pause(3)
        checkCards("after zooming out", atLeast: 1)
        shot("close-up-zoomed-out")
        // In on one of them, as far as single blocks.
        for _ in 0..<2 {
            guard let card = cards.first else { break }
            point(card.midX, card.midY).doubleTap()
            pause(2.5)
        }
        checkCards("after zooming in", atLeast: 1)
        shot("close-up-zoomed-in")
        app.swipeLeft()
        pause(3)
        checkCards("after panning", atLeast: 1)
        shot("close-up-panned")
    }

    func test5TimeRange() {
        launch()
        arrive("San Francisco")
        XCTAssertEqual(time.value as? String, "Visited at any time")
        shot("slider-rest")
        // Held and dragged down, toward now. A picture is taken from outside while the finger's still down.
        let start = point(time.frame.midX, time.frame.midY)
        ask("picture slider-dragging 2.5")
        start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 62)), withVelocity: .slow, thenHoldForDuration: 3)
        pause(2)
        let chosen = time.value as? String ?? ""
        XCTAssertNotEqual(chosen, "Visited at any time", "Dragging down should look back less far")
        pause(2)
        XCTAssertFalse(rowText.contains("Past"), "At home the row is the name alone; the control says when: \(rowText)")
        shot("slider-past")
        time.tap()
        pause(0.8)
        shot("slider-open")
        pause(4)
        // All the way down, then what's left of everywhere.
        let again = point(time.frame.midX, time.frame.midY)
        again.press(forDuration: 0.1, thenDragTo: again.withOffset(CGVector(dx: 0, dy: 260)), withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(3)
        shot("slider-shortest")
        let shortest = time.value as? String ?? ""
        XCTAssertNotEqual(shortest, chosen)
    }

    func test6Search() {
        launch()
        arrive("San Francisco")
        let atRest = view
        app.buttons["Search"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "No keyboard")
        app.typeText("Chi")
        XCTAssertTrue(found("Chicago").waitForExistence(timeout: 10))
        pause(2)
        shot("search")
        // A neighborhood of the city on the map.
        found("Chinatown").tap()
        pause(4)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertLessThan(view[2] - view[0], (atRest[2] - atRest[0]) * 0.8, "Chinatown should be closer than the city")
        shot("search-neighborhood")
        XCTAssertTrue(app.buttons["Search"].isHittable, "Picking a place should drop the sheet")
        // Again, from the field in the sheet as it rests halfway.
        medium()
        app.textFields.firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        // Once the sheet has finished rising.
        pause(1.5)
        app.buttons["Clear"].firstMatch.tapIfThere()
        XCTAssertNotEqual(app.textFields.firstMatch.value as? String, "Chi", "Clear should empty the field")
        app.typeText("Chica")
        XCTAssertTrue(found("Chicago").waitForExistence(timeout: 10))
        found("Chicago").tap()
        arrive("Chicago")
        shot("search-chicago")
        medium()
        app.textFields.firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        app.buttons["Cancel"].firstMatch.tap()
        pause()
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    /// A row of the list, by how its label begins. Home's says so first.
    private func found(_ name: String) -> XCUIElement {
        app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", name, "Home, \(name)")).firstMatch
    }

    func test7Panning() {
        launch(["-all"])
        wait("the counts", 60) { rowText.contains("Cities") }
        pause(5)
        large()
        shot("sections-north-america")
        XCTAssertTrue(found("San Francisco").waitForExistence(timeout: 5))
        collapse()
        // Over to Europe, slowly enough not to coast.
        point(app.frame.width - 16, 350).press(forDuration: 0.05, thenDragTo: point(30, 350), withVelocity: .slow, thenHoldForDuration: 0.4)
        pause(4)
        XCTAssertTrue(dot("Paris").exists, "Paris should be on the screen: \(view)")
        shot("panned-europe")
        large()
        shot("sections-europe")
        XCTAssertTrue(found("Paris").exists, "Europe's cities should come first")
        XCTAssertLessThan(found("Paris").frame.minY, app.frame.height * 0.75)
    }

    func test9TimeRangeEverywhere() {
        launch(["-at", "37.7762,-122.4262,1100"])
        arrive("San Francisco")
        wait("thumbnails") { thumbnails.count > 0 }
        pause(2)
        let ever = shown
        lookBack(stopsDown: 6)
        XCTAssertEqual(time.value as? String, "Visited in the past month")
        pause(2)
        XCTAssertLessThan(shown, ever, "A month of photos should be fewer than all of them")
        shot("close-up-past-month")
        app.terminate()

        launch(["-all"])
        wait("the counts", 60) { rowText.contains("Cities") }
        pause(3)
        let everywhere = rowText
        lookBack(stopsDown: 4)
        XCTAssertEqual(time.value as? String, "Visited in the past year")
        wait("fewer cities") { rowText != everywhere }
        shot("all-cities-past-year")
        large()
        XCTAssertTrue(found("Seattle").waitForExistence(timeout: 5))
        XCTAssertFalse(found("London").exists, "London was too long ago")
        shot("sections-past-year")
    }

    func testMemory() {
        launch()
        arrive("San Francisco")
        app.terminate()
        launch(["-city", "BayArea"])
        wait("the Bay Area", 180) { rowText.contains("Bay Area") && rowText.contains("%") }
        pause(8)
        shot("bay-area")
        ask("memory Bay Area")
        pause(2)
        // Around some other cities, and back.
        for (name, short) in [("San Francisco", "San Francisco"), ("New York", "New York"), ("Chicago", "Chicago")] {
            large()
            let row = found(name)
            for _ in 0..<6 where !row.isHittable { app.swipeUp(velocity: .slow) }
            row.tap()
            arrive(short)
            ask("memory then \(short)")
            pause(2)
            shot("after-\(short)")
        }
    }

    /// Told it's short of memory, the app lets go of other cities, and what's on screen stays.
    func testMemoryWarning() {
        launch(["-city", "NewYork"])
        arrive("New York")
        // Somewhere with a couple of cities ready: here, and home.
        pause(6)
        let before = view, text = rowText, photos = thumbnails.count
        shot("warning-before")
        ask("memory before the warning")
        pause(4)
        ask("warn")
        pause(6)
        ask("memory after the warning")
        pause(4)
        shot("warning-after")
        XCTAssertEqual(rowText, text)
        XCTAssertTrue(close(view, before), "The map moved: \(view) \(before)")
        XCTAssertEqual(thumbnails.count, photos)
        // And the city that was let go comes back when you do.
        large()
        let home = found("San Francisco")
        for _ in 0..<6 where !home.isHittable { app.swipeUp(velocity: .slow) }
        home.tap()
        arrive("San Francisco")
        shot("warning-home-again")
    }

    /// Switching away while a very large city is being worked out.
    func testBackground() {
        launch()
        arrive("San Francisco")
        app.terminate()
        launch(["-city", "BayArea"])
        wait("the Bay Area to start", 60) { rowText.contains("Bay Area") }
        let matched = rowText.contains("%")
        shot("loading")
        XCUIDevice.shared.press(.home)
        pause(20)
        app.activate()
        XCTAssertFalse(matched, "It was done before there was a chance to switch away")
        wait("the Bay Area, after coming back", 120) { rowText.contains("Bay Area") && rowText.contains("%") }
        shot("bay-area-after-switching")
    }

    func test8OtherCities() {
        for (id, name) in [("LosAngeles", "Los Angeles"), ("MexicoCity", "Mexico City"), ("Portland", "Portland")] {
            launch(["-city", id])
            arrive(name)
            shot("city-\(id)")
            app.terminate()
        }
    }
}

// MARK: - The place card and the viewer

extension PhoneTests {
    private var picture: XCUIElement { app.images.matching(identifier: "Viewer photo").firstMatch }
    private var back: XCUIElement { app.buttons["Back"].firstMatch }
    /// The open place's x. There's one in the card and one in the collapsed row, and only one can be tapped.
    /// The open card's ×, and the row's, which is the one to use with the sheet down. The hidden one of the two is
    /// in the tree as well, and overlaps, so say which.
    private var closeButton: XCUIElement { app.buttons.matching(identifier: "Close").allElementsBoundByIndex.last ?? app.buttons["Close"].firstMatch }
    private var rowCloseButton: XCUIElement { app.descendants(matching: .any)["Panel row"].firstMatch.buttons["Close"] }
    /// As in "1,204 photos", under the open place's name.
    private var photosFact: XCUIElement { app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9,]+ photos?'")).firstMatch }
    private var cardPhotos: Int { photosFact.exists ? Int(photosFact.label.filter(\.isNumber)) ?? 0 : 0 }
    private var viewerDate: String {
        let element = app.descendants(matching: .any)["Viewer date"].firstMatch
        return element.exists ? element.label : ""
    }

    /// The thumbnails on the map, with how many photos each stands for.
    private var mapMarkers: [(frame: CGRect, count: Int)] {
        func find(_ element: any XCUIElementSnapshot) -> [(CGRect, Int)] {
            (element.identifier == "Photo" ? [(element.frame, Int((element.value as? String ?? "").filter(\.isNumber)) ?? 1)] : []) + element.children.flatMap(find)
        }
        var found: [CGRect: Int] = [:]
        for (frame, count) in (try? app.snapshot()).map(find) ?? [] { found[frame] = count }
        return found.map { ($0.key, $0.value) }
            .sorted { $0.0.midY < $1.0.midY }
    }

    /// In portrait, stay clear of both the top and the sheet across the bottom.
    private var markers: [(frame: CGRect, count: Int)] {
        let bottom = row.frame.minY - 80, right = app.frame.width - 40
        return mapMarkers.filter { $0.frame.midY > 130 && $0.frame.midY < bottom && $0.frame.midX > 40 && $0.frame.midX < right }
    }

    /// Where a spot on the screen is on the map, and back.
    private func coordinate(at spot: CGPoint) -> (Double, Double) {
        let view = view
        return (view[2] - (view[2] - view[0]) * spot.y / app.frame.height, view[1] + (view[3] - view[1]) * spot.x / app.frame.width)
    }

    private func screen(_ spot: (Double, Double)) -> CGPoint {
        let view = view
        return CGPoint(x: (spot.1 - view[1]) / (view[3] - view[1]) * app.frame.width, y: (view[2] - spot.0) / (view[2] - view[0]) * app.frame.height)
    }

    /// The photos in the open place's grid, or the big one above them.
    private var tiles: [XCUIElement] {
        app.scrollViews.buttons.matching(NSPredicate(format: "label MATCHES '.*, [0-9]{4}'")).allElementsBoundByIndex
            .filter { $0.isHittable && $0.frame.width < 200 }
    }

    private func waitForViewer() {
        XCTAssertTrue(picture.waitForExistence(timeout: 10), "The viewer didn't open")
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        pause(1.5)
    }

    private func closeByDragging(picture name: String? = nil) {
        let middle = point(app.frame.midX, app.frame.midY)
        // For a picture, stop partway and hold.
        if let name { ask("picture \(name) 2.2") }
        middle.press(forDuration: 0.1, thenDragTo: point(app.frame.midX + 20, app.frame.midY + (name == nil ? 280 : 170)), withVelocity: .slow,
                     thenHoldForDuration: name == nil ? 0.1 : 2.5)
        XCTAssertTrue(back.waitForNonExistence(timeout: 5), "Dragging down should close the viewer")
        pause(1.5)
    }

    func testPlaceFromAStreet() {
        launch(["-at", "37.7637,-122.4218,900"])
        arrive("San Francisco")
        pause(3)
        // Somewhere walked, with no thumbnail on it.
        let clear = markers.map { $0.frame.insetBy(dx: -30, dy: -30) }
        let valencia = screen((37.7650, -122.4219))
        var spot = valencia
        for offset in [0.0, 30, -30, 60, -60, 90, -90, 120, -120] {
            spot = CGPoint(x: valencia.x, y: valencia.y + offset)
            if !clear.contains(where: { $0.contains(spot) }) { break }
        }
        let place = coordinate(at: spot), atRest = view
        point(spot.x, spot.y).tap()
        XCTAssertTrue(closeButton.waitForExistence(timeout: 10), "No place card for tapping a street you've walked")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'last visit'")).firstMatch.waitForExistence(timeout: 5))
        pause(3)
        let above = screen(place)
        XCTAssertTrue(above.y > 70 && above.y < app.frame.height * 0.47, "The spot you tapped should be above the sheet: \(above.y)")
        shot("place-medium")
        large()
        shot("place-large")
        collapse()
        XCTAssertTrue(rowCloseButton.isHittable, "Collapsed, the place is still open")
        XCTAssertFalse(rowText.contains("%"), "The row should name the place: \(rowText)")
        shot("place-collapsed")
        rowCloseButton.tap()
        wait("the city again") { rowText.contains("San Francisco") && rowText.contains("%") }
        pause(2)
        shot("place-closed")

        // Opening and closing it leaves the map where it was.
        launch(["-at", "37.7637,-122.4218,900"])
        arrive("San Francisco")
        pause(3)
        let before = view
        point(spot.x, spot.y).tap()
        XCTAssertTrue(closeButton.waitForExistence(timeout: 10))
        pause(2)
        closeButton.tap()
        pause(3)
        XCTAssertTrue(app.buttons["Search"].isHittable, "Closing should return the sheet to how it was")
        XCTAssertTrue(close(view, before), "Closing should put the map back: \(view) \(before) \(atRest)")
    }

    func testViewerFromTheMap() {
        launch(["-at", "37.7712,-122.4625,500"])
        arrive("San Francisco")
        wait("a thumbnail of one photo") { markers.contains { $0.count == 1 } }
        pause(2)
        let atRest = view
        guard let marker = markers.first(where: { $0.count == 1 }) else { return XCTFail("No single photo") }
        ask("frames viewer-opening")
        point(marker.frame.midX, marker.frame.midY).tap()
        waitForViewer()
        shot("viewer")
        let first = viewerDate
        XCTAssertTrue(first.contains(" of "), first)
        XCTAssertFalse(first.contains("1 of 1"), "The rest of the day should be there to swipe to: \(first)")

        // Swiping goes through the day.
        let forward = !first.contains(" of \(first.components(separatedBy: " of ").last ?? ""), ")
        _ = forward
        app.swipeLeft()
        pause(1.2)
        if viewerDate == first { app.swipeRight(); pause(1.2) }
        XCTAssertNotEqual(viewerDate, first, "Swiping should show another photo")
        shot("viewer-next")
        app.swipeRight(velocity: .default)
        pause(1.2)

        // Zooming in and out.
        let fitted = picture.frame
        picture.doubleTap()
        pause(1.2)
        XCTAssertGreaterThan(picture.frame.height, fitted.height * 1.5, "Double tap should zoom in")
        shot("viewer-zoomed")
        picture.doubleTap()
        pause(1.2)
        XCTAssertEqual(picture.frame.height, fitted.height, accuracy: 2)
        picture.pinch(withScale: 3, velocity: 2)
        pause(1.2)
        XCTAssertGreaterThan(picture.frame.height, fitted.height * 1.3, "Pinching should zoom")
        picture.doubleTap()
        pause(1.2)

        // A tap hides the controls.
        picture.tap()
        pause(1)
        XCTAssertFalse(back.exists, "A tap should hide the controls")
        shot("viewer-no-controls")
        picture.tap()
        pause(1)
        XCTAssertTrue(back.exists, "And another should bring them back")

        closeByDragging(picture: "viewer-closing")
        XCTAssertTrue(app.buttons["Search"].isHittable, "The sheet should be as it was")
        XCTAssertTrue(close(view, atRest), "The map should be as it was: \(view) \(atRest)")
        shot("viewer-closed")

        // The same with the back button.
        guard let again = markers.first(where: { $0.count == 1 }) else { return XCTFail("No single photo") }
        point(again.frame.midX, again.frame.midY).tap()
        waitForViewer()
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5))
        pause()
        XCTAssertTrue(close(view, atRest))
    }

    func testViewerFromAGroup() {
        launch(["-at", "37.7764,-122.4210,600"])
        arrive("San Francisco")
        wait("a group") { markers.contains { $0.count > 20 } }
        pause(3)
        guard let group = markers.max(by: { $0.count < $1.count }) else { return XCTFail("No group") }
        point(group.frame.midX, group.frame.midY).tap()
        XCTAssertTrue(closeButton.waitForExistence(timeout: 10), "No card for a group")
        XCTAssertTrue(photosFact.waitForExistence(timeout: 5))
        pause(3)
        shot("group-medium")
        large()
        app.swipeUp()
        pause(1.5)
        shot("group-grid")
        ask("memory group grid")
        pause(1)
        for _ in 0..<4 { app.swipeUp(velocity: .fast) }
        pause(1.5)
        shot("group-grid-farther")
        let showing = tiles
        XCTAssertGreaterThan(showing.count, 8, "The grid should be full of photos")
        let tile = showing[showing.count / 2], where_ = tile.frame
        tile.tap()
        waitForViewer()
        shot("viewer-from-grid")
        let first = viewerDate
        app.swipeLeft()
        pause(1.2)
        XCTAssertNotEqual(viewerDate, first, "Swiping should go through the group")
        app.swipeRight()
        pause(1.2)
        XCTAssertEqual(viewerDate, first)
        closeByDragging(picture: "viewer-closing-grid")
        XCTAssertTrue(closeButton.exists, "The card should still be open")
        XCTAssertTrue(tiles.contains { abs($0.frame.minY - where_.minY) < 2 && abs($0.frame.minX - where_.minX) < 2 }, "The grid shouldn't have moved")
        shot("viewer-closed-to-grid")
        ask("memory after viewing")
        pause(1)

        // The menu's commands.
        tiles[0].tap()
        waitForViewer()
        app.buttons["More"].tap()
        for command in ["Show on Map", "Play This Day", "Hide from Magrathea"] {
            XCTAssertTrue(app.buttons[command].waitForExistence(timeout: 5), command)
        }
        shot("viewer-menu")
        app.buttons["Show on Map"].tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5))
        pause(5)
        XCTAssertTrue(app.buttons["Search"].isHittable, "Show on Map should drop the sheet")
        shot("show-on-map")
    }

    /// Hiding a photo takes it off the map and out of the place, until it's restored from the end of the list.
    func testHideAndRestore() {
        let block = ["-at", "37.7764,-122.4210,600"]
        launch(block)
        arrive("San Francisco")
        wait("a group") { markers.contains { $0.count > 20 } }
        pause(3)
        func group() -> (frame: CGRect, count: Int) { markers.max { $0.count < $1.count } ?? (.zero, 0) }
        let before = group()
        point(before.frame.midX, before.frame.midY).tap()
        XCTAssertTrue(photosFact.waitForExistence(timeout: 10))
        XCTAssertEqual(cardPhotos, before.count)
        large()
        app.swipeUp()
        pause(1.5)
        tiles[0].tap()
        waitForViewer()
        XCTAssertTrue(viewerDate.contains("of \(before.count.formatted())"), viewerDate)
        app.buttons["More"].tap()
        app.buttons["Hide from Magrathea"].tap()
        wait("one fewer in the viewer") { viewerDate.contains("of \((before.count - 1).formatted())") }
        shot("hidden-viewer")
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5))
        // Back up to the top of the place, without dragging the sheet down.
        for _ in 0..<4 where !photosFact.isHittable { app.swipeDown(velocity: .slow) }
        wait("one fewer in the place") { cardPhotos == before.count - 1 }
        shot("hidden-place")
        closeButton.tap()
        wait("one fewer on the map") { group().count == before.count - 1 }

        // Still hidden next time.
        app.terminate()
        launch(block)
        arrive("San Francisco")
        wait("one fewer on the map") { group().count == before.count - 1 }
        large()
        let restore = app.buttons["Restore Hidden Photos (1)"]
        for _ in 0..<12 where !restore.isHittable { app.swipeUp(velocity: .fast) }
        pause(1.5)
        XCTAssertTrue(restore.isHittable, "No way to restore")
        XCTAssertGreaterThanOrEqual(restore.frame.height, 44)
        shot("list-end")

        app.buttons["About Magrathea"].tap()
        let visit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Visit Magrathea'")).firstMatch
        XCTAssertTrue(visit.waitForExistence(timeout: 5))
        pause()
        shot("about")
        visit.tap()
        // Quick Look takes its time.
        let done = app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"]
        XCTAssertTrue(done.waitForExistence(timeout: 20), "The old page didn't open")
        pause(8)
        shot("about-2007")
        done.tap()
        pause(1.5)
        // Down and away.
        point(app.frame.midX, visit.frame.minY - 220).press(forDuration: 0.05, thenDragTo: point(app.frame.midX, app.frame.height - 10))
        pause(1.5)
        XCTAssertFalse(visit.exists, "About should have gone")

        restore.tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))
        shot("list-end-restored")
        collapse()
        wait("all of them back on the map") { group().count == before.count }
        point(group().frame.midX, group().frame.midY).tap()
        XCTAssertTrue(photosFact.waitForExistence(timeout: 10))
        XCTAssertEqual(cardPhotos, before.count)
    }

    /// Play This Day, from the viewer's menu: the map goes from photo to photo, with the controls above the sheet.
    func testPlayDay() {
        launch(["-at", "37.7712,-122.4625,500"])
        arrive("San Francisco")
        wait("a thumbnail of one photo") { markers.contains { $0.count == 1 } }
        pause(2)
        guard let marker = markers.first(where: { $0.count == 1 }) else { return XCTFail("No single photo") }
        point(marker.frame.midX, marker.frame.midY).tap()
        waitForViewer()
        app.buttons["More"].tap()
        app.buttons["Play This Day"].tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5))
        let stop = app.buttons["Stop"], pauseButton = app.buttons["Pause"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10), "Nothing's playing")
        var which: String { app.staticTexts.matching(NSPredicate(format: "label MATCHES '.*, [0-9]+ of [0-9]+'")).firstMatch.label }
        wait("the first of them") { which.contains(" 1 of ") }
        for name in ["Previous", "Pause", "Next", "Stop"] {
            let frame = app.buttons[name].frame
            XCTAssertGreaterThanOrEqual(min(frame.width, frame.height), 43.5, name)
            XCTAssertLessThanOrEqual(frame.maxY, row.frame.minY, "\(name) should be above the sheet")
        }
        pause(2)
        let first = view
        shot("play-day")
        // On its own, it moves along, and the map with it.
        wait("the next one", 15) { !which.contains(" 1 of ") }
        pause(2)
        shot("play-day-next")
        app.buttons["Next"].tap()
        app.buttons["Next"].tap()
        pause(3)
        XCTAssertFalse(close(view, first), "The map should follow: \(view) \(first)")
        pauseButton.tap()
        let paused = which
        pause(6)
        XCTAssertEqual(which, paused, "Paused, it should stay put")
        app.buttons["Previous"].tap()
        pause(1.5)
        XCTAssertNotEqual(which, paused)
        app.buttons["Play"].tap()
        XCTAssertTrue(pauseButton.waitForExistence(timeout: 3))
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        XCTAssertTrue(time.waitForExistence(timeout: 5), "The time control should be back")
        shot("play-day-stopped")
    }

    /// An empty library, and one where no photo says where it was taken, each say so. Made up by the app itself.
    func testNothingToShow() {
        for (name, arguments, title, detail) in [
            ("empty", ["-synthetic", "0"], "No Photos", "Photos you take will light up the map."),
            ("no-locations", ["-synthetic", "40", "-nowhere"], "No Locations", "None of your photos say where they were taken.")
        ] {
            // Opening out at sea, where there's no city to name instead of saying so.
            let sea = "<array><real>20</real><real>-40</real><real>30</real><real>30</real></array>"
            launch(arguments + ["-opening", sea])
            wait("“\(title)”") { rowText.contains(title) && rowText.contains(detail) }
            pause(3)
            shot(name)
            medium()
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", detail)).firstMatch.exists)
            shot("\(name)-medium")
            large()
            shot("\(name)-large")
            app.terminate()
        }
    }

    /// Each part of the app, to look at on phones of other sizes. It needs no photos: the app makes some up.
    func testSizes() {
        let made = ["-synthetic", "3000"]
        launch(["-at", "37.7764,-122.4210,600"] + made)
        arrive("San Francisco")
        pause(4)
        shot("collapsed")
        medium()
        shot("medium")
        large()
        shot("large")
        collapse()
        app.buttons["Search"].tap()
        pause(3)
        shot("search")
        app.typeText("chi")
        pause(3)
        shot("search-typed")
        app.terminate()
        launch(["-at", "37.7764,-122.4210,600"] + made)
        arrive("San Francisco")
        guard let group = markers.max(by: { $0.count < $1.count }) else { return XCTFail("No group") }
        point(group.frame.midX, group.frame.midY).tap()
        pause(4)
        shot("place")
        large()
        app.swipeUp()
        pause()
        tiles.first?.tap()
        waitForViewer()
        shot("viewer")
        app.buttons["More"].tap()
        app.buttons["Play This Day"].tap()
        pause(5)
        shot("playing")
        app.terminate()
        launch(["-all"] + made)
        wait("the counts", 60) { rowText.contains("Cities") }
        pause(5)
        shot("all")
    }

    /// Turned on its side, the sheet is a card at the leading side, and the map fills the rest.
    func testLandscape() {
        let turn = XCUIDevice.shared
        defer { turn.orientation = .portrait }
        launch(["-at", "37.7764,-122.4210,600"])
        arrive("San Francisco")
        turn.orientation = .landscapeLeft
        pause(5)
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertLessThan(row.frame.maxX, app.frame.width / 2, "No card at the side")
        shot("land-collapsed")
        XCTAssertLessThan(app.links["Legal"].frame.maxY, app.buttons["Expand"].frame.minY, "The card covers Apple's legal link")
        func open() { row.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).press(forDuration: 0.05, thenDragTo: point(200, 40)) }
        app.buttons["Expand"].tap()
        pause(3)
        shot("land-open")
        XCTAssertGreaterThan(app.links["Legal"].frame.minX, app.buttons["Collapse"].frame.midX + 170, "The card covers Apple's legal link")
        app.buttons["Collapse"].tap()
        pause(2)
        open()
        pause(3)
        XCTAssertTrue(app.buttons["Collapse"].exists, "A flick didn't open it")
        app.buttons["Collapse"].tap()
        pause(2)
        app.buttons["Search"].tap()
        pause(3)
        app.typeText("chi")
        pause(3)
        shot("land-search")
        app.buttons["Cancel"].tap()
        pause(2)
        app.buttons["Collapse"].tap()
        pause(3)
        func groupBesideCard() -> (frame: CGRect, count: Int)? {
            let left = row.frame.maxX, control = time.frame
            let bounds = app.frame.insetBy(dx: 36, dy: 40)
            return mapMarkers.filter {
                let center = CGPoint(x: $0.frame.midX, y: $0.frame.midY)
                return $0.count > 1 && center.x > left && bounds.contains(center) && !control.contains(center)
            }.max { $0.count < $1.count }
        }
        wait("a group beside the card") { groupBesideCard() != nil }
        guard let group = groupBesideCard() else { return XCTFail("No group") }
        point(group.frame.midX, group.frame.midY).tap()
        pause(5)
        shot("land-place")
        app.swipeDown(velocity: .fast)
        let card = app.frame.width
        point(200, 250).press(forDuration: 0.05, thenDragTo: point(200, 30))
        pause(2)
        guard let tile = tiles.first(where: { $0.isHittable && $0.frame.maxX < card / 2 }) else { return XCTFail("No photo in the card") }
        tile.tap()
        waitForViewer()
        shot("land-viewer")
        turn.orientation = .portrait
        pause(4)
        XCTAssertTrue(app.buttons["Back"].isHittable, "Turning lost the viewer")
        shot("land-viewer-turned")
        turn.orientation = .landscapeRight
        pause(4)
        XCTAssertTrue(app.buttons["Back"].isHittable, "Turning lost the viewer")
        app.buttons["More"].tap()
        pause()
        shot("land-menu")
        app.buttons["Play This Day"].tap()
        pause(5)
        shot("land-playing")
        app.buttons["Stop"].tap()
        pause(2)
        app.otherElements["Time range"].firstMatch.press(forDuration: 1)
        shot("land-time")
        turn.orientation = .portrait
        pause(4)
        XCTAssertGreaterThan(row.frame.width, app.frame.width * 0.7, "The sheet didn’t come back")
        shot("land-back")
        turn.orientation = .landscapeLeft
        app.terminate()
        launch(["-all"])
        wait("the counts", 60) { rowText.contains("Cities") }
        pause(5)
        shot("land-all")
    }

    /// Everything, with the text as large as iOS makes it, and as large as most people go.
    func testLargeText() {
        for (name, size) in [("ax", "UICTContentSizeCategoryAccessibilityXXXL"), ("xl", "UICTContentSizeCategoryExtraExtraLarge")] {
            let large_ = ["-UIPreferredContentSizeCategoryName", size]
            launch(["-at", "37.7764,-122.4210,600"] + large_)
            wait("San Francisco") { rowText.contains("San Francisco") }
            pause(6)
            shot("\(name)-collapsed")
            medium()
            shot("\(name)-medium")
            large()
            shot("\(name)-large")
            collapse()
            if let group = markers.max(by: { $0.count < $1.count }) {
                point(group.frame.midX, group.frame.midY).tap()
                pause(4)
                shot("\(name)-place")
                large()
                shot("\(name)-place-large")
                app.swipeUp()
                pause()
                if let tile = tiles.first {
                    tile.tap()
                    waitForViewer()
                    shot("\(name)-viewer")
                    app.buttons["More"].tap()
                    pause()
                    shot("\(name)-viewer-menu")
                    app.buttons["Play This Day"].tap()
                    pause(4)
                    shot("\(name)-playing")
                }
            }
            app.terminate()
            launch(["-all"] + large_)
            wait("the counts", 60) { rowText.contains("Cities") }
            pause(5)
            shot("\(name)-all")
            medium()
            shot("\(name)-all-medium")
            app.terminate()
            launch(["-synthetic", "0", "-all"] + large_)
            pause(4)
            shot("\(name)-empty")
            app.terminate()
        }
    }

    func testVideo() {
        launch(["-at", "37.7596,-122.4270,300"])
        arrive("San Francisco")
        pause(4)
        let spot = screen((37.7596, -122.4270))
        point(spot.x, spot.y).tap()
        // Either its thumbnail opens it straight away, or the place does, with it inside.
        if !picture.waitForExistence(timeout: 4) {
            large()
            let video = app.scrollViews.buttons.matching(NSPredicate(format: "label == 'December 20, 2026'")).firstMatch
            for _ in 0..<6 where !video.isHittable { app.swipeUp(velocity: .slow) }
            video.tap()
        }
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        pause(4)
        XCTAssertTrue(viewerDate.contains("December 20, 2026"), viewerDate)
        shot("viewer-video")
        point(app.frame.midX, app.frame.midY).tap()
        pause(1.5)
        shot("viewer-video-tapped")
    }
}

// MARK: - Before there's access

/// Runs after PhoneTests: it takes Photos access away from the app, and gives it back through the system's own alerts.
final class PhoneWelcomeTests: XCTestCase {
    private let shots = ProcessInfo.processInfo.environment["SHOTS"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUpWithError() throws { continueAfterFailure = false }

    private func shot(_ name: String) {
        let picture = XCUIScreen.main.screenshot()
        if let shots { try? picture.pngRepresentation.write(to: shots.appending(path: "\(name).png")) }
        let attachment = XCTAttachment(screenshot: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func pause(_ seconds: Double = 1) { RunLoop.current.run(until: .now + seconds) }

    private func ask() -> (XCUIApplication, XCUIElement) {
        let app = XCUIApplication()
        app.resetAuthorizationStatus(for: .photos)
        app.launchArguments = ["-uitest", "-fogRange", "<integer>0</integer>"]
        app.launch()
        let allow = app.buttons["Allow Photos Access"]
        XCTAssertTrue(allow.waitForExistence(timeout: 30), "No welcome screen")
        XCTAssertGreaterThanOrEqual(allow.frame.height, 44)
        XCTAssertTrue(app.staticTexts["Your photos never leave your device."].exists)
        pause(4)
        return (app, allow)
    }

    /// The system's alert, whatever its buttons are called this year.
    private func answer(_ begins: String) {
        let button = springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", begins)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15), "No button beginning “\(begins)”: \(springboard.buttons.allElementsBoundByIndex.map(\.label))")
        pause()
        button.tap()
    }

    /// The system's picker: taps these photos, counting from the newest, then Done.
    private func pick(_ photos: Range<Int>, in app: XCUIApplication) {
        let grid = app.images.matching(identifier: "PXGGridLayout-Info")
        XCTAssertTrue(grid.firstMatch.waitForExistence(timeout: 20), "No photo picker")
        pause(2)
        for i in photos { grid.element(boundBy: i).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        pause()
        app.buttons["Update"].tap()
        pause(3)
    }

    /// Given only some photos, the sheet says so and offers to choose more, with the system's own picker.
    func testLimitedAccess() {
        let (app, allow) = ask()
        allow.tap()
        answer("Select Photos")
        pick(0..<9, in: app)
        let came = app.descendants(matching: .any)["Panel row"].firstMatch.waitForExistence(timeout: 30)
        pause(12)
        shot("limited")
        XCTAssertTrue(came, "The map never came")
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), withVelocity: .slow,
                   thenHoldForDuration: 0.2)
        let more = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Choose More Photos'")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), "Nothing offers more")
        XCTAssertTrue(more.isHittable, "It should show with the sheet halfway")
        pause(2)
        shot("limited-medium")
        more.tap()
        pick(9..<15, in: app)
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        pause(8)
        shot("limited-more")
    }

    func testDeniedThenAllowed() {
        var (app, allow) = ask()
        shot("welcome")
        allow.tap()
        _ = springboard.alerts.firstMatch.waitForExistence(timeout: 15)
        shot("welcome-asking")
        answer("Don")
        let settings = app.buttons["Open Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "No way to Settings")
        XCTAssertTrue(app.staticTexts["Photos access is off for Magrathea."].exists)
        pause()
        shot("welcome-denied")
        settings.tap()
        let preferences = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        XCTAssertTrue(preferences.wait(for: .runningForeground, timeout: 15), "Settings didn't open")
        pause(6)
        shot("welcome-settings")
        preferences.terminate()

        (app, allow) = ask()
        allow.tap()
        answer("Allow Full Access")
        XCTAssertTrue(app.descendants(matching: .any)["Panel row"].firstMatch.waitForExistence(timeout: 60), "The map never came")
        pause(20)
        shot("welcome-allowed")
    }
}

private extension XCUIElement {
    func tapIfThere() { if exists { tap() } }
}
