import Foundation
import Security

// MARK: - Certificate identity model

public struct WSKCertificateSummary: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let commonName: String
    public let teamIdentifier: String?
    public let organization: String?
    public let serialNumber: String
    public let notBefore: Date?
    public let notAfter: Date?
    public let isImported: Bool

    public func isExpired(at date: Date = Date()) -> Bool {
        guard let notAfter else { return false }
        return notAfter <= date
    }

    public var expiration: Date? { notAfter }
}

/// Holds a SecIdentity for the lifetime of a signing session. The identity is
/// never written to logs or persisted in plain text.
public final class WSKCertificateIdentity: @unchecked Sendable {
    public let identity: SecIdentity
    public let certificate: SecCertificate
    public let certificateData: Data
    public let info: WSKX509Info
    public let chain: [SecCertificate]
    public let summary: WSKCertificateSummary
    /// Key ID returned by SecPKCS12Import, used to remove imported keychain items.
    public var importedKeyID: Data?

    public init(identity: SecIdentity, certificate: SecCertificate, chain: [SecCertificate] = []) throws {
        self.identity = identity
        self.certificate = certificate
        let data = SecCertificateCopyData(certificate) as Data
        self.certificateData = data
        self.info = try WSKX509.parse(data)
        self.chain = chain
        let teamID = info.organizationalUnit
        self.summary = WSKCertificateSummary(
            id: WSKHash.sha256Hex(data),
            commonName: info.commonName ?? (SecCertificateCopySubjectSummary(certificate) as String?) ?? "Certificate",
            teamIdentifier: teamID,
            organization: info.organization,
            serialNumber: info.serialNumber.map { String(format: "%02x", $0) }.joined(),
            notBefore: info.notBefore,
            notAfter: info.notAfter,
            isImported: true
        )
    }

    public class func pkcs12(data: Data, password: String) throws -> (identity: WSKCertificateIdentity, extraCertificates: [SecCertificate]) {
        var importOptions: [String: Any] = [kSecImportExportPassphrase as String: password]
        #if targetEnvironment(macCatalyst)
        if #available(macCatalyst 18.0, *) {
            importOptions[kSecImportToMemoryOnly as String] = true
        }
        #elseif os(iOS)
        if #available(iOS 18.0, *) {
            importOptions[kSecImportToMemoryOnly as String] = true
        }
        #endif
        var itemsRef: CFArray?
        let status = SecPKCS12Import(data as CFData, importOptions as CFDictionary, &itemsRef)
        switch status {
        case errSecSuccess:
            break
        case errSecAuthFailed, errSecPkcs12VerifyFailure:
            throw WSKError(
                .incorrectCertificatePassword,
                "The password for this PKCS#12 file is not correct.",
                diagnosticDetail: "Security status \(status)",
                failedOperation: "Import certificate",
                recoverySuggestion: "Check the certificate password and try again."
            )
        case errSecDecode:
            throw WSKError(
                .invalidCertificate,
                "This file is not valid PKCS#12 data.",
                diagnosticDetail: "Security status \(status)",
                failedOperation: "Import certificate",
                recoverySuggestion: "Choose a .p12 file exported from Keychain Access or Xcode."
            )
        default:
            throw WSKError(
                .invalidCertificate,
                "The certificate could not be imported.",
                diagnosticDetail: "Security status \(status): \((SecCopyErrorMessageString(status, nil) as String?) ?? "unknown")",
                failedOperation: "Import certificate"
            )
        }
        guard let items = itemsRef as? [[String: Any]], let first = items.first else {
            throw WSKError(.invalidCertificate, "The PKCS#12 file contains no identity.", failedOperation: "Import certificate")
        }
        guard let identityRef = first[kSecImportItemIdentity as String] else {
            throw WSKError(.invalidCertificate, "The PKCS#12 file has no signing identity.", failedOperation: "Import certificate")
        }
        let secIdentity = identityRef as! SecIdentity
        var certRef: SecCertificate?
        guard SecIdentityCopyCertificate(secIdentity, &certRef) == errSecSuccess, let certificate = certRef else {
            throw WSKError(.invalidCertificate, "The identity has no certificate.", failedOperation: "Import certificate")
        }
        let chain = (first[kSecImportItemCertChain as String] as? [SecCertificate]) ?? []
        let identity = try WSKCertificateIdentity(identity: secIdentity, certificate: certificate, chain: chain.filter { $0 !== certificate })
        identity.importedKeyID = first[kSecImportItemKeyID as String] as? Data
        return (identity, chain)
    }
}

