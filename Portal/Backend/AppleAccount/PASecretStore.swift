//
//  PASecretStore.swift
//  Portal
//
//  Keychain storage for the signed-in Apple Account record, including its
//  session. The record is kept in the keychain instead of UserDefaults so the
//  developer token and session keys are encrypted at rest by the system.
//

import Foundation
import Security

enum PASecretStore {
	/// Saves `data` in the keychain under `service`, replacing the old value.
	@discardableResult
	static func save(_ data: Data, service: String, account: String = "account") -> Bool {
		delete(service: service, account: account)
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: account,
			kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
			kSecValueData as String: data
		]
		return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
	}

	static func load(service: String, account: String = "account") -> Data? {
		var query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: account
		]
		query[kSecReturnData as String] = true
		query[kSecMatchLimit as String] = kSecMatchLimitOne

		var result: CFTypeRef?
		guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else {
			return nil
		}
		return result as? Data
	}

	static func delete(service: String, account: String = "account") {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: account
		]
		SecItemDelete(query as CFDictionary)
	}
}
