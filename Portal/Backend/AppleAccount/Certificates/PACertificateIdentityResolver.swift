//
//  PACertificateIdentityResolver.swift
//  Portal
//
//  Reads local signing identities from the certificate store and checks
//  whether a private key belongs to an Apple development certificate. The
//  match is made from the public key, and confirmed by signing a fixed test
//  value with the private key and verifying it with the certificate's key.
//

import Foundation
import Security
import CryptoKit

struct PALocalKeyMaterial {
	var privateKey: SecKey?
	/// The certificate carried by a PKCS#12 file, when the key file is one.
	var certificateDER: Data?
	var hasPrivateKey: Bool
	var publicKeyFingerprint: String?
}

enum PACertificateIdentityResolver {
	/// Portal treats a certificate as needing renewal in the last day of its
	/// life, as the automatic certificate setting always has.
	static let renewalWindow: TimeInterval = 24 * 60 * 60

	private static let verificationMessage = Data("Portal.AppleAccount.IdentityCheck".utf8)

	// MARK: - Public key fingerprints

	static func publicKeyFingerprint(certificateData: Data) -> String? {
		guard
			let certificate = SecCertificateCreateWithData(nil, certificateData as CFData),
			let key = SecCertificateCopyKey(certificate),
			let data = SecKeyCopyExternalRepresentation(key, nil) as Data?
		else {
			return nil
		}
		return fingerprint(data)
	}

	static func publicKeyFingerprint(privateKey: SecKey) -> String? {
		guard
			let publicKey = SecKeyCopyPublicKey(privateKey),
			let data = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?
		else {
			return nil
		}
		return fingerprint(data)
	}

	static func fingerprint(_ data: Data) -> String {
		SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
	}

	// MARK: - X.509 fields

	/// Reads the X.509 validity period directly from the certificate DER.
	/// `SecCertificateCopyValues` is not available on iOS.
	static func certificateValidity(certificateData: Data) -> (notBefore: Date?, notAfter: Date?)? {
		guard
			let certificate = _derChildren(certificateData).first,
			let tbs = _derChildren(certificate.content).first
		else {
			return nil
		}
		let tbsFields = _derChildren(tbs.content)

		// Validity is the sequence of two time values (UTCTime or GeneralizedTime)
		// that follows the issuer.
		for field in tbsFields where field.tag == 0x30 {
			let times = _derChildren(field.content)
			guard times.count == 2,
			      times.allSatisfy({ $0.tag == 0x17 || $0.tag == 0x18 })
			else {
				continue
			}
			return (
				_parseASN1Time(times[0]),
				_parseASN1Time(times[1])
			)
		}
		return nil
	}

	private struct _DERNode {
		var tag: UInt8
		var content: Data
	}

	private static func _derChildren(_ data: Data) -> [_DERNode] {
		var nodes: [_DERNode] = []
		var index = data.startIndex
		let end = data.endIndex

		while index < end {
			let tag = data[index]
			index = data.index(after: index)
			guard index < end else { break }

			var length = Int(data[index])
			index = data.index(after: index)
			if length & 0x80 != 0 {
				let count = length & 0x7F
				guard count > 0, count <= 4, data.distance(from: index, to: end) >= count else { break }
				length = 0
				for _ in 0..<count {
					length = (length << 8) | Int(data[index])
					index = data.index(after: index)
				}
			}
			guard length >= 0, data.distance(from: index, to: end) >= length else { break }
			let contentEnd = data.index(index, offsetBy: length)
			nodes.append(_DERNode(tag: tag, content: data.subdata(in: index..<contentEnd)))
			index = contentEnd
		}
		return nodes
	}

	private static func _parseASN1Time(_ node: _DERNode) -> Date? {
		guard let text = String(data: node.content, encoding: .ascii) else { return nil }
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.timeZone = TimeZone(secondsFromGMT: 0)

		if node.tag == 0x17 {
			// UTCTime: YYMMDDHHMMSSZ (or without seconds). YY < 50 is 2000+.
			guard text.count >= 11, text.hasSuffix("Z") else { return nil }
			let digits = String(text.dropLast())
			let format = digits.count == 12 ? "yyMMddHHmmss" : "yyMMddHHmm"
			formatter.dateFormat = format
			guard let date = formatter.date(from: digits) else { return nil }
			// DateFormatter maps 2-digit years to 2000...2068. Certificates use
			// 1950...2049, so adjust years past 2068 back by 100 years.
			let year = Calendar(identifier: .gregorian).component(.year, from: date)
			if year > 2068, let adjusted = Calendar(identifier: .gregorian).date(byAdding: .year, value: -100, to: date) {
				return adjusted
			}
			return date
		}

		if node.tag == 0x18 {
			// GeneralizedTime: YYYYMMDDHHMMSSZ
			guard text.count >= 15, text.hasSuffix("Z") else { return nil }
			let digits = String(text.dropLast())
			formatter.dateFormat = "yyyyMMddHHmmss"
			return formatter.date(from: digits)
		}

		return nil
	}

