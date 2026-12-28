//
//  PAPKCS12Writer.swift
//  Portal
//
//  Writes a password-protected PKCS#12 (PFX) file from an X.509 certificate
//  and its RSA private key. `SecItemExport` cannot export PKCS#12 on iOS, so
//  Portal builds the standard PFX structure itself: one encrypted
//  AuthenticatedSafe holding a certBag and a keyBag, protected by a SHA-1 MAC.
//  The format uses the PKCS#12 PBE (3DES + SHA-1) that iOS, macOS, and OpenSSL
//  all read.
//

import Foundation
import CommonCrypto
import CryptoKit

enum PAPKCS12WriterError: LocalizedError {
	case invalidKey(String)
	case encryptionFailed(String)

	var errorDescription: String? {
		switch self {
		case .invalidKey(let message), .encryptionFailed(let message):
			return message
		}
	}
}

enum PAPKCS12Writer {
	private static let iterations = 2048
	/// SHA-1 block size in bytes. The PKCS#12 KDF pads salt and password to
	/// multiples of this value (RFC 7292, Appendix B uses v = 64 for SHA-1).
	private static let kdfBlockSize = 64
	private static let des3IVSize = 8
	private static let des3KeySize = 24

	/// Builds a PFX from the certificate DER and the PKCS#1 RSA private key.
	static func makePKCS12(
		certificateDER: Data,
		privateKeyPKCS1: Data,
		password: String,
		friendlyName: String? = nil
	) throws -> Data {
		guard !password.isEmpty else {
			throw PAPKCS12WriterError.invalidKey(String.localized("Choose a password for the exported file."))
		}

		// PKCS#8 PrivateKeyInfo around the PKCS#1 key.
		let rsaAlgorithm = DER.sequence([
			DER.objectIdentifier([1, 2, 840, 113549, 1, 1, 1]),
			DER.null
		])
		let privateKeyInfo = DER.sequence([
			DER.int(0),
			rsaAlgorithm,
			DER.octetString(privateKeyPKCS1)
		])

		let certBag = DER.sequence([
			DER.objectIdentifier([1, 2, 840, 113549, 1, 9, 22, 1]), // x509Certificate
			DER.explicit(0xA0, DER.octetString(certificateDER))
		])
		let certSafeBag = _safeBag(
			bagOID: [1, 2, 840, 113549, 1, 12, 10, 1, 3], // certBag
			value: certBag,
			friendlyName: friendlyName
		)
		// The private key goes in a pkcs8ShroudedKeyBag with its own 3DES
		// encryption. Security.framework pairs the key with the certificate
		// only when the key is shrouded, as standard PKCS#12 tools write it.
		let keySalt = _randomBytes(8)
		let keyEncryptionKey = _kdf(password: password, salt: keySalt, id: 1, keyLength: des3KeySize)
		let keyEncryptionIV = _kdf(password: password, salt: keySalt, id: 2, keyLength: des3IVSize)
		guard let keyCiphertext = _tripleDESEncrypt(Data(privateKeyInfo), key: keyEncryptionKey, iv: keyEncryptionIV) else {
			throw PAPKCS12WriterError.encryptionFailed(String.localized("Portal could not encrypt the signing identity."))
		}
		let keyPBEAlgorithm = DER.sequence([
			DER.objectIdentifier([1, 2, 840, 113549, 1, 12, 1, 3]),
			DER.sequence([
				DER.octetString(keySalt),
				DER.int(iterations)
			])
		])
		let shroudedKey = DER.sequence([
			keyPBEAlgorithm,
			DER.octetString(keyCiphertext)
		])
		let keySafeBag = _safeBag(
			bagOID: [1, 2, 840, 113549, 1, 12, 10, 1, 2], // pkcs8ShroudedKeyBag
			value: shroudedKey,
			friendlyName: friendlyName
		)
		let safeContents = DER.sequence([certSafeBag, keySafeBag])

		// Encrypt the SafeContents with pbeWithSHAAnd3-KeyTripleDES-CBC.
		let encryptionSalt = _randomBytes(8)
		let encryptionKey = _kdf(password: password, salt: encryptionSalt, id: 1, keyLength: des3KeySize)
		let encryptionIV = _kdf(password: password, salt: encryptionSalt, id: 2, keyLength: des3IVSize)
		guard let ciphertext = _tripleDESEncrypt(Data(safeContents), key: encryptionKey, iv: encryptionIV) else {
			throw PAPKCS12WriterError.encryptionFailed(String.localized("Portal could not encrypt the signing identity."))
		}

		let pbeParameter = DER.sequence([
			DER.octetString(encryptionSalt),
			DER.int(iterations)
		])
		let pbeAlgorithm = DER.sequence([
			DER.objectIdentifier([1, 2, 840, 113549, 1, 12, 1, 3]), // pbeWithSHAAnd3-KeyTripleDES-CBC
			pbeParameter
		])
		let encryptedContentInfo = DER.sequence([
			DER.objectIdentifier([1, 2, 840, 113549, 1, 7, 1]), // data
			pbeAlgorithm,
			DER.tagged(0x80, [UInt8](ciphertext)) // [0] IMPLICIT OCTET STRING
		])
		let encryptedData = DER.sequence([
			DER.int(0),
			encryptedContentInfo
		])
		let encryptedContentInfoOuter = DER.sequence([
			DER.objectIdentifier([1, 2, 840, 113549, 1, 7, 6]), // encryptedData
			DER.explicit(0xA0, encryptedData)
		])

		let authenticatedSafe = DER.sequence([encryptedContentInfoOuter])
		let authSafe = DER.sequence([
			DER.objectIdentifier([1, 2, 840, 113549, 1, 7, 1]), // data
			DER.explicit(0xA0, DER.octetString(Data(authenticatedSafe)))
		])

		// MacData: HMAC-SHA-1 with a key from the PKCS#12 KDF (id 3).
		let macSalt = _randomBytes(8)
		let macKey = _kdf(password: password, salt: macSalt, id: 3, keyLength: 20)
		let mac = HMAC<Insecure.SHA1>.authenticationCode(
			for: Data(authenticatedSafe),
			using: SymmetricKey(data: macKey)
		)
		let digestInfo = DER.sequence([
			DER.sequence([
				DER.objectIdentifier([1, 3, 14, 3, 2, 26]), // sha1
				DER.null
			]),
			DER.octetString(Data(mac))
		])
		let macData = DER.sequence([
			digestInfo,
			DER.octetString(macSalt),
			DER.int(iterations)
		])

		let pfx = DER.sequence([
			DER.int(3),
			authSafe,
			macData
		])
		return Data(pfx)
	}

