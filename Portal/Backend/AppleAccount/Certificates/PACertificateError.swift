//
//  PACertificateError.swift
//  Portal
//
//  Structured certificate errors, with a recovery action for each one, and the
//  mapping from Apple's raw answers to those errors.
//

import Foundation

// MARK: - Recovery action

enum PACertificateRecoveryAction: Equatable, Sendable {
	case manageCertificates
	case retry
	case signInAgain
	case importIdentity
	case chooseTeam
	case waitAndRetry
	case none

	var title: String {
		switch self {
		case .manageCertificates: return String.localized("Manage Certificates")
		case .retry: return String.localized("Retry")
		case .signInAgain: return String.localized("Sign In Again")
		case .importIdentity: return String.localized("Import .p12")
		case .chooseTeam: return String.localized("Choose Team")
		case .waitAndRetry: return String.localized("Try Again Later")
		case .none: return String.localized("OK")
		}
	}
}

// MARK: - Error

enum PACertificateError: LocalizedError, Equatable, Sendable {
	case quotaReached(code: String?, message: String)
	case certificateExpired(serialNumber: String)
	case certificateRevoked(serialNumber: String)
	case missingPrivateKey(certificateName: String)
	case invalidSigningIdentity(String)
	case authenticationExpired(String)
	case authenticationChallengeRequired(String)
	case developerTeamUnavailable(String)
	case unsupportedAccountCapability(String)
	case networkFailure(String)
	case serviceUnavailable(code: String?, message: String)
	case certificateCreationFailed(code: String?, message: String)
	case certificateRevocationFailed(code: String?, message: String)
	case provisioningProfileFailed(code: String?, message: String)
	case importFailed(String)
	case exportFailed(String)
	case cancelled

	/// The exact text Portal shows for a reached certificate limit.
	static let quotaMessage = "Your Apple Account has reached its development certificate limit. Manage your existing certificates to free up space or reuse an available signing identity."

	var errorTitle: String {
		switch self {
		case .quotaReached:
			return String.localized("Certificate Limit Reached")
		case .certificateExpired:
			return String.localized("Certificate Expired")
		case .certificateRevoked:
			return String.localized("Certificate Revoked")
		case .missingPrivateKey:
			return String.localized("Private Key Unavailable")
		case .invalidSigningIdentity:
			return String.localized("Invalid Signing Identity")
		case .authenticationExpired:
			return String.localized("Session Expired")
		case .authenticationChallengeRequired:
			return String.localized("Verification Required")
		case .developerTeamUnavailable:
			return String.localized("Developer Team Unavailable")
		case .unsupportedAccountCapability:
			return String.localized("Not Supported for This Account")
		case .networkFailure:
			return String.localized("No Connection to Apple")
		case .serviceUnavailable:
			return String.localized("Apple Service Unavailable")
		case .certificateCreationFailed:
			return String.localized("Certificate Creation Failed")
		case .certificateRevocationFailed:
			return String.localized("Certificate Revocation Failed")
		case .provisioningProfileFailed:
			return String.localized("Provisioning Profile Failed")
		case .importFailed:
			return String.localized("Import Failed")
		case .exportFailed:
			return String.localized("Export Failed")
		case .cancelled:
			return String.localized("Cancelled")
		}
	}

	var errorDescription: String? {
		switch self {
		case .quotaReached:
			return String.localized(Self.quotaMessage)
		case .certificateExpired:
			return String.localized("This certificate has expired. Portal can make a new signing identity when Apple allows it.")
		case .certificateRevoked:
			return String.localized("This certificate is no longer valid because it was revoked. Sign the affected applications again with a valid certificate.")
		case .missingPrivateKey(let name):
			return String.localized(
				"Portal cannot reuse \"%@\" because its private key is not available on this device. Portal cannot recover or recreate a missing private key. Import the signing identity with its private key (.p12), or revoke this certificate to free space.",
				arguments: name
			)
		case .invalidSigningIdentity(let message):
			return message
		case .authenticationExpired(let message):
			return message.isEmpty
				? String.localized("Your Apple session has expired. Sign out, then sign in again with your Apple Account.")
				: message
		case .authenticationChallengeRequired(let message):
			return message.isEmpty
				? String.localized("Apple needs a verification code for this Apple Account. Sign in again and enter the code Apple sends you.")
				: message
		case .developerTeamUnavailable(let message):
			return message.isEmpty
				? String.localized("The selected developer team is not available. Choose another team in Apple Account Signing, or sign in again.")
				: message
		case .unsupportedAccountCapability(let message):
			return message
		case .networkFailure(let message):
			return message.isEmpty
				? String.localized("Portal could not reach Apple. Check your internet connection and try again.")
				: "\(message) \(String.localized("Check your internet connection and try again."))"
		case .serviceUnavailable(_, let message), .certificateCreationFailed(_, let message):
			return message
		case .certificateRevocationFailed(_, let message):
			return message
		case .provisioningProfileFailed(_, let message):
			return message
		case .importFailed(let message), .exportFailed(let message):
			return message
		case .cancelled:
			return String.localized("The operation was cancelled.")
		}
	}

