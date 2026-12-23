import ActivityKit
import SwiftUI
import WidgetKit

struct PortalActivityAttributes: ActivityAttributes {
	struct ContentState: Codable, Hashable {
		var title: String
		var progress: Double
		var status: String
		var symbol: String?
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
	private func symbol(for state: PortalActivityAttributes.ContentState) -> String {
		if let symbol = state.symbol, !symbol.isEmpty {
			return symbol
		}
		return "arrow.down.circle.fill"
	}
	
	var body: some WidgetConfiguration {
		ActivityConfiguration(for: PortalActivityAttributes.self) { context in
			HStack(spacing: 14) {
				Image(systemName: symbol(for: context.state))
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
					Image(systemName: symbol(for: context.state)).foregroundStyle(.tint)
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
				Image(systemName: symbol(for: context.state))
			} compactTrailing: {
				Text(context.state.progress, format: .percent.precision(.fractionLength(0))).font(.caption2.monospacedDigit())
			} minimal: {
				Image(systemName: symbol(for: context.state))
			}
		}
	}
}
