# LegacyKit

LegacyKit is a local Swift package that gives the Portal IPA signer the
ability to **analyze, prepare, package, and execute** legacy 32-bit iOS
applications on modern ARM64 devices (execution requires the Rust runtime
core — see "Building the runtime core" below; a stub keeps everything else
working without it).

It is built on the open-source [iDared32bit](https://github.com/iDared32bit-emu/iDared32bit)
emulator (a touchHLE fork, MPL-2.0), vendored under `Runtime/Upstream/`.

## What works today

| Capability | Status |
|---|---|
| Mach-O parsing (thin + fat/universal) | ✅ Implemented & tested |
| Architecture detection (ARMv6/v7/v7s/ARM64/ARM64e) | ✅ Implemented & tested |
| Compatibility analysis & structured verdicts | ✅ Implemented & tested |
| IPA inspection & path-traversal-safe extraction | ✅ Implemented & tested |
| Compatibility-host IPA generation (`LKIPABuilder`) | ✅ Implemented (needs host binary) |
| In-signer guest resource embedding | ✅ Implemented |
| SwiftUI "Legacy App Support" UI + signing toggle | ✅ Implemented |
| ARM32 interpreter execution (Rust core) | ⚠️ Requires `Scripts/build-xcframework.sh` |
| Standalone host app execution | ⚠️ Requires runtime + host build |

## Layout

```
LegacyKit/
├── Package.swift                  SwiftPM manifest (runtime binary target, stub committed)
├── Sources/
│   ├── LegacyKit/                 Public façade: analyze / checkCompatibility / prepare
│   ├── LegacyCore/                Mach-O parser, arch detection, compatibility analyzer
│   ├── LegacyPackaging/           IPA extraction, ZIP writer, host-IPA builder
│   ├── LegacyRuntime/             Runtime lifecycle API + on-demand assets installer
│   └── LegacyRuntimeC/            C FFI header (legacykit_runtime.h)
├── Runtime/
│   ├── Upstream/                  Vendored iDared32bit (Rust) sources @ pinned rev
│   ├── ffi/legacykit_ffi.rs       FFI shim injected into the Rust crate at build time
│   ├── host/CompatibilityHost.m   Minimal ARM64 host executable source
│   ├── Resources/                 Runtime assets (dylibs/fonts/host) — NOT bundled in Portal;
│   │                              downloaded on demand from LegacyKit-Runtime
│   ├── VERSION                    Upstream pin record
│   └── build/                     Cargo output (git-ignored)
├── Resources/                     (reserved)
├── Scripts/                       build-runtime / build-xcframework / build-host /
│                                  update-upstream / validate-runtime
├── Tests/LegacyKitTests/          XCTest suite (16 tests, all passing)
├── LICENSES/                      Upstream + vendored license notices
└── *.md                           Documentation set
```

## Quick start

```swift
import LegacyKit

// Analyze an IPA
let analysis = try await LegacyKit.analyze(ipaAt: ipaURL)
print(analysis.compatibility.status)   // .native / .supported / .partiallySupported / .unsupported / .unknown

// Prepare for execution (in-signer embedding mode)
let prepared = try await LegacyKit.prepare(ipaAt: ipaURL, configuration: .default)

// Runtime lifecycle (requires the real runtime core)
let runtime = LegacyRuntime()
try await runtime.load(applicationAt: appBundleURL)
try await runtime.start()
runtime.stop()
```

## Building the runtime core

The Rust/iDared32bit core is **not** built by SwiftPM. A stub
`Runtime/LegacyCore.xcframework` is kept in place for app builds so Portal
stays small and the runtime is never linked into the app. Build the real core
and publish it to the LegacyKit-Runtime repository:

```bash
cd LegacyKit
./Scripts/build-xcframework.sh   # produces real iOS slices in Runtime/LegacyCore.xcframework
./Scripts/build-host.sh          # produces Runtime/build/host/*/CompatibilityHost
./Scripts/package-runtime.sh     # zips assets + xcframework into Runtime/dist
```

Publish the contents of `Runtime/dist` (plus `Runtime/Resources/host/CompatibilityHost.gz`
as `Runtime/LegacyKitRuntime.zip`) to `dylans2010/LegacyKit-Runtime`. Portal
downloads `Runtime/LegacyKitRuntime.zip` from that repo when the user enables
Legacy App Support (state label: "Installing Assets..."). Do not commit the
real `.a` files or `Runtime/Resources` into Portal; run
`./Scripts/build-stub.sh` before building Portal so it links the stub.

Requirements: `rustup` (targets `aarch64-apple-ios`, `aarch64-apple-ios-sim`,
`x86_64-apple-ios`), `cmake`, Xcode CLT, and ~4 GB free disk. The macOS slice
is intentionally a stub — `LegacyRuntime` reports `runtimeUnavailable` on
macOS.

See `LegacyKitBuild.md` for details.

## Legal

- Upstream runtime: MPL-2.0 (see `LICENSES/MPL-2.0.txt`).
- Guest dylibs/fonts ship their own licenses under `LICENSES/` and
  `Runtime/Upstream/{dylibs,fonts}`.
- LegacyKit never bypasses FairPlay DRM: encrypted executables are reported
  `.unsupported`.
