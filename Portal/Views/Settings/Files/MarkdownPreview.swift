import SwiftUI
import UIKit

struct MarkdownPreviewBlock: Identifiable {
	enum Kind {
		case heading(level: Int, text: String)
		case paragraph(text: String)
		case listItem(level: Int, marker: String, text: String)
		case code(language: String, code: String)
		case quote(text: String)
		case rule
		case table(headers: [String], rows: [[String]])
		case image(alt: String, url: String)
	}
	let id = UUID()
	let kind: Kind
}

enum MarkdownPreviewParser {
	static func parse(_ markdown: String) -> [MarkdownPreviewBlock] {
		let lines = MarkdownParsing.normalizedLines(markdown)
		var blocks: [MarkdownPreviewBlock] = []
		var index = 0
		
		while index < lines.count {
			let line = lines[index]
			let trimmed = line.trimmingCharacters(in: .whitespaces)
			if trimmed.isEmpty {
				index += 1
				continue
			}
			if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
				let fenceCharacter = trimmed.first ?? "`"
				let fence = String(repeating: fenceCharacter, count: 3)
				let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
				index += 1
				var codeLines: [String] = []
				while index < lines.count {
					if lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
						index += 1
						break
					}
					codeLines.append(lines[index])
					index += 1
				}
				blocks.append(MarkdownPreviewBlock(kind: .code(language: language, code: codeLines.joined(separator: "\n"))))
				continue
			}
			if let heading = MarkdownParsing.heading(line) {
				blocks.append(MarkdownPreviewBlock(kind: .heading(level: heading.level, text: heading.text)))
				index += 1
				continue
			}
			if MarkdownParsing.isThematicBreak(trimmed) {
				blocks.append(MarkdownPreviewBlock(kind: .rule))
				index += 1
				continue
			}
			if MarkdownParsing.isTableStart(lines, at: index) {
				let headers = MarkdownParsing.tableCells(lines[index])
				var rows: [[String]] = []
				index += 2
				while index < lines.count {
					let candidate = lines[index].trimmingCharacters(in: .whitespaces)
					if candidate.isEmpty || !candidate.contains("|") { break }
					rows.append(MarkdownParsing.tableCells(lines[index]))
					index += 1
				}
				blocks.append(MarkdownPreviewBlock(kind: .table(headers: headers, rows: rows)))
				continue
			}
			if trimmed.hasPrefix(">") {
				var quoteLines: [String] = []
				while index < lines.count {
					let candidate = lines[index].trimmingCharacters(in: .whitespaces)
					guard candidate.hasPrefix(">") else { break }
					var content = String(candidate.dropFirst())
					if content.hasPrefix(" ") { content.removeFirst() }
					quoteLines.append(content)
					index += 1
				}
				blocks.append(MarkdownPreviewBlock(kind: .quote(text: quoteLines.joined(separator: "\n"))))
				continue
			}
			if MarkdownParsing.listMatch(line) != nil {
				var counters: [Int: Int] = [:]
				while index < lines.count, let item = MarkdownParsing.listMatch(lines[index]) {
					let level = min(6, item.level)
					for key in counters.keys where key > level { counters[key] = 0 }
					var marker: String
					if item.ordered {
						let next = (counters[level] ?? 0) + 1
						counters[level] = next
						marker = "\(next)."
					} else {
						counters[level] = 0
						let bullets = ["•", "◦", "▪"]
						marker = bullets[min(level, bullets.count - 1)]
					}
					var content = item.content
					if content.hasPrefix("[ ] ") {
						marker = "☐"
						content.removeFirst(4)
					} else if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") {
						marker = "☑"
						content.removeFirst(4)
					}
					blocks.append(MarkdownPreviewBlock(kind: .listItem(level: level, marker: marker, text: content)))
					index += 1
				}
				continue
			}
			if let image = MarkdownParsing.imageMatch(trimmed) {
				blocks.append(MarkdownPreviewBlock(kind: .image(alt: image.alt, url: image.url)))
				index += 1
				continue
			}
			var paragraphLines: [String] = [trimmed]
			index += 1
			while index < lines.count {
				let candidate = lines[index].trimmingCharacters(in: .whitespaces)
				if candidate.isEmpty { break }
				if MarkdownParsing.startsBlock(lines, at: index) { break }
				paragraphLines.append(candidate)
				index += 1
			}
			blocks.append(MarkdownPreviewBlock(kind: .paragraph(text: paragraphLines.joined(separator: " "))))
		}
		return blocks
	}
}

struct MarkdownPreviewView: View {
	let markdown: String
	var baseURL: URL? = nil
	
