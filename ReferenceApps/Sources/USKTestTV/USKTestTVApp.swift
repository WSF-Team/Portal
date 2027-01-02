import SwiftUI

@main
struct USKTestTVApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "appletv")
                .font(.largeTitle)
            Text("USK Test TV")
                .font(.title)
            Text("Platform: tvOS")
                .font(.subheadline)
            Text("Ready")
                .font(.headline)
                .foregroundStyle(.green)
        }
        .padding()
    }
}
