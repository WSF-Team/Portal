import SwiftUI
import UniversalSigningKit
import GuidedTutorialKit

// MARK: - Flow stage

public enum DCKConnectStage: Int, CaseIterable, Sendable {
    case choosePlatform
    case requirements
    case tutorial
    case preparation
    case localNetwork
    case discovery
    case selection
    case pairing
    case connecting
    case capabilities
    case result
}

public enum DCKFlowResult: Equatable, Sendable {
    case installationAvailable
    case connectedLimited(String)
    case awaitingAuthorization(String)
    case macRequired(String)
    case unsupported(String)
    case failed(String)

    public var title: String {
        switch self {
        case .installationAvailable: return "Device Connected — Installation Available"
        case .connectedLimited: return "Device Connected — Limited Capabilities"
        case .awaitingAuthorization: return "Authorization Required"
        case .macRequired: return "Mac-Assisted Installation Required"
        case .unsupported: return "Connection Not Supported"
        case .failed: return "Connection Failed"
        }
    }
}

/// Main Connect Device guided experience. Uses live providers by default; pass
/// `DCKManager.mock(scenario:)` in tests or labeled demonstrations.
public struct DCKConnectDeviceView: View {
    @StateObject private var manager: DCKManager
    @State private var stage: DCKConnectStage = .choosePlatform
    @State private var selectedDevice: DCKDevice?
    @State private var flowResult: DCKFlowResult?
    @State private var pairingError: String?
    @State private var showTutorial = false
    private let tutorialManager: GTKManager
    private let onContinueToSigning: (() -> Void)?
    private let fixedPlatform: DCKDevicePlatform?

    /// - Parameter initialPlatform: When set, the flow skips the platform chooser
    ///   and starts with that platform's requirements. Used by the Settings
    ///   "Devices" section (Apple Watch, Apple TV, Apple Vision Pro).
    public init(
        manager: DCKManager? = nil,
        initialPlatform: DCKDevicePlatform? = nil,
        tutorialManager: GTKManager = .shared,
        onContinueToSigning: (() -> Void)? = nil
    ) {
        let resolvedManager = manager ?? DCKManager.live()
        if let initialPlatform {
            resolvedManager.selectedPlatform = initialPlatform
        }
        _manager = StateObject(wrappedValue: resolvedManager)
        _stage = State(initialValue: initialPlatform == nil ? .choosePlatform : .requirements)
        self.fixedPlatform = initialPlatform
        self.tutorialManager = tutorialManager
        self.onContinueToSigning = onContinueToSigning
    }

    private var tutorial: GTKTutorial? {
        tutorialManager.tutorial(forSetupFlow: tutorialFlowID)
    }

