import SwiftUI
import NimbleExtensions

struct UpdateBannerView: View {
	@ObservedObject var updateChecker: PortalUpdateChecker
	
	var body: some View {
		ZStack {
			if let update = updateChecker.availableUpdate {
				HStack(spacing: 12) {
					Button {
						UIApplication.open(update.url)
					} label: {
						HStack(spacing: 12) {
							Image(systemName: "arrow.down.circle.fill")
								.font(.title2)
							VStack(alignment: .leading, spacing: 2) {
								Text(String.localized("Update Available!"))
									.font(.subheadline.weight(.semibold))
								Text(String.localized(
									"Portal %@ is available. You are using version %@.",
									arguments: update.version, update.localVersion
								))
								.font(.caption)
								.opacity(0.9)
								.multilineTextAlignment(.leading)
							}
							Spacer(minLength: 0)
							Image(systemName: "chevron.right")
								.font(.footnote.weight(.semibold))
						}
						.contentShape(Rectangle())
					}
					.buttonStyle(.plain)
					
					Button {
						updateChecker.dismiss()
					} label: {
						Image(systemName: "xmark")
							.font(.footnote.weight(.semibold))
							.padding(6)
					}
					.buttonStyle(.plain)
					.accessibilityLabel(Text(String.localized("Dismiss")))
				}
				.foregroundStyle(.white)
				.padding(.horizontal, 14)
				.padding(.vertical, 10)
				.background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
				.padding(.horizontal)
				.padding(.top, 4)
				.transition(.move(edge: .top).combined(with: .opacity))
			}
		}
		.animation(.spring(), value: updateChecker.availableUpdate)
		.guidanceTip(.updateBanner)
	}
}
