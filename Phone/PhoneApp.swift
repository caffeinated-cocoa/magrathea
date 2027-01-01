import MagratheaKit
import SwiftUI

@main
struct PhoneApp: App {
    @State private var atlas = PhoneApp.atlas()

    private static func atlas() -> Atlas {
#if DEBUG
        // A made-up library keeps its index to itself.
        if SyntheticLibrary.count != nil {
            let keep = ProcessInfo.processInfo.arguments.contains("-keep")
            let path = keep ? URL.temporaryDirectory.appending(path: "Synthetic.sqlite").path : ":memory:"
            return Atlas(index: try? PhotoIndex(path: path))
        }
#endif
        return Atlas()
    }

    var body: some Scene {
        WindowGroup {
            PhoneExplorer(atlas: atlas)
                // Neon needs the night.
                .preferredColorScheme(.dark)
        }
    }
}
