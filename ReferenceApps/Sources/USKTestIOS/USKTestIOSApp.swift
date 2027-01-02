import SwiftUI

@main
struct USKTestIOSApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "iphone")
                .font(.largeTitle)
            Text("USK Test iOS")
                .font(.title)
            Text("Platform: iOS / iPadOS")
                .font(.subheadline)
            Text("Ready")
                .font(.headline)
                .foregroundStyle(.green)
        }
        .padding()
    }
}
