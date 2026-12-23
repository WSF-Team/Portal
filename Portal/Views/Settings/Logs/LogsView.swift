import SwiftUI
import UniformTypeIdentifiers

struct LogsView: View {
	@StateObject private var _logging = LoggingManager.shared
	@State private var _filter: LogFilter = .all
	@State private var _isExporting = false
	@State private var _exportDocument: LogFileDocument?
	@State private var _exportContentType: UTType = .json
	@State private var _exportFilename = "Portal-Logs"
	@State private var _errorMessage: String?
	@State private var _showError = false

	enum LogFilter: String, CaseIterable, Identifiable {
		case all = "All"
		case errors = "Errors"
		case warnings = "Warnings"
		case info = "Basic"
		case verbose = "Verbose"

		var id: String { rawValue }
	}

	private var _filteredEntries: [LogEntry] {
		let entries = _logging.entries
		switch _filter {
		case .all:
			return entries
		case .errors:
			return entries.filter { $0.level == .error }
		case .warnings:
			return entries.filter { $0.level == .warning }
		case .info:
			return entries.filter { $0.level == .info }
		case .verbose:
			return entries.filter { $0.level == .verbose }
		}
	}

	var body: some View {
		List {
			Section {
				Picker("Show", selection: $_filter) {
					ForEach(LogFilter.allCases) { filter in
						Text(filter.rawValue).tag(filter)
					}
				}
				.pickerStyle(.segmented)

				Toggle("Verbose Logging", isOn: Binding(
					get: { _logging.verboseLoggingEnabled },
					set: { _logging.verboseLoggingEnabled = $0 }
				))
			} footer: {
				Text("Verbose logs contain detailed diagnostic steps. Errors are red, warnings are yellow and basic logs use the system font.")
			}

			Section {
				if _filteredEntries.isEmpty {
					Text("No Logs")
						.font(.subheadline)
						.foregroundStyle(.secondary)
				} else {
					ForEach(_filteredEntries.reversed()) { entry in
						_logRow(entry)
					}
				}
			} header: {
				Text("\(_filteredEntries.count) Entries")
			}
		}
		.navigationTitle("Logs")
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Menu {
					Button {
						_export(.json)
					} label: {
						Label("Export as JSON", systemImage: "curlybraces")
					}
					Button {
						_export(.plist)
					} label: {
						Label("Export as Plist", systemImage: "list.bullet.rectangle")
					}
					Divider()
					Button(role: .destructive) {
						_logging.clear()
					} label: {
						Label("Clear Logs", systemImage: "trash")
					}
				} label: {
					Image(systemName: "ellipsis.circle")
				}
			}
		}
		.fileExporter(
			isPresented: $_isExporting,
			document: _exportDocument,
			contentType: _exportContentType,
			defaultFilename: _exportFilename
		) { result in
			switch result {
			case .success(let url):
				LoggingManager.info("Exported logs to \(url.lastPathComponent)", category: "Logs")
			case .failure(let error):
				LoggingManager.error(error, category: "Logs", context: "Export failed")
				_errorMessage = error.localizedDescription
				_showError = true
			}
		}
		.alert("Export Failed", isPresented: $_showError) {
			Button("OK", role: .cancel) { _errorMessage = nil }
		} message: {
			Text(_errorMessage ?? "Could not export logs.")
		}
	}

	@ViewBuilder
	private func _logRow(_ entry: LogEntry) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack(spacing: 6) {
				Text(entry.level.label)
					.font(.caption.weight(.semibold))
					.foregroundStyle(_color(for: entry.level))
				Text(entry.category)
					.font(.caption)
					.foregroundStyle(.secondary)
				Spacer()
				Text(entry.date, format: .dateTime.month().day().hour().minute().second())
					.font(.caption2)
					.foregroundStyle(.secondary)
			}
			Text(entry.message)
				.font(_font(for: entry.level))
				.foregroundStyle(_color(for: entry.level))
				.textSelection(.enabled)
		}
		.padding(.vertical, 2)
	}

	private func _color(for level: LogLevel) -> Color {
		switch level {
		case .error: .red
		case .warning: .yellow
		case .info, .verbose: .primary
		}
	}

	private func _font(for level: LogLevel) -> Font {
		switch level {
		case .verbose: .footnote
		case .info, .warning, .error: .subheadline
		}
	}

	private func _export(_ format: LogExportFormat) {
		do {
			let data = try _logging.exportData(as: format)
			_exportDocument = LogFileDocument(data: data)
			_exportContentType = format == .json ? .json : .propertyList
			let formatter = DateFormatter()
			formatter.dateFormat = "yyyy-MM-dd-HHmmss"
			_exportFilename = "Portal-Logs-\(formatter.string(from: Date()))"
			_isExporting = true
		} catch {
			LoggingManager.error(error, category: "Logs", context: "Export failed")
			_errorMessage = error.localizedDescription
			_showError = true
		}
	}
}

struct LogFileDocument: FileDocument {
	static var readableContentTypes: [UTType] { [.json, .propertyList] }

	var data: Data

	init(data: Data) {
		self.data = data
	}

	init(configuration: ReadConfiguration) throws {
		self.data = configuration.file.regularFileContents ?? Data()
	}

	func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
		FileWrapper(regularFileWithContents: data)
	}
}