	// MARK: - Bags

	private static func _safeBag(bagOID: [Int], value: [UInt8], friendlyName: String?) -> [UInt8] {
		var elements: [[UInt8]] = [
			DER.objectIdentifier(bagOID),
			DER.explicit(0xA0, value)
		]
		if let friendlyName, !friendlyName.isEmpty {
			let attributes = DER.set([
				DER.sequence([
					DER.objectIdentifier([1, 2, 840, 113549, 1, 9, 20]), // friendlyName
					DER.set([DER.bmpString(friendlyName)])
				])
			])
			elements.append(attributes)
		}
		return DER.sequence(elements)
	}

	// MARK: - PKCS#12 KDF (RFC 7292, Appendix B)

	private static func _kdf(password: String, salt: Data, id: UInt8, keyLength: Int) -> Data {
		var passwordBytes: [UInt8] = []
		for unit in password.utf16 {
			passwordBytes.append(UInt8(unit >> 8))
			passwordBytes.append(UInt8(unit & 0xFF))
		}
		// The password is a BMPString (UTF-16BE) with a two-byte terminator.
		passwordBytes.append(0)
		passwordBytes.append(0)

		let diversifier = [UInt8](repeating: id, count: kdfBlockSize)
		let saltBlock = _repeatToMultiple([UInt8](salt), kdfBlockSize)
		let passwordBlock = _repeatToMultiple(passwordBytes, kdfBlockSize)
		var input = saltBlock + passwordBlock
		var output: [UInt8] = []

		while output.count < keyLength {
			var digest = _sha1(diversifier + input)
			for _ in 1..<iterations {
				digest = _sha1(digest)
			}
			output += digest

			let b = _repeatToMultiple(digest, kdfBlockSize)
			let blocks = input.count / kdfBlockSize
			for blockIndex in 0..<blocks {
				let start = blockIndex * kdfBlockSize
				var carry: UInt32 = 1
				for offset in stride(from: kdfBlockSize - 1, through: 0, by: -1) {
					let sum = UInt32(input[start + offset]) + UInt32(b[offset]) + carry
					input[start + offset] = UInt8(sum & 0xFF)
					carry = sum >> 8
				}
			}
		}

		return Data(output.prefix(keyLength))
	}

