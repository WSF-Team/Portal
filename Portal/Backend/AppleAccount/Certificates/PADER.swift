//
//  PADER.swift
//  Portal
//
//  Minimal ASN.1 DER writer used by the certificate request and the PKCS#12
//  export. Extracted so the certificate subsystem compiles on its own in tests.
//

import Foundation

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
