//
//  CertificateIdentity.swift
//  Portal
//
//  The signing key and certificate request for Apple Account signing.
//
//  Apple hands out a development certificate for a certificate request, not
//  for a key it never sees. So the flow is: make an RSA key, send Apple a
//  PKCS#10 request signed with it, and keep the key. Zsign can sign with that
//  key written as a PEM file, and finds the matching certificate in the
//  provisioning profile.
//
//  The key is made in memory and kept as the PKCS#1 data of the key in a
//  keychain item. A keychain key item does not give its private data back
//  (macOS answers with a wrapped blob, iOS with nothing), so the data has to
//  be kept as the item's own value.
//

import Foundation
import Security

enum CertificateIdentity {

	/// Where the signing keys are kept, in the keychain.
	private static let keyService = "Portal.AppleAccount.SigningKey"
	/// The service name used before the Apple Account rename; read once and migrated.
	private static let legacyKeyService = "Portal.AppleID.SigningKey"

	// MARK: - Key

	/// Makes the RSA 2048 signing key called `tag`, replacing an older one, and
	/// keeps it until `deleteKey(tag:)`.
	@discardableResult
	static func generateKey(tag: String) throws -> SecKey {
		deleteKey(tag: tag)

		let attributes: [String: Any] = [
			kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
			kSecAttrKeySizeInBits as String: 2048,
			kSecAttrIsPermanent as String: false
		]

		var error: Unmanaged<CFError>?
		guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
			throw AppleAccountError.keychain(describe(error))
		}

