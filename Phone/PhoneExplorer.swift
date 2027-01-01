import MagratheaKit
import MapKit
import PhotosUI
import SwiftUI

/// Everything is on one map, edge to edge, with a sheet you can pull up, like Maps.
struct PhoneExplorer: View {
    @Bindable var atlas: Atlas
    @State private var list = CityList()
    @State private var panel = PanelState()
    /// Whether Photos has been asked about yet. Without this the welcome screen would flash at every launch.
    @State private var checked = false
    /// The sheet keeps out of the way of Photos' own picker.
    @State private var sheetUp = false
    /// Whether this launch is the one that asks for your photos.
    @State private var asking = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var height
    private static let cardWidth = 340.0
    private var streets: Exploration { atlas.streets }

    var body: some View {
        GeometryReader { geometry in
            let top = geometry.safeAreaInsets.top, bottom = geometry.safeAreaInsets.bottom
            let screen = geometry.size.height + top + bottom
            // In landscape the sheet is a card at the leading side, clear of the island.
            let card = height == .compact, edge = geometry.safeAreaInsets.leading
            let side = card ? max(edge, 8) + Self.cardWidth : 0
            // How much of the bottom of the map the sheet covers when it's at rest. Dragging it doesn't move the map.
            let covered = panel.level == .collapsed ? PhonePanel.cover(type) : PhonePanel.half(screen)
            map
                // Before access, Apple's logo sits above the welcome screen's button rather than behind it.
                // The short card at the side covers the corner with Apple's logo, so that sits above it.
                .environment(\.mapCover, atlas.hasAccess ? card && panel.level != .collapsed ? 0 : covered : card ? 80 : 150)
                .environment(\.mapSide, atlas.hasAccess && panel.level != .collapsed ? side : 0)
                .environment(\.mapCard, side)
                .environment(\.mapPlace, streets.vicinity?.center.coordinate)
                .ignoresSafeArea()
                .overlay(alignment: .top) { StatusBarBlur(height: top) }
                .overlay(alignment: .bottomTrailing) {
                    if atlas.hasAccess, !atlas.flyby.isActive {
                        AbovePanel(state: panel, screen: screen, bottom: bottom, limit: screen * 0.6, card: card) {
                            TimeControl(window: Bindable(streets).window)
                        }
                        .padding(.trailing, 16)
                        .ignoresSafeArea(.keyboard)
                    }
                }
                .overlay(alignment: .bottom) {
                    if atlas.flyby.isActive {
                        AbovePanel(state: panel, screen: screen, bottom: bottom, limit: screen * 0.6, card: card) {
                            FlybyControls(flyby: atlas.flyby)
                                .environment(\.timeZone, atlas.flyby.current.map(atlas.timeZone) ?? .current)
                                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        }
                        .padding(.leading, card ? Self.cardWidth : 0)
                    }
                }
                .overlay(alignment: .top) {
                    if atlas.flyby.isActive, let photo = atlas.selection {
                        PhotoCard(photo: photo).id(photo.id).environment(\.timeZone, atlas.timeZone(for: photo)).padding(.top, 8).padding(.leading, card ? Self.cardWidth : 0)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if card, sheetUp, atlas.hasAccess {
                        SideCard(atlas: atlas, list: list, state: panel, width: Self.cardWidth,
                                 short: PhonePanel.row(type), tall: geometry.size.height - 16)
                            .modifier(ProblemAlert(atlas: atlas))
                            .padding(.leading, edge > 0 ? 0 : 8)
                            .padding(.bottom, bottom > 0 ? 0 : 8)
                    }
                }
                .onChange(of: card, initial: true) { panel.card = card }
        }
        .modifier(ViewerCover(atlas: atlas, panel: panel))
        .overlay {
            if checked, !atlas.hasAccess { Welcome(atlas: atlas) }
        }
        .task(id: atlas.hasAccess) {
            guard atlas.hasAccess else { return sheetUp = false }
            @MainActor func picking() -> Bool { UIApplication.shared.root?.presentedViewController is PHPickerViewController }
            // Choosing "Select Photos" brings up Photos' picker a few seconds after access is given. It's already on the
            // way, and a sheet asked for in the meantime never comes up, so wait for it to come and go.
            if asking, atlas.access == .limited {
                var waited = 0
                while !picking(), waited < 40 {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    waited += 1
                }
                while picking() {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
            }
            sheetUp = true
        }
        .sheet(isPresented: Binding(get: { sheetUp && atlas.hasAccess && height != .compact }, set: { _ in })) {
            sheet
        }
        .task(id: streets.source(for: atlas)) { await streets.load(atlas) }
        .task(id: streets.display) { await streets.render() }
        .task(id: atlas.libraryVersion) {
            await list.findFamiliar(atlas)
            // A phone can't keep many cities ready.
            await streets.prepare(list.familiar.prefix(2).map(\.city), in: atlas)
        }
        .task(id: list.coverRequest(atlas)) { await list.findCovers(atlas) }
        .onChange(of: streets.cutoff) { withAnimation(.smooth(duration: 0.35)) { list.arrange(atlas) } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            streets.reference = .now
        }
        .onAppear {
            atlas.activate()
            checked = true
            asking = atlas.access == .notDetermined
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { atlas.activate() }
        }
        .onChange(of: streets.vicinity == nil) { _, closed in
            if closed { panel.placeClosed() }
        }
        .onChange(of: atlas.selection) { _, photo in
            if atlas.flyby.isActive && atlas.flyby.current != photo { atlas.flyby.stop() }
        }
        // Watching it play, you aren't touching the screen.
        .onChange(of: atlas.flyby.isPlaying) { _, playing in UIApplication.shared.isIdleTimerDisabled = playing }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            // Nothing on screen goes: the thumbnails showing hold on to their pictures.
            streets.saveMemory()
            PhotoLibrary.forgetThumbnails()
        }
#if DEBUG
        .modifier(Rehearsal(atlas: atlas, list: list, panel: panel))
        .onAppear { Meter.start(atlas: atlas, panel: panel) }
#endif
    }

    private var map: some View {
        PhotoMap(photos: atlas.mapPhotos, revision: atlas.mapRevision,
                 selection: atlas.selection, target: atlas.target, showPhotos: atlas.hasAccess,
                 streetLayer: streets.overlay, lights: streets.lights, since: streets.cutoff,
                 onPlace: { point, radius in
            atlas.selection = nil
            streets.select(around: point, radius: radius)
            guard let spot = streets.vicinity else { return nil }
            panel.showPlace()
            return spot.area
        }, onGroup: { group in
            atlas.selection = nil
            streets.select(group)
            panel.showPlace()
        }, onLight: { city in
            panel.toMap()
            atlas.open(city)
        }, onBounds: atlas.moved, onPick: { photo, origin in
            atlas.view(photo, from: origin)
        }, onGlance: { _, _ in }, onFlight: { atlas.isFlying = $0 })
    }

    private var sheet: some View {
        let collapsed = PresentationDetent.height(PhonePanel.rest(type))
        let detent = Binding<PresentationDetent> {
            switch panel.level {
            case .collapsed: collapsed
            case .medium: .medium
            case .large: .large
            }
        } set: {
            panel.level = $0 == .large ? .large : $0 == .medium ? .medium : .collapsed
        }
        return PhonePanel(atlas: atlas, list: list, state: panel)
            .presentationDetents([collapsed, .medium, .large], selection: detent)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationDragIndicator(.visible)
            .interactiveDismissDisabled()
            .preferredColorScheme(.dark)
            // Alerts can't come from behind a sheet.
            .modifier(ProblemAlert(atlas: atlas))
    }
}

private struct ProblemAlert: ViewModifier {
    let atlas: Atlas

