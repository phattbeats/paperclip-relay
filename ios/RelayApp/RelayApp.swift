import SwiftUI

@main
struct RelayApp: App {
    @StateObject private var session = SessionStore()
    /// The app's single state owner. The reader, the decision queue, the run
    /// inspector and every Ops pane read from it; no view keeps a second
    /// copy of board data.
    @StateObject private var relay = RelayStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(relay)
                .tint(Color.accentColor)
        }
    }
}