		guard let data = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
			throw AppleAccountError.keychain(describe(error))
		}

		let item: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: keyService,
			kSecAttrAccount as String: tag,
			kSecValueData as String: data,
			kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
		]

		let status = SecItemAdd(item as CFDictionary, nil)
		guard status == errSecSuccess else {
			throw AppleAccountError.keychain("Unable to keep the signing key (error \(status)).")
		}

		return key
	}

	/// Whether the key called `tag` is kept.
	static func hasKey(tag: String) -> Bool {
		storedKeyData(tag: tag) != nil
	}

	/// Removes the key called `tag`, if it is there.
	static func deleteKey(tag: String) {
		SecItemDelete(query(tag: tag, service: keyService) as CFDictionary)
		SecItemDelete(query(tag: tag, service: legacyKeyService) as CFDictionary)
	}

	/// The key called `tag` as an unencrypted PKCS#1 PEM file, which is what
	/// Zsign reads. `Zsign/openssl.cpp` loads it with `PEM_read_bio_PrivateKey`,
	/// so a PKCS#8 body works as well; the header names whichever one it is.
	static func privateKeyPEM(tag: String) throws -> String {
		guard let data = storedKeyData(tag: tag) else {
			throw AppleAccountError.keychain("The signing key is not there any more.")
		}

		return pem(data, label: privateKeyLabel(for: data))
	}

	// MARK: - Certificate request

	/// A PKCS#10 certificate request in PEM, signed with the key `tag`. Apple's
	/// `submitDevelopmentCSR` takes it as the `csrContent` field, the way
	/// isideload sends what rcgen writes.
	static func certificateRequest(commonName: String, tag: String) throws -> String {
		pem(try certificateRequestDER(commonName: commonName, tag: tag), label: "CERTIFICATE REQUEST")
	}

	/// The same request as one base64 body, for endpoints that take the DER.
	static func certificateRequestBase64(commonName: String, tag: String) throws -> String {
		try certificateRequestDER(commonName: commonName, tag: tag).base64EncodedString()
	}

	/// PKCS#10 `CertificationRequest`, DER encoded.
	private static func certificateRequestDER(commonName: String, tag: String) throws -> Data {
		let privateKey = try key(tag: tag)
		guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
			throw AppleAccountError.certificate("The signing key has no public key.")
		}

		var error: Unmanaged<CFError>?
		guard let publicKeyData = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
			throw AppleAccountError.certificate(describe(error))
		}

		// SubjectPublicKeyInfo: the RSA public key, wrapped for X.509.
		let algorithm = DER.sequence([
			DER.objectIdentifier([1, 2, 840, 113549, 1, 1, 1]), // rsaEncryption
			DER.null
		])
		let subjectPublicKeyInfo = DER.sequence([
			algorithm,
			DER.bitString([UInt8](publicKeyData), unusedBits: 0)
		])

		// Subject: one attribute, the common name.
		let subject = DER.sequence([
			DER.set([
				DER.sequence([
					DER.objectIdentifier([2, 5, 4, 3]), // commonName
					DER.utf8String(commonName)
				])
			])
		])

		// CertificationRequestInfo, the bytes the signature covers.
		let requestInfo = DER.sequence([
			DER.integer([0]),           // version v1
			subject,
			subjectPublicKeyInfo,
			DER.tagged(0xA0, [])        // empty attributes, [0] IMPLICIT SET OF
		])

		guard let signature = SecKeyCreateSignature(
			privateKey,
			.rsaSignatureMessagePKCS1v15SHA256,
			Data(requestInfo) as CFData,
			&error
		) as Data? else {
			throw AppleAccountError.certificate(describe(error))
		}

		let signatureAlgorithm = DER.sequence([
			DER.objectIdentifier([1, 2, 840, 113549, 1, 1, 11]), // sha256WithRSAEncryption
			DER.null
		])

		return Data(DER.sequence([
			requestInfo,
			signatureAlgorithm,
			DER.bitString([UInt8](signature), unusedBits: 0)
		]))
	}

	// MARK: - Keychain

	private static func query(tag: String, service: String = keyService) -> [String: Any] {
		[
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: tag
		]
	}

	private static func storedKeyData(tag: String) -> Data? {
		if let data = copyKeyData(tag: tag, service: keyService) {
			return data
		}

		// Migrate a key stored under the pre-rename service.
		guard let legacy = copyKeyData(tag: tag, service: legacyKeyService) else {
			return nil
		}
		var item = query(tag: tag)
		item[kSecValueData as String] = legacy
		item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
		if SecItemAdd(item as CFDictionary, nil) == errSecSuccess {
			SecItemDelete(query(tag: tag, service: legacyKeyService) as CFDictionary)
		}
		return legacy
	}

	private static func copyKeyData(tag: String, service: String) -> Data? {
		var query = query(tag: tag, service: service)
		query[kSecReturnData as String] = true
		query[kSecMatchLimit as String] = kSecMatchLimitOne

		var result: CFTypeRef?
		guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else {
			return nil
		}

		return result as? Data
	}

	private static func key(tag: String) throws -> SecKey {
		guard let data = storedKeyData(tag: tag) else {
			throw AppleAccountError.keychain("The signing key is not there any more.")
		}

		let attributes: [String: Any] = [
			kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
			kSecAttrKeyClass as String: kSecAttrKeyClassPrivate
		]

		var error: Unmanaged<CFError>?
		guard let key = SecKeyCreateWithData(data as CFData, attributes as CFDictionary, &error) else {
			throw AppleAccountError.keychain(describe(error))
		}

		return key
	}

	/// Whether the stored key is a PKCS#1 private key, whose first element
	/// after the version is an INTEGER, or a PKCS#8 one, which has an
	/// AlgorithmIdentifier there instead.
	private static func privateKeyLabel(for data: Data) -> String {
		let bytes = [UInt8](data)
		guard bytes.first == 0x30,
			  let (outer, _) = DER.element(bytes, at: 0),
			  let (_, versionEnd) = DER.element(bytes, at: outer.lowerBound + 1),
			  versionEnd < bytes.count else {
			return "RSA PRIVATE KEY"
		}

		return bytes[versionEnd] == 0x02 ? "RSA PRIVATE KEY" : "PRIVATE KEY"
	}

	private static func describe(_ error: Unmanaged<CFError>?) -> String {
		guard let error else { return "The security framework refused the request." }
		return (error.takeRetainedValue() as Error).localizedDescription
	}

	// MARK: - PEM

	private static func pem(_ der: Data, label: String) -> String {
		let base64 = der.base64EncodedString()
		var body = ""
		var index = base64.startIndex

		while index < base64.endIndex {
			let end = base64.index(index, offsetBy: 64, limitedBy: base64.endIndex) ?? base64.endIndex
			body += base64[index..<end] + "\n"
			index = end
		}

		return "-----BEGIN \(label)-----\n\(body)-----END \(label)-----\n"
	}
}

