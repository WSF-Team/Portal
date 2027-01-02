# WatchSigningKit

Standalone Swift package for local Apple Watch app signing and packaging, with a feature-gated SwiftUI interface for Portal. All public types use the `WSK` prefix. Requires iOS 16+ / macOS 13+; Swift tools 5.9; no external dependencies.

## What it does

- Import `.ipa`, `.app`, `.xcarchive` (directory) and `.zip`; classify iOS, iOS+Watch, standalone watch, legacy WatchKit, simulator and unsupported packages.
- Import user-supplied `.p12` certificates and `.mobileprovision` profiles (no issuing, no Apple account, no upload).
- Recursively sign nested bundles in dependency order (dylibs/frameworks/extensions/watch apps before containing app), rewrite bundle identifiers and relationship keys, resolve entitlements against profiles, embed profiles and write CodeDirectory/SuperBlob/CMS signatures.
- Validate resulting signatures and special slots; export signed IPA.
- Maintain a local application library and sanitized diagnostics.
- Provide installation providers: OTA manifest generation (returned to the host to serve), companion guide, with honest capability reporting, and macOS `devicectl` fallback.
- Feature flag `com.Portal.WatchSigningKit.isEnabled` defaults to `false`.

## Quick start

```swift
import WatchSigningKit

let manager = WSKManager()
let package = try await manager.importPackage(at: ipaURL)
let result = try await manager.sign(
    package: package,
    certificateID: certID,       // nil for ad-hoc
    profileUUIDs: nil,           // nil = resolve automatically
    configuration: WSKSigningConfiguration(iphoneDeviceID: phoneUDID, watchDeviceID: watchUDID),
    progress: nil
)
let ipa = try await manager.export(result: result, format: .ipa, to: outURL)
```

SwiftUI: present `WSKMainView()` behind `WSKConfiguration.isEnabled`.

## Build and test

```bash
cd WatchSigningKit
swift build
swift test
```

Current status: build passes; 44 XCTest cases pass on macOS arm64 (Swift 6.4 / Xcode 27.3), including external `openssl cms -verify` verification of generated CMS blobs, `codesign --verify --strict` acceptance of an ad-hoc signed system binary, fat-binary signing, and LC_CODE_SIGNATURE insertion. See `../WatchSigningKit-Testing.md`.

## Honest limits

- **Watch installation from an iPhone-only workflow is blocked**: no public iOS API can install a watchOS app on the paired Watch. Portal can install the iOS companion through its OTA server and guide the system Watch install. Watch installation is marked blocked/unverified and the feature flag stays off.
- Not verified: real Apple-issued certificate chains, `codesign --verify --strict` comparison, physical-device installation/launch, iOS runtime/Keychain behavior, `devicectl` against hardware. Portal compiles for iOS Simulator with the integration, but the app and its UI were not run or viewed.
- Standalone watch apps are not converted into companion apps (refused with reason).
- Profile CMS signature and X.509 `notAfter` are not verified/parsed.

Full docs: `../WatchSigningKit-*.md`, `../Research/WatchSigningKit/*.md`, and `Documentation/` in this folder.
