import MagratheaKit
import SwiftUI

/// Flyby Slideshow: walks photos in chronological order, focusing each on the Atlas map.
@MainActor @Observable
final class Flyby {
    static let interval: Duration = .seconds(4)

    private(set) var isActive = false
    private(set) var isPlaying = false
    private(set) var current: Photo?
    private(set) var position = 0

    private var photos: [Photo] = []
    private weak var atlas: Atlas?
    private var timer: Task<Void, Never>?
    private var preload: Task<Void, Never>?

    var count: Int { photos.count }
    private var isOnLast: Bool { position == photos.count - 1 }

    init() {}

    func start(photos: [Photo], atlas: Atlas) {
        stop()
        let sorted = photos.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
        guard !sorted.isEmpty else { return }
        self.photos = sorted
        self.atlas = atlas
        isActive = true
        isPlaying = true
        show(0)
    }

    func stop() {
        cancelTimer()
        preload?.cancel()
        isActive = false
        isPlaying = false
        current = nil
        position = 0
        photos = []
        atlas = nil
    }

    func checkSlides(in current: [Photo.ID: Photo]) {
        if photos.contains(where: { current[$0.id] != $0 }) { stop() }
    }

    func togglePlayback() {
        guard isActive else { return }
        if isPlaying {
            isPlaying = false
            cancelTimer()
        } else if isOnLast {
            // Replay from the first slide when play is pressed at the end.
            isPlaying = true
            show(0)
        } else {
            isPlaying = true
            scheduleTimer()
        }
    }

    func next() {
        guard isActive, position + 1 < photos.count else { return }
        show(position + 1)
    }

    func previous() {
        guard isActive, position > 0 else { return }
        show(position - 1)
    }

    // MARK: - Private

    private func show(_ index: Int) {
        guard photos.indices.contains(index), let atlas else { return }
        position = index
        current = photos[index]
        atlas.focus(photos[index])
        preload?.cancel()
        let neighbors = [index + 1, index - 1].filter { photos.indices.contains($0) }.map { photos[$0] }
        preload = Task {
            for photo in neighbors {
                guard !Task.isCancelled else { return }
                _ = await PhotoLibrary.image(for: photo.id, pixels: 680, network: true)
            }
        }
        // Autoplay ends on the last slide; the controls remain visible.
        if isOnLast { isPlaying = false }
        scheduleTimer()
    }

    /// Restarts the advance timer so each slide gets a full interval.
    private func scheduleTimer() {
        cancelTimer()
        guard isPlaying, isActive else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: Flyby.interval)
            guard !Task.isCancelled, let self else { return }
            self.advanceAutomatically()
        }
    }

    private func advanceAutomatically() {
        guard isPlaying, isActive else { return }
        show(position + 1)
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }
}

/// Compact floating playback controls for `Flyby`.
struct FlybyControls: View {
    let flyby: Flyby
    @Environment(\.timeZone) private var timeZone

#if os(macOS)
    private static let size = 34.0, height = 46.0
#else
    private static let size = 44.0, height = 52.0
#endif

    var body: some View {
        GlassEffectContainer(spacing: 10) {
#if os(macOS)
            HStack(spacing: 10) {
                which
                transport
            }
#else
            // Side by side, they wouldn't fit a phone.
            VStack(spacing: 8) {
                which
                transport
            }
#endif
        }
    }

    /// Which photo of how many, and when.
    private var which: some View {
        VStack(spacing: 1) {
            if let date = flyby.current?.date {
                Text(date, format: dateStyle)
                    .font(.callout.weight(.medium))
            }
            Text("\(flyby.position + 1) of \(flyby.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 15)
        .frame(height: 46)
        .glassEffect(.night, in: .capsule)
        .accessibilityElement(children: .combine)
    }

    private var transport: some View {
        HStack(spacing: 3) {
            button("Previous", "backward.end.fill", action: flyby.previous)
                .disabled(flyby.position == 0)
                .keyboardShortcut(.leftArrow, modifiers: [])
            button(flyby.isPlaying ? "Pause" : "Play", flyby.isPlaying ? "pause.fill" : "play.fill",
                   action: flyby.togglePlayback)
                .keyboardShortcut(.space, modifiers: [])
            button("Next", "forward.end.fill", action: flyby.next)
                .disabled(flyby.position >= flyby.count - 1)
                .keyboardShortcut(.rightArrow, modifiers: [])
            Divider().frame(height: 16).padding(.horizontal, 2)
            button("Stop", "xmark", action: flyby.stop)
        }
        .padding(.horizontal, 6)
        .frame(height: Self.height)
        .glassEffect(.night, in: .capsule)
    }

    private var dateStyle: Date.FormatStyle {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day().year().hour().minute()
        style.timeZone = timeZone
        return style
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                .frame(width: Self.size, height: Self.size).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }
}