	private static func _repeatToMultiple(_ bytes: [UInt8], _ multiple: Int) -> [UInt8] {
		guard !bytes.isEmpty else { return [] }
		let target = max(((bytes.count + multiple - 1) / multiple) * multiple, multiple)
		return (0..<target).map { bytes[$0 % bytes.count] }
	}

	// MARK: - Crypto helpers

	private static func _sha1(_ bytes: [UInt8]) -> [UInt8] {
		var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
		CC_SHA1(bytes, CC_LONG(bytes.count), &digest)
		return digest
	}

	private static func _tripleDESEncrypt(_ data: Data, key: Data, iv: Data) -> Data? {
		var output = Data(count: data.count + kCCBlockSize3DES)
		var length = 0
		let status = output.withUnsafeMutableBytes { outputBytes in
			data.withUnsafeBytes { inputBytes in
				key.withUnsafeBytes { keyBytes in
					iv.withUnsafeBytes { ivBytes in
						CCCrypt(
							CCOperation(kCCEncrypt),
							CCAlgorithm(kCCAlgorithm3DES),
							CCOptions(kCCOptionPKCS7Padding),
							keyBytes.baseAddress,
							kCCKeySize3DES,
							ivBytes.baseAddress,
							inputBytes.baseAddress,
							data.count,
							outputBytes.baseAddress,
							outputBytes.count,
							&length
						)
					}
				}
			}
		}
		guard status == kCCSuccess else { return nil }
		return output.prefix(length)
	}

	private static func _randomBytes(_ count: Int) -> Data {
		var data = Data(count: count)
		let status = data.withUnsafeMutableBytes { buffer in
			SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
		}
		if status != errSecSuccess {
			return Data((0..<count).map { _ in UInt8.random(in: 0...255) })
		}
		return data
	}
}

// MARK: - DER helpers for PKCS#12

extension DER {
	static func octetString(_ data: Data) -> Bytes {
		tagged(0x04, [UInt8](data))
	}

	static func explicit(_ tag: UInt8, _ content: Bytes) -> Bytes {
		tagged(tag, content)
	}

	static func bmpString(_ string: String) -> Bytes {
		var bytes: Bytes = []
		for unit in string.utf16 {
			bytes.append(UInt8(unit >> 8))
			bytes.append(UInt8(unit & 0xFF))
		}
		return tagged(0x1E, bytes)
	}

	static func int(_ value: Int) -> Bytes {
		if value == 0 { return integer([0]) }
		var bytes: Bytes = []
		var rest = value
		while rest > 0 {
			bytes.insert(UInt8(rest & 0xFF), at: 0)
			rest >>= 8
		}
		return integer(bytes)
	}
}
