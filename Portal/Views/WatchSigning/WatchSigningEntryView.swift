import SwiftUI
import UniversalSigningKit

/// Portal entry point for the Apple Watch Sideloading feature. The feature is
/// gated by `com.Portal.WatchSigningKit.isEnabled` and stays off by default
/// until the physical-device validation gates pass.
struct WatchSigningEntryView: View {
    @AppStorage(USKConfiguration.featureFlagKey) private var isEnabled: Bool = false

    var body: some View {
        if isEnabled {
            NavigationLink(destination: USKMainView(otaInstallHandler: { result, ipaURL in
                try await WatchSigningInstallationHandler.present(result: result, ipaURL: ipaURL)
            })) {
                Label(.localized("Apple Watch Sideloading"), systemImage: "applewatch")
            }
        }
    }
}
