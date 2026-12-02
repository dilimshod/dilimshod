import simd
import SwiftUI

@main
struct Skan3DApp: App {
    @StateObject private var library = ScanLibrary()
    var body: some Scene {
        WindowGroup {
            GalleryView()
                .environmentObject(library)
                .preferredColorScheme(.dark)
                .tint(Color(red: 0.21, green: 0.82, blue: 0.48))
        }
    }
}
