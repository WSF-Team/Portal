import Foundation
import Security

// MARK: - Minimal DER reader/writer

public struct USKASN1Node: Sendable {
    public let tag: UInt8
    public let content: Data
    public let full: Data
    public let children: [USKASN1Node]

    public static func parse(_ data: Data, at offset: Int = 0) throws -> (node: USKASN1Node, next: Int) {
        guard offset >= 0, offset + 2 <= data.count else {
            throw USKError(.invalidProvisioningProfile, "DER data is truncated.")
        }
        let tag = data[data.startIndex + offset]
        var cursor = offset + 1
        let lengthByte = data[data.startIndex + cursor]
        cursor += 1
        var length = 0
        if lengthByte & 0x80 == 0 {
            length = Int(lengthByte)
        } else {
            let byteCount = Int(lengthByte & 0x7F)
            guard byteCount > 0, byteCount <= 4, cursor + byteCount <= data.count else {
                throw USKError(.invalidProvisioningProfile, "DER length is invalid.")
            }
            for _ in 0..<byteCount {
                length = (length << 8) | Int(data[data.startIndex + cursor])
                cursor += 1
            }
        }
        guard cursor + length <= data.count else {
            throw USKError(.invalidProvisioningProfile, "DER value exceeds available data.")
        }
        let content = data.subdata(in: (data.startIndex + cursor)..<(data.startIndex + cursor + length))
        let full = data.subdata(in: (data.startIndex + offset)..<(data.startIndex + cursor + length))
        var children: [USKASN1Node] = []
        if tag & 0x20 != 0 {
            var childCursor = 0
            while childCursor < content.count {
                let (child, next) = try parse(content, at: childCursor)
                children.append(child)
                childCursor = next
            }
        }
        return (USKASN1Node(tag: tag, content: content, full: full, children: children), cursor + length)
    }

    public static func parse(_ data: Data) throws -> USKASN1Node {
        try parse(data, at: 0).node
    }
}

public enum USKDER {
    public static func length(_ length: Int) -> Data {
        if length < 0x80 { return Data([UInt8(length)]) }
        if length <= 0xFF { return Data([0x81, UInt8(length)]) }
        if length <= 0xFFFF { return Data([0x82, UInt8(length >> 8), UInt8(length & 0xFF)]) }
        return Data([0x83, UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
    }

    public static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        out.append(length(content.count))
        out.append(content)
        return out
    }

    public static func sequence(_ items: [Data]) -> Data {
        tlv(0x30, items.reduce(into: Data()) { $0.append($1) })
    }

    /// DER SET OF: elements sorted lexicographically by their full encoding.
    public static func set(_ items: [Data]) -> Data {
        let sorted = items.sorted { $0.lexicographicallyPrecedes($1) }
        return tlv(0x31, sorted.reduce(into: Data()) { $0.append($1) })
    }

    public static func integer(_ value: Int) -> Data {
        var bytes: [UInt8] = []
        var v = value
        if v == 0 { bytes = [0] }
        while v > 0 {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        }
        if let first = bytes.first, first & 0x80 != 0 {
            bytes.insert(0, at: 0)
        }
        return tlv(0x02, Data(bytes))
    }

    public static func oid(_ bytes: [UInt8]) -> Data {
        tlv(0x06, Data(bytes))
    }

    public static func octetString(_ data: Data) -> Data {
        tlv(0x04, data)
    }

    public static func null() -> Data { Data([0x05, 0x00]) }

    public static func contextConstructed(_ tag: UInt8, _ content: Data) -> Data {
        tlv(0xA0 | tag, content)
    }
}

// MARK: - OIDs

public enum USKOID {
    public static let data: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01]
    public static let signedData: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02]
    public static let contentType: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x03]
    public static let messageDigest: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x04]
    public static let signingTime: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x05]
    public static let sha256: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01]
    public static let sha1: [UInt8] = [0x2B, 0x0E, 0x03, 0x02, 0x1A]
    public static let sha256WithRSA: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B]
    public static let ecdsaWithSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
    public static let appleCDHashes: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x63, 0x64, 0x09, 0x01]
    public static let appleCDHashes2: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x63, 0x64, 0x09, 0x02]
    public static let commonName: [UInt8] = [0x55, 0x04, 0x03]
    public static let organizationUnit: [UInt8] = [0x55, 0x04, 0x0B]
    public static let organization: [UInt8] = [0x55, 0x04, 0x0A]
}

// MARK: - X.509 minimal parsing

public struct USKX509Info: Sendable, Equatable {
    public let commonName: String?
    public let organizationalUnit: String?
    public let organization: String?
    public let serialNumber: Data
    public let issuerDER: Data
    public let certificateDER: Data
    public let notBefore: Date?
    public let notAfter: Date?
}

