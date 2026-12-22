# Portal

[![GitHub Release](https://img.shields.io/github/v/release/WSF-Team/Portal?include_prereleases)](https://github.com/WSF-Team/Portal/releases)
[![GitHub Downloads](https://img.shields.io/github/downloads/WSF-Team/Portal/total)](https://github.com/WSF-Team/Portal/releases)
[![GitHub License](https://img.shields.io/github/license/WSF-Team/Portal)](https://github.com/WSF-Team/Portal/blob/main/LICENSE)

Portal lets you browse, sign and install iOS apps on your device. Download an app from an [AltStore-compatible source](https://faq.altstore.io/developers/make-a-source) or import a local `.ipa` or `.tipa` file.

## Screenshots

| Sources | Source catalog | App details | Library |
| :---: | :---: | :---: | :---: |
| ![Sources showing 47 apps across repositories](../assets/sources.png) | ![News and apps in SideStore Team Picks](../assets/source.png) | ![StikNES with its version, screenshots and Get button](../assets/app.png) | ![Five downloaded apps ready to sign in Library](../assets/library.png) |

## Get Portal

Download [the latest Portal.ipa](https://github.com/WSF-Team/Portal/releases/latest) for iOS 16.0 or later. To sign apps, import a developer certificate (`.p12`) and its provisioning profile (`.mobileprovision`).

Portal includes the official repository by default. To add it to another AltStore-compatible app, copy the source URL below.

```
https://raw.githubusercontent.com/WSF-Team/Portal/main/repo.json
```

## Using Portal

### Add sources

Open **Sources** and tap **+**. Choose a featured source or paste a source URL. To add several at once, copy their URLs, one per line, and tap **Import**.

### Download and sign apps

1. Open a source or choose **All Repositories** to browse every source together.
2. Tap an app to review its details, then tap **Get**.
3. In **Library → Unsigned**, tap **Sign**. Choose your certificate and adjust the app's settings.
4. Open **Library → Signed** and tap **Install**.

### App management

- Check certificate details, entitlements and expiration dates.
- Customize the name, bundle identifier, version, icon, appearance and file sharing for each app.
- Inject `.deb` and `.dylib` tweaks using [ElleKit](https://github.com/tealbathingsuit/ellekit).
- Check for app updates in Library and get notified in Portal when a new release is available.

Portal uses no tracking or analytics.

## Development

### Build from source

You need Xcode 16 or later.

```sh
git clone https://github.com/WSF-Team/Portal --recursive
cd Portal
open Portal.xcworkspace
```

Build an unsigned `.ipa` from the command line with the build script.

```sh
./build-ipa.sh
```

The package is written to `packages/Portal.ipa`.

### Project layout

| Path | Contents |
| --- | --- |
| `Portal/` | Views, storage, signing and installation handlers |
| `AltSourceKit/` | Models and decoding for AltStore-style sources |
| `NimbleKit/` | Shared SwiftUI views and extensions |
| `Zsign/` | On-device signing (submodule) |
| `IDeviceKitten/` | Device communication used for installing (submodule) |
| `repo.json` | The source feed for Portal itself |
| `version.json` | Latest version, used as a fallback by the in-app update check |

### Releases and updates

Releases are published at [WSF-Team/Portal/releases](https://github.com/WSF-Team/Portal/releases). The app checks the latest release on launch and offers to open it when a newer version exists. Publishing a release runs a workflow that updates `repo.json` and `version.json` on `main`.

### Translating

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
