import Foundation
import Combine
import UserNotifications

final class PortalNotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
	static let shared = PortalNotificationManager()
	
	@Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
	
	private override init() {
		super.init()
		UNUserNotificationCenter.current().delegate = self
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
	
	func scheduleCertificateReminders() {
		guard UserDefaults.standard.object(forKey: "Portal.notifications.certificates") as? Bool ?? true else {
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
					content.title = "Certificate expiring soon"
					content.body = "\(certificate.nickname ?? "A signing certificate") expires in about seven days."
					content.sound = .default
					let trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate), repeats: false)
					let request = UNNotificationRequest(identifier: "portal.certificate.\(certificate.uuid ?? UUID().uuidString)", content: content, trigger: trigger)
					center.add(request)
				}
			}
		}
	}
	
	func notifyDownloadCompleted(_ fileName: String) {
		guard UserDefaults.standard.object(forKey: "Portal.notifications.downloads") as? Bool ?? true else { return }
		let content = UNMutableNotificationContent()
		content.title = "Download ready"
		content.body = "\(fileName) is ready in Portal."
		content.sound = .default
		UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
	}
	
	func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
		completionHandler([.banner, .sound])
	}
}
