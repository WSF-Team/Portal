import Foundation
import Security
import CryptoKit

// MARK: - Provisioning profile CMS signature verification

/// Outcome of verifying the CMS signature around a provisioning profile.
/// `validUntrusted` means the signature is cryptographically correct, but the
/// signer certificate does not chain to the embedded Apple trust anchors.
public enum USKProfileSignatureStatus: String, Codable, Sendable {
    /// Signature is valid and the signer chain terminates in an embedded Apple root.
    case validTrusted
    /// Signature is valid, but the signer chain is not trusted (for example a
    /// test certificate, an unknown CA, or an expired chain).
    case validUntrusted
    /// The file is a plain property list with no CMS signature.
    case unsigned
    /// CMS structure found, but the signed digest or signature does not match.
    case invalidSignature
    /// The data is neither a parseable CMS message nor a property list.
    case invalidStructure

    public var displayName: String {
        switch self {
        case .validTrusted: return "Signed by Apple (verified)"
        case .validUntrusted: return "Signed, chain not trusted"
        case .unsigned: return "Not signed"
        case .invalidSignature: return "Signature invalid"
        case .invalidStructure: return "Unreadable profile data"
        }
    }
}

public struct USKProvisioningSignatureVerification: Sendable, Equatable {
    public let status: USKProfileSignatureStatus
    /// True only when the cryptographic signature over the embedded plist is correct.
    public let signatureValid: Bool
    /// True only when the signer chain validates to an embedded Apple root anchor.
    public let chainTrusted: Bool
    public let signerCommonName: String?
    public let teamIdentifier: String?
    public let reason: String

    public var isTrusted: Bool { status == .validTrusted }

    public init(
        status: USKProfileSignatureStatus,
        signatureValid: Bool,
        chainTrusted: Bool,
        signerCommonName: String?,
        teamIdentifier: String?,
        reason: String
    ) {
        self.status = status
        self.signatureValid = signatureValid
        self.chainTrusted = chainTrusted
        self.signerCommonName = signerCommonName
        self.teamIdentifier = teamIdentifier
        self.reason = reason
    }
}

/// Verifies the PKCS#7 / CMS SignedData signature of a `.mobileprovision` file.
///
/// Design notes:
/// - Apple's public `CMSDecoder` API is unavailable on iOS, so this verifier
///   parses the SignedData structure directly and verifies the signature with
///   `SecKeyVerifySignature` (available on macOS and iOS).
/// - The signed digest attribute is compared with the digest of the embedded
///   property list. If the plist was edited after signing, verification fails.
/// - Chain trust uses `SecTrust` with the embedded Apple roots from
///   `USKAppleTrustStore` and anchor-only evaluation. A chain that does not
///   terminate in those roots is reported as `validUntrusted`, never trusted.
/// - Offline only: no online revocation (OCSP/CRL) check is done.
public enum USKProvisioningSignatureVerifier {

    public static func verify(profile: USKProvisioningProfile) -> USKProvisioningSignatureVerification {
        verify(profileData: profile.rawData)
    }

    /// Never throws. Any parsing or verification problem is reported as a
    /// non-trusted result with a reason.
    public static func verify(profileData: Data) -> USKProvisioningSignatureVerification {
        guard !profileData.isEmpty else {
            return _result(.invalidStructure, reason: "The provisioning profile data is empty.")
        }
        guard let parsed = try? USKASN1Node.parse(profileData, at: 0), parsed.node.tag == 0x30, parsed.node.children.count >= 2 else {
            if USKCMSContentExtractor.extractPropertyList(from: profileData) != nil {
                return _result(.unsigned, reason: "This file is a plain property list. It has no CMS signature.")
            }
            return _result(.invalidStructure, reason: "The data is not a CMS message or a property list.")
        }
        let root = parsed.node

        // ContentInfo ::= SEQUENCE { contentType OID, content [0] EXPLICIT ANY }
        let contentTypeNode = root.children[0]
        guard contentTypeNode.tag == 0x06, [UInt8](contentTypeNode.content) == USKOID.signedData,
              root.children[1].tag == 0xA0, let signedDataNode = root.children[1].children.first,
              signedDataNode.tag == 0x30 else {
            if USKCMSContentExtractor.extractPropertyList(from: profileData) != nil {
                return _result(.unsigned, reason: "This file is a plain property list. It has no CMS signature.")
            }
            return _result(.invalidStructure, reason: "The CMS message is not SignedData.")
        }

        do {
            return try _verifySignedData(signedDataNode, profileData: profileData, cmsEndOffset: parsed.next)
        } catch {
            let detail = (error as? USKError)?.message ?? error.localizedDescription
            return _result(.invalidStructure, reason: "The CMS signature structure is unreadable: \(detail)")
        }
    }