// MARK: - Importer

public enum WSKCertificateImporter {
    public static let maximumP12Size = 8 * 1024 * 1024

    public static func importPKCS12(data: Data, password: String) throws -> WSKCertificateIdentity {
        guard !data.isEmpty else {
            throw WSKError(.invalidCertificate, "The PKCS#12 file is empty.", failedOperation: "Import certificate")
        }
        guard data.count <= maximumP12Size else {
            throw WSKError(.invalidCertificate, "The PKCS#12 file is too large.", diagnosticDetail: "\(data.count) bytes", failedOperation: "Import certificate")
        }
        return try WSKCertificateIdentity.pkcs12(data: data, password: password).identity
    }
}

// MARK: - Validator

public enum WSKCertificateValidator {
    public static func validate(
        _ identity: WSKCertificateIdentity,
        date: Date = Date(),
        teamIdentifier: String? = nil,
        profile: WSKProvisioningProfile? = nil
    ) throws {
        if let profile {
            guard !profile.isExpired(at: date) else {
                throw WSKError(
                    .expiredProvisioningProfile,
                    "The provisioning profile \"\(profile.name ?? profile.uuid)\" has expired.",
                    diagnosticDetail: "Expiration: \(profile.expirationDate)",
                    failedOperation: "Validate provisioning profile",
                    recoverySuggestion: "Create a new provisioning profile with your developer account."
                )
            }
            let matchesCertificate = profile.developerCertificates.contains { $0 == identity.certificateData }
            if !profile.developerCertificates.isEmpty && !matchesCertificate {
                throw WSKError(
                    .invalidProvisioningProfile,
                    "This provisioning profile does not include the selected signing certificate.",
                    affectedBundle: profile.applicationIdentifier,
                    failedOperation: "Validate certificate and profile",
                    recoverySuggestion: "Use a profile that was created for this certificate."
                )
            }
            if let teamIdentifier, let profileTeam = profile.teamIdentifiers.first, teamIdentifier != profileTeam {
                throw WSKError(
                    .invalidProvisioningProfile,
                    "The provisioning profile belongs to a different developer team.",
                    diagnosticDetail: "Certificate team \(teamIdentifier), profile team \(profileTeam)",
                    failedOperation: "Validate certificate and profile"
                )
            }
        }
        guard !identity.summary.isExpired(at: date) else {
            throw WSKError(.expiredCertificate, "The signing certificate has expired.", failedOperation: "Validate certificate")
        }
    }
}

// MARK: - Keychain manager

public final class WSKKeychainManager: @unchecked Sendable {
    public static let defaultService = "com.Portal.WatchSigningKit"
    private let service: String
    private let lock = NSLock()
    private var _memory: [String: String] = [:] // fallback when keychain is unavailable

    public init(service: String = WSKKeychainManager.defaultService) {
        self.service = service
    }

    private func _query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    public func savePassword(_ password: String, for account: String) -> Bool {
        let data = Data(password.utf8)
        let query = _query(account)
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess {
            lock.lock()
            _memory[account] = password
            lock.unlock()
            return false
        }
        return true
    }

    public func loadPassword(for account: String) -> String? {
        var query = _query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            return String(data: data, encoding: .utf8)
        }
        lock.lock()
        let fallback = _memory[account]
        lock.unlock()
        return fallback
    }

    public func deletePassword(for account: String) {
        SecItemDelete(_query(account) as CFDictionary)
        lock.lock()
        _memory.removeValue(forKey: account)
        lock.unlock()
    }

    public func deleteAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        SecItemDelete(query as CFDictionary)
        lock.lock()
        _memory.removeAll()
        lock.unlock()
    }

    /// Deletes an identity's key and certificate from the default keychain
    /// when SecPKCS12Import placed them there (older OS versions).
    public func deleteImportedIdentity(keyID: Data?, certificate: SecCertificate?) {
        if let keyID {
            let keyQuery: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecAttrApplicationLabel as String: keyID
            ]
            SecItemDelete(keyQuery as CFDictionary)
        }
        if let certificate {
            // Resolve the certificate to a persistent reference, then delete by
            // that reference (kSecValueRef alone does not delete reliably).
            let copyQuery: [String: Any] = [
                kSecClass as String: kSecClassCertificate,
                kSecValueRef as String: certificate,
                kSecReturnPersistentRef as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var persistentRef: CFTypeRef?
            if SecItemCopyMatching(copyQuery as CFDictionary, &persistentRef) == errSecSuccess, let persistentRef {
                let deleteQuery: [String: Any] = [
                    kSecClass as String: kSecClassCertificate,
                    kSecValuePersistentRef as String: persistentRef
                ]
                SecItemDelete(deleteQuery as CFDictionary)
            }
            // Fallback: remove any keychain certificate with the same label,
            // in case the certificate item was stored with a different ref.
            if let label = SecCertificateCopySubjectSummary(certificate) as String?, !label.isEmpty {
                let labelQuery: [String: Any] = [
                    kSecClass as String: kSecClassCertificate,
                    kSecAttrLabel as String: label
                ]
                SecItemDelete(labelQuery as CFDictionary)
            }
        }
    }
}

