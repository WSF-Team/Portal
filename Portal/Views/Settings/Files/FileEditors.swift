import Foundation
import SwiftUI

struct ManagedFileEditor: Identifiable {
	enum Kind: String {
		case text
		case markdown
		case markdownPreview
		case propertyList
		case hexadecimal
	}
	
	let kind: Kind
	let url: URL
	var id: String { "\(kind.rawValue)-\(url.path)" }
}

struct ManagedTextEditor: View {
	let fileURL: URL
	let isPropertyList: Bool
	@Environment(\.dismiss) private var _dismiss
	@State private var _text = ""
	@State private var _originalText = ""
	@State private var _errorMessage: String?
	
	var body: some View {
		NavigationStack {
			TextEditor(text: $_text)
				.font(.system(.body, design: .monospaced))
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()
				.navigationTitle(fileURL.lastPathComponent)
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .cancellationAction) {
						Button("Close") { _dismiss() }
					}
					ToolbarItem(placement: .confirmationAction) {
						Button("Save", action: _save)
							.disabled(_text == _originalText)
					}
				}
				.alert("Could Not Save File", isPresented: Binding(
					get: { _errorMessage != nil },
					set: { if !$0 { _errorMessage = nil } }
				)) {
					Button("OK", role: .cancel) { _errorMessage = nil }
				} message: {
					Text(_errorMessage ?? "")
				}
		}
		.task {
			do {
				let contents = try String(contentsOf: fileURL, encoding: .utf8)
				_text = contents
				_originalText = contents
			} catch {
				_errorMessage = error.localizedDescription
			}
		}
	}
	
	private func _save() {
		do {
			let data = Data(_text.utf8)
			if isPropertyList {
				var format = PropertyListSerialization.PropertyListFormat.xml
				_ = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
			}
			try data.write(to: fileURL, options: .atomic)
			_originalText = _text
		} catch {
			_errorMessage = isPropertyList
				? "This is not a valid property list. \(error.localizedDescription)"
				: error.localizedDescription
		}
	}
}

private struct ManagedHexLine: Identifiable {
	let offset: Int
	let bytes: [UInt8]
	var id: Int { offset }
}

struct ManagedHexViewer: View {
	let fileURL: URL
	@Environment(\.dismiss) private var _dismiss
	@State private var _data = Data()
	@State private var _searchText = ""
	@State private var _stringMode = false
	@State private var _errorMessage: String?
	
	private let _displayLimit = 65_536
	
	private var _lines: [ManagedHexLine] {
		stride(from: 0, to: _data.count, by: 16).map { offset in
			ManagedHexLine(offset: offset, bytes: Array(_data[offset..<min(offset + 16, _data.count)]))
		}
	}
	
	var body: some View {
		NavigationStack {
			VStack(spacing: 0) {
				Picker("View", selection: $_stringMode) {
					Text("Bytes").tag(false)
					Text("Text").tag(true)
				}
				.pickerStyle(.segmented)
				.padding()
				TextField("Search hex or text", text: $_searchText)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.padding(.horizontal)
					.padding(.bottom, 10)
				ScrollView {
					LazyVStack(alignment: .leading, spacing: 4) {
						ForEach(_lines) { line in
							Text(_formattedLine(line))
								.frame(maxWidth: .infinity, alignment: .leading)
								.padding(.horizontal, 12)
								.padding(.vertical, 2)
								.background(_matchesSearch(line) ? Color.yellow.opacity(0.25) : Color.clear)
						}
					}
					.font(.system(.caption, design: .monospaced))
				}
				if _data.count >= _displayLimit {
					Text("Showing the first 64 KB")
						.font(.footnote)
						.foregroundStyle(.secondary)
						.padding(.vertical, 8)
				}
			}
			.navigationTitle(fileURL.lastPathComponent)
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) { Button("Close") { _dismiss() } }
			}
			.alert("Could Not Read File", isPresented: Binding(
				get: { _errorMessage != nil },
				set: { if !$0 { _errorMessage = nil } }
			)) {
				Button("OK", role: .cancel) { _errorMessage = nil }
			} message: {
				Text(_errorMessage ?? "")
			}
		}
		.task {
			do {
				let file = try FileHandle(forReadingFrom: fileURL)
				defer { try? file.close() }
				_data = try file.read(upToCount: _displayLimit) ?? Data()
			} catch {
				_errorMessage = error.localizedDescription
			}
		}
	}
	
	private func _formattedLine(_ line: ManagedHexLine) -> String {
		if _stringMode {
			let text = String(line.bytes.map { byte in
				(byte >= 32 && byte < 127) || byte == 9 ? Character(UnicodeScalar(byte)) : "."
			})
			return String(format: "%08X  %@", line.offset, text)
		}
		let hex = line.bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
		let text = String(line.bytes.map { byte in
			(byte >= 32 && byte < 127) || byte == 9 ? Character(UnicodeScalar(byte)) : "."
		})
		return String(format: "%08X  %-47@  %@", line.offset, hex as NSString, text)
	}
	
	private func _matchesSearch(_ line: ManagedHexLine) -> Bool {
		guard !_searchText.isEmpty else { return false }
		return _formattedLine(line).localizedCaseInsensitiveContains(_searchText)
	}
}