    private var tutorialFlowID: String {
        switch manager.selectedPlatform {
        case .watchOS: return "watch"
        case .tvOS: return "tv"
        case .visionOS: return "vision"
        case .iOS: return "installation"
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ProgressView(value: Double(stage.rawValue), total: Double(DCKConnectStage.allCases.count - 1))
                    .padding(.horizontal)
                    .accessibilityLabel(Text("Setup progress"))
                    .accessibilityValue(Text("Step \(stage.rawValue + 1) of \(DCKConnectStage.allCases.count)"))
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        content
                    }
                    .padding()
                }
            }
            .navigationTitle(fixedPlatform.map { "\($0.displayName) Setup" } ?? "Connect Device")
            .toolbar {
                if manager.usingMockProviders {
                    ToolbarItem(placement: .automatic) {
                        Text("DEMO")
                            .font(.caption.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.2), in: Capsule())
                            .accessibilityLabel(Text("Demonstration with mock devices"))
                    }
                }
                if stage != .choosePlatform {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Cancel") { reset() }
                    }
                }
            }
            .sheet(isPresented: $showTutorial) {
                if let tutorial {
                    GTKFullscreenVideoPlayer(tutorial: tutorial, manager: tutorialManager)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch stage {
        case .choosePlatform:
            DCKPlatformSelectionView(selected: $manager.selectedPlatform) { platform in
                manager.selectedPlatform = platform
                stage = .requirements
            }
        case .requirements:
            DCKDeviceRequirementsView(platform: manager.selectedPlatform) {
                stage = tutorial == nil ? .preparation : .tutorial
            }
        case .tutorial:
            DCKVideoTutorialView(
                tutorial: tutorial,
                manager: tutorialManager,
                onContinue: { stage = .preparation }
            )
        case .preparation:
            DCKDevicePreparationView(platform: manager.selectedPlatform, onTutorial: { showTutorial = true }) {
                stage = .localNetwork
            }
        case .localNetwork:
            DCKLocalNetworkPermissionView(platform: manager.selectedPlatform) {
                stage = .discovery
                Task {
                    await manager.startDiscovery(for: manager.selectedPlatform)
                    if manager.usingMockProviders {
                        deliverMockDiscoveredDevicesIfNeeded()
                    }
                    stage = .selection
                }
            }
        case .discovery:
            DCKDeviceDiscoveryView(platform: manager.selectedPlatform, isSearching: manager.isDiscovering) {
                Task {
                    await manager.startDiscovery(for: manager.selectedPlatform)
                    stage = .selection
                }
            }
        case .selection:
            DCKDeviceSelectionView(
                platform: manager.selectedPlatform,
                devices: manager.devices(for: manager.selectedPlatform),
                notes: manager.discoveryNotes,
                usingMocks: manager.usingMockProviders,
                onSelect: { device in
                    selectedDevice = device
                    stage = .pairing
                },
                onRetry: {
                    Task {
                        await manager.startDiscovery(for: manager.selectedPlatform)
                        stage = .selection
                    }
                },
                onChoosePlatform: { reset() }
            )
        case .pairing:
            if let device = selectedDevice {
                DCKPairingInstructionsView(
                    device: device,
                    usingMocks: manager.usingMockProviders,
                    onContinue: { Task { await pairAndConnect(device) } },
                    onTutorial: { showTutorial = true }
                )
            }
        case .connecting:
            DCKConnectionProgressView(device: selectedDevice)
        case .capabilities:
            DCKCapabilityValidationView(device: selectedDevice, verdict: selectedDevice.map { manager.verdict(for: $0) })
        case .result:
            resultView
        }
    }

    @ViewBuilder
    private var resultView: some View {
        if let result = flowResult {
            switch result {
            case .installationAvailable:
                DCKConnectionSuccessView(result: result, device: selectedDevice, onContinueToSigning: onContinueToSigning, onDone: reset)
            case .connectedLimited, .awaitingAuthorization, .macRequired, .unsupported, .failed:
                DCKConnectionFailureView(
                    result: result,
                    device: selectedDevice,
                    onRetry: { reset() },
                    onTutorial: { showTutorial = true },
                    onViewTroubleshooting: {}
                )
            }
        }
    }

    private func deliverMockDiscoveredDevicesIfNeeded() {
        // Mock discovery already merges devices in startDiscovery.
    }

    private func pairAndConnect(_ device: DCKDevice) async {
        stage = .connecting
        let pairing = await manager.pair(device)
        switch pairing {
        case .userConfirmationRequired(let instructions):
            flowResult = .awaitingAuthorization(instructions)
            stage = .result
            return
        case .requiresDesktopTooling(let message):
            flowResult = .macRequired(message)
            stage = .result
            return
        case .unsupported(let message):
            flowResult = .unsupported(message)
            stage = .result
            return
        case .failed(let message):
            pairingError = message
            flowResult = .failed(message)
            stage = .result
            return
        case .paired:
            break
        }
        guard let refreshed = manager.devices.first(where: { $0.id == device.id }) else {
            flowResult = .failed("The device is no longer available.")
            stage = .result
            return
        }
        let connection = await manager.connect(refreshed)
        switch connection {
        case .connected(let capabilities):
            var updated = refreshed
            updated.state = .installationCapable
            if let latest = manager.devices.first(where: { $0.id == device.id }) { updated = latest }
            selectedDevice = updated
            stage = .capabilities
            let verdict = manager.verdict(for: updated)
            switch verdict {
            case .installationCapable:
                flowResult = .installationAvailable
            case .limited(let reason):
                flowResult = capabilities.canInstallAppsFromThisDevice ? .connectedLimited(reason) : .connectedLimited(reason)
            case .notAuthorized(let reason):
                flowResult = .awaitingAuthorization(reason)
            }
            stage = .result
        case .awaitingAuthorization(let message):
            flowResult = .awaitingAuthorization(message)
            stage = .result
        case .unsupported(let message):
            flowResult = .unsupported(message)
            stage = .result
        case .failed(let message):
            flowResult = .failed(message)
            stage = .result
        }
    }

    private func reset() {
        selectedDevice = nil
        flowResult = nil
        pairingError = nil
        if let fixedPlatform {
            manager.selectedPlatform = fixedPlatform
            stage = .requirements
        } else {
            stage = .choosePlatform
        }
    }
}

