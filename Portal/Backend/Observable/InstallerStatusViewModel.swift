import Foundation
import Combine

extension InstallerStatusViewModel {
	enum InstallerStatus {
		case none
		case ready
		case sendingManifest
		case sendingPayload
		case installing
		case completed(Result<Void, Error>)
		case broken(Error)
	}
}

class InstallerStatusViewModel: ObservableObject {
	@Published var status: InstallerStatus
	@Published var packageProgress: Double = 0.0
	@Published var installProgress: Double = 0.0

	var overallProgress: Double {
		(installProgress + packageProgress) / 2.0
	}

	var isCompleted: Bool {
		if case .completed = status {
			true
		} else {
			false
		}
	}

	init(status: InstallerStatus = .none) {
		self.status = status
	}
}

extension InstallerStatusViewModel {
	var statusImage: String {
		switch status {
		case .none: "archivebox.fill"
		case .ready: "app.gift"
		case .sendingManifest, .sendingPayload: "paperplane.fill"
		case .installing: "square.and.arrow.down"
		case .completed: "app.badge.checkmark"
		case .broken: "exclamationmark.triangle.fill"
		}
	}

	var statusLabel: String {
		switch status {
		case .none: .localized("Packaging")
		case .ready: .localized("Ready")
		case .sendingManifest: .localized("Sending Manifest")
		case .sendingPayload: .localized("Sending Payload")
		case .installing: .localized("Installing")
		case .completed: .localized("Completed")
		case .broken: .localized("Error")
		}
	}
}
