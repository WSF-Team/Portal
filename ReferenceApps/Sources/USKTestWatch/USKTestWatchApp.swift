import SwiftUI

@main
struct USKTestWatchApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "applewatch")
                .font(.title2)
            Text("USK Test Watch")
                .font(.headline)
            Text("Platform: watchOS")
                .font(.caption)
            Text("Ready")
                .font(.subheadline)
                .foregroundStyle(.green)
        }
        .padding()
    }
}