// MARK: - Stage views

public struct DCKPlatformSelectionView: View {
    @Binding public var selected: DCKDevicePlatform
    public let onContinue: (DCKDevicePlatform) -> Void

    public init(selected: Binding<DCKDevicePlatform>, onContinue: @escaping (DCKDevicePlatform) -> Void) {
        self._selected = selected
        self.onContinue = onContinue
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose a device").font(.title2.bold())
            Text("Each platform has its own signing and installation limits.")
                .foregroundStyle(.secondary)
            ForEach(DCKDevicePlatform.allCases) { platform in
                Button {
                    selected = platform
                    onContinue(platform)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(platform.displayName).font(.headline)
                            Spacer()
                            Label(
                                platform.supportsInstallationFromIPhone ? "Install from iPhone" : "Export only",
                                systemImage: platform.supportsInstallationFromIPhone ? "arrow.down.app" : "square.and.arrow.up"
                            )
                            .font(.caption)
                            .foregroundStyle(platform.supportsInstallationFromIPhone ? .green : .orange)
                        }
                        Text(platform.shortDescription)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("\(platform.displayName). \(platform.shortDescription)"))
            }
        }
    }
}

public struct DCKDeviceRequirementsView: View {
    public let platform: DCKDevicePlatform
    public let onContinue: () -> Void

    public init(platform: DCKDevicePlatform, onContinue: @escaping () -> Void) {
        self.platform = platform
        self.onContinue = onContinue
    }

