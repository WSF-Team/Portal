//
//  AppleAccountTokenRefresher.swift
//  Portal
//
//  Renews the Xcode developer token (`com.apple.gs.xcode.auth`) from the
//  account data saved at sign-in, without a new password prompt. Apple ties
//  the token to the anisette machine that signed in, so the same identity is
//  used.
//

import Foundation

enum AppleAccountTokenRefresher {
	static let app = "com.apple.gs.xcode.auth"

	static let expiredMessage = "Your Apple session has expired. Sign out, then sign in again with your Apple Account."

	/// Asks Apple for a new developer token and returns the session with it.
	/// The caller saves the returned session.
	static func refresh(session: AppleAccountAuthSession, anisette: AnisetteProvider) async throws -> AppleAccountAuthSession {
		guard
			let authToken = session.idmsToken, !authToken.isEmpty,
			let sessionKey = session.sessionKey,
			let context = session.context,
			!session.adsid.isEmpty
		else {
			throw AppleAccountError.developer(expiredMessage)
		}

		let anisetteData = try await anisette.headers(using: session.anisetteIdentity)
		let checksum = AppleAccountAuth.hmac(sessionKey, "apptokens" + session.adsid + app)

		let body: [String: Any] = [
			"Header": ["Version": "1.0.1"],
			"Request": [
				"app": [app],
				"c": context,
				"checksum": checksum,
				"cpd": AppleAccountAuth.clientProvidedData(from: anisetteData),
				"o": "apptokens",
				"t": authToken,
				"u": session.adsid
			]
		]

		// Use the URL bag to get the correct gsService endpoint, like the initial sign-in does
		let urlBag = try await URLBag.fetch(
			client: AppleAccountClientInfo.resolved(
				clientInfo: anisetteData.clientInfo,
				userAgent: anisetteData.userAgent
			)
		)
		guard let gsServiceURL = urlBag["gsService"], let serviceURL = URL(string: gsServiceURL) else {
			throw AppleAccountError.developer("Apple's sign-in lookup did not include gsService.")
		}

		var request = AppleAccountHTTP.post(
			serviceURL,
			body: try AppleAccountPlist.data(body),
			contentType: "text/x-xml-plist",
			headers: [
				"X-Xcode-Version": "14.2 (14C18)",
				"X-Apple-App-Info": app
			]
		)
		anisetteData.apply(to: &request)

		let answer = try await AppleAccountHTTP.plist(for: request)
		let response = answer["Response"] as? [String: Any] ?? [:]
		let status = (answer["Status"] as? [String: Any])
			?? (response["Status"] as? [String: Any])
			?? [:]
		if let code = AppleAccountAuth.int(status["ec"]), code != 0 {
			let message = status["em"] as? String ?? "Apple did not renew the session (error \(code))."
			throw AppleAccountError.developer(message)
		}

		guard let encrypted = AppleAccountAuth.data(response["et"]) else {
			throw AppleAccountError.developer(expiredMessage)
		}

		let decrypted = try AppleAccountAuth.decryptGCM(encrypted, key: sessionKey)
		let tokenPlist = try AppleAccountPlist.object(from: decrypted)

		guard
			let apps = tokenPlist["t"] as? [String: Any],
			let appEntry = apps[app] as? [String: Any],
			let token = appEntry["token"] as? String
		else {
			throw AppleAccountError.developer(expiredMessage)
		}

		var updated = session
		updated.token = token
		updated.tokenExpiry = AppleAccountAuth.expiryDate(from: AppleAccountAuth.int(appEntry["expiry"]))
			?? AppleAccountAuth.int(appEntry["duration"]).flatMap {
				$0 > 0 ? Date().addingTimeInterval(TimeInterval($0)) : nil
			}
		return updated
	}
}