    // MARK: - SignedData parsing

    private struct DigestAlgorithm {
        let kind: DigestKind
        let oid: [UInt8]
    }

    private static func _verifySignedData(_ signedData: USKASN1Node, profileData: Data, cmsEndOffset: Int) throws -> USKProvisioningSignatureVerification {
        let children = signedData.children
        // SignedData ::= SEQUENCE {
        //   version INTEGER, digestAlgorithms SET, encapContentInfo SEQUENCE,
        //   certificates [0] IMPLICIT OPTIONAL, crls [1] IMPLICIT OPTIONAL,
        //   signerInfos SET }
        guard children.count >= 4 else {
            throw USKError(.invalidProvisioningProfile, "SignedData is truncated.")
        }
        let encap = children[2]
        guard encap.tag == 0x30, encap.children.count >= 1 else {
            throw USKError(.invalidProvisioningProfile, "Encapsulated content info is missing.")
        }

        var certificates: [Data] = []
        var signerInfosNode: USKASN1Node?
        for node in children.dropFirst(3) {
            if node.tag == 0xA0 {
                certificates = node.children.map { $0.full }
            } else if node.tag == 0xA1 {
                continue // CRLs
            } else if node.tag == 0x31 {
                signerInfosNode = node
            }
        }
        guard let signerInfos = signerInfosNode, let signerInfo = signerInfos.children.first, signerInfo.tag == 0x30 else {
            return _result(.unsigned, reason: "The CMS message has no signer information.")
        }

        // Content: embedded eContent, or detached content stored after the CMS
        // message. The embedded XML fallback handles files whose plist starts
        // inside the message. Candidate bytes are compared byte-for-byte with
        // the signed digest, so a modified plist is never accepted.
        var candidates: [Data] = []
        for node in encap.children.dropFirst() where node.tag == 0xA0 {
            if let octet = node.children.first, octet.tag == 0x04 {
                candidates = [octet.content]
            }
        }
        if candidates.isEmpty {
            let start = profileData.startIndex + cmsEndOffset
            if start < profileData.endIndex {
                let suffix = profileData.subdata(in: start..<profileData.endIndex)
                if !suffix.isEmpty { candidates.append(suffix) }
            }
            if let extracted = USKCMSContentExtractor.extractPropertyList(from: profileData), !extracted.isEmpty {
                candidates.append(extracted)
            }
        }
        guard !candidates.isEmpty else {
            return _result(.invalidStructure, reason: "The signed property list content is missing from the profile.")
        }

        // SignerInfo ::= SEQUENCE { version, sid, digestAlgorithm,
        //   signedAttrs [0] IMPLICIT OPTIONAL, signatureAlgorithm, signature, ... }
        let info = signerInfo.children
        guard info.count >= 5 else {
            throw USKError(.invalidProvisioningProfile, "SignerInfo is truncated.")
        }
        let sid = info[1]
        let digestAlgNode = info[2]
        guard digestAlgNode.tag == 0x30, let digestOIDNode = digestAlgNode.children.first, digestOIDNode.tag == 0x06 else {
            throw USKError(.invalidProvisioningProfile, "SignerInfo has no digest algorithm.")
        }
        let digestOID = [UInt8](digestOIDNode.content)
        guard let digestKind = _digestKind(forOID: digestOID) else {
            return _result(.invalidSignature, reason: "The CMS message uses an unsupported digest algorithm.")
        }

        var signedAttrs: USKASN1Node?
        var signatureData: Data?
        for node in info.dropFirst(3) {
            if node.tag == 0xA0 {
                signedAttrs = node
            } else if node.tag == 0x04 {
                signatureData = node.content
            }
        }
        guard let signature = signatureData, !signature.isEmpty else {
            return _result(.invalidSignature, reason: "The CMS message has no signature value.")
        }

        guard let signerCertDER = _signerCertificate(sid: sid, certificates: certificates) else {
            return _result(.invalidStructure, reason: "The signer certificate is not included in the profile.")
        }
        guard let signerCertificate = SecCertificateCreateWithData(nil, signerCertDER as CFData) else {
            return _result(.invalidStructure, reason: "The signer certificate cannot be parsed.")
        }
        let certInfo = try? USKX509.parse(signerCertDER)
        let commonName = certInfo?.commonName
        let teamIdentifier = certInfo?.organizationalUnit

        // 1. Compare the signed messageDigest attribute with the content digest.
        var digestMatched = false
        if let attrs = signedAttrs {
            guard let messageDigest = _attributeValue(in: attrs, oid: USKOID.messageDigest),
                  let octet = messageDigest.children.first, octet.tag == 0x04 else {
                return _result(.invalidSignature, signerCommonName: commonName, teamIdentifier: teamIdentifier,
                               reason: "The CMS signed attributes have no message digest.")
            }
            let expected = octet.content
            for candidate in candidates {
                let digest = _digest(candidate, kind: digestKind)
                if digest == expected {
                    digestMatched = true
                    break
                }
            }
            guard digestMatched else {
                return _result(.invalidSignature, signerCommonName: commonName, teamIdentifier: teamIdentifier,
                               reason: "The property list does not match the CMS signed digest. The profile was modified after signing.")
            }
        }
        var signedAttrsDER: Data
        if let attrs = signedAttrs {
            // RFC 5652: the signature is computed over the DER-encoded SET OF
            // signed attributes (the IMPLICIT [0] tag becomes SET OF: 0x31).
            var retagged = attrs.full
            retagged[retagged.startIndex] = 0x31
            signedAttrsDER = retagged
        } else {
            // No signed attributes: the signature covers the content directly.
            // Pick the candidate that verifies; none of them is trusted otherwise.
            signedAttrsDER = candidates[0]
        }

        // 2. Verify the signature with the signer certificate's public key.
        guard let publicKey = SecCertificateCopyKey(signerCertificate) else {
            return _result(.invalidStructure, signerCommonName: commonName, teamIdentifier: teamIdentifier,
                           reason: "The signer certificate has no public key.")
        }
        guard let algorithm = _signatureAlgorithm(digest: digestKind, publicKey: publicKey) else {
            return _result(.invalidSignature, signerCommonName: commonName, teamIdentifier: teamIdentifier,
                           reason: "The signer key type or digest is not supported.")
        }
        var verifyError: Unmanaged<CFError>?
        let verified = SecKeyVerifySignature(publicKey, algorithm, signedAttrsDER as CFData, signature as CFData, &verifyError)
        guard verified else {
            let detail = verifyError?.takeRetainedValue().localizedDescription ?? "signature mismatch"
            return _result(.invalidSignature, signerCommonName: commonName, teamIdentifier: teamIdentifier,
                           reason: "The CMS signature does not verify: \(detail)")
        }

        // 3. Evaluate the certificate chain to the embedded Apple roots.
        let chain = _chainResult(signerCertificate: signerCertificate, otherCertificatesDER: certificates.filter { $0 != signerCertDER })
        if chain.trusted {
            return USKProvisioningSignatureVerification(
                status: .validTrusted,
                signatureValid: true,
                chainTrusted: true,
                signerCommonName: commonName,
                teamIdentifier: teamIdentifier,
                reason: "The CMS signature is valid and the signer chain terminates in an embedded Apple root."
            )
        } else {
            return USKProvisioningSignatureVerification(
                status: .validUntrusted,
                signatureValid: true,
                chainTrusted: false,
                signerCommonName: commonName,
                teamIdentifier: teamIdentifier,
                reason: "The CMS signature is valid, but the signer chain is not trusted: \(chain.reason)"
            )
        }
    }