// MARK: - DER

/// Just enough ASN.1 DER to write a certificate request.
enum DER {
	typealias Bytes = [UInt8]

	static let null = tagged(0x05, [])

	static func tagged(_ tag: UInt8, _ content: Bytes) -> Bytes {
		[tag] + length(content.count) + content
	}

	static func sequence(_ elements: [Bytes]) -> Bytes {
		tagged(0x30, elements.flatMap { $0 })
	}

	static func set(_ elements: [Bytes]) -> Bytes {
		tagged(0x31, elements.flatMap { $0 })
	}

	static func bitString(_ bytes: Bytes, unusedBits: UInt8 = 0) -> Bytes {
		tagged(0x03, [unusedBits] + bytes)
	}

	static func utf8String(_ string: String) -> Bytes {
		tagged(0x0C, Array(string.utf8))
	}

	/// A non-negative INTEGER: leading zero bytes go, and one is put back when
	/// the high bit of the first byte would make it look negative.
	static func integer(_ bytes: Bytes) -> Bytes {
		var content = bytes
		while content.count > 1, content.first == 0x00 {
			content.removeFirst()
		}
		if content.isEmpty {
			content = [0x00]
		}
		if content[0] & 0x80 != 0 {
			content.insert(0x00, at: 0)
		}
		return tagged(0x02, content)
	}

	/// An OBJECT IDENTIFIER from its dotted parts, e.g. `[1, 2, 840, 113549, 1, 1, 11]`.
	static func objectIdentifier(_ parts: [Int]) -> Bytes {
		var content: Bytes = []
		var index = 0

		// The first two arcs share one byte: 40 * first + second.
		if parts.count >= 2 {
			content += base128(parts[0] * 40 + parts[1])
			index = 2
		}

		while index < parts.count {
			content += base128(parts[index])
			index += 1
		}

		return tagged(0x06, content)
	}

	/// The length octets of DER: short form under 128, else long form.
	static func length(_ count: Int) -> Bytes {
		if count < 0x80 {
			return [UInt8(count)]
		}

		var bytes: Bytes = []
		var rest = count
		while rest > 0 {
			bytes.insert(UInt8(rest & 0xFF), at: 0)
			rest >>= 8
		}

		return [0x80 | UInt8(bytes.count)] + bytes
	}

	/// Reads the element that starts at `offset`: the range of its content,
	/// and the offset just after it.
	static func element(_ bytes: Bytes, at offset: Int) -> (content: Range<Int>, end: Int)? {
		guard offset + 1 < bytes.count else { return nil }

		var index = offset + 1
		var count = 0

		if bytes[index] & 0x80 == 0 {
			count = Int(bytes[index])
			index += 1
		} else {
			let octets = Int(bytes[index] & 0x7F)
			index += 1
			guard octets > 0, octets <= 4, index + octets <= bytes.count else { return nil }
			for _ in 0..<octets {
				count = (count << 8) | Int(bytes[index])
				index += 1
			}
		}

		guard index + count <= bytes.count else { return nil }
		return (index..<(index + count), index + count)
	}

	/// One OID arc in base 128, high bit set on every byte but the last.
	private static func base128(_ value: Int) -> Bytes {
		var encoded: Bytes = [UInt8(value & 0x7F)]
		var rest = value >> 7

		while rest > 0 {
			encoded.insert(UInt8((rest & 0x7F) | 0x80), at: 0)
			rest >>= 7
		}

		return encoded
	}
}
