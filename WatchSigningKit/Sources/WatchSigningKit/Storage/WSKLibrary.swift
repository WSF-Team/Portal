import Foundation

// MARK: - Application library

public enum WSKApplicationLibraryStatus: String, Codable, Sendable {
    case imported
    case signed
    case exported
    case submittedForInstallation
    case installed
    case installationUnverified
    case failed
}

public struct WSKLibraryEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var bundleIdentifier: String?
    public var version: String?
    public var packageKind: WSKPackageKind
    public var originalPackageReference: String?
    public var signedPackageReference: String?
    public var exportedPackageReference: String?
    public var iconPath: String?
    public var importedAt: Date
    public var signingDate: Date?
    public var signingIdentityReference: String?
    public var provisioningExpirationDate: Date?
    public var compatibilitySummary: String?
    public var status: WSKApplicationLibraryStatus
    public var installationAttempts: Int
    public var lastInstallationOutcome: WSKInstallationOutcome?
    public var signingDiagnostics: [String]
    public var watchBundleIdentifier: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        bundleIdentifier: String? = nil,
        version: String? = nil,
        packageKind: WSKPackageKind,
        originalPackageReference: String? = nil,
        signedPackageReference: String? = nil,
        exportedPackageReference: String? = nil,
        iconPath: String? = nil,
        importedAt: Date = Date(),
        signingDate: Date? = nil,
        signingIdentityReference: String? = nil,
        provisioningExpirationDate: Date? = nil,
        compatibilitySummary: String? = nil,
        status: WSKApplicationLibraryStatus = .imported,
        installationAttempts: Int = 0,
        lastInstallationOutcome: WSKInstallationOutcome? = nil,
        signingDiagnostics: [String] = [],
        watchBundleIdentifier: String? = nil
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.packageKind = packageKind
        self.originalPackageReference = originalPackageReference
        self.signedPackageReference = signedPackageReference
        self.exportedPackageReference = exportedPackageReference
        self.iconPath = iconPath
        self.importedAt = importedAt
        self.signingDate = signingDate
        self.signingIdentityReference = signingIdentityReference
        self.provisioningExpirationDate = provisioningExpirationDate
        self.compatibilitySummary = compatibilitySummary
        self.status = status
        self.installationAttempts = installationAttempts
        self.lastInstallationOutcome = lastInstallationOutcome
        self.signingDiagnostics = signingDiagnostics
        self.watchBundleIdentifier = watchBundleIdentifier
    }
}

public final class WSKApplicationLibrary: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("WatchSigningKit", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.fileURL = folder.appendingPathComponent("library.json")
    }

    public func entries() -> [WSKLibraryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return _read().sorted { $0.importedAt > $1.importedAt }
    }

    @discardableResult
    public func upsert(_ entry: WSKLibraryEntry) -> WSKLibraryEntry {
        lock.lock()
        var all = _read()
        if let index = all.firstIndex(where: { $0.id == entry.id }) {
            all[index] = entry
        } else {
            all.append(entry)
        }
        _write(all)
        lock.unlock()
        return entry
    }

    public func update(id: String, _ mutate: (inout WSKLibraryEntry) -> Void) {
        lock.lock()
        var all = _read()
        if let index = all.firstIndex(where: { $0.id == id }) {
            mutate(&all[index])
            _write(all)
        }
        lock.unlock()
    }

    public func remove(id: String) {
        lock.lock()
        var all = _read()
        all.removeAll { $0.id == id }
        _write(all)
        lock.unlock()
    }

    public func clear() {
        lock.lock()
        _write([])
        lock.unlock()
    }

    private func _read() -> [WSKLibraryEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([WSKLibraryEntry].self, from: data)) ?? []
    }

    private func _write(_ entries: [WSKLibraryEntry]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