	private var blocks: [MarkdownPreviewBlock] {
		MarkdownPreviewParser.parse(markdown)
	}
	
	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 12) {
				if blocks.isEmpty {
					Text("Nothing to preview")
						.font(.subheadline)
						.foregroundStyle(.secondary)
				} else {
					ForEach(blocks) { block in
						blockView(block.kind)
					}
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			.padding(16)
		}
		.textSelection(.enabled)
	}
	
	private func inlineText(_ text: String, font: UIFont, color: UIColor = .label) -> Text {
		Text(AttributedString(MarkdownInlineParser.attributedString(from: text, baseFont: font, color: color)))
	}
	
	private func resolvedURL(_ raw: String) -> URL? {
		let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		if let url = URL(string: trimmed), let scheme = url.scheme, !scheme.isEmpty {
			return url
		}
		let decoded = trimmed.removingPercentEncoding ?? trimmed
		if decoded.hasPrefix("/") {
			return URL(fileURLWithPath: decoded)
		}
		return baseURL?.appendingPathComponent(decoded)
	}
	
	@ViewBuilder
	private func blockView(_ kind: MarkdownPreviewBlock.Kind) -> some View {
		switch kind {
		case .heading(let level, let text):
			inlineText(text, font: MarkdownDocument.headingFont(level))
				.padding(.top, level <= 2 ? 6 : 2)
		case .paragraph(let text):
			inlineText(text, font: MarkdownDocument.bodyFont)
				.fixedSize(horizontal: false, vertical: true)
		case .listItem(let level, let marker, let text):
			HStack(alignment: .firstTextBaseline, spacing: 8) {
				Text(marker)
					.font(.system(size: 16, weight: .regular))
					.foregroundStyle(.secondary)
					.frame(minWidth: 18, alignment: .trailing)
				inlineText(text, font: MarkdownDocument.bodyFont)
					.fixedSize(horizontal: false, vertical: true)
			}
			.padding(.leading, CGFloat(level) * 18)
		case .code(let language, let code):
			VStack(alignment: .leading, spacing: 6) {
				if !language.isEmpty {
					Text(language)
						.font(.system(.caption2, design: .monospaced))
						.foregroundStyle(.secondary)
				}
				ScrollView(.horizontal, showsIndicators: false) {
					Text(code.isEmpty ? " " : code)
						.font(.system(.footnote, design: .monospaced))
						.foregroundStyle(.primary)
						.frame(maxWidth: .infinity, alignment: .leading)
				}
			}
			.padding(12)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
		case .quote(let text):
			HStack(alignment: .top, spacing: 10) {
				RoundedRectangle(cornerRadius: 2)
					.fill(Color.accentColor.opacity(0.6))
					.frame(width: 3)
				inlineText(text, font: MarkdownDocument.bodyFont, color: .secondaryLabel)
					.fixedSize(horizontal: false, vertical: true)
			}
			.padding(.vertical, 2)
		case .rule:
			Divider()
		case .table(let headers, let rows):
			ScrollView(.horizontal, showsIndicators: false) {
				Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
					GridRow {
						ForEach(Array(headers.enumerated()), id: \.offset) { _, cell in
							inlineText(cell, font: UIFont.systemFont(ofSize: 15, weight: .semibold))
								.fixedSize(horizontal: true, vertical: false)
						}
					}
					GridRow {
						ForEach(Array(headers.indices), id: \.self) { _ in
							Rectangle()
								.fill(Color.secondary.opacity(0.3))
								.frame(height: 1)
						}
					}
					ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
						GridRow {
							ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
								inlineText(cell, font: UIFont.systemFont(ofSize: 15))
									.fixedSize(horizontal: true, vertical: false)
							}
						}
					}
				}
				.padding(12)
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
		case .image(let alt, let url):
			MarkdownPreviewImage(alt: alt, url: resolvedURL(url))
		}
	}
}

private struct MarkdownPreviewImage: View {
	let alt: String
	let url: URL?
	
	var body: some View {
		if let url {
			if url.isFileURL {
				if let image = UIImage(contentsOfFile: url.path) {
					Image(uiImage: image)
						.resizable()
						.scaledToFit()
						.frame(maxHeight: 260)
						.clipShape(RoundedRectangle(cornerRadius: 10))
				} else {
					placeholder
				}
			} else {
				AsyncImage(url: url) { phase in
					switch phase {
					case .success(let image):
						image
							.resizable()
							.scaledToFit()
							.frame(maxHeight: 260)
							.clipShape(RoundedRectangle(cornerRadius: 10))
					case .failure:
						placeholder
					default:
						ProgressView()
							.frame(minWidth: 120, minHeight: 80)
					}
				}
			}
		} else {
			placeholder
		}
	}
	
	private var placeholder: some View {
		Label(alt.isEmpty ? "Image" : alt, systemImage: "photo")
			.font(.footnote)
			.foregroundStyle(.secondary)
			.padding(12)
			.background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
	}
}