    private var requirements: [String] {
        switch platform {
        case .iOS:
            return [
                "Your own Apple developer certificate and a matching provisioning profile.",
                "The device UDID must be in the profile for development builds.",
                "Portal's local OTA server can deliver signed iOS apps. This flow is not verified end to end."
            ]
        case .watchOS:
            return [
                "Your Apple Watch must already be paired with this iPhone in the Watch app.",
                "A watchOS provisioning profile that includes the Watch UDID.",
                "An iOS provisioning profile for the companion app.",
                "Developer Mode on Apple Watch for development-signed builds.",
                "Portal cannot install directly to Apple Watch. The system Watch app installs the embedded watch app."
            ]
        case .tvOS:
            return [
                "Apple TV and this iPhone on the same Wi-Fi network.",
                "A tvOS provisioning profile that includes the Apple TV UDID.",
                "Developer Mode on Apple TV where required.",
                "Installation needs a Mac with Xcode or CoreDevice. iPhone-only installation is not supported."
            ]
        case .visionOS:
            return [
                "A visionOS provisioning profile that includes the Apple Vision Pro UDID.",
                "Developer Mode on Apple Vision Pro.",
                "Pairing and installation need a Mac with Xcode or CoreDevice.",
                "Portal has no iPhone discovery or installation API for Apple Vision Pro."
            ]
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Before you start").font(.title2.bold())
            Text(platform.displayName).font(.headline).foregroundStyle(.secondary)
            ForEach(requirements, id: \.self) { item in
                Label(item, systemImage: "checkmark.circle")
                    .font(.subheadline)
                    .labelStyle(.titleAndIcon)
            }
            Button(action: onContinue) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

public struct DCKDevicePreparationView: View {
    public let platform: DCKDevicePlatform
    public let onTutorial: () -> Void
    public let onContinue: () -> Void

    public init(platform: DCKDevicePlatform, onTutorial: @escaping () -> Void, onContinue: @escaping () -> Void) {
        self.platform = platform
        self.onTutorial = onTutorial
        self.onContinue = onContinue
    }

    private var steps: [String] {
        switch platform {
        case .watchOS:
            return [
                "Keep your iPhone and Apple Watch close and unlocked.",
                "On Apple Watch, open Settings > Privacy & Security > Developer Mode and turn it on.",
                "In the Watch app on iPhone, turn on Automatic App Install if you want automatic delivery."
            ]
        case .tvOS:
            return [
                "Put Apple TV on the same Wi-Fi network as this iPhone.",
                "On Apple TV, open Settings > System (or General) > Software Updates and turn on Developer Mode if shown.",
                "For installation, connect Apple TV to Xcode on a Mac."
            ]
        case .visionOS:
            return [
                "Update Apple Vision Pro and turn on Developer Mode in Settings > Privacy & Security.",
                "Connect Apple Vision Pro to Xcode on a Mac for developer pairing.",
                "Portal can discover no Vision Pro from iPhone because iOS exposes no public API for it."
            ]
        case .iOS:
            return [
                "Keep the device on the same Wi-Fi network as this iPhone.",
                "Turn on Developer Mode in Settings > Privacy & Security on iOS 16 or later."
            ]
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Prepare your device").font(.title2.bold())
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").fontWeight(.semibold)
                    Text(step).font(.subheadline)
                }
            }
            Button(action: onTutorial) {
                Label("Watch Tutorial", systemImage: "play.rectangle.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Button(action: onContinue) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

public struct DCKLocalNetworkPermissionView: View {
    public let platform: DCKDevicePlatform
    public let onContinue: () -> Void

    public init(platform: DCKDevicePlatform, onContinue: @escaping () -> Void) {
        self.platform = platform
        self.onContinue = onContinue
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Local Network Access").font(.title2.bold())
            Text("iOS asks for Local Network access when Portal looks for nearby devices. Portal uses it only to browse the documented Bonjour service types for the selected platform.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("If you denied access, open Settings > Privacy & Security > Local Network and turn on Portal.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(action: onContinue) {
                Text("Search for Devices").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

public struct DCKDeviceDiscoveryView: View {
    public let platform: DCKDevicePlatform
    public let isSearching: Bool
    public let onRetry: () -> Void

    public init(platform: DCKDevicePlatform, isSearching: Bool, onRetry: @escaping () -> Void) {
        self.platform = platform
        self.isSearching = isSearching
        self.onRetry = onRetry
    }

    public var body: some View {
        VStack(spacing: 14) {
            if isSearching {
                ProgressView()
                Text("Searching for \(platform.displayName)…").font(.headline)
            } else {
                Text("Search finished").font(.headline)
            }
            Button("Search Again", action: onRetry)
        }
        .frame(maxWidth: .infinity)
    }
}

public struct DCKDeviceSelectionView: View {
    public let platform: DCKDevicePlatform
    public let devices: [DCKDevice]
    public let notes: [String]
    public let usingMocks: Bool
    public let onSelect: (DCKDevice) -> Void
    public let onRetry: () -> Void
    public let onChoosePlatform: () -> Void

    public init(
        platform: DCKDevicePlatform,
        devices: [DCKDevice],
        notes: [String],
        usingMocks: Bool,
        onSelect: @escaping (DCKDevice) -> Void,
        onRetry: @escaping () -> Void,
        onChoosePlatform: @escaping () -> Void
    ) {
        self.platform = platform
        self.devices = devices
        self.notes = notes
        self.usingMocks = usingMocks
        self.onSelect = onSelect
        self.onRetry = onRetry
        self.onChoosePlatform = onChoosePlatform
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Select \(platform.displayName)").font(.title2.bold())
            if usingMocks {
                Label("Demonstration: these devices are mock data.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if devices.isEmpty {
                Text("No \(platform.displayName) was found.")
                    .font(.subheadline)
                Text("Discovery is not proof of pairing or installation capability.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(notes, id: \.self) { note in
                    Text("• \(note)").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Search Again", action: onRetry).buttonStyle(.borderedProminent)
                    Button("Choose Another Device", action: onChoosePlatform).buttonStyle(.bordered)
                }
            } else {
                ForEach(devices) { device in
                    Button {
                        onSelect(device)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(device.name).font(.headline)
                                Spacer()
                                Text(device.pairingStatus.rawValue).font(.caption).foregroundStyle(.secondary)
                            }
                            if let model = device.model {
                                Text(model).font(.footnote).foregroundStyle(.secondary)
                            }
                            Text(device.capabilities.notes.first ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                            if device.capabilities.canInstallAppsFromThisDevice {
                                Label("Installation capable", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
                            } else {
                                Label("Discovery only — installation needs another path", systemImage: "info.circle").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }
                Button("Search Again", action: onRetry).buttonStyle(.bordered)
            }
        }
    }
}

public struct DCKPairingInstructionsView: View {
    public let device: DCKDevice
    public let usingMocks: Bool
    public let onContinue: () -> Void
    public let onTutorial: () -> Void

    public init(device: DCKDevice, usingMocks: Bool, onContinue: @escaping () -> Void, onTutorial: @escaping () -> Void) {
        self.device = device
        self.usingMocks = usingMocks
        self.onContinue = onContinue
        self.onTutorial = onTutorial
    }

    private var instructions: [String] {
        switch device.platform {
        case .watchOS:
            return [
                "Portal will check the existing pairing with WatchConnectivity.",
                "If the Watch shows as not paired, open the Watch app on iPhone and pair it there.",
                "Portal does not replace Apple's Watch pairing."
            ]
        case .tvOS:
            return [
                "Portal will check whether this iPhone can reach an installation service for Apple TV.",
                "A normal iPhone app cannot pair with Apple TV for development. Pair it with Xcode on a Mac.",
                "If a pairing confirmation appears on the device for a valid protocol, confirm it there."
            ]
        case .visionOS:
            return [
                "Portal will check whether this iPhone can reach an installation service for Apple Vision Pro.",
                "iOS has no public API for this. Pair Apple Vision Pro with Xcode on a Mac."
            ]
        case .iOS:
            return [
                "Portal will check the connection to this device.",
                "A sandboxed app cannot open a developer installation session. Use the local OTA delivery path for iOS apps."
            ]
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pair or Authorize").font(.title2.bold())
            Text(device.name).font(.headline).foregroundStyle(.secondary)
            if usingMocks {
                Label("Demonstration with mock pairing. No real device is contacted.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            ForEach(instructions, id: \.self) { line in
                Label(line, systemImage: "info.circle").font(.subheadline)
            }
            Button(action: onContinue) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button("Watch Tutorial", action: onTutorial).buttonStyle(.bordered)
        }
    }
}

/// Pairing-code entry. Real Apple developer pairing does not expose a code
/// entry API to third-party iOS apps, so this view is used only for labeled
/// mock demonstrations. It never pretends to pair a real device.
public struct DCKPairingCodeView: View {
    public let expectedCode: String
    public let onConfirm: (String) -> Void

    @State private var code: String = ""
    @State private var errorMessage: String?

    public init(expectedCode: String, onConfirm: @escaping (String) -> Void) {
        self.expectedCode = expectedCode
        self.onConfirm = onConfirm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Demonstration Only", systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
            Text("Enter Pairing Code").font(.title2.bold())
            Text("Portal does not implement a pairing code protocol for Apple devices. This screen shows the mock flow for tests.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            TextField("Code", text: $code)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Pairing code"))
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.footnote)
            }
            Button("Confirm") {
                if code == expectedCode {
                    errorMessage = nil
                    onConfirm(code)
                } else {
                    errorMessage = "The code does not match."
                }
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

public struct DCKDeviceAuthorizationView: View {
    public let instructions: String

    public init(instructions: String) {
        self.instructions = instructions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Authorization Required").font(.title2.bold())
            Text(instructions).font(.subheadline)
            Text("Confirm on the destination device when the real protocol asks for it. Portal never skips that step.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

public struct DCKConnectionProgressView: View {
    public let device: DCKDevice?

    public init(device: DCKDevice?) {
        self.device = device
    }

    public var body: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("Connecting to \(device?.name ?? "device")…").font(.headline)
            Text("Portal checks device identity and available capabilities.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

public struct DCKCapabilityValidationView: View {
    public let device: DCKDevice?
    public let verdict: DCKAuthorizationVerdict?

    public init(device: DCKDevice?, verdict: DCKAuthorizationVerdict?) {
        self.device = device
        self.verdict = verdict
    }

    private let allOperations: [DCKConnectionCapability] = [
        .deviceInformation, .applicationTransfer, .applicationInstallation, .installationProgress, .launchVerification
    ]

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Available Capabilities").font(.title2.bold())
            if let device {
                ForEach(allOperations, id: \.self) { operation in
                    let supported = device.capabilities.supportedOperations.contains(operation)
                    Label(operation.rawValue, systemImage: supported ? "checkmark.circle.fill" : "xmark.circle")
                        .foregroundStyle(supported ? .primary : .secondary)
                }
                if let verdict {
                    switch verdict {
                    case .installationCapable:
                        Text("Ready to install.").foregroundStyle(.green)
                    case .limited(let reason):
                        Text(reason).foregroundStyle(.orange)
                    case .notAuthorized(let reason):
                        Text(reason).foregroundStyle(.red)
                    }
                }
            }
        }
    }
}

public struct DCKConnectionSuccessView: View {
    public let result: DCKFlowResult
    public let device: DCKDevice?
    public let onContinueToSigning: (() -> Void)?
    public let onDone: () -> Void

    public init(result: DCKFlowResult, device: DCKDevice?, onContinueToSigning: (() -> Void)?, onDone: @escaping () -> Void) {
        self.result = result
        self.device = device
        self.onContinueToSigning = onContinueToSigning
        self.onDone = onDone
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(result.title, systemImage: "checkmark.seal.fill")
                .font(.title2.bold())
                .foregroundStyle(.green)
            if let device {
                Text("\(device.name) is connected and can receive installations.").font(.subheadline)
                if device.isMock {
                    Text("Mock device: this result is simulated.").font(.footnote).foregroundStyle(.orange)
                }
            }
            if let onContinueToSigning {
                Button {
                    onContinueToSigning()
                } label: {
                    Text("Continue to Signing").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            Button("Done", action: onDone).buttonStyle(.bordered)
        }
    }
}

public struct DCKConnectionFailureView: View {
    public let result: DCKFlowResult
    public let device: DCKDevice?
    public let onRetry: () -> Void
    public let onTutorial: () -> Void
    public let onViewTroubleshooting: () -> Void

    public init(result: DCKFlowResult, device: DCKDevice?, onRetry: @escaping () -> Void, onTutorial: @escaping () -> Void, onViewTroubleshooting: @escaping () -> Void) {
        self.result = result
        self.device = device
        self.onRetry = onRetry
        self.onTutorial = onTutorial
        self.onViewTroubleshooting = onViewTroubleshooting
    }

    private var detail: String {
        switch result {
        case .installationAvailable: return ""
        case .connectedLimited(let reason), .awaitingAuthorization(let reason),
             .macRequired(let reason), .unsupported(let reason), .failed(let reason):
            return reason
        }
    }

    private var platform: DCKDevicePlatform { device?.platform ?? .watchOS }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(result.title, systemImage: "exclamationmark.triangle.fill")
                .font(.title2.bold())
                .foregroundStyle(.orange)
            Text(detail).font(.subheadline)
            if let device, device.capabilities.requiresMacForInstallation || platform == .tvOS || platform == .visionOS {
                Text("Supported fallback: export the signed package from Portal and install it from a Mac with Xcode or CoreDevice.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if device?.isMock == true {
                Text("Mock device: this result is simulated.").font(.footnote).foregroundStyle(.orange)
            }
            Button("Try Again", action: onRetry).buttonStyle(.borderedProminent)
            Button("Watch Tutorial", action: onTutorial).buttonStyle(.bordered)
            NavigationLink("Troubleshooting", destination: DCKDeviceTroubleshootingView(platform: platform))
                .buttonStyle(.bordered)
        }
    }
}

public struct DCKConnectedDevicesView: View {
    @StateObject private var manager: DCKManager
    private let onConnectNew: () -> Void
    private let tutorialManager: GTKManager
    @State private var tutorialToShow: GTKTutorial?

    public init(manager: DCKManager? = nil, tutorialManager: GTKManager = .shared, onConnectNew: @escaping () -> Void = {}) {
        _manager = StateObject(wrappedValue: manager ?? DCKManager.live())
        self.tutorialManager = tutorialManager
        self.onConnectNew = onConnectNew
    }

    public var body: some View {
        List {
            if manager.usingMockProviders {
                Section {
                    Label("Demonstration data — mock devices", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            if manager.installedOrDiscoveredDevices().isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "antenna.radiowaves.left.and.right").font(.largeTitle).foregroundStyle(.secondary)
                        Text("No Devices Yet").font(.headline)
                        Text("Connect a device to see its status and capabilities.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    Button("Connect Device", action: onConnectNew).buttonStyle(.borderedProminent)
                }
            } else {
                Section("Devices") {
                    ForEach(manager.installedOrDiscoveredDevices()) { device in
                        NavigationLink {
                            DCKDeviceDetailsView(deviceID: device.id, manager: manager)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(device.name).font(.headline)
                                Text("\(device.platform.displayName) • \(device.state.rawValue)")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                if let verdict = Optional(manager.verdict(for: device)) {
                                    switch verdict {
                                    case .installationCapable:
                                        Label("Installation capable", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
                                    case .limited(let reason):
                                        Text(reason).font(.caption).foregroundStyle(.orange)
                                    case .notAuthorized(let reason):
                                        Text(reason).font(.caption).foregroundStyle(.red)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Section("Tutorials") {
                ForEach(tutorialManager.tutorials()) { tutorial in
                    Button {
                        tutorialToShow = tutorial
                    } label: {
                        VStack(alignment: .leading) {
                            Text(tutorial.title).font(.headline)
                            Text(tutorial.connectionMethod).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let device = manager.installedOrDiscoveredDevices().first, let tutorial = tutorialManager.tutorial(forSetupFlow: flowID(for: device.platform)) {
                Section("Replay Setup Tutorial") {
                    Button {
                        tutorialToShow = tutorial
                    } label: {
                        Label("Watch Tutorial", systemImage: "play.rectangle.fill")
                    }
                }
            }
            Section {
                Button("Forget All Devices", role: .destructive) {
                    manager.forgetAll()
                }
            }
        }
        .navigationTitle("Connected Devices")
        .sheet(item: $tutorialToShow) { tutorial in
            GTKFullscreenVideoPlayer(tutorial: tutorial, manager: tutorialManager)
        }
    }

    private func flowID(for platform: DCKDevicePlatform) -> String {
        switch platform {
        case .watchOS: return "watch"
        case .tvOS: return "tv"
        case .visionOS: return "vision"
        case .iOS: return "installation"
        }
    }
}

public struct DCKDeviceDetailsView: View {
    public let deviceID: String
    @ObservedObject public var manager: DCKManager
    @State private var showForgetConfirm = false

    public init(deviceID: String, manager: DCKManager) {
        self.deviceID = deviceID
        self.manager = manager
    }

    private var device: DCKDevice? {
        manager.devices.first { $0.id == deviceID }
    }

    public var body: some View {
        List {
            if let device {
                Section("Device") {
                    LabeledContent("Name", value: device.name)
                    LabeledContent("Platform", value: device.platform.displayName)
                    if let model = device.model { LabeledContent("Model", value: model) }
                    if let os = device.osVersion { LabeledContent("OS", value: os) }
                    LabeledContent("State", value: device.state.rawValue)
                    LabeledContent("Pairing", value: device.pairingStatus.rawValue)
                    if device.isMock {
                        Label("Mock device — demonstration only", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                Section("Capabilities") {
                    LabeledContent("Install apps", value: device.capabilities.canInstallAppsFromThisDevice ? "Yes" : "No")
                    LabeledContent("Needs a Mac", value: device.capabilities.requiresMacForInstallation ? "Yes" : "No")
                    LabeledContent("Launch verification", value: device.capabilities.canVerifyLaunch ? "Yes" : "No")
                }
                Section("Actions") {
                    Button("Reconnect") {
                        Task { await manager.reconnect(deviceID: deviceID) }
                    }
                    Button("Disconnect") {
                        manager.disconnect(deviceID: deviceID)
                    }
                    Button("Forget Device", role: .destructive) {
                        showForgetConfirm = true
                    }
                }
                Section("Notes") {
                    ForEach(device.capabilities.notes, id: \.self) { note in
                        Text(note).font(.footnote)
                    }
                }
            } else {
                Text("This device is no longer stored.")
            }
        }
        .navigationTitle("Device Details")
        .confirmationDialog("Forget this device?", isPresented: $showForgetConfirm, titleVisibility: .visible) {
            Button("Forget Device", role: .destructive) {
                manager.forget(deviceID: deviceID)
            }
        } message: {
            Text("Portal deletes the saved device record. To revoke Apple developer trust, also remove the device in Xcode on a Mac or reset the pairing on the device.")
        }
    }
}

public struct DCKDeviceTroubleshootingView: View {
    public let platform: DCKDevicePlatform

    public init(platform: DCKDevicePlatform) {
        self.platform = platform
    }

    private var items: [(String, String)] {
        switch platform {
        case .watchOS:
            return [
                ("Device not found", "Pair the Watch in the Watch app and keep it near the iPhone."),
                ("Watch app does not install", "Install the iPhone companion app, then open Watch > Available Apps and tap Install. Turn on Automatic App Install to try automatic delivery."),
                ("Install rejected", "Check the watchOS provisioning profile includes the Watch UDID and the certificate matches.")
            ]
        case .tvOS:
            return [
                ("Apple TV discovered but cannot connect", "AirPlay discovery does not give an installation session. Pair Apple TV with Xcode on a Mac."),
                ("Install rejected", "Check the tvOS profile includes the Apple TV UDID and Developer Mode is on."),
                ("No devices found", "Keep Apple TV and iPhone on the same Wi-Fi and allow Local Network access.")
            ]
        case .visionOS:
            return [
                ("No Vision Pro found", "iOS has no public discovery API for Vision Pro developer pairing. Use Xcode on a Mac."),
                ("Spatial content missing", "Keep .reality, .usdz and Reality Composer Pro resources inside the app bundle. Portal seals them unchanged.")
            ]
        case .iOS:
            return [
                ("Install did not start", "Confirm the OTA link in Safari and keep Portal in the foreground."),
                ("Signature invalid", "Re-import a valid certificate and a profile that matches the bundle identifier and device UDID.")
            ]
        }
    }

    public var body: some View {
        List {
            ForEach(items, id: \.0) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.0).font(.headline)
                    Text(item.1).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Troubleshooting")
    }
}

public struct DCKVideoTutorialView: View {
    public let tutorial: GTKTutorial?
    private let manager: GTKManager
    private let onContinue: () -> Void

    public init(tutorial: GTKTutorial?, manager: GTKManager = .shared, onContinue: @escaping () -> Void) {
        self.tutorial = tutorial
        self.manager = manager
        self.onContinue = onContinue
    }

    public var body: some View {
        if let tutorial {
            GTKTutorialView(tutorial: tutorial, manager: manager, onContinue: onContinue)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("Tutorial Unavailable").font(.headline)
                Text("The tutorial manifest has no entry for this setup flow. Continue with the written steps.")
                    .font(.subheadline)
                Button("Continue Setup", action: onContinue).buttonStyle(.borderedProminent)
            }
        }
    }
}
