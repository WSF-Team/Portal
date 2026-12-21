import SwiftUI
import LegacyKit

/// Log console for the legacy runtime. Mirrors `LegacyRuntime.events` and
/// keeps a bounded in-memory history.
@MainActor
final class LegacyRuntimeLogStore: ObservableObject {
	@Published private(set) var lines: [String] = []
	private let limit = 500

	func append(_ line: String) {
		lines.append(line)
		if lines.count > limit { lines.removeFirst(lines.count - limit) }
	}

	func clear() { lines.removeAll() }
}

/// Displays runtime log output and lifecycle state.
struct LegacyRuntimeLogsView: View {
	@StateObject private var logs = LegacyRuntimeLogStore()
	@State private var runtime: LegacyRuntime?
	@State private var eventTask: Task<Void, Never>?

	var body: some View {
		VStack(spacing: 0) {
			if let runtime {
				LabeledContent("State", value: runtime.state.rawValue)
					.font(.footnote)
					.padding(.horizontal)
					.padding(.vertical, 6)
					.background(.thinMaterial)
			}
			ScrollViewReader { proxy in
				ScrollView {
					LazyVStack(alignment: .leading, spacing: 2) {
						ForEach(Array(logs.lines.enumerated()), id: \.offset) { _, line in
							Text(line)
								.font(.system(.caption, design: .monospaced))
								.frame(maxWidth: .infinity, alignment: .leading)
								.id(line)
						}
					}
					.padding(8)
				}
				.onChange(of: logs.lines.count) { _ in
					if let last = logs.lines.last {
						withAnimation { proxy.scrollTo(last, anchor: .bottom) }
					}
				}
			}
		}
		.navigationTitle("Runtime Logs")
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Button("Clear") { logs.clear() }
			}
		}
		.task {
			let rt = LegacyRuntime()
			runtime = rt
			eventTask = Task {
				for await event in rt.events {
					await MainActor.run {
						switch event {
						case .log(let line): logs.append(line)
						case .stateChanged(let state): logs.append("[state] \(state.rawValue)")
						case .guestCrashed(let message): logs.append("[crash] \(message)")
						case .guestExited(let code): logs.append("[exit] code \(code)")
						}
					}
				}
			}
		}
		.onDisappear {
			eventTask?.cancel()
			runtime?.stop()
		}
	}
}