public enum USKX509 {
    public static func parse(_ der: Data) throws -> USKX509Info {
        let root = try USKASN1Node.parse(der)
        guard root.tag == 0x30, root.children.count >= 1 else {
            throw USKError(.invalidCertificate, "Certificate is not a DER sequence.")
        }
        let tbs = root.children[0]
        guard tbs.tag == 0x30, tbs.children.count >= 6 else {
            throw USKError(.invalidCertificate, "Certificate body is malformed.")
        }
        var index = 0
        if tbs.children[0].tag == 0xA0 { index = 1 }
        guard tbs.children.count > index + 4 else {
            throw USKError(.invalidCertificate, "Certificate body is truncated.")
        }
        let serialNode = tbs.children[index]
        let issuerNode = tbs.children[index + 2]
        let validityNode = tbs.children[index + 3]
        let subjectNode = tbs.children[index + 4]
        let names = _names(from: subjectNode)
        let validity = _validity(from: validityNode)
        return USKX509Info(
            commonName: names.cn,
            organizationalUnit: names.ou,
            organization: names.o,
            serialNumber: serialNode.content,
            issuerDER: issuerNode.full,
            certificateDER: der,
            notBefore: validity.notBefore,
            notAfter: validity.notAfter
        )
    }

    private static func _validity(from node: USKASN1Node) -> (notBefore: Date?, notAfter: Date?) {
        guard node.tag == 0x30, node.children.count == 2 else { return (nil, nil) }
        return (_time(node.children[0]), _time(node.children[1]))
    }

    private static func _time(_ node: USKASN1Node) -> Date? {
        guard let string = String(data: node.content, encoding: .ascii) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        if node.tag == 0x17 {
            formatter.dateFormat = "yyMMddHHmmss'Z'"
        } else if node.tag == 0x18 {
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        } else {
            return nil
        }
        return formatter.date(from: string)
    }

    private static func _names(from node: USKASN1Node) -> (cn: String?, ou: String?, o: String?) {
        var cn: String?
        var ou: String?
        var o: String?
        for rdn in node.children {
            for attribute in rdn.children {
                guard attribute.children.count >= 2 else { continue }
                let oid = attribute.children[0]
                let value = attribute.children[1]
                guard oid.tag == 0x06, let string = String(data: value.content, encoding: .utf8) else { continue }
                let bytes = [UInt8](oid.content)
                if bytes == USKOID.commonName { cn = string }
                else if bytes == USKOID.organizationUnit { ou = string }
                else if bytes == USKOID.organization { o = string }
            }
        }
        return (cn, ou, o)
    }
}

// MARK: - CMS SignedData encoder (Apple embedded code signature format)

public enum USKCMS {
    /// Builds a detached CMS SignedData blob over `content` using `identity`.
    /// Apple's embedded signature uses detached content and includes the
    /// Apple CDHashes signed attributes.
    public static func signDetached(
        content: Data,
        identity: SecIdentity,
        additionalCertificates: [SecCertificate] = [],
        now: Date = Date()
    ) throws -> Data {
        var certificateRef: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificateRef) == errSecSuccess,
              let certificate = certificateRef else {
            throw USKError(.invalidCertificate, "The signing identity has no certificate.")
        }
        var privateKeyRef: SecKey?
        guard SecIdentityCopyPrivateKey(identity, &privateKeyRef) == errSecSuccess,
              let privateKey = privateKeyRef else {
            throw USKError(.invalidCertificate, "The signing identity has no private key.")
        }

        let certDER = SecCertificateCopyData(certificate) as Data
        let certInfo = try USKX509.parse(certDER)
        let digest = USKHash.sha256(content)

        let keyType = _keyType(privateKey)
        let signatureAlgorithm: [UInt8] = keyType == .ecdsa ? USKOID.ecdsaWithSHA256 : USKOID.sha256WithRSA

        let sha256Alg = USKDER.sequence([USKDER.oid(USKOID.sha256), USKDER.null()])

        // Signed attributes (CMS requires sorting into canonical order).
        let contentTypeAttr = USKDER.sequence([
            USKDER.oid(USKOID.contentType),
            USKDER.set([USKDER.oid(USKOID.data)])
        ])
        let messageDigestAttr = USKDER.sequence([
            USKDER.oid(USKOID.messageDigest),
            USKDER.set([USKDER.octetString(digest)])
        ])
        let appleHashesAttr = USKDER.sequence([
            USKDER.oid(USKOID.appleCDHashes),
            USKDER.set([USKDER.octetString(digest)])
        ])
        let appleHashes2Attr = USKDER.sequence([
            USKDER.oid(USKOID.appleCDHashes2),
            USKDER.set([USKDER.sequence([USKDER.oid(USKOID.sha256), USKDER.octetString(digest)])])
        ])
        let signingTimeContent = USKDER.tlv(0x17, Data(String(format: "%02d%02d%02d%02d%02d%02dZ",
            _utcParts(now).year % 100, _utcParts(now).month, _utcParts(now).day,
            _utcParts(now).hour, _utcParts(now).minute, _utcParts(now).second).utf8))
        let signingTimeAttr = USKDER.sequence([
            USKDER.oid(USKOID.signingTime),
            USKDER.set([signingTimeContent])
        ])

