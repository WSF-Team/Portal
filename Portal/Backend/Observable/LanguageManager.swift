import Foundation
import ObjectiveC.runtime

struct AppLanguage: Identifiable, Equatable {
	let code: String
	let name: String
	let flag: String
	
	var id: String { code }
}

final class LanguageManager {
	static let shared = LanguageManager()
	
	static let storageKey = "Portal.appLanguage"
	static let systemCode = "system"
	
	let languages: [AppLanguage] = [
		AppLanguage(code: "en", name: "English", flag: "🇺🇸"),
		AppLanguage(code: "es", name: "Español", flag: "🇪🇸"),
		AppLanguage(code: "it", name: "Italiano", flag: "🇮🇹"),
		AppLanguage(code: "de", name: "Deutsch", flag: "🇩🇪"),
		AppLanguage(code: "ru", name: "Русский", flag: "🇷🇺"),
		AppLanguage(code: "zh-Hans", name: "简体中文", flag: "🇨🇳"),
		AppLanguage(code: "pt-BR", name: "Português (Brasil)", flag: "🇧🇷"),
		AppLanguage(code: "ja", name: "日本語", flag: "🇯🇵"),
		AppLanguage(code: "ko", name: "한국어", flag: "🇰🇷"),
		AppLanguage(code: "fr", name: "Français", flag: "🇫🇷"),
		AppLanguage(code: "nl", name: "Nederlands", flag: "🇳🇱"),
		AppLanguage(code: "ar", name: "العربية", flag: "🇸🇦"),
		AppLanguage(code: "cs", name: "Čeština", flag: "🇨🇿"),
		AppLanguage(code: "id", name: "Indonesia", flag: "🇮🇩"),
		AppLanguage(code: "pl", name: "Polski", flag: "🇵🇱"),
		AppLanguage(code: "tr", name: "Türkçe", flag: "🇹🇷"),
		AppLanguage(code: "vi", name: "Tiếng Việt", flag: "🇻🇳"),
		AppLanguage(code: "sv", name: "Svenska", flag: "🇸🇪"),
		AppLanguage(code: "nb", name: "Norsk bokmål", flag: "🇳🇴"),
		AppLanguage(code: "da", name: "Dansk", flag: "🇩🇰"),
		AppLanguage(code: "fi", name: "Suomi", flag: "🇫🇮"),
		AppLanguage(code: "hu", name: "Magyar", flag: "🇭🇺"),
		AppLanguage(code: "ro", name: "Română", flag: "🇷🇴"),
		AppLanguage(code: "el", name: "Ελληνικά", flag: "🇬🇷"),
		AppLanguage(code: "he", name: "עברית", flag: "🇮🇱"),
		AppLanguage(code: "th", name: "ไทย", flag: "🇹🇭"),
		AppLanguage(code: "hi", name: "हिन्दी", flag: "🇮🇳"),
		AppLanguage(code: "uk", name: "Українська", flag: "🇺🇦"),
		AppLanguage(code: "bg", name: "Български", flag: "🇧🇬"),
		AppLanguage(code: "sk", name: "Slovenčina", flag: "🇸🇰"),
		AppLanguage(code: "sl", name: "Slovenščina", flag: "🇸🇮"),
		AppLanguage(code: "hr", name: "Hrvatski", flag: "🇭🇷"),
		AppLanguage(code: "sr", name: "Српски", flag: "🇷🇸"),
		AppLanguage(code: "lt", name: "Lietuvių", flag: "🇱🇹"),
		AppLanguage(code: "lv", name: "Latviešu", flag: "🇱🇻"),
		AppLanguage(code: "et", name: "Eesti", flag: "🇪🇪"),
		AppLanguage(code: "ms", name: "Bahasa Melayu", flag: "🇲🇾"),
		AppLanguage(code: "fil", name: "Filipino", flag: "🇵🇭"),
		AppLanguage(code: "bn", name: "বাংলা", flag: "🇧🇩"),
		AppLanguage(code: "ur", name: "اردو", flag: "🇵🇰"),
		AppLanguage(code: "fa", name: "فارسی", flag: "🇮🇷"),
		AppLanguage(code: "sw", name: "Kiswahili", flag: "🇰🇪"),
		AppLanguage(code: "ca", name: "Català", flag: "🏴"),
		AppLanguage(code: "ta", name: "தமிழ்", flag: "🇱🇰"),
	]
	
	var selectedCode: String {
		UserDefaults.standard.string(forKey: Self.storageKey) ?? Self.systemCode
	}
	
	var selectedLanguage: AppLanguage? {
		languages.first(where: { $0.code == selectedCode })
	}
	
	var selectedDisplayName: String {
		selectedLanguage?.name ?? String.localized("Default")
	}
	
	private init() {}
	
	/// Starts the localization swizzle so NSLocalizedString uses the picked language.
	func activate() {
		Bundle.enableLanguageSwizzling()
	}
	
	func select(_ code: String) {
		UserDefaults.standard.set(code, forKey: Self.storageKey)
	}
	
	/// Returns the bundle for the selected language, or nil to use the system language.
	var selectedBundle: Bundle? {
		let code = selectedCode
		guard code != Self.systemCode, !code.isEmpty else { return nil }
		return Self.bundle(for: code)
	}
	
	static func bundle(for code: String) -> Bundle? {
		if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
		   let bundle = Bundle(path: path) {
			return bundle
		}
		let fallback = Locale(identifier: code).languageCode ?? code
		if fallback != code,
		   let path = Bundle.main.path(forResource: fallback, ofType: "lproj"),
		   let bundle = Bundle(path: path) {
			return bundle
		}
		return nil
	}
}

private var _languageSwizzleOnce: Void = {
	let original = #selector(Bundle.localizedString(forKey:value:table:))
	let swizzled = #selector(Bundle.portal_localizedString(forKey:value:table:))
	guard
		let originalMethod = class_getInstanceMethod(Bundle.self, original),
		let swizzledMethod = class_getInstanceMethod(Bundle.self, swizzled)
	else { return }
	method_exchangeImplementations(originalMethod, swizzledMethod)
}()

extension Bundle {
	static func enableLanguageSwizzling() {
		_ = _languageSwizzleOnce
	}
	
	@objc fileprivate func portal_localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
		if self == Bundle.main, let languageBundle = LanguageManager.shared.selectedBundle {
			let localized = languageBundle.localizedString(forKey: key, value: value, table: tableName)
			if localized != key || value != nil {
				return localized
			}
			return self.portal_localizedString(forKey: key, value: value, table: tableName)
		}
		return self.portal_localizedString(forKey: key, value: value, table: tableName)
	}
}