	var recoveryAction: PACertificateRecoveryAction {
		switch self {
		case .quotaReached:
			return .manageCertificates
		case .certificateExpired, .certificateRevoked:
			return .retry
		case .missingPrivateKey:
			return .manageCertificates
		case .invalidSigningIdentity:
			return .manageCertificates
		case .authenticationExpired, .authenticationChallengeRequired:
			return .signInAgain
		case .developerTeamUnavailable:
			return .chooseTeam
		case .unsupportedAccountCapability:
			return .manageCertificates
		case .networkFailure:
			return .retry
		case .serviceUnavailable:
			return .waitAndRetry
		case .certificateCreationFailed, .certificateRevocationFailed, .provisioningProfileFailed:
			return .retry
		case .importFailed:
			return .importIdentity
		case .exportFailed:
			return .retry
		case .cancelled:
			return .none
		}
	}

	/// The Apple result code, or a short local code, with no message text.
	var sanitizedCode: String? {
		switch self {
		case .quotaReached(let code, _),
			 .serviceUnavailable(let code, _),
			 .certificateCreationFailed(let code, _),
			 .certificateRevocationFailed(let code, _),
			 .provisioningProfileFailed(let code, _):
			return code
		default:
			return nil
		}
	}

	var isQuotaError: Bool {
		if case .quotaReached = self { return true }
		return false
	}

	var isAuthenticationError: Bool {
		switch self {
		case .authenticationExpired, .authenticationChallengeRequired:
			return true
		default:
			return false
		}
	}
}

// MARK: - Error handling

enum PACertificateOperation: String, Sendable {
	case list
	case create
	case revoke
	case profile
	case teams
	case refreshSession
}

enum PACertificateErrorHandler {
	/// Turns any error from the Apple Account stack into a structured
	/// certificate error with a recovery action.
	static func classify(_ error: Error, operation: PACertificateOperation = .list) -> PACertificateError {
		if let error = error as? PACertificateError {
			return error
		}

		if let error = error as? AppleAccountError {
			switch error {
			case .notSignedIn:
				return .authenticationExpired("")
			case .cancelled:
				return .cancelled
			case .network(let message):
				return .networkFailure(sanitize(message))
			case .developer(let message):
				return classifyMessage(message, operation: operation)
			case .apple(let message), .anisette(let message):
				return classifyMessage(message, operation: operation)
			case .invalidCredentials(let message):
				return .authenticationExpired(message ?? "")
			case .twoFactorRequired:
				return .authenticationChallengeRequired("")
			case .certificate(let message), .keychain(let message):
				if operation == .create {
					return .certificateCreationFailed(code: nil, message: sanitize(message))
				}
				return .invalidSigningIdentity(sanitize(message))
			}
		}

		let nsError = error as NSError
		if nsError.domain == NSURLErrorDomain {
			return .networkFailure(sanitize(nsError.localizedDescription))
		}

		return .serviceUnavailable(code: nil, message: sanitize(error.localizedDescription))
	}

