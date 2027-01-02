import SwiftUI
import DeviceConnectKit
import GuidedTutorialKit
import UniversalSigningKit

/// Settings "Devices" section. Each platform opens its own setup flow, which
/// starts at that platform's requirements instead of the platform chooser.
/// The section is always visible, independent of feature flags.
struct DevicesSettingsSection: View {
    var body: some View {
        Section {
            NavigationLink(destination: DCKConnectDeviceView(initialPlatform: .watchOS)) {
                Label("Apple Watch", systemImage: "applewatch")
            }
            NavigationLink(destination: DCKConnectDeviceView(initialPlatform: .tvOS)) {
                Label("Apple TV", systemImage: "appletv")
            }
            NavigationLink(destination: DCKConnectDeviceView(initialPlatform: .visionOS)) {
                Label("Apple Vision Pro", systemImage: "visionpro")
            }
        } header: {
            Text("Devices")
        } footer: {
            Text("Each device has its own setup and pairing steps. Apple Watch installs through the Watch app on iPhone. Apple TV and Apple Vision Pro need a Mac with Xcode for installation.")
        }
        Section {
            NavigationLink(destination: DCKConnectedDevicesView()) {
                Label("Connected Devices", systemImage: "desktopcomputer")
            }
            NavigationLink(destination: GTKTutorialLibraryView()) {
                Label("Tutorials", systemImage: "play.rectangle")
            }
        }
    }
}

/// Debug flag controls. These flags default to off. Keep them off for release
/// builds until the validation gates pass.
struct DeviceFeatureFlagsView: View {
    @AppStorage(USKFeatureFlags.universalKey) private var universal = false
    @AppStorage(USKFeatureFlags.watchKey) private var watch = false
    @AppStorage(USKFeatureFlags.tvKey) private var tv = false
    @AppStorage(USKFeatureFlags.visionKey) private var vision = false
    @AppStorage(USKFeatureFlags.guidedTutorialKey) private var tutorials = false
    @AppStorage(USKFeatureFlags.experimentalInstallationKey) private var experimental = false

    var body: some View {
        Form {
            Section("Universal Signing") {
                Toggle("UniversalSigningKit", isOn: $universal)
                Toggle("watchOS Signing", isOn: $watch)
                Toggle("tvOS Signing", isOn: $tv)
                Toggle("visionOS Signing", isOn: $vision)
            }
            Section("Device Experience") {
                Toggle("Guided Tutorials", isOn: $tutorials)
            }
            Section {
                Toggle("Experimental Installation", isOn: $experimental)
            } footer: {
                Text("Experimental installation providers stay disabled by default. Only enable flags on a test device.")
            }
        }
        .navigationTitle("Feature Flags")
    }
}