// MARK: - Certificate store

public final class WSKCertificateStore: @unchecked Sendable {
    private let keychain: WSKKeychainManager
    private let lock = NSLock()
    private var _identities: [String: WSKCertificateIdentity] = [:]

    public init(keychain: WSKKeychainManager = WSKKeychainManager()) {
        self.keychain = keychain
    }

    public func add(_ identity: WSKCertificateIdentity, password: String) -> WSKCertificateSummary {
        lock.lock()
        _identities[identity.summary.id] = identity
        lock.unlock()
        _ = keychain.savePassword(password, for: identity.summary.id)
        return identity.summary
    }

    public func identity(for id: String) -> WSKCertificateIdentity? {
        lock.lock()
        defer { lock.unlock() }
        return _identities[id]
    }

    public func allIdentities() -> [WSKCertificateIdentity] {
        lock.lock()
        defer { lock.unlock() }
        return Array(_identities.values)
    }

    public func summaries() -> [WSKCertificateSummary] {
        allIdentities().map(\.summary)
    }

    public func password(for id: String) -> String? {
        keychain.loadPassword(for: id)
    }

    /// Removes one stored identity, its keychain password and any keychain
    /// key/certificate items created by SecPKCS12Import.
    public func remove(id: String) {
        lock.lock()
        let identity = _identities.removeValue(forKey: id)
        lock.unlock()
        if let identity {
            keychain.deleteImportedIdentity(keyID: identity.importedKeyID, certificate: identity.certificate)
        }
        keychain.deletePassword(for: id)
    }

    /// Explicit user-requested removal of every stored signing identity.
    public func removeAll() {
        lock.lock()
        let identities = Array(_identities.values)
        _identities.removeAll()
        lock.unlock()
        for identity in identities {
            keychain.deleteImportedIdentity(keyID: identity.importedKeyID, certificate: identity.certificate)
        }
        keychain.deleteAll()
    }
}

// MARK: - Certificate manager

public final class WSKCertificateManager: @unchecked Sendable {
    public let store: WSKCertificateStore
    public let importer: WSKCertificateImporter.Type

    public init(store: WSKCertificateStore = WSKCertificateStore()) {
        self.store = store
        self.importer = WSKCertificateImporter.self
    }

    @discardableResult
    public func importIdentity(data: Data, password: String, fileName: String = "certificate.p12") throws -> WSKCertificateSummary {
        let identity = try WSKCertificateImporter.importPKCS12(data: data, password: password)
        try WSKCertificateValidator.validate(identity)
        return store.add(identity, password: password)
    }

    public func identity(for id: String) -> WSKCertificateIdentity? {
        store.identity(for: id)
    }

    public func removeIdentity(id: String) {
        store.remove(id: id)
    }

    public func removeStoredIdentities() {
        store.removeAll()
    }

    public func validIdentities(at date: Date = Date()) -> [WSKCertificateIdentity] {
        store.allIdentities().filter { !$0.summary.isExpired(at: date) }
    }
}

public final class WSKCertificateExpirationMonitor: @unchecked Sendable {
    public struct Warning: Sendable, Equatable {
        public let certificateID: String
        public let commonName: String
        public let expiration: Date
        public let daysRemaining: Int
    }

    public init() {}

    public func warnings(for summaries: [WSKCertificateSummary], withinDays days: Int = 30, now: Date = Date()) -> [Warning] {
        let threshold = now.addingTimeInterval(TimeInterval(days) * 86_400)
        return summaries.compactMap { summary in
            guard let expiration = summary.notAfter, expiration <= threshold else { return nil }
            let remaining = max(0, Int(expiration.timeIntervalSince(now) / 86_400))
            return Warning(
                certificateID: summary.id,
                commonName: summary.commonName,
                expiration: expiration,
                daysRemaining: remaining
            )
        }
    }
}
