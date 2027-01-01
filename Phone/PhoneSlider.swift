import SwiftUI

/// The time range on iPhone: a small piece of glass that says how far back you're looking, and grows into the
/// stretchy slider while you hold it and drag. Up is farther back, as on the Mac.
struct TimeControl: View {
    @Binding var window: TimeWindow
    /// The slider stays up for a moment after you let go, or longer after a tap.
    @State private var open = false
    @State private var closing: Task<Void, Never>?
    /// Where on the slider your finger is pulling, while it's down.
    @GestureState(resetTransaction: Transaction(animation: .spring(duration: 0.5, bounce: 0.55))) private var held: Double?
    /// Where on the slider the drag began, and how far the handle goes for each point your finger moves.
    @State private var anchor: Double?
    @State private var gain = 1.0
    /// The top of the slider on screen.
    @State private var top = 0.0

    private static let step = 25.0, inset = 22.0
    /// Dragging from the small control, this much finger moves one stop. It sits low on the screen,
    /// and all the way from "All Time" to "Month" has to fit under it.
    private static let reach = 17.0
    private static let stops = TimeWindow.allCases
    private static let height = inset * 2 + step * Double(stops.count - 1)
    private static let width = TimeSlider.width

    private var index: Int { Self.stops.firstIndex(of: window) ?? 0 }
    private static func y(_ index: Int) -> Double { height - inset - Double(index) * step }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if open {
                slider.transition(.scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
            } else {
                label.transition(.opacity)
            }
        }
        .frame(minWidth: Self.width, minHeight: 48, alignment: .bottomTrailing)
        .contentShape(.rect)
        .gesture(drag)
        .animation(.spring(duration: 0.32, bounce: 0.2), value: open)
        .accessibilityElement()
        .accessibilityLabel("Time range")
        .accessibilityValue(window.description)
        .accessibilityIdentifier("Time range")
        .accessibilityAdjustableAction { pick(index + ($0 == .increment ? 1 : -1)) }
    }

    private var label: some View {
        HStack(spacing: 6) {
            Text(window == .lifetime ? window.span : "Past \(window.span)")
                .font(.system(size: 16, weight: .semibold))
                .contentTransition(.numericText())
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.55))
        }
        .foregroundStyle(.white)
        .fixedSize()
        .padding(.horizontal, 17)
        .frame(height: 48)
        .glassEffect(.night.interactive(), in: .capsule)
    }

    /// The Mac's slider, with its value beside the handle.
    private var slider: some View {
        let stretch = TimeSlider.stretch(held), tall = Self.height + abs(stretch)
        let wide = Self.width - abs(stretch) * 0.22
        let rest = Self.y(index)
        let tug = held.map { (min(max($0, Self.inset), Self.height - Self.inset) - rest) * 0.55 } ?? 0
        let spread = tall / Self.height, handle = (rest + tug) * spread
        return ZStack {
            ForEach(Self.stops.indices, id: \.self) { stop in
                Capsule().fill(.white.opacity(stop <= index ? 0.75 : 0.28))
                    .frame(width: 14, height: 2)
                    .position(x: wide / 2, y: Self.y(stop) * spread)
            }
            Capsule().fill(.white)
                .frame(width: held == nil ? 28 : 31 - abs(tug) * 0.35, height: held == nil ? 7 : 9 + abs(tug) * 0.55)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .position(x: wide / 2, y: handle)
        }
        .frame(width: wide, height: tall)
        .glassEffect(.night, in: .rect(cornerRadius: 17))
        .overlay(alignment: .topTrailing) {
            VStack(spacing: -1) {
                if window != .lifetime {
                    Text("Past").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                }
                Text(window.span).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).contentTransition(.numericText())
            }
            .fixedSize()
            .padding(.horizontal, 15)
            .frame(height: 48)
            .glassEffect(.night, in: .rect(cornerRadius: 16))
            // Well clear of your thumb.
            .offset(x: -wide - 16, y: handle - 24)
        }
        // The frame stays put, so the stretch never moves what your finger is measured against.
        .frame(width: Self.width, height: Self.height, alignment: stretch < 0 ? .bottom : .top)
        .onGeometryChange(for: Double.self) { $0.frame(in: .global).minY } action: { top = $0 }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($held) { drag, y, transaction in
                guard abs(drag.translation.height) > 3 || y != nil else { return }
                y = (anchor ?? Self.y(index)) + drag.translation.height * gain
                transaction.animation = .interactiveSpring(duration: 0.18)
            }
            .onChanged { drag in
                closing?.cancel()
                if anchor == nil {
                    // On the slider itself, you pick what you touch. From the small control, you move what's there.
                    anchor = open ? min(max(0, drag.startLocation.y - top), Self.height) : Self.y(index)
                    gain = open ? 1 : Self.step / Self.reach
                    if !open { Platform.tick() }
                    open = true
                }
                guard let anchor else { return }
                let y = anchor + drag.translation.height * gain
                pick(Int(((Self.height - Self.inset - y) / Self.step).rounded()))
            }
            .onEnded { drag in
                anchor = nil
                // A tap leaves it up long enough to use.
                close(after: abs(drag.translation.height) < 4 ? 3 : 0.6)
            }
    }

    private func close(after seconds: Double) {
        closing?.cancel()
        closing = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { open = false }
        }
    }

    private func pick(_ stop: Int) {
        let next = Self.stops[min(max(0, stop), Self.stops.count - 1)]
        guard next != window else { return }
        Platform.tick()
        withAnimation(.snappy(duration: 0.25)) { window = next }
    }
}
