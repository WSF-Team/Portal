//
//  NBSheetButton.swift
//  NimbleKit
//
//  Created by samara on 8.05.2025.
//

import SwiftUI
import Foundation

public struct NBSheetButton: View {
	public enum NSSheetButtonStyle {
		case prominent
		case standard
	}
	
	@Environment(\.isEnabled) private var isEnabled
	@Environment(\.colorScheme) private var _colorScheme
	@AppStorage("Portal.userTintColor") private var _tintHex = "#848ef9"
	
	private var _title: String
	private var _systemImage: String?
	private var _style: NSSheetButtonStyle
	
	public init(
		title: String,
		systemImage: String? = nil,
		style: NSSheetButtonStyle = .standard
	) {
		self._title = title
		self._systemImage = systemImage
		self._style = style
	}
	
	public var body: some View {
		ZStack {
			if isEnabled {
				Label {
					Text(_title)
				} icon: {
					if let image = _systemImage {
						Image(systemName: image)
					}
				}
				.labelStyle(.titleAndIcon)
			} else {
				ProgressView()
					.progressViewStyle(.circular)
					.opacity(1)
			}
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.background {
			adaptiveGlassBackground(
				tintColor: isEnabled ? backgroundColor : Color(uiColor: .quaternarySystemFill),
				fallback: isEnabled ? backgroundColor : Color(uiColor: .quaternarySystemFill)
			)
		}
		.foregroundColor(foregroundColor)
		.clipShape(RoundedRectangle(cornerRadius: _cornerRadius, style: .continuous))
		.contentShape(RoundedRectangle(cornerRadius: _cornerRadius, style: .continuous))
		.fontWeight(.semibold)
		.frame(height: 50)
	}
	
	@ViewBuilder
	private var content: some View {
		Label {
			Text(_title)
		} icon: {
			if let image = _systemImage {
				Image(systemName: image)
			}
		}
		.labelStyle(.titleAndIcon)
	}

	
	private var backgroundColor: Color {
		switch _style {
		case .prominent:
			if _colorScheme == .dark && _isLightTint {
				return .black
			}
			return .accentColor
		case .standard: 	return Color(uiColor: .quaternarySystemFill)
		}
	}
	
	private var _isLightTint: Bool {
		var hex = _tintHex.trimmingCharacters(in: .whitespacesAndNewlines)
		if hex.hasPrefix("#") { hex.removeFirst() }
		var value: UInt64 = 0
		guard Scanner(string: hex).scanHexInt64(&value), hex.count >= 6 else {
			return false
		}
		let r = CGFloat((value >> 16) & 0xFF) / 255
		let g = CGFloat((value >> 8) & 0xFF) / 255
		let b = CGFloat(value & 0xFF) / 255
		return (0.299 * r + 0.587 * g + 0.114 * b) > 0.65
	}
	
	private var foregroundColor: Color {
		switch _style {
		case .prominent: 	.white
		case .standard: 	.accentColor
		}
	}
	
	private var _cornerRadius: CGFloat {
		if #available(iOS 26.0, *) {
			return 28.0
		} else {
			return 12.0
		}
	}
}

private extension View {
	@ViewBuilder
	func adaptiveGlassBackground(
		tintColor: Color,
		fallback: Color
	) -> some View {
		if #available(iOS 26.0, *) {
			Color.clear
				.glassEffect(.regular.tint(tintColor), in: .rect(cornerRadius: 28, style: .continuous))
		} else {
			fallback
		}
	}
}
