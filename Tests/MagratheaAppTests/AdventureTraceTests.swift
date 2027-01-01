import Foundation
import MapKit
import MagratheaKit
import Testing
@testable import MagratheaAppLogic

struct AdventureTraceTests {
    @Test func anInterruptedTraceCannotAffectTheNextDay() {
        let first = UUID(), next = UUID()
        var trace = AdventureTrace()
        trace.prepare(first, animate: true)
        #expect(trace.head == 0)
        var changed = trace.start(first, at: 10)
        #expect(changed)
        changed = trace.advance(first, at: 10.75, times: [0, 0.5, 1.5])
        #expect(changed)
        #expect(trace.head == 1.25)

        trace.prepare(next, animate: true)
        changed = trace.advance(first, at: 11, times: [0, 1.5])
        #expect(!changed)
        #expect(trace.head == 0)
        changed = trace.start(next, at: 12)
        #expect(changed)
        trace.prepare(nil, animate: false)
        changed = trace.advance(next, at: 12.5, times: [0, 1.5])
        #expect(!changed)
        #expect(trace.head == nil)
    }

    @Test func onlyOneTracePerOpeningAndNoneWithReduceMotion() {
        let route = UUID()
        var trace = AdventureTrace()
        trace.prepare(route, animate: true)
        var changed = trace.start(route, at: 10)
        #expect(changed)
        changed = trace.start(route, at: 11)
        #expect(!changed)
        changed = trace.advance(route, at: 12, times: [0, 1, 2])
        #expect(changed && trace.head! > 1 && trace.head! < 2, "It slows down toward the end")
        changed = trace.advance(route, at: 13, times: [0, 1, 2])
        #expect(!changed && trace.spark == 0)
        trace.prepare(route, animate: true)
        changed = trace.start(route, at: 14)
        #expect(!changed)
        #expect(trace.head == nil)

        let still = UUID()
        trace.prepare(still, animate: false)
        changed = trace.start(still, at: 15)
        #expect(!changed && trace.head == nil)
    }

    @MainActor
    @Test func dotsWaitForTheirRoutePlaceAcrossSettlingAndZooming() throws {
        let route = UUID()
        var trace = AdventureTrace()
        trace.prepare(route, animate: true)
        #expect(!AdventureTrace.reached(0, through: trace.head))
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        let lines = PhotoLines(map: map)
        lines.revealStops(through: trace.head)
        let origin = MKMapPoint(.init(latitude: 0, longitude: 0))
        func dot(_ place: Double) -> PhotoClusters.Cluster {
            let spot = MKMapPoint(x: origin.x + place * 100, y: origin.y)
            let shot = Photo(id: "\(place)", date: Date(), latitude: spot.coordinate.latitude,
                             longitude: spot.coordinate.longitude, kind: .image)
            return .init(cover: shot, second: nil, center: spot, photos: [shot], radius: 0, rank: Int(place),
                         spots: [spot, MKMapPoint(x: spot.x, y: spot.y + 50)], isRouteDot: true, routePlace: place)
        }
        func shown() throws -> Int {
            let layer = try #require(lines.layer?.sublayers?.last as? CAShapeLayer)
            var count = 0
            layer.path?.applyWithBlock { if $0.pointee.type == .moveToPoint { count += 1 } }
            return count
        }
        lines.showStops([dot(0), dot(1)])
        #expect(try shown() == 0)
        _ = trace.start(route, at: 1)
        _ = trace.advance(route, at: 1.5, times: [0, 1, 2])
        lines.revealStops(through: trace.head)
        #expect(try shown() == 1)
        // Settling at a different zoom can regroup a photo or bring another one into view.
        map.setRegion(MKCoordinateRegion(center: origin.coordinate, latitudinalMeters: 500, longitudinalMeters: 500),
                      animated: false)
        lines.showStops([dot(0.25), dot(0.75), dot(1)])
        #expect(try shown() == 1)
        #expect(!AdventureTrace.reached(0.75, through: trace.head))
        _ = trace.advance(route, at: 2, times: [0, 1, 2])
        lines.revealStops(through: trace.head)
        #expect(try shown() == 3)
    }
}
