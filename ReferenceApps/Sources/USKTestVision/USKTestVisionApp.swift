import SwiftUI

@main
struct USKTestVisionApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "visionpro")
                .font(.largeTitle)
            Text("USK Test Vision")
                .font(.title)
            Text("Platform: visionOS")
                .font(.subheadline)
            Text("Ready")
                .font(.headline)
                .foregroundStyle(.green)
        }
        .padding(40)
    }
}
