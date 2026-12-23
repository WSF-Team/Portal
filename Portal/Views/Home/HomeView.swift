import SwiftUI
import UniformTypeIdentifiers
import NimbleViews

struct HomeView: View {
	@StateObject private var _quickSign = QuickSignManager.shared
	@StateObject private var _profileStore = ProfilePictureStore.shared
	@AppStorage("Portal.profileName") private var _profileName: String = ""
	@State private var _enabledActions: Set<HomeQuickAction> = HomeQuickAction.stored
	@State private var _showAddCertificate = false
	@State private var _showManageActions = false
	@State private var _showProfilePicker = false
	@State private var _showImportFile = false
	@State private var _showURLAlert = false
	@State private var _urlText = ""
	@State private var _showNameEditor = false
	@State private var _nameDraft = ""

	@FetchRequest(entity: AltSource.entity(), sortDescriptors: []) private var _sources: FetchedResults<AltSource>
	@FetchRequest(entity: CertificatePair.entity(), sortDescriptors: []) private var _certificates: FetchedResults<CertificatePair>
	@FetchRequest(entity: Signed.entity(), sortDescriptors: []) private var _signedApps: FetchedResults<Signed>
	@FetchRequest(entity: Imported.entity(), sortDescriptors: []) private var _importedApps: FetchedResults<Imported>

	private let _actionColumns = [GridItem(.adaptive(minimum: 88), spacing: 10)]

