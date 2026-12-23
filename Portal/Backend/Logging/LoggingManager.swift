import Foundation
import UIKit

/// The single place that collects, stores and exports Portal logs.
///
/// All logs in the app must go through `LoggingManager`. It keeps simple
/// (`info`) logs for normal events, `warning` logs for recoverable problems,
/// `error` logs for failures and optional `verbose` logs for detailed
/// diagnostics.
enum LogLevel: String, Codable, CaseIterable, Sendable {
	case verbose
	case info
	case warning
	case error

	var label: String {
		switch self {
		case .verbose: "Verbose"
		case .info: "Info"
		case .warning: "Warning"
		case .error: "Error"
		}
	}
}

struct LogEntry: Codable, Identifiable, Sendable {
	let id: UUID
	let date: Date
	let level: LogLevel
	let category: String
	let message: String
	let file: String
	let function: String
	let line: Int
}

enum LogExportFormat: String, CaseIterable {
	case json
	case plist

	var fileExtension: String {
		switch self {
		case .json: "json"
		case .plist: "plist"
		}
	}
}

/// A full log report. It holds the collected logs plus environment details
/// that help to find the cause of a problem.
struct LogReport: Codable {
	struct DeviceInfo: Codable {
		let modelIdentifier: String
		let modelName: String
		let systemName: String
		let systemVersion: String
		let idiom: String
	}

	struct AppInfo: Codable {
		let name: String
		let bundleIdentifier: String
		let version: String
		let build: String
	}

	struct StorageInfo: Codable {
		let appBundleSizeBytes: Int64
		let documentsSizeBytes: Int64
		let freeDiskSpaceBytes: Int64
		let totalDiskSpaceBytes: Int64
	}

	struct AppRecord: Codable {
		let kind: String
		let name: String?
		let bundleIdentifier: String?
		let version: String?
		let date: Date?
		let sizeBytes: Int64
		let certificateUUID: String?
		let sourceURL: String?
	}

	let generatedAt: Date
	let device: DeviceInfo
	let app: AppInfo
	let storage: StorageInfo
	let recentlySignedApps: [AppRecord]
	let recentlyImportedApps: [AppRecord]
	let bundleIdentifiers: [String]
	let logs: [LogEntry]
}

final class LoggingManager: ObservableObject {
	static let shared = LoggingManager()

	/// Logs shown in the app. Updated on the main thread.
	@Published private(set) var entries: [LogEntry] = []

	/// When true, `verbose` logs are collected too.
	@Published var verboseLoggingEnabled: Bool {
		didSet {
			UserDefaults.standard.set(verboseLoggingEnabled, forKey: Self._verboseKey)
		}
	}

	private static let _verboseKey = "portal.verboseLoggingEnabled"
	private static let _maxEntries = 2000

	private let _queue = DispatchQueue(label: "com.wsfteam.portal.logging", qos: .utility)
	private let _fileURL: URL
	private var _storedEntries: [LogEntry]

	private init() {
		let defaults = UserDefaults.standard
		if defaults.object(forKey: Self._verboseKey) == nil {
			defaults.set(true, forKey: Self._verboseKey)
		}
		self.verboseLoggingEnabled = defaults.bool(forKey: Self._verboseKey)
		self._fileURL = Self._makeFileURL()
		let loaded = Self._load(from: _fileURL)
		self._storedEntries = loaded
		self.entries = loaded
	}

	// MARK: - Logging

	/// True when verbose logs should be collected. Safe to call from any thread.
	static var isVerboseEnabled: Bool {
		if UserDefaults.standard.object(forKey: _verboseKey) == nil {
			return true
		}
		return UserDefaults.standard.bool(forKey: _verboseKey)
	}

	static func verbose(
		_ message: @autoclosure () -> String,
		category: String = "General",
		file: StaticString = #fileID,
		function: String = #function,
		line: UInt = #line
	) {
		guard isVerboseEnabled else { return }
		shared._append(level: .verbose, message: message(), category: category, file: "\(file)", function: function, line: Int(line))
	}

	static func info(
		_ message: @autoclosure () -> String,
		category: String = "General",
		file: StaticString = #fileID,
		function: String = #function,
		line: UInt = #line
	) {
		shared._append(level: .info, message: message(), category: category, file: "\(file)", function: function, line: Int(line))
	}

	static func warning(
		_ message: @autoclosure () -> String,
		category: String = "General",
		file: StaticString = #fileID,
		function: String = #function,
		line: UInt = #line
	) {
		shared._append(level: .warning, message: message(), category: category, file: "\(file)", function: function, line: Int(line))
	}

	static func error(
		_ message: @autoclosure () -> String,
		category: String = "General",
		file: StaticString = #fileID,
		function: String = #function,
		line: UInt = #line
	) {
		shared._append(level: .error, message: message(), category: category, file: "\(file)", function: function, line: Int(line))
	}

	/// Logs an `Error` value as an error entry.
	static func error(
		_ error: Error,
		category: String = "General",
		context: String? = nil,
		file: StaticString = #fileID,
		function: String = #function,
		line: UInt = #line
	) {
		let prefix = context.map { "\($0): " } ?? ""
		shared._append(
			level: .error,
			message: "\(prefix)\(error.localizedDescription)",
			category: category,
			file: "\(file)",
			function: function,
			line: Int(line)
		)
	}