	static func classifyMessage(_ rawMessage: String, operation: PACertificateOperation) -> PACertificateError {
		let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
		let lower = message.lowercased()
		let code = code(in: message)

		// Apple's certificate limit answer. The code is Apple's, not a quota
		// Portal assumes.
		if code == "7460" || lower.contains("maximum number of certificates") {
			return .quotaReached(code: code ?? "7460", message: message)
		}

		if code == "1100"
			|| lower.contains("session has expired")
			|| lower.contains("session expired")
			|| lower.contains("sign in again")
			|| lower.contains("not signed in") {
			return .authenticationExpired(message.isEmpty ? "" : sanitize(message))
		}

		if lower.contains("verification code")
			|| lower.contains("two-factor")
			|| lower.contains("two factor")
			|| lower.contains("2fa")
			|| lower.contains("authentication challenge") {
			return .authenticationChallengeRequired("")
		}

		if lower.contains("not on a developer team")
			|| lower.contains("choose the apple account team")
			|| lower.contains("team is not available")
			|| lower.contains("team does not exist")
			|| code == "7"
			|| code == "7260" {
			return .developerTeamUnavailable(message.isEmpty ? "" : sanitize(message))
		}

		if lower.contains("paid")
			|| lower.contains("membership")
			|| lower.contains("not allowed for free")
			|| lower.contains("not available for free")
			|| lower.contains("does not have permission")
			|| lower.contains("not permitted")
			|| lower.contains("unauthorized")
			|| lower.contains("forbidden") {
			return .unsupportedAccountCapability(
				sanitize(message).isEmpty
					? String.localized("Apple does not allow this operation for this Apple Account. You can still revoke unused development certificates here and reuse a valid signing identity.")
					: sanitize(message)
			)
		}

		if lower.contains("internet connection")
			|| lower.contains("network")
			|| lower.contains("timed out")
			|| lower.contains("timeout")
			|| lower.contains("offline")
			|| lower.contains("could not connect")
			|| lower.contains("did not answer")
			|| lower.contains("lost connection") {
			return .networkFailure(sanitize(message))
		}

		if lower.contains("http 5")
			|| lower.contains("service unavailable")
			|| lower.contains("temporarily unavailable")
			|| lower.contains("try again in a moment") {
			return .serviceUnavailable(code: code, message: sanitize(message))
		}

		switch operation {
		case .create:
			if lower.contains("csr") || lower.contains("certificate request") || lower.contains("7801") || lower.contains("3250") {
				return .certificateCreationFailed(
					code: code,
					message: String.localized("Apple refused the certificate request. Try again in a moment.")
				)
			}
			if code == "7252" || lower.contains("does not exist") {
				return .certificateRevoked(serialNumber: "")
			}
			return .certificateCreationFailed(
				code: code,
				message: message.isEmpty
					? String.localized("Apple could not create the certificate. Try again.")
					: String.localized("Apple could not create the certificate. %@", arguments: sanitize(message))
			)
		case .revoke:
			if code == "7252" || lower.contains("does not exist") {
				return .certificateRevoked(serialNumber: "")
			}
			return .certificateRevocationFailed(
				code: code,
				message: message.isEmpty
					? String.localized("Apple could not revoke the certificate. Try again.")
					: String.localized("Apple could not revoke the certificate. %@", arguments: sanitize(message))
			)
		case .profile:
			return .provisioningProfileFailed(
				code: code,
				message: message.isEmpty
					? String.localized("Apple could not make the provisioning profile. Try again.")
					: String.localized("Apple could not make the provisioning profile. %@", arguments: sanitize(message))
			)
		case .refreshSession:
			return .authenticationExpired("")
		case .teams:
			return .developerTeamUnavailable("")
		case .list:
			return .serviceUnavailable(
				code: code,
				message: message.isEmpty
					? String.localized("Apple's developer service did not answer. Try again in a moment.")
					: sanitize(message)
			)
		}
	}

	/// Finds Apple's result code in a message such as "… (7460)" or "7460 …".
	static func code(in message: String) -> String? {
		guard let regex = try? NSRegularExpression(pattern: "\\b(\\d{3,5})\\b") else { return nil }
		let range = NSRange(message.startIndex..<message.endIndex, in: message)
		guard let match = regex.matches(in: message, options: [], range: range).last,
			  let codeRange = Range(match.range(at: 1), in: message) else {
			return nil
		}
		return String(message[codeRange])
	}

	/// Removes anything that looks like an account identifier, a token, a
	/// header value, or a long blob, and caps the length.
	static func sanitize(_ message: String) -> String {
		var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
		if text.isEmpty { return "" }

		let patterns = [
			"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", // email
			"(?i)(x-apple-[a-z-]+|authorization|cookie)\\s*[:=]\\s*\\S+", // headers
			"[A-Za-z0-9+/=_-]{40,}", // long token or blob
			"(?i)password\\s*[:=]\\s*\\S+"
		]
		for pattern in patterns {
			text = text.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
		}

		if text.count > 200 {
			text = String(text.prefix(200)) + "…"
		}
		return text
	}
}