	var body: some View {
		NavigationStack {
			VStack(spacing: 0) {
				ScrollView {
					VStack(alignment: .leading, spacing: 16) {
						_header
						_stats
						_quickSignCard
						_quickActions
					}
					.padding(.horizontal, 16)
					.padding(.top, 8)
					.padding(.bottom, 12)
				}
				Divider()
				VStack(alignment: .leading, spacing: 0) {
					HStack(spacing: 8) {
						Image(systemName: "folder.fill")
							.foregroundStyle(Color.accentColor)
						Text("Files")
							.font(.headline)
						Spacer()
					}
					.padding(.horizontal, 16)
					.padding(.top, 10)
					.padding(.bottom, 4)
					FileBrowserView(directory: URL.documentsDirectory)
				}
				.frame(maxHeight: 320)
			}
			.navigationTitle("Home")
			.navigationBarTitleDisplayMode(.inline)
			.onAppear {
				if _profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
					_profileName = UIDevice.current.name
				}
			}
			.sheet(isPresented: $_showAddCertificate) {
				CertificatesAddView()
			}
			.sheet(isPresented: $_showManageActions) {
				QuickActionsManageView(enabled: $_enabledActions)
					.presentationDetents([.medium, .large])
			}
			.sheet(isPresented: $_showProfilePicker) {
				ProfilePicturePickerView()
			}
			.sheet(isPresented: $_showImportFile) {
				FileImporterRepresentableView(
					allowedContentTypes: [.ipa, .tipa],
					onDocumentsPicked: { urls in
						guard let url = urls.first else { return }
						_quickSign.quickSignFile(from: url)
					}
				)
				.ignoresSafeArea()
			}
			.sheet(item: $_quickSign.appToInstall) { app in
				InstallPreviewView(app: app.base)
					.presentationDetents([.height(200)])
					.presentationDragIndicator(.visible)
			}
			.alert("Quick Sign URL", isPresented: $_showURLAlert) {
				TextField("https://example.com/app.ipa", text: $_urlText)
					.textInputAutocapitalization(.never)
					.keyboardType(.URL)
				Button("Cancel", role: .cancel) { _urlText = "" }
				Button("Sign & Install") {
					let value = _urlText.trimmingCharacters(in: .whitespacesAndNewlines)
					if let url = URL(string: value) {
						_quickSign.quickSignURL(url)
					}
					_urlText = ""
				}
			} message: {
				Text("Portal downloads the app, signs it with your certificate and starts installing it.")
			}
			.alert("Quick Sign", isPresented: $_quickSign.showError) {
				Button("OK", role: .cancel) { _quickSign.errorMessage = nil }
			} message: {
				Text(_quickSign.errorMessage ?? "Quick Sign failed.")
			}
			.alert("Your Name", isPresented: $_showNameEditor) {
				TextField("Name", text: $_nameDraft)
				Button("Cancel", role: .cancel) {}
				Button("Save") {
					let trimmed = _nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
					if !trimmed.isEmpty {
						_profileName = trimmed
					}
				}
			} message: {
				Text("This name is shown in the greeting on Home.")
			}
		}
	}

	// MARK: - Header

	private var _header: some View {
		HStack(alignment: .center, spacing: 14) {
			VStack(alignment: .leading, spacing: 4) {
				TimelineView(.periodic(from: .now, by: 60)) { context in
					Text("\(_greeting(for: context.date)), \(_displayName)")
						.font(.title2.bold())
						.lineLimit(2)
						.minimumScaleFactor(0.75)
				}
				Button {
					_nameDraft = _profileName
					_showNameEditor = true
				} label: {
					HStack(spacing: 4) {
						Image(systemName: "pencil")
						Text("Edit Name")
					}
					.font(.caption)
					.foregroundStyle(.secondary)
				}
				.buttonStyle(.plain)
			}
			Spacer(minLength: 0)
			Button {
				_showProfilePicker = true
			} label: {
				_avatar
			}
			.buttonStyle(.plain)
			.accessibilityLabel("Change Profile Picture")
		}
	}

	private var _avatar: some View {
		ZStack(alignment: .bottomTrailing) {
			Group {
				if let image = _profileStore.currentImage {
					Image(uiImage: image)
						.resizable()
						.scaledToFill()
				} else {
					ZStack {
						Color(.tertiarySystemFill)
						Image(systemName: "person.fill")
							.resizable()
							.scaledToFit()
							.padding(14)
							.foregroundStyle(.secondary)
					}
				}
			}
			.frame(width: 68, height: 68)
			.clipShape(Circle())
			.overlay(Circle().stroke(Color.accentColor.opacity(0.35), lineWidth: 2))

			Image(systemName: "camera.fill")
				.font(.system(size: 10, weight: .bold))
				.foregroundStyle(.white)
				.frame(width: 22, height: 22)
				.background(Circle().fill(Color.accentColor))
				.offset(x: 2, y: 2)
		}
	}

	private var _displayName: String {
		let trimmed = _profileName.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed.isEmpty ? UIDevice.current.name : trimmed
	}

	private func _greeting(for date: Date) -> String {
		let hour = Calendar.current.component(.hour, from: date)
		switch hour {
		case 5..<12: return "Good Morning"
		case 12..<17: return "Good Afternoon"
		case 17..<22: return "Good Evening"
		default: return "Good Night"
		}
	}

	// MARK: - Stats

	private var _stats: some View {
		HStack(spacing: 10) {
			_statCard(title: "Repositories", value: _sources.count, icon: "globe.desk")
			_statCard(title: "Certificates", value: _certificates.count, icon: "checkmark.seal")
			_statCard(title: "Apps", value: _signedApps.count + _importedApps.count, icon: "square.grid.2x2")
		}
	}

	private func _statCard(title: String, value: Int, icon: String) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack(spacing: 6) {
				Image(systemName: icon)
					.font(.caption)
					.foregroundStyle(Color.accentColor)
				Text(title)
					.font(.caption)
					.foregroundStyle(.secondary)
					.lineLimit(1)
					.minimumScaleFactor(0.8)
			}
			Text("\(value)")
				.font(.title2.bold())
				.monospacedDigit()
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(12)
		.background(
			RoundedRectangle(cornerRadius: 16, style: .continuous)
				.fill(Color(.quaternarySystemFill))
		)
	}

	// MARK: - Quick Sign

	private var _quickSignCard: some View {
		VStack(alignment: .leading, spacing: 10) {
			HStack(spacing: 8) {
				Image(systemName: "bolt.fill")
					.foregroundStyle(Color.accentColor)
				Text("Quick Sign")
					.font(.headline)
				Spacer()
			}
			Text("Import an app file or URL. Portal signs it with your selected certificate and starts installing it.")
				.font(.footnote)
				.foregroundStyle(.secondary)

			if _quickSign.isWorking {
				HStack(spacing: 10) {
					ProgressView()
					Text(_quickSign.stage.isEmpty ? "Working…" : _quickSign.stage)
						.font(.subheadline)
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(.vertical, 4)
			} else {
				HStack(spacing: 10) {
					Button {
						_showImportFile = true
					} label: {
						Label("Import File", systemImage: "folder")
							.frame(maxWidth: .infinity)
					}
					.buttonStyle(.borderedProminent)

					Button {
						_urlText = ""
						_showURLAlert = true
					} label: {
						Label("Import URL", systemImage: "link")
							.frame(maxWidth: .infinity)
					}
					.buttonStyle(.bordered)
				}
			}
		}
		.padding(14)
		.background(
			RoundedRectangle(cornerRadius: 18, style: .continuous)
				.fill(Color(.secondarySystemBackground))
		)
	}

	// MARK: - Quick Actions

	private var _quickActions: some View {
		VStack(alignment: .leading, spacing: 10) {
			HStack {
				Text("Quick Actions")
					.font(.headline)
				Spacer()
				Button {
					_showManageActions = true
				} label: {
					Text("Manage")
						.font(.subheadline.weight(.medium))
				}
			}

			LazyVGrid(columns: _actionColumns, spacing: 10) {
				ForEach(HomeQuickAction.allCases.filter { _enabledActions.contains($0) }) { action in
					if action == .addCertificate {
						Button {
							_showAddCertificate = true
						} label: {
							_actionTile(action)
						}
						.buttonStyle(.plain)
					} else {
						NavigationLink {
							_destination(for: action)
						} label: {
							_actionTile(action)
						}
						.buttonStyle(.plain)
					}
				}
				Button {
					_showManageActions = true
				} label: {
					VStack(spacing: 6) {
						Image(systemName: "slider.horizontal.3")
							.font(.title3)
							.foregroundStyle(.secondary)
						Text("Manage")
							.font(.caption)
							.foregroundStyle(.secondary)
							.lineLimit(1)
					}
					.frame(maxWidth: .infinity)
					.frame(height: 78)
					.background(
						RoundedRectangle(cornerRadius: 14, style: .continuous)
							.fill(Color(.quaternarySystemFill))
					)
				}
				.buttonStyle(.plain)
			}
		}
	}

	private func _actionTile(_ action: HomeQuickAction) -> some View {
		VStack(spacing: 6) {
			Image(systemName: action.icon)
				.font(.title3)
				.foregroundStyle(Color.accentColor)
			Text(action.title)
				.font(.caption)
				.foregroundStyle(.primary)
				.multilineTextAlignment(.center)
				.lineLimit(2)
				.minimumScaleFactor(0.8)
		}
		.frame(maxWidth: .infinity)
		.frame(height: 78)
		.padding(.horizontal, 4)
		.background(
			RoundedRectangle(cornerRadius: 14, style: .continuous)
				.fill(Color(.quaternarySystemFill))
		)
	}

	@ViewBuilder
	private func _destination(for action: HomeQuickAction) -> some View {
		switch action {
		case .certificates: CertificatesView()
		case .signingOptions: ConfigurationView()
		case .bundleIDSearch: BundleIDSearchView()
		case .logs: LogsView()
		case .backupRestore: BackupRestoreView()
		case .refreshDownloads: RefreshDownloadsView()
		case .notifications: NotificationsView()
		case .appearance: AppearanceView()
		case .reset: ResetView()
		case .addCertificate: EmptyView()
		}
	}
}

