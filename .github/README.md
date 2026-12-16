# Portal

[![GitHub Release](https://img.shields.io/github/v/release/WSF-Team/Portal?include_prereleases)](https://github.com/WSF-Team/Portal/releases)
[![GitHub Downloads](https://img.shields.io/github/downloads/WSF-Team/Portal/total)](https://github.com/WSF-Team/Portal/releases)
[![GitHub License](https://img.shields.io/github/license/WSF-Team/Portal)](https://github.com/WSF-Team/Portal/blob/main/LICENSE)

Portal is an on-device iOS app signer and installer. Import an app and a developer certificate, sign the app on your device, and install it without a computer.

## Features

- Sign and install `.ipa` and `.tipa` files directly on device.
- Browse and download apps from [AltStore-compatible sources](https://faq.altstore.io/distribute-your-apps/make-a-source#apps).
- Add a source by pasting its URL or importing a list from the clipboard.
- Manage certificates and view their details, entitlements and expiry.
- Change signing options per app: name, bundle identifier, version, icon, appearance and file sharing.
- Inject `.deb` and `.dylib` tweaks using [ElleKit](https://github.com/tealbathingsuit/ellekit).
- See when an installed app has a newer version in its source.
- Get notified in the app when a new Portal release is published.
- No tracking and no analytics.

## Download

Get the latest `Portal.ipa` from the [releases page](https://github.com/WSF-Team/Portal/releases/latest).

To receive updates through a source, add this URL in Portal or any AltStore-compatible app:

```
https://raw.githubusercontent.com/WSF-Team/Portal/main/app-repo.json
```

## Requirements

- iOS 16.0 or later
- A developer certificate (`.p12`) and its provisioning profile (`.mobileprovision`)

## Building

You need Xcode 16 or later.

```sh
git clone https://github.com/WSF-Team/Portal --recursive
cd Portal
open Portal.xcworkspace
```

To build an unsigned `.ipa` from the command line:

```sh
make iphoneos
```

The package is written to `packages/Portal.ipa`.

## Project layout

| Path | Contents |
| --- | --- |
| `Portal/` | The app: views, storage, signing and install handlers |
| `AltSourceKit/` | Models and decoding for AltStore-style sources |
| `NimbleKit/` | Shared SwiftUI views and extensions |
| `Zsign/` | On-device signing (submodule) |
| `IDeviceKitten/` | Device communication used for installing (submodule) |
| `app-repo.json` | The source feed for Portal itself |
| `version.json` | Latest version, used as a fallback by the in-app update check |

## Releases and updates

Releases are published at [WSF-Team/Portal/releases](https://github.com/WSF-Team/Portal/releases). The app checks the latest release on launch and offers to open it when a newer version exists. Publishing a release runs a workflow that updates `app-repo.json` and `version.json` on `main`.

## Translating

All strings are in `Portal/Resources/Localizable.xcstrings`. Open the file in Xcode to add or edit a language. See the [contributing guide](./CONTRIBUTING.md) before opening a pull request.

## Documentation

- [How it works](./HOW_IT_WORKS.md)
- [Contributing](./CONTRIBUTING.md)
- [Code of conduct](./CODE_OF_CONDUCT.md)

## Acknowledgements

- [idevice](https://github.com/jkcoxson/idevice) - communication with `installd`
- [Zsign](https://github.com/zhlynn/zsign) - on-device signing
- [Vapor](https://github.com/vapor/vapor) - local HTTP server used for installation
- [*.backloop.dev](https://backloop.dev/) - localhost with a publicly trusted SSL certificate
- [Nuke](https://github.com/kean/Nuke) - image loading and caching
- [LiveContainer](https://github.com/LiveContainer/LiveContainer) - fixes and help
- [Asspp](https://github.com/Lakr233/Asspp) - HTTP server setup code
- [plistworker](https://github.com/palera1n/plistworker) - install manifest hosting

## License

Portal is licensed under the [GPL-3.0 license](https://github.com/WSF-Team/Portal/blob/main/LICENSE). By contributing, you agree to license your contributions under the same terms.
