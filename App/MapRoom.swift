#if os(macOS)
import MapKit

/// The part of the map you can see: all of it but what's under the sidebar and the toolbar, and a panel if one's open.
/// Anything that has to fit beside a panel is worked out here.
struct MapRoom {
    /// The whole map view.
    let size: CGSize
    /// What the sidebar and toolbar cover: the map's safe area, which MapKit already keeps clear of them.
    let insets: NSEdgeInsets
    /// A panel and the gaps on both sides of it.
    static let panel = PlacePanel.width + 16

    func leading(_ width: CGFloat) -> MapRoom {
        MapRoom(size: size, insets: .init(top: insets.top, left: width, bottom: insets.bottom, right: insets.right))
    }

    /// In the map's points, from its top left.
    func visible(besidePanel: Bool) -> CGRect {
        let left = insets.left + (besidePanel ? Self.panel : 0)
        return CGRect(x: left, y: insets.top, width: size.width - left - insets.right, height: size.height - insets.top - insets.bottom)
    }

    /// The width over the height of what's in sight, which a city's region is chosen for.
    func shape(besidePanel: Bool) -> Double {
        let clear = visible(besidePanel: besidePanel)
        return clear.height > 0 && clear.width > 0 ? clear.width / clear.height : 0.92
    }

    /// The region to ask the map for so that `region` fills what's in sight, beside any panel. MapKit fits what it's asked for
    /// between the sidebar and the window's edge, so this reaches farther west, and farther out only if it has to.
    func framing(_ region: MKCoordinateRegion, besidePanel: Bool = true) -> MKCoordinateRegion {
        let all = visible(besidePanel: false), clear = visible(besidePanel: besidePanel)
        guard clear.width > 100, clear.height > 100 else { return region }
        let world = MKMapSize.world.width, middle = region.center, half = region.span.latitudeDelta / 2
        let center = MKMapPoint(middle)
        let north = MKMapPoint(CLLocationCoordinate2D(latitude: min(85, middle.latitude + half), longitude: middle.longitude)).y
        let south = MKMapPoint(CLLocationCoordinate2D(latitude: max(-85, middle.latitude - half), longitude: middle.longitude)).y
        // Map points to a screen point.
        let scale = max(region.span.longitudeDelta / 360 * world / clear.width, (south - north) / clear.height)
        let x = wrappedX(center.x - (clear.midX - all.midX) * scale), y = (north + south) / 2
        // MapKit puts the center in the middle of the view, which from a few states away isn't the middle of the latitudes.
        // How tall it takes a span to be varies too, so ask for a little less and the width decides.
        let here = MKMapPoint(x: x, y: y).coordinate
        return MKCoordinateRegion(center: here, span: .init(latitudeDelta: 0.9 * min(180, all.height * scale / world * 360 * cos(here.latitude * .pi / 180)),
                                                            longitudeDelta: all.width * scale / world * 360))
    }
}

extension MapRoom {
    @MainActor init?(_ map: MKMapView) {
        guard !map.bounds.isEmpty else { return nil }
        self.init(size: map.bounds.size, insets: map.safeAreaInsets)
    }
}
#endif