// MARK: - Quick Actions Model

enum HomeQuickAction: String, CaseIterable, Identifiable {
	case addCertificate
	case certificates
	case signingOptions
	case bundleIDSearch
	case logs
	case backupRestore
	case refreshDownloads
	case notifications
	case appearance
	case reset

	var id: String { rawValue }

	var title: String {
		switch self {
		case .addCertificate: "Add Certificate"
		case .certificates: "Certificates"
		case .signingOptions: "Signing Options"
		case .bundleIDSearch: "Search Bundle ID"
		case .logs: "Logs"
		case .backupRestore: "Backup & Restore"
		case .refreshDownloads: "Refresh & Downloads"
		case .notifications: "Notifications"
		case .appearance: "Appearance"
		case .reset: "Reset"
		}
	}

	var icon: String {
		switch self {
		case .addCertificate: "plus.seal"
		case .certificates: "checkmark.seal"
		case .signingOptions: "signature"
		case .bundleIDSearch: "magnifyingglass"
		case .logs: "doc.text.magnifyingglass"
		case .backupRestore: "externaldrive"
		case .refreshDownloads: "arrow.clockwise.circle"
		case .notifications: "bell.badge"
		case .appearance: "paintbrush"
		case .reset: "trash"
		}
	}

	private static let _storageKey = "Portal.homeQuickActions"
	private static let _defaultActions: Set<HomeQuickAction> = [
		.addCertificate, .certificates, .signingOptions, .bundleIDSearch, .logs, .backupRestore
	]

	static var stored: Set<HomeQuickAction> {
		guard let raw = UserDefaults.standard.stringArray(forKey: _storageKey) else {
			return _defaultActions
		}
		return Set(raw.compactMap(HomeQuickAction.init(rawValue:)))
	}

	static func save(_ actions: Set<HomeQuickAction>) {
		UserDefaults.standard.set(actions.map(\.rawValue), forKey: _storageKey)
	}
}

struct QuickActionsManageView: View {
	@Binding var enabled: Set<HomeQuickAction>
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			List {
				Section {
					ForEach(HomeQuickAction.allCases) { action in
						Toggle(isOn: Binding(
							get: { enabled.contains(action) },
							set: { isOn in
								if isOn {
									enabled.insert(action)
								} else {
									enabled.remove(action)
								}
								HomeQuickAction.save(enabled)
							}
						)) {
							Label(action.title, systemImage: action.icon)
						}
					}
				} footer: {
					Text("Choose the shortcuts that appear on Home. Adding sources is not available as a quick action.")
				}
			}
			.navigationTitle("Quick Actions")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .confirmationAction) {
					Button("Done") { dismiss() }
				}
			}
		}
	}
}
