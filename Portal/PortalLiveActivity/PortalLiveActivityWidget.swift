import ActivityKit
import SwiftUI
import WidgetKit

struct PortalActivityAttributes: ActivityAttributes {
	struct ContentState: Codable, Hashable {
		var title: String
		var progress: Double
		var status: String
	}
	
	var downloadID: String
}

@main
struct PortalLiveActivityWidget: WidgetBundle {
	var body: some Widget {
		PortalDownloadLiveActivity()
	}
}

struct PortalDownloadLiveActivity: Widget {
	var body: some WidgetConfiguration {
		ActivityConfiguration(for: PortalActivityAttributes.self) { context in
			HStack(spacing: 14) {
				Image(systemName: "arrow.down.circle.fill")
					.font(.title2)
					.foregroundStyle(.tint)
				VStack(alignment: .leading, spacing: 6) {
					Text(context.state.title).font(.headline).lineLimit(1)
					ProgressView(value: context.state.progress)
					Text(context.state.status).font(.caption).foregroundStyle(.secondary)
				}
				Text(context.state.progress, format: .percent.precision(.fractionLength(0)))
					.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
			}
			.padding()
			.activityBackgroundTint(Color(uiColor: .secondarySystemBackground))
			.activitySystemActionForegroundColor(.primary)
		} dynamicIsland: { context in
			DynamicIsland {
				DynamicIslandExpandedRegion(.leading) {
					Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
				}
				DynamicIslandExpandedRegion(.trailing) {
					Text(context.state.progress, format: .percent.precision(.fractionLength(0))).font(.caption.monospacedDigit())
				}
				DynamicIslandExpandedRegion(.center) {
					Text(context.state.title).font(.caption).lineLimit(1)
				}
				DynamicIslandExpandedRegion(.bottom) {
					VStack(alignment: .leading, spacing: 6) {
						ProgressView(value: context.state.progress)
						Text(context.state.status).font(.caption2).foregroundStyle(.secondary)
					}
				}
			} compactLeading: {
				Image(systemName: "arrow.down.circle.fill")
			} compactTrailing: {
				Text(context.state.progress, format: .percent.precision(.fractionLength(0))).font(.caption2.monospacedDigit())
			} minimal: {
				Image(systemName: "arrow.down.circle.fill")
			}
		}
	}
}
