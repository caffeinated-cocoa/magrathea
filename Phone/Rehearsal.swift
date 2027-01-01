#if DEBUG
import MapKit
import SwiftUI

/// Sets the app up for a picture, from launch arguments. Only in debug builds, for Tools/phone.sh:
/// -sheet medium, -city SanFrancisco, -all, -at 37.77,-122.43,900 (latitude, longitude, meters), -range 12.
struct Rehearsal: ViewModifier {
    let atlas: Atlas
    let list: CityList
    let panel: PanelState
    @State private var done = false

    private func value(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
    }

    func body(content: Content) -> some View {
        content.task(id: list.familiar.isEmpty) {
            guard !done, !list.familiar.isEmpty else { return }
            done = true
            if let months = value("-range").flatMap(Int.init), let window = TimeWindow(rawValue: months) { atlas.streets.window = window }
            try? await Task.sleep(for: .seconds(1))
            if let id = value("-city"), let city = atlas.streets.catalog.cities.first(where: { $0.id == id }) { atlas.open(city) }
            if ProcessInfo.processInfo.arguments.contains("-all") { atlas.openAll(list.visited.map(\.city)) }
            if let at = value("-at")?.split(separator: ",").compactMap({ Double($0) }), at.count == 3 {
                atlas.navigate(to: MKCoordinateRegion(center: .init(latitude: at[0], longitude: at[1]), latitudinalMeters: at[2], longitudinalMeters: at[2]))
            }
            if value("-sheet") == "medium" { panel.level = .medium }
            if value("-sheet") == "large" { panel.level = .large }
        }
    }
}

/// The UI test can't see the neon, so in its runs there's something invisible where each city's light is,
/// and one more that says where the map is.
@MainActor
enum TestMarks {
    static func start(on map: MKMapView, lights: @escaping @MainActor () -> NightLights?) {
        guard ProcessInfo.processInfo.arguments.contains("-uitest") else { return }
        func mark(_ name: String) -> UIView {
            let view = UIView(frame: CGRect(x: 0, y: 0, width: 4, height: 4))
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = true
            view.accessibilityIdentifier = name
            map.addSubview(view)
            return view
        }
        let bounds = mark("Map bounds")
        var dots: [City.ID: UIView] = [:]
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak map] timer in
            MainActor.assumeIsolated {
                guard let map else { return timer.invalidate() }
                let top = map.convert(.zero, toCoordinateFrom: map)
                let bottom = map.convert(CGPoint(x: map.bounds.maxX, y: map.bounds.maxY), toCoordinateFrom: map)
                bounds.accessibilityValue = [bottom.latitude, top.longitude, top.latitude, bottom.longitude].map { String(format: "%.4f", $0) }.joined(separator: ",")
                for city in lights()?.cities ?? [] {
                    let point = map.convert(city.region.center, toPointTo: map)
                    let view = dots[city.id] ?? mark("Dot \(city.id)")
                    dots[city.id] = view
                    view.center = point
                    view.isHidden = !map.bounds.contains(point)
                }
            }
        }
    }
}
#endif
