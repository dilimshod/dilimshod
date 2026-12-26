import SwiftUI

@main
struct M3UPlayerApp: App {
    @State private var store = PlaylistStore()

    var body: some Scene {
        WindowGroup {
            PlaylistsView().environment(store)
        }
    }
}