	private func _append(level: LogLevel, message: String, category: String, file: String, function: String, line: Int) {
		let entry = LogEntry(
			id: UUID(),
			date: Date(),
			level: level,
			category: category,
			message: message,
			file: file,
			function: function,
			line: line
		)
		_queue.async {
			self._storedEntries.append(entry)
			if self._storedEntries.count > Self._maxEntries {
				self._storedEntries.removeFirst(self._storedEntries.count - Self._maxEntries)
			}
			Self._save(self._storedEntries, to: self._fileURL)
			let snapshot = self._storedEntries
			DispatchQueue.main.async {
				self.entries = snapshot
			}
		}
	}

	func clear() {
		_queue.async {
			self._storedEntries.removeAll()
			try? FileManager.default.removeItem(at: self._fileURL)
			DispatchQueue.main.async {
				self.entries = []
			}
		}
	}

	// MARK: - Report and export

	/// Builds a report with device details, app details, app sizes, recently
	/// signed apps and all collected logs. Must run on the main thread because
	/// it reads Core Data objects.
	@MainActor
	func makeReport() -> LogReport {
		let device = UIDevice.current
		let modelIdentifier = Self._deviceModelIdentifier()
		let info = Bundle.main.infoDictionary ?? [:]
		let appInfo = LogReport.AppInfo(
			name: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? "Portal",
			bundleIdentifier: Bundle.main.bundleIdentifier ?? "unknown",
			version: info["CFBundleShortVersionString"] as? String ?? "unknown",
			build: info["CFBundleVersion"] as? String ?? "unknown"
		)

		let apps = Storage.shared.getApps()
		let signed = apps.compactMap { $0 as? Signed }
		let imported = apps.compactMap { $0 as? Imported }

		let signedRecords = signed
			.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
			.prefix(10)
			.map { app -> LogReport.AppRecord in
				let directory = Storage.shared.getUuidDirectory(for: app)
				return LogReport.AppRecord(
					kind: "signed",
					name: app.name,
					bundleIdentifier: app.identifier,
					version: app.version,
					date: app.date,
					sizeBytes: directory.map { FileManager.default.directorySize(at: $0) } ?? 0,
					certificateUUID: app.certificate?.uuid,
					sourceURL: app.source?.absoluteString
				)
			}

		let importedRecords = imported
			.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
			.prefix(10)
			.map { app -> LogReport.AppRecord in
				let directory = Storage.shared.getUuidDirectory(for: app)
				return LogReport.AppRecord(
					kind: "imported",
					name: app.name,
					bundleIdentifier: app.identifier,
					version: app.version,
					date: app.date,
					sizeBytes: directory.map { FileManager.default.directorySize(at: $0) } ?? 0,
					certificateUUID: nil,
					sourceURL: app.source?.absoluteString
				)
			}

		let bundleIdentifiers = Array(Set(apps.compactMap(\.identifier))).sorted()

		let volumeURL = URL(fileURLWithPath: NSHomeDirectory())
		let volumeValues = try? volumeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
		let storage = LogReport.StorageInfo(
			appBundleSizeBytes: FileManager.default.directorySize(at: Bundle.main.bundleURL),
			documentsSizeBytes: FileManager.default.directorySize(at: URL.documentsDirectory),
			freeDiskSpaceBytes: Int64(volumeValues?.volumeAvailableCapacityForImportantUsage ?? 0),
			totalDiskSpaceBytes: Int64(volumeValues?.volumeTotalCapacity ?? 0)
		)

		let system = UIDevice.current.systemName
		let idiom: String
		switch device.userInterfaceIdiom {
		case .phone: idiom = "phone"
		case .pad: idiom = "pad"
		case .tv: idiom = "tv"
		case .mac: idiom = "mac"
		case .carPlay: idiom = "carPlay"
		default: idiom = "other"
		}

		return LogReport(
			generatedAt: Date(),
			device: LogReport.DeviceInfo(
				modelIdentifier: modelIdentifier,
				modelName: DeviceMap.name(for: modelIdentifier),
				systemName: system,
				systemVersion: device.systemVersion,
				idiom: idiom
			),
			app: appInfo,
			storage: storage,
			recentlySignedApps: signedRecords,
			recentlyImportedApps: importedRecords,
			bundleIdentifiers: bundleIdentifiers,
			logs: entries
		)
	}

	@MainActor
	func exportData(as format: LogExportFormat) throws -> Data {
		let report = makeReport()
		switch format {
		case .json:
			let encoder = JSONEncoder()
			encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
			encoder.dateEncodingStrategy = .iso8601
			return try encoder.encode(report)
		case .plist:
			let encoder = PropertyListEncoder()
			encoder.outputFormat = .xml
			return try encoder.encode(report)
		}
	}

	// MARK: - Helpers

	private static func _deviceModelIdentifier() -> String {
		var systemInfo = utsname()
		uname(&systemInfo)
		return withUnsafeBytes(of: &systemInfo.machine) { pointer in
			guard let base = pointer.baseAddress else { return "unknown" }
			return String(cString: base.assumingMemoryBound(to: CChar.self))
		}
	}

	private static func _makeFileURL() -> URL {
		let fileManager = FileManager.default
		let base = (try? fileManager.url(
			for: .applicationSupportDirectory,
			in: .userDomainMask,
			appropriateFor: nil,
			create: true
		)) ?? fileManager.temporaryDirectory
		let directory = base.appendingPathComponent("PortalLogs", isDirectory: true)
		try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
		return directory.appendingPathComponent("logs.json")
	}

	private static func _load(from url: URL) -> [LogEntry] {
		guard let data = try? Data(contentsOf: url) else { return [] }
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		return (try? decoder.decode([LogEntry].self, from: data)) ?? []
	}

	private static func _save(_ entries: [LogEntry], to url: URL) {
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		guard let data = try? encoder.encode(entries) else { return }
		try? data.write(to: url, options: .atomic)
	}
}
