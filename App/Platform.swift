import SwiftUI
#if os(macOS)
import AppKit

typealias PlatformImage = NSImage
typealias PlatformView = NSView
typealias PlatformColor = NSColor
#else
import UIKit

typealias PlatformImage = UIImage
typealias PlatformView = UIView
typealias PlatformColor = UIColor
#endif

/// The small differences between the Mac and the iPhone.
@MainActor
enum Platform {
    static var reduceMotion: Bool {
#if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
#else
        UIAccessibility.isReduceMotionEnabled
#endif
    }

    /// A tick under your finger as a control moves from one stop to the next.
    static func tick() {
#if os(macOS)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
#else
        UISelectionFeedbackGenerator().selectionChanged()
#endif
    }

    /// On iPhone, asks for a little longer if you switch away in the middle of something. If that isn't enough, the work
    /// pauses with the app and carries on when you're back. Call what this returns when you're done.
    static func keepWorking(_ name: String) -> @MainActor () -> Void {
#if os(macOS)
        return {}
#else
        var task = UIBackgroundTaskIdentifier.invalid
        let done: @MainActor () -> Void = {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(withName: name) { MainActor.assumeIsolated { done() } }
        return done
#endif
    }

    /// Frames per second for fog when nothing else is moving.
    static var restingFrameRate: Int {
#if os(macOS)
        NSApp.isActive ? 20 : 10
#else
        // Easier on the battery when it's asked for, or when the phone is warm.
        let process = ProcessInfo.processInfo
#if DEBUG
        // Simulators have no Low Power Mode to turn on.
        if process.arguments.contains("-lowPower") { return 10 }
#endif
        return process.isLowPowerModeEnabled || process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue ? 10 : 20
#endif
    }
}

extension Image {
    init(platformImage: PlatformImage) {
#if os(macOS)
        self.init(nsImage: platformImage)
#else
        self.init(uiImage: platformImage)
#endif
    }
}

extension PlatformImage {
    /// Draws an image. The origin is at the bottom left on the Mac, and at the top left on iPhone.
    static func drawn(size: CGSize, _ draw: @escaping (CGContext) -> Void) -> PlatformImage {
#if os(macOS)
        NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(context)
            return true
        }
#else
        UIGraphicsImageRenderer(size: size).image { draw($0.cgContext) }
#endif
    }

#if os(macOS)
    var pixels: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
#else
    var pixels: CGImage? { cgImage }
#endif
}

/// Straight up the screen is positive on the Mac, and negative on iPhone.
let upward: CGFloat = {
#if os(macOS)
    1
#else
    -1
#endif
}()

#if os(macOS)
typealias PlatformBezierPath = NSBezierPath

extension NSBezierPath {
    static func rounded(_ rect: CGRect, radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius) }
    static func oval(_ rect: CGRect) -> NSBezierPath { NSBezierPath(ovalIn: rect) }
}
#else
typealias PlatformBezierPath = UIBezierPath

extension UIBezierPath {
    static func rounded(_ rect: CGRect, radius: CGFloat) -> UIBezierPath { UIBezierPath(roundedRect: rect, cornerRadius: radius) }
    static func oval(_ rect: CGRect) -> UIBezierPath { UIBezierPath(ovalIn: rect) }
}

extension UIColor {
    convenience init(srgbRed: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(red: srgbRed, green: green, blue: blue, alpha: alpha)
    }
}

extension UIView {
    var alphaValue: CGFloat {
        get { alpha }
        set { alpha = newValue }
    }

    func displayLink(target: Any, selector: Selector) -> CADisplayLink { CADisplayLink(target: target, selector: selector) }
}
#endif
