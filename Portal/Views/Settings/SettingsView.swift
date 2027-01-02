import SwiftUI
import NimbleViews
import UIKit
import Darwin
import WatchSigningKit

struct SettingsView: View {
	@StateObject private var _appleAccountManager = AppleAccountSigningManager.shared
	@AppStorage(Guidance.storageKey) private var _guidanceEnabled: Bool = false
	
	var body: some View {
		NBNavigationView(.localized("Settings")) {
			Form {
				Section {
					_deviceCard
				}
				
				Section {
					Toggle(.localized("Guidance"), isOn: $_guidanceEnabled)
						.guidanceTip(.guidance)
				} footer: {
					Text(.localized("Shows a short tip on each screen. The tip explains the feature and how to turn it on."))
				}
				.onChange(of: _guidanceEnabled) { _ in
					Guidance.resetTips()
				}
				
				DevicesSettingsSection()
				
				Section {
					NavigationLink(destination: AppearanceView()) {
						Label(.localized("Appearance"), systemImage: "paintbrush")
					}
					NavigationLink(destination: CertificatesView()) {
						Label(.localized("Certificates"), systemImage: "checkmark.seal")
					}
					NavigationLink(destination: NotificationsView()) {
						Label("Notifications", systemImage: "bell.badge")
					}
					NavigationLink(destination: RefreshDownloadsView()) {
						Label("Refresh & Downloads", systemImage: "arrow.clockwise.circle")
					}
					NavigationLink(destination: BackupRestoreView()) {
						Label("Backup & Restore", systemImage: "externaldrive")
					}
					NavigationLink(destination: ConfigurationView()) {
						Label(.localized("Signing Options"), systemImage: "signature")
					}
					WatchSigningEntryView()
					NavigationLink(destination: BundleIDSearchView()) {
						Label(.localized("Search Bundle ID"), systemImage: "magnifyingglass")
					}
					NavigationLink(destination: LogsView()) {
						Label(.localized("Logs"), systemImage: "doc.text.magnifyingglass")
					}
					NavigationLink(destination: PACertificateDiagnosticsView()) {
						Label(.localized("Certificate Diagnostics"), systemImage: "stethoscope")
					}
					NavigationLink(destination: ResetView()) {
						Label(.localized("Reset"), systemImage: "trash")
					}
				}
			}
		}
	}
	
	private var _deviceCard: some View {
		HStack(spacing: 16) {
			Image(uiImage: _appIcon)
				.resizable()
				.frame(width: 60, height: 60)
				.clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
			
			VStack(alignment: .leading, spacing: 4) {
				Text(DeviceMap.name(for: _deviceModelIdentifier))
					.font(.headline)
				Text("iOS \(UIDevice.current.systemVersion)")
					.font(.subheadline)
					.foregroundColor(.secondary)
				Text("Portal \(_appVersion)")
					.font(.subheadline)
					.foregroundColor(.secondary)
				if let udid = _deviceCardUDID {
					Text(udid)
						.font(.system(.caption, design: .monospaced))
						.foregroundColor(.secondary)
						.lineLimit(1)
						.truncationMode(.middle)
				}
			}
			Spacer()
		}
		.padding(.vertical, 8)
		.contentShape(Rectangle())
		.contextMenu {
			if let udid = _deviceCardUDID {
				Button {
					UIPasteboard.general.string = udid
				} label: {
					Label(.localized("Copy UDID"), systemImage: "doc.on.doc")
				}
			}
			Button {
				UIPasteboard.general.string = DeviceMap.name(for: _deviceModelIdentifier)
			} label: {
				Label(.localized("Copy Device Model"), systemImage: "iphone")
			}
			Button {
				UIPasteboard.general.string = UIDevice.current.systemVersion
			} label: {
				Label(.localized("Copy iOS Version"), systemImage: "gear")
			}
			Button {
				UIPasteboard.general.string = _appVersion
			} label: {
				Label(.localized("Copy App Version"), systemImage: "app.badge")
			}
			if let bundleId = Bundle.main.bundleIdentifier {
				Button {
					UIPasteboard.general.string = bundleId
				} label: {
					Label(.localized("Copy Bundle ID"), systemImage: "doc.badge.gearshape")
				}
			}
		}
	}
	
	private var _deviceModelIdentifier: String {
		var systemInfo = utsname()
		uname(&systemInfo)
		return withUnsafeBytes(of: &systemInfo.machine) { ptr in
			String(cString: ptr.baseAddress!.assumingMemoryBound(to: CChar.self))
		}
	}
	
	private var _appIcon: UIImage {
		UIImage(named: "AppIcon60x60") ?? UIImage(named: "Glyph") ?? UIImage()
	}
	
	private var _deviceCardUDID: String? {
		if let udid = _provisionedUDID, !udid.isEmpty {
			return udid
		}
		if let udid = _appleAccountManager.account?.deviceUDID, !udid.isEmpty {
			return udid
		}
		return _appleAccountManager.pendingUDID?.isEmpty == false ? _appleAccountManager.pendingUDID : nil
	}
	
	private var _provisionedUDID: String? {
		guard
			let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
			let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
			let start = data.range(of: Data("<?xml".utf8)),
			let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.count),
			let plist = try? PropertyListSerialization.propertyList(
				from: data[start.lowerBound..<end.upperBound],
				format: nil
			) as? [String: Any],
			let devices = plist["ProvisionedDevices"] as? [String]
		else { return nil }
		
		return devices.first
	}
	
	private var _appVersion: String {
		Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
	}
}

