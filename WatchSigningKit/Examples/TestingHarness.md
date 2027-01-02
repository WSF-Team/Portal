# Testing Harness (proposed; blocked in this workspace)

## Prerequisites

- iPhone + Apple Watch SE (2nd generation), watchOS 9+, Developer Mode enabled on Watch.
- User-owned Apple Development certificate and development provisioning profiles for the iOS companion, watch app, and any extensions; both iPhone UDID and Watch UDID registered.
- Xcode-built "iOS App with Watch App" `.ipa` (or `.xcarchive`).

## Steps

1. `swift test` in `WatchSigningKit` — automated baseline.
2. Import the real `.ipa` through `WSKMainView` (or `exampleSignWatchApp`).
3. Verify classification: iOS application containing a Watch application; watch architectures include `arm64_32`.
4. Import `.p12` + profiles; enter iPhone and Watch UDIDs manually.
5. Sign. Confirm per-bundle profiles matched, no missing device authorization, entitlements warnings understood.
6. Export the signed IPA. If on macOS, optionally run `codesign --verify --deep --strict` on the extracted app to compare against Apple tooling.
7. Install iOS companion via Portal's OTA server.
8. Observe Watch app > Available Apps; install manually or rely on Automatic App Install.
9. Record: iPhone model/iOS version, Watch model/watchOS version, certificate category, provisioning configuration, package structure, installation method, install outcome, launch outcome, reproducibility.
10. Record the result in `WatchSigningKit-FinalReport.md` and only then consider enabling the feature flag.

Do not mark the installation gate passed without observed physical-device installation and launch.
