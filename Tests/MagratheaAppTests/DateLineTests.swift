import MapKit
import Testing
@testable import MagratheaAppLogic

/// The map says where it is in one copy of the world, so a view across the date line runs past the end of it.
struct DateLineTests {
    let world = MKMapSize.world.width

    /// Honolulu is just past the line and Suva just short of it.
    @Test func placesLandOnTheViewFromEitherSide() {
        let hawaii = MKMapPoint(.init(latitude: 19.7, longitude: -155.5)), fiji = MKMapPoint(.init(latitude: -18.1, longitude: 178.4))
        let width = world / 4, scale = 1_000 / width
        // Centered on the line, counted from the end of the world as MapKit does, from before its start, and from far off.
        for start in [world - width / 2, -width / 2, 2 * world - width / 2] {
            let rect = MKMapRect(x: start, y: hawaii.y - width / 2, width: width, height: width)
            let east = rect.point(of: hawaii, scale: scale), west = rect.point(of: fiji, scale: scale)
            #expect(abs(east.x - (500 + (hawaii.x) * scale)) < 0.001)
            #expect(abs(west.x - (500 - (world - fiji.x) * scale)) < 0.001)
            #expect(abs(east.y - 500) < 0.001)
        }
        // A view of the Pacific that starts west of the line, as when Hawaii is on screen beside California.
        let pacific = MKMapRect(x: world * 0.98, y: hawaii.y - width / 2, width: width, height: width)
        let shown = pacific.point(of: hawaii, scale: scale)
        #expect(shown.x > 0 && shown.x < 1_000)
        // Fiji is on it too, on the other side of the line.
        #expect(pacific.shows(hawaii) && pacific.shows(fiji))
        #expect(!pacific.offsetBy(dx: world / 4, dy: 0).shows(fiji))
        #expect(MKMapRect(x: -width / 2, y: fiji.y - 1, width: width, height: 2).shows(fiji))
    }

    /// The map keeps a view's left edge within one world, so it leaps as the edge crosses the line.
    @Test func theFogCarriesOnAcrossTheLine() {
        var ground = Ground()
        let width = world / 16
        func look(_ left: Double) -> Double { ground.x(of: MKMapRect(x: left, y: 0, width: width, height: width)) }
        // Anywhere else it's the map's own number, exactly.
        #expect(look(world * 0.98) == world * 0.98)
        #expect(look(world * 0.999) == world * 0.999)
        // Eastward over the line and back.
        #expect(abs(look(world * 0.001) - world * 1.001) < 1)
        #expect(abs(look(world * 0.03) - world * 1.03) < 1)
        #expect(abs(look(world * 0.002) - world * 1.002) < 1)
        #expect(look(world * 0.999) == world * 0.999)
        // Over again, then somewhere far off.
        _ = look(world * 0.001)
        #expect(look(world * 0.4) == world * 0.4)
    }
}