	static func certificateSerialNumber(certificateData: Data) -> String? {
		guard let certificate = SecCertificateCreateWithData(nil, certificateData as CFData) else {
			return nil
		}
		guard let serial = SecCertificateCopySerialNumberData(certificate, nil) as Data? else {
			return nil
		}
		return serial.map { String(format: "%02X", $0) }.joined()
	}

	/// Checks that `privateKey` belongs to `certificateDER`: the public keys
	/// must match and a test signature must verify.
	static func verifyKeyPair(privateKey: SecKey, certificateDER: Data) -> Bool {
		guard
			let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData),
			let publicKey = SecCertificateCopyKey(certificate)
		else {
			return false
		}

		guard
			let certFingerprint = publicKeyFingerprint(certificateData: certificateDER),
			let keyFingerprint = publicKeyFingerprint(privateKey: privateKey),
			certFingerprint == keyFingerprint
		else {
			return false
		}

		var error: Unmanaged<CFError>?
		guard let signature = SecKeyCreateSignature(
			privateKey,
			.rsaSignatureMessagePKCS1v15SHA256,
			verificationMessage as CFData,
			&error
		) as Data? else {
			return false
		}
		return SecKeyVerifySignature(
			publicKey,
			.rsaSignatureMessagePKCS1v15SHA256,
			verificationMessage as CFData,
			signature as CFData,
			&error
		)
	}

	// MARK: - Key file inspection

	/// Reads a Portal key file: either a PEM private key (written by Portal
	/// for an Apple Account certificate) or a password-protected PKCS#12 file
	/// (imported by the user).
	static func inspect(keyFileURL: URL?, password: String?) -> PALocalKeyMaterial {
		guard let url = keyFileURL, let data = try? Data(contentsOf: url) else {
			return PALocalKeyMaterial(privateKey: nil, certificateDER: nil, hasPrivateKey: false, publicKeyFingerprint: nil)
		}
		return inspect(keyData: data, password: password ?? "")
	}

	static func inspect(keyData: Data, password: String) -> PALocalKeyMaterial {
		// PEM text.
		if let prefix = String(data: keyData.prefix(128), encoding: .utf8), prefix.contains("-----BEGIN") {
			guard let key = privateKeyFromPEM(keyData) else {
				return PALocalKeyMaterial(privateKey: nil, certificateDER: nil, hasPrivateKey: false, publicKeyFingerprint: nil)
			}
			return PALocalKeyMaterial(
				privateKey: key,
				certificateDER: nil,
				hasPrivateKey: true,
				publicKeyFingerprint: publicKeyFingerprint(privateKey: key)
			)
		}

		// PKCS#12.
		var items: CFArray?
		var options: [String: Any] = [kSecImportExportPassphrase as String: password]
		#if targetEnvironment(macCatalyst)
		if #available(macCatalyst 18.0, *) {
			options[kSecImportToMemoryOnly as String] = true
		}
		#endif
		let status = SecPKCS12Import(keyData as CFData, options as CFDictionary, &items)
		guard
			status == errSecSuccess,
			let first = (items as? [[String: Any]])?.first,
			let identityRef = first[kSecImportItemIdentity as String]
		else {
			return PALocalKeyMaterial(privateKey: nil, certificateDER: nil, hasPrivateKey: false, publicKeyFingerprint: nil)
		}

		let identity = identityRef as! SecIdentity
		var key: SecKey?
		guard SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, let key else {
			return PALocalKeyMaterial(privateKey: nil, certificateDER: nil, hasPrivateKey: false, publicKeyFingerprint: nil)
		}

		var certificateRef: SecCertificate?
		var certificateDER: Data?
		if SecIdentityCopyCertificate(identity, &certificateRef) == errSecSuccess, let certificateRef {
			certificateDER = SecCertificateCopyData(certificateRef) as Data
		}

		return PALocalKeyMaterial(
			privateKey: key,
			certificateDER: certificateDER,
			hasPrivateKey: true,
			publicKeyFingerprint: publicKeyFingerprint(privateKey: key)
		)
	}

	/// Whether the private key is a type the current signer supports (RSA).
	static func isSigningCompatible(key: SecKey) -> Bool {
		guard let attributes = SecKeyCopyAttributes(key) as? [String: Any] else { return false }
		return (attributes[kSecAttrKeyType as String] as? String) == (kSecAttrKeyTypeRSA as String)
	}

	// MARK: - PEM

	static func privateKeyFromPEM(_ data: Data) -> SecKey? {
		guard let text = String(data: data, encoding: .utf8) else { return nil }
		guard
			let begin = text.range(of: "-----BEGIN "),
			let end = text.range(of: "-----END ")
		else {
			return nil
		}

		let labelEnd = text[begin.upperBound...].firstIndex(of: "\n") ?? begin.upperBound
		let label = text[begin.upperBound..<labelEnd].trimmingCharacters(in: .whitespacesAndNewlines)
		let bodyStart = text.index(after: labelEnd)
		guard bodyStart <= end.lowerBound else { return nil }
		let base64 = text[bodyStart..<end.lowerBound].components(separatedBy: .whitespacesAndNewlines).joined()
		guard let der = Data(base64Encoded: base64) else { return nil }

		var pkcs1 = der
		if !label.contains("RSA"), let inner = pkcs1FromPKCS8(der) {
			pkcs1 = inner
		}

		let attributes: [String: Any] = [
			kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
			kSecAttrKeyClass as String: kSecAttrKeyClassPrivate
		]
		var error: Unmanaged<CFError>?
		return SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, &error)
	}

	/// PKCS#8 PrivateKeyInfo → PKCS#1 RSAPrivateKey.
	private static func pkcs1FromPKCS8(_ der: Data) -> Data? {
		let bytes = [UInt8](der)
		guard bytes.first == 0x30, let (outer, _) = DER.element(bytes, at: 0) else { return nil }
		var index = outer.lowerBound

		// version INTEGER
		guard index < bytes.count, bytes[index] == 0x02, let (_, versionEnd) = DER.element(bytes, at: index) else { return nil }
		index = versionEnd

		// AlgorithmIdentifier SEQUENCE
		guard index < bytes.count, bytes[index] == 0x30, let (_, algorithmEnd) = DER.element(bytes, at: index) else { return nil }
		index = algorithmEnd

		// privateKey OCTET STRING
		guard index < bytes.count, bytes[index] == 0x04, let (content, _) = DER.element(bytes, at: index) else { return nil }
		return Data(bytes[content])
	}

	// MARK: - Local identity inspection

	/// Reads all stored `CertificatePair` snapshots into inspected identities.
	static func loadIdentities(from snapshots: [PALocalCertificateSnapshot]) -> [PALocalSigningIdentity] {
		snapshots.map { snapshot in
			let material = inspect(keyFileURL: snapshot.keyFileURL, password: snapshot.password)

			var profileExpiration = snapshot.profileExpiration
			var teamID = snapshot.teamID
			var profileCertificates: [Data] = []

			if let profileURL = snapshot.profileURL, let decoded = CertificateReader(profileURL).decoded {
				profileExpiration = decoded.ExpirationDate
				if let firstTeam = decoded.TeamIdentifier.first, !firstTeam.isEmpty {
					teamID = firstTeam
				}
				profileCertificates = decoded.DeveloperCertificates ?? []
			}

			// Find the certificate that belongs to the private key.
			var pairedCertificate: Data?
			if let keyCertificate = material.certificateDER,
			   let keyFingerprint = material.publicKeyFingerprint,
			   publicKeyFingerprint(certificateData: keyCertificate) == keyFingerprint {
				pairedCertificate = keyCertificate
			}
			if pairedCertificate == nil, let keyFingerprint = material.publicKeyFingerprint {
				pairedCertificate = profileCertificates.first {
					publicKeyFingerprint(certificateData: $0) == keyFingerprint
				}
			}

			let validity = pairedCertificate.flatMap { certificateValidity(certificateData: $0) }
			let serial = pairedCertificate.flatMap { certificateSerialNumber(certificateData: $0) }

			var isValidPair = false
			var hasPrivateKey = false
			if let privateKey = material.privateKey {
				hasPrivateKey = true
				isValidPair = isSigningCompatible(key: privateKey)
				if isValidPair, let pairedCertificate {
					isValidPair = verifyKeyPair(privateKey: privateKey, certificateDER: pairedCertificate)
				} else if isValidPair {
					// A key without a local certificate can still be checked once
					// a server certificate with the same public key is matched.
					isValidPair = material.publicKeyFingerprint != nil
				}
			}

			return PALocalSigningIdentity(
				certificateUUID: snapshot.uuid,
				nickname: snapshot.nickname,
				teamID: teamID,
				profileExpiration: profileExpiration,
				certificateExpiration: validity?.notAfter,
				certificateNotBefore: validity?.notBefore,
				certificateSerialNumber: serial,
				publicKeyFingerprint: material.publicKeyFingerprint,
				hasPrivateKey: hasPrivateKey,
				isValidKeyPair: isValidPair,
				isRevoked: snapshot.isRevoked,
				isImported: snapshot.isImported,
				signedApps: snapshot.signedApps,
				keyFilePath: snapshot.keyFileURL?.path
			)
		}
	}
}