        let attributes = [contentTypeAttr, messageDigestAttr, appleHashesAttr, appleHashes2Attr, signingTimeAttr]
        let sortedContent = attributes.sorted { $0.lexicographicallyPrecedes($1) }
        let attributesSet = USKDER.set(sortedContent)
        // The signature is computed over the DER encoding of the SET OF attributes.
        let toSign = attributesSet

        let signature = try _sign(privateKey, data: toSign, keyType: keyType)
        // RFC 5758: ecdsa-with-SHA256 parameters MUST be absent.
        let signatureAlgorithmDER = keyType == .ecdsa
            ? USKDER.sequence([USKDER.oid(signatureAlgorithm)])
            : USKDER.sequence([USKDER.oid(signatureAlgorithm), USKDER.null()])

        let signerInfoItems: [Data] = [
            USKDER.integer(1),
            USKDER.sequence([certInfo.issuerDER, USKDER.tlv(0x02, certInfo.serialNumber)]),
            sha256Alg,
            USKDER.contextConstructed(0, sortedContent.reduce(into: Data()) { $0.append($1) }),
            signatureAlgorithmDER,
            USKDER.octetString(signature)
        ]
        let signerInfo = USKDER.sequence(signerInfoItems)

        var otherCerts: [Data] = []
        for cert in additionalCertificates {
            let data = SecCertificateCopyData(cert) as Data
            if data != certDER { otherCerts.append(data) }
        }
        // CertificateSet is a DER SET OF: sort elements lexicographically.
        let certSetContent = ([certDER] + otherCerts).sorted { $0.lexicographicallyPrecedes($1) }.reduce(into: Data()) { $0.append($1) }

        let signedData = USKDER.sequence([
            USKDER.integer(1),
            USKDER.set([sha256Alg]),
            USKDER.sequence([USKDER.oid(USKOID.data)]),
            USKDER.contextConstructed(0, certSetContent),
            USKDER.set([signerInfo])
        ])

        return USKDER.sequence([
            USKDER.oid(USKOID.signedData),
            USKDER.contextConstructed(0, signedData)
        ])
    }

    private enum KeyKind { case rsa, ecdsa }

    private static func _keyType(_ key: SecKey) -> KeyKind {
        if let attrs = SecKeyCopyAttributes(key) as? [String: Any],
           let raw = attrs[kSecAttrKeyType as String] as? String {
            if raw == (kSecAttrKeyTypeECSECPrimeRandom as String) || raw == (kSecAttrKeyTypeEC as String) {
                return .ecdsa
            }
        }
        return .rsa
    }

    private static func _sign(_ key: SecKey, data: Data, keyType: KeyKind) throws -> Data {
        let algorithm: SecKeyAlgorithm = keyType == .ecdsa
            ? .ecdsaSignatureMessageX962SHA256
            : .rsaSignatureMessagePKCS1v15SHA256
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, algorithm, data as CFData, &error) else {
            let detail = error?.takeRetainedValue().localizedDescription ?? "Unknown Security error"
            throw USKError(.signingFailure, "The CMS signature could not be created.", diagnosticDetail: detail)
        }
        return signature as Data
    }

    private static func _utcParts(_ date: Date) -> (year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return (c.year ?? 1970, c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}

// MARK: - CMS content extraction (provisioning profiles)

public enum USKCMSContentExtractor {
    /// Extracts the embedded XML property list from a provisioning profile.
    /// Works for both signed profiles and bare plists.
    public static func extractPropertyList(from data: Data) -> Data? {
        if let xmlStart = data.range(of: Data("<?xml".utf8)) {
            if let plistEnd = data.range(of: Data("</plist>".utf8), in: xmlStart.lowerBound..<data.endIndex) {
                return data.subdata(in: xmlStart.lowerBound..<plistEnd.upperBound)
            }
            return data.subdata(in: xmlStart.lowerBound..<data.endIndex)
        }
        if let start = data.range(of: Data("<plist".utf8)),
           let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) {
            return data.subdata(in: start.lowerBound..<end.upperBound)
        }
        // Binary plist fallback.
        if data.starts(with: Data("bplist00".utf8)) {
            return data
        }
        return nil
    }
}