    func body(content: Content) -> some View {
        content.alert("Couldn’t update your map", isPresented: Binding(
            get: { atlas.problem != nil },
            set: { if !$0 { atlas.problem = nil } }
        )) {
            Button("Try Again") { atlas.refresh() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(atlas.problem ?? "") }
    }
}

/// The sheet in landscape: a card with the short row, which opens to the full height of the screen, as in Maps.
private struct SideCard: View {
    let atlas: Atlas
    let list: CityList
    let state: PanelState
    let width: CGFloat, short: CGFloat, tall: CGFloat
    private static let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)

    private var open: Bool { state.level != .collapsed }

    var body: some View {
        PhonePanel(atlas: atlas, list: list, state: state)
            .frame(width: width, height: open ? max(short, tall) : short, alignment: .top)
            .clipShape(Self.shape)
            .glassEffect(.regular, in: Self.shape)
            .overlay(alignment: .top) {
                Button { state.level = open ? .collapsed : .medium } label: {
                    Capsule().fill(.tertiary)
                        .frame(width: 36, height: 5)
                        .padding(.top, 5)
                        .frame(width: 88, height: 20, alignment: .top)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "Collapse" : "Expand")
            }
            // Flick it open or shut. Once open, dragging down belongs to the list, unless it starts at the top.
            .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { drag in
                let move = drag.translation
                guard abs(move.height) > abs(move.width) else { return }
                if move.height < -30, !open { state.level = .medium }
                else if move.height > 30, drag.startLocation.y < 70 { state.level = .collapsed }
            })
            .animation(.snappy(duration: 0.3), value: open)
            .environment(\.colorScheme, .dark)
    }
}

extension UIApplication {
    /// What everything else is presented over.
    var root: UIViewController? { connectedScenes.compactMap { $0 as? UIWindowScene }.compactMap(\.keyWindow).first?.rootViewController }
}

/// Keeps the time and battery legible over the map, and fades into it.
private struct StatusBarBlur: View {
    let height: CGFloat

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .mask { LinearGradient(stops: [.init(color: .black, location: 0.45), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            .frame(height: height > 0 ? height + 14 : 0)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Rides just above the sheet, and fades once that fills the screen. It's a view of its own
/// so that dragging the sheet doesn't update the map.
private struct AbovePanel<Content: View>: View {
    let state: PanelState
    let screen: CGFloat, bottom: CGFloat, limit: CGFloat
    /// With the sheet at the side, nothing to ride above.
    let card: Bool
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let covered = card ? 0 : max(screen - state.top, PhonePanel.cover(type))
        content
            .padding(.bottom, max(0, min(covered, limit) - bottom) + 10)
            .opacity(covered > limit ? 0 : 1)
            .allowsHitTesting(covered <= limit)
            .accessibilityHidden(true, isEnabled: covered > limit)
            .animation(.easeOut(duration: 0.15), value: covered > limit)
    }
}
