import SwiftUI

@main
struct BenchSpotterApp: App {
    @State private var model: AppModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        // Begun here, not when the first screen shows: "Hey Meta, start Bench Spotter" may open the app with
        // the phone locked and no screen to show. `begin` does its work once.
        Task { await model.begin() }
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .task { await model.begin() }
                .onOpenURL { url in
                    Task { await model.open(url) }
                }
        }
    }
}
