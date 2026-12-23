import Foundation
import Combine
import UserNotifications
import UIKit

final class PortalNotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
	static let shared = PortalNotificationManager()
	
	@Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
	
	private static let _categoryDownloadComplete = "PORTAL_DOWNLOAD_COMPLETE"
	private static let _categoryDownloadFailed = "PORTAL_DOWNLOAD_FAILED"
	private static let _categorySigningComplete = "PORTAL_SIGNING_COMPLETE"
	private static let _categorySigningFailed = "PORTAL_SIGNING_FAILED"
	private static let _categoryCertificateExpiry = "PORTAL_CERTIFICATE_EXPIRY"
	
	private static let _actionCopyLink = "PORTAL_ACTION_COPY_LINK"
	private static let _actionRetryDownload = "PORTAL_ACTION_RETRY_DOWNLOAD"
	private static let _actionCopyBundleID = "PORTAL_ACTION_COPY_BUNDLE_ID"
	private static let _actionCopyError = "PORTAL_ACTION_COPY_ERROR"
	private static let _actionRemindTomorrow = "PORTAL_ACTION_REMIND_TOMORROW"
	
	private enum SettingsKey {
		static let downloadStarted = "Portal.notifications.downloadStart"
		static let downloadComplete = "Portal.notifications.downloads"
		static let downloadFailed = "Portal.notifications.downloadFailed"
		static let signingComplete = "Portal.notifications.signingComplete"
		static let signingFailed = "Portal.notifications.signingFailed"
		static let certificates = "Portal.notifications.certificates"
	}
	
	private override init() {
		super.init()
		let center = UNUserNotificationCenter.current()
		center.delegate = self
		_registerCategories()
	}
	
	private func _registerCategories() {
		let downloadComplete = UNNotificationCategory(
			identifier: Self._categoryDownloadComplete,
			actions: [
				UNNotificationAction(identifier: Self._actionCopyLink, title: .localized("Copy Link"), options: []),
				UNNotificationAction(identifier: Self._actionRetryDownload, title: .localized("Download Again"), options: [])
			],
			intentIdentifiers: [],
			options: [.customDismissAction]
		)
		let downloadFailed = UNNotificationCategory(
			identifier: Self._categoryDownloadFailed,
			actions: [
				UNNotificationAction(identifier: Self._actionRetryDownload, title: .localized("Retry"), options: []),
				UNNotificationAction(identifier: Self._actionCopyLink, title: .localized("Copy Link"), options: [])
			],
			intentIdentifiers: [],
			options: []
		)
		let signingComplete = UNNotificationCategory(
			identifier: Self._categorySigningComplete,
			actions: [
				UNNotificationAction(identifier: Self._actionCopyBundleID, title: .localized("Copy Bundle ID"), options: [])
			],
			intentIdentifiers: [],
			options: []
		)
		let signingFailed = UNNotificationCategory(
			identifier: Self._categorySigningFailed,
			actions: [
				UNNotificationAction(identifier: Self._actionCopyError, title: .localized("Copy Error"), options: [])
			],
			intentIdentifiers: [],
			options: []
		)
		let certificateExpiry = UNNotificationCategory(
			identifier: Self._categoryCertificateExpiry,
			actions: [
				UNNotificationAction(identifier: Self._actionRemindTomorrow, title: .localized("Remind Me Tomorrow"), options: [])
			],
			intentIdentifiers: [],
			options: []
		)
		UNUserNotificationCenter.current().setNotificationCategories([
			downloadComplete, downloadFailed, signingComplete, signingFailed, certificateExpiry
		])
	}
	
	private func _isEnabled(_ key: String) -> Bool {
		(UserDefaults.standard.object(forKey: key) as? Bool) ?? true
	}
	
	func refreshAuthorizationStatus() async {
		let settings = await UNUserNotificationCenter.current().notificationSettings()
		await MainActor.run { self.authorizationStatus = settings.authorizationStatus }
	}
	
	func requestAuthorization() async throws -> Bool {
		let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
		await refreshAuthorizationStatus()
		return granted
	}
	
	// MARK: - Certificate reminders
	
	func scheduleCertificateReminders() {
		guard _isEnabled(SettingsKey.certificates) else {
			UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
				UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: requests.map(\.identifier).filter { $0.hasPrefix("portal.certificate.") })
			}
			return
		}
		let center = UNUserNotificationCenter.current()
		center.getPendingNotificationRequests { requests in
			center.removePendingNotificationRequests(withIdentifiers: requests.map(\.identifier).filter { $0.hasPrefix("portal.certificate.") })
			DispatchQueue.main.async {
				for certificate in Storage.shared.getAllCertificates() {
					guard let expiration = certificate.expiration else { continue }
					guard expiration > Date() else { continue }
					let proposedFireDate = Calendar.current.date(byAdding: .day, value: -7, to: expiration) ?? expiration
					let fireDate = max(proposedFireDate, Date().addingTimeInterval(5))
					let content = UNMutableNotificationContent()
					content.title = .localized("Certificate expiring soon")
					content.body = .localized("%@ expires in about seven days.", arguments: certificate.nickname ?? .localized("A signing certificate"))
					content.sound = .default
					content.categoryIdentifier = Self._categoryCertificateExpiry
					content.userInfo = [
						"certificateID": certificate.uuid ?? "",
						"certificateName": certificate.nickname ?? ""
					]
					let trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate), repeats: false)
					let request = UNNotificationRequest(identifier: "portal.certificate.\(certificate.uuid ?? UUID().uuidString)", content: content, trigger: trigger)
					center.add(request)
				}
			}
		}
	}
	
	// MARK: - Download notifications
	
	func notifyDownloadStarted(_ fileName: String) {
		guard _isEnabled(SettingsKey.downloadStarted) else { return }
		let content = UNMutableNotificationContent()
		content.title = .localized("Download started")
		content.body = fileName
		content.sound = .default
		_deliver(content)
	}
	
	func notifyDownloadCompleted(_ fileName: String, downloadURL: URL? = nil) {
		guard _isEnabled(SettingsKey.downloadComplete) else { return }
		let content = UNMutableNotificationContent()
		content.title = .localized("Download ready")
		content.body = .localized("%@ is ready. Open Library to sign it.", arguments: fileName)
		content.sound = .default
		content.categoryIdentifier = Self._categoryDownloadComplete
		if let downloadURL {
			content.userInfo = ["url": downloadURL.absoluteString]
		}
		_deliver(content)
	}
	
	func notifyDownloadFailed(_ fileName: String, error: String, downloadURL: URL? = nil) {
		guard _isEnabled(SettingsKey.downloadFailed) else { return }
		let content = UNMutableNotificationContent()
		content.title = .localized("Download failed")
		content.body = "\(fileName): \(error)"
		content.sound = .default
		content.categoryIdentifier = Self._categoryDownloadFailed
		var info: [String: Any] = ["error": error]
		if let downloadURL {
			info["url"] = downloadURL.absoluteString
		}
		content.userInfo = info
		_deliver(content)
	}
	
	// MARK: - Signing notifications
	
	func notifySigningCompleted(appName: String, appIdentifier: String? = nil) {
		guard _isEnabled(SettingsKey.signingComplete) else { return }
		let content = UNMutableNotificationContent()
		content.title = .localized("Signing complete")
		content.body = .localized("%@ was signed and added to Library.", arguments: appName)
		content.sound = .default
		content.categoryIdentifier = Self._categorySigningComplete
		if let appIdentifier, !appIdentifier.isEmpty {
			content.userInfo = ["bundleId": appIdentifier]
		}
		_deliver(content)
	}
	
	func notifySigningFailed(appName: String, error: String) {
		guard _isEnabled(SettingsKey.signingFailed) else { return }
		let content = UNMutableNotificationContent()
		content.title = .localized("Signing failed")
		content.body = "\(appName): \(error)"
		content.sound = .default
		content.categoryIdentifier = Self._categorySigningFailed
		content.userInfo = ["error": error]
		_deliver(content)
	}
	
	private func _deliver(_ content: UNMutableNotificationContent) {
		UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
	}
	
	// MARK: - Notification delegate
	
	func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
		completionHandler([.banner, .list, .sound])
	}
	
	func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
		let action = response.actionIdentifier
		let content = response.notification.request.content
		let userInfo = content.userInfo
		
		switch action {
		case UNNotificationDefaultActionIdentifier, UNNotificationDismissActionIdentifier:
			break
		case Self._actionCopyLink:
			if let url = userInfo["url"] as? String, !url.isEmpty {
				DispatchQueue.main.async { UIPasteboard.general.string = url }
			}
		case Self._actionRetryDownload:
			if let urlString = userInfo["url"] as? String, let url = URL(string: urlString) {
				Task { @MainActor in
					_ = DownloadManager.shared.startDownload(from: url)
				}
			}
		case Self._actionCopyBundleID:
			if let bundleID = userInfo["bundleId"] as? String, !bundleID.isEmpty {
				DispatchQueue.main.async { UIPasteboard.general.string = bundleID }
			}
		case Self._actionCopyError:
			if let error = userInfo["error"] as? String, !error.isEmpty {
				DispatchQueue.main.async { UIPasteboard.general.string = error }
			}
		case Self._actionRemindTomorrow:
			_remindTomorrow(from: content)
		default:
			break
		}
		
		if action != UNNotificationDefaultActionIdentifier, action != UNNotificationDismissActionIdentifier {
			center.removeDeliveredNotifications(withIdentifiers: [response.notification.request.identifier])
		}
		completionHandler()
	}
	
	private func _remindTomorrow(from content: UNNotificationContent) {
		guard _isEnabled(SettingsKey.certificates) else { return }
		let copy = content.mutableCopy() as? UNMutableNotificationContent ?? UNMutableNotificationContent()
		copy.title = content.title
		copy.body = content.body
		copy.sound = .default
		copy.categoryIdentifier = Self._categoryCertificateExpiry
		copy.userInfo = content.userInfo
		let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 24 * 60 * 60, repeats: false)
		let request = UNNotificationRequest(identifier: "portal.certificate.snooze.\(UUID().uuidString)", content: copy, trigger: trigger)
		UNUserNotificationCenter.current().add(request)
	}
}