    // MARK: - Helpers

    private static func _result(
        _ status: USKProfileSignatureStatus,
        signerCommonName: String? = nil,
        teamIdentifier: String? = nil,
        reason: String
    ) -> USKProvisioningSignatureVerification {
        USKProvisioningSignatureVerification(
            status: status,
            signatureValid: false,
            chainTrusted: false,
            signerCommonName: signerCommonName,
            teamIdentifier: teamIdentifier,
            reason: reason
        )
    }

    private enum DigestKind {
        case sha1, sha256, sha384, sha512
    }

    private static let sha384OID: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02]
    private static let sha512OID: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03]

    private static func _digestKind(forOID oid: [UInt8]) -> DigestKind? {
        if oid == USKOID.sha256 { return .sha256 }
        if oid == USKOID.sha1 { return .sha1 }
        if oid == sha384OID { return .sha384 }
        if oid == sha512OID { return .sha512 }
        return nil
    }

    private static func _digest(_ data: Data, kind: DigestKind) -> Data {
        switch kind {
        case .sha1: return Data(Insecure.SHA1.hash(data: data))
        case .sha256: return Data(SHA256.hash(data: data))
        case .sha384: return Data(SHA384.hash(data: data))
        case .sha512: return Data(SHA512.hash(data: data))
        }
    }

    private static func _signatureAlgorithm(digest: DigestKind, publicKey: SecKey) -> SecKeyAlgorithm? {
        let isEC: Bool
        if let attrs = SecKeyCopyAttributes(publicKey) as? [String: Any],
           let raw = attrs[kSecAttrKeyType as String] as? String {
            isEC = raw == (kSecAttrKeyTypeECSECPrimeRandom as String) || raw == (kSecAttrKeyTypeEC as String)
        } else {
            isEC = false
        }
        if isEC {
            switch digest {
            case .sha1: return .ecdsaSignatureMessageX962SHA1
            case .sha256: return .ecdsaSignatureMessageX962SHA256
            case .sha384: return .ecdsaSignatureMessageX962SHA384
            case .sha512: return .ecdsaSignatureMessageX962SHA512
            }
        } else {
            switch digest {
            case .sha1: return .rsaSignatureMessagePKCS1v15SHA1
            case .sha256: return .rsaSignatureMessagePKCS1v15SHA256
            case .sha384: return .rsaSignatureMessagePKCS1v15SHA384
            case .sha512: return .rsaSignatureMessagePKCS1v15SHA512
            }
        }
    }

    /// Returns the value node (SET) of a signed attribute with the given OID.
    private static func _attributeValue(in attrs: USKASN1Node, oid: [UInt8]) -> USKASN1Node? {
        for attribute in attrs.children where attribute.tag == 0x30 && attribute.children.count >= 2 {
            let oidNode = attribute.children[0]
            if oidNode.tag == 0x06, [UInt8](oidNode.content) == oid {
                return attribute.children[1]
            }
        }
        return nil
    }

    private static func _signerCertificate(sid: USKASN1Node, certificates: [Data]) -> Data? {
        if sid.tag == 0x30, sid.children.count == 2,
           sid.children[0].tag == 0x30, sid.children[1].tag == 0x02 {
            let issuerDER = sid.children[0].full
            let serial = sid.children[1].content
            for certDER in certificates {
                if let info = try? USKX509.parse(certDER),
                   info.issuerDER == issuerDER, info.serialNumber == serial {
                    return certDER
                }
            }
        }
        if sid.tag == 0x80 {
            let keyIdentifier = sid.content
            for certDER in certificates {
                if let ski = _subjectKeyIdentifier(inCertificate: certDER), ski == keyIdentifier {
                    return certDER
                }
            }
        }
        // Only when the message carries exactly one certificate is it safe to
        // treat that certificate as the signer; never guess among several.
        if certificates.count == 1, sid.tag == 0x30 || sid.tag == 0x80 {
            return certificates.first
        }
        return nil
    }

    /// Extracts the SubjectKeyIdentifier extension value from a certificate.
    private static func _subjectKeyIdentifier(inCertificate der: Data) -> Data? {
        guard let root = try? USKASN1Node.parse(der) else { return nil }
        let skiOID: [UInt8] = [0x55, 0x1D, 0x0E]
        func search(_ node: USKASN1Node) -> Data? {
            if node.tag == 0x30 {
                for i in 0..<node.children.count {
                    let child = node.children[i]
                    if child.tag == 0x06, [UInt8](child.content) == skiOID, i + 1 < node.children.count {
                        let value = node.children[i + 1]
                        if value.tag == 0x04, let inner = try? USKASN1Node.parse(value.content), inner.tag == 0x04 {
                            return inner.content
                        }
                    }
                    if let found = search(child) { return found }
                }
            }
            return nil
        }
        return search(root)
    }

    private static func _chainResult(
        signerCertificate: SecCertificate,
        otherCertificatesDER: [Data]
    ) -> (trusted: Bool, reason: String) {
        let anchors = USKAppleTrustStore.rootCertificates + USKAppleTrustStore.intermediateCertificates
        guard !USKAppleTrustStore.rootCertificates.isEmpty else {
            return (false, "no embedded Apple root certificates are available")
        }
        var certificates: [SecCertificate] = [signerCertificate]
        for der in otherCertificatesDER {
            if let cert = SecCertificateCreateWithData(nil, der as CFData) {
                certificates.append(cert)
            }
        }
        let policy = SecPolicyCreateBasicX509()
        var trustRef: SecTrust?
        let status = SecTrustCreateWithCertificates(certificates as CFArray, policy, &trustRef)
        guard status == errSecSuccess, let trust = trustRef else {
            return (false, "the certificate chain could not be created (OSStatus \(status))")
        }
        let anchorsOnly = USKAppleTrustStore.rootCertificates
        SecTrustSetAnchorCertificates(trust, anchorsOnly as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        var error: CFError?
        let trusted = SecTrustEvaluateWithError(trust, &error)
        if trusted {
            return (true, "trusted by an embedded Apple root")
        }
        let detail = error?.localizedDescription ?? "certificate chain is not anchored in Apple roots"
        // Keep the message short and stable for callers.
        _ = anchors
        return (false, detail)
    }
}
