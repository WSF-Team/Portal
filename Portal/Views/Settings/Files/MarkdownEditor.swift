import Foundation
import SwiftUI
import UIKit

extension NSAttributedString.Key {
	static let markdownHeading = NSAttributedString.Key("PortalMarkdownHeading")
	static let markdownInlineCode = NSAttributedString.Key("PortalMarkdownInlineCode")
	static let markdownCodeBlock = NSAttributedString.Key("PortalMarkdownCodeBlock")
	static let markdownBlockquote = NSAttributedString.Key("PortalMarkdownBlockquote")
	static let markdownLiteral = NSAttributedString.Key("PortalMarkdownLiteral")
	static let markdownRule = NSAttributedString.Key("PortalMarkdownRule")
	static let markdownListKind = NSAttributedString.Key("PortalMarkdownListKind")
	static let markdownListLevel = NSAttributedString.Key("PortalMarkdownListLevel")
}

enum MarkdownListKind: String {
	case disc
	case decimal
}

// MARK: - Shared line parsing

enum MarkdownParsing {
	static func normalizedLines(_ markdown: String) -> [String] {
		markdown
			.replacingOccurrences(of: "\r\n", with: "\n")
			.replacingOccurrences(of: "\r", with: "\n")
			.components(separatedBy: "\n")
	}
	
	static func heading(_ line: String) -> (level: Int, text: String)? {
		let trimmed = line.trimmingCharacters(in: .whitespaces)
		var level = 0
		for character in trimmed {
			if character == "#" { level += 1 } else { break }
		}
		guard level >= 1, level <= 6 else { return nil }
		let rest = trimmed.dropFirst(level)
		guard rest.isEmpty || rest.first == " " else { return nil }
		var text = rest.trimmingCharacters(in: .whitespaces)
		while text.last == "#" {
			text.removeLast()
			text = text.trimmingCharacters(in: .whitespaces)
		}
		return (level, text)
	}
	
	static func listMatch(_ line: String) -> (level: Int, ordered: Bool, content: String)? {
		var spaces = 0
		var index = line.startIndex
		while index < line.endIndex, line[index] == " " || line[index] == "\t" {
			spaces += line[index] == "\t" ? 4 : 1
			index = line.index(after: index)
		}
		guard index < line.endIndex else { return nil }
		let rest = line[index...]
		var ordered = false
		var markerLength = 0
		if let first = rest.first, "-*+".contains(first) {
			markerLength = 1
		} else {
			var digits = 0
			var cursor = rest.startIndex
			while cursor < rest.endIndex, rest[cursor].isNumber {
				digits += 1
				cursor = rest.index(after: cursor)
			}
			guard digits > 0, cursor < rest.endIndex, rest[cursor] == "." || rest[cursor] == ")" else { return nil }
			markerLength = digits + 1
			ordered = true
		}
		var after = rest.index(rest.startIndex, offsetBy: markerLength)
		guard after < rest.endIndex, rest[after] == " " || rest[after] == "\t" else { return nil }
		while after < rest.endIndex, rest[after] == " " || rest[after] == "\t" {
			after = rest.index(after: after)
		}
		return (min(6, spaces / 2), ordered, String(rest[after...]))
	}
	
	static func isThematicBreak(_ line: String) -> Bool {
		let trimmed = line.trimmingCharacters(in: .whitespaces)
		guard trimmed.count >= 3, let first = trimmed.first, "-*_".contains(first) else { return false }
		return trimmed.allSatisfy { $0 == first }
	}
	
	static func tableCells(_ line: String) -> [String] {
		var text = line.trimmingCharacters(in: .whitespaces)
		if text.hasPrefix("|") { text.removeFirst() }
		if text.hasSuffix("|") { text.removeLast() }
		return text.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
	}
	
	static func isTableSeparator(_ line: String) -> Bool {
		let cells = tableCells(line)
		guard !cells.isEmpty else { return false }
		return cells.allSatisfy { cell in
			let trimmed = cell.replacingOccurrences(of: ":", with: "")
			return trimmed.count >= 3 && trimmed.allSatisfy { $0 == "-" }
		}
	}
	
	static func isTableStart(_ lines: [String], at index: Int) -> Bool {
		guard index + 1 < lines.count else { return false }
		return lines[index].contains("|") && isTableSeparator(lines[index + 1])
	}
	
	static func imageMatch(_ line: String) -> (alt: String, url: String)? {
		let trimmed = line.trimmingCharacters(in: .whitespaces)
		guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")"), let close = trimmed.range(of: "](") else { return nil }
		let alt = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<close.lowerBound])
		let url = String(trimmed[close.upperBound..<trimmed.index(before: trimmed.endIndex)]).trimmingCharacters(in: .whitespaces)
		guard !url.isEmpty else { return nil }
		return (alt, url)
	}
	
	static func startsBlock(_ lines: [String], at index: Int) -> Bool {
		guard index < lines.count else { return false }
		let line = lines[index]
		let trimmed = line.trimmingCharacters(in: .whitespaces)
		if trimmed.isEmpty { return true }
		if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return true }
		if heading(line) != nil { return true }
		if trimmed.hasPrefix(">") { return true }
		if listMatch(line) != nil { return true }
		if isThematicBreak(trimmed) { return true }
		if imageMatch(trimmed) != nil { return true }
		if isTableStart(lines, at: index) { return true }
		return false
	}
}

// MARK: - Inline parser

struct MarkdownInlineStyle {
	var bold = false
	var italic = false
	var strike = false
	var underline = false
	var code = false
	var link: String?
}

enum MarkdownInlineParser {
	static func attributedString(from text: String, baseFont: UIFont, color: UIColor = .label, linksEnabled: Bool = true) -> NSAttributedString {
		let output = NSMutableAttributedString()
		parse(Array(text), baseFont: baseFont, color: color, style: MarkdownInlineStyle(), linksEnabled: linksEnabled, into: output)
		return output
	}
	
	private static func font(base: UIFont, style: MarkdownInlineStyle) -> UIFont {
		if style.code {
			return UIFont.monospacedSystemFont(ofSize: max(10, base.pointSize * 0.92), weight: style.bold ? .bold : .regular)
		}
		var traits = base.fontDescriptor.symbolicTraits
		if style.bold { traits.insert(.traitBold) }
		if style.italic { traits.insert(.traitItalic) }
		guard let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
		return UIFont(descriptor: descriptor, size: base.pointSize)
	}
	
	private static func append(_ string: String, baseFont: UIFont, color: UIColor, style: MarkdownInlineStyle, linksEnabled: Bool, into output: NSMutableAttributedString) {
		guard !string.isEmpty else { return }
		var attributes: [NSAttributedString.Key: Any] = [
			.font: font(base: baseFont, style: style),
			.foregroundColor: color
		]
		if style.code {
			attributes[.markdownInlineCode] = true
			attributes[.backgroundColor] = UIColor.secondarySystemFill
		}
		if style.strike {
			attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
		}
		if style.underline {
			attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
		}
		if linksEnabled, let link = style.link, let url = URL(string: link) ?? URL(string: link.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "") {
			attributes[.link] = url
		}
		output.append(NSAttributedString(string: string, attributes: attributes))
	}
	
	private static func parse(_ chars: [Character], baseFont: UIFont, color: UIColor, style: MarkdownInlineStyle, linksEnabled: Bool, into output: NSMutableAttributedString) {
		var index = 0
		var buffer = ""
		func flush() {
			guard !buffer.isEmpty else { return }
			append(buffer, baseFont: baseFont, color: color, style: style, linksEnabled: linksEnabled, into: output)
			buffer.removeAll(keepingCapacity: true)
		}
		
		while index < chars.count {
			let character = chars[index]
			if character == "\\" {
				if index + 1 < chars.count {
					let next = chars[index + 1]
					if next.isPunctuation || next == " " {
						buffer.append(next)
						index += 2
						continue
					}
				}
				buffer.append(character)
				index += 1
				continue
			}
			if character == "`" {
				let run = countRun(of: "`", in: chars, from: index)
				if let close = findRun(of: "`", count: run, in: chars, from: index + run) {
					flush()
					var codeStyle = style
					codeStyle.code = true
					codeStyle.bold = false
					codeStyle.italic = false
					codeStyle.strike = false
					codeStyle.underline = false
					var content = String(chars[(index + run)..<close])
					if content.count >= 2, content.hasPrefix(" "), content.hasSuffix(" "), content.contains("`") {
						content = String(content.dropFirst().dropLast())
					}
					append(content.isEmpty ? " " : content, baseFont: baseFont, color: color, style: codeStyle, linksEnabled: linksEnabled, into: output)
					index = close + run
					continue
				}
			}
			if character == "!", index + 1 < chars.count, chars[index + 1] == "[" {
				if let match = matchLink(chars, from: index + 1) {
					flush()
					if !match.label.isEmpty {
						var altStyle = style
						altStyle.link = nil
						parse(Array(match.label), baseFont: baseFont, color: color, style: altStyle, linksEnabled: false, into: output)
					}
					index = match.end
					continue
				}
			}
			if character == "[" {
				if let match = matchLink(chars, from: index) {
					flush()
					var linkStyle = style
					if linksEnabled { linkStyle.link = match.url }
					parse(Array(match.label), baseFont: baseFont, color: color, style: linkStyle, linksEnabled: false, into: output)
					index = match.end
					continue
				}
			}
			if character == "<" {
				let remaining = String(chars[index...])
				if remaining.hasPrefix("<u>"), let close = remaining.range(of: "</u>") {
					let inner = String(remaining[remaining.index(remaining.startIndex, offsetBy: 3)..<close.lowerBound])
					flush()
					var underlineStyle = style
					underlineStyle.underline = true
					parse(Array(inner), baseFont: baseFont, color: color, style: underlineStyle, linksEnabled: linksEnabled, into: output)
					index += remaining.distance(from: remaining.startIndex, to: close.upperBound)
					continue
				}
				if remaining.hasPrefix("</u>") {
					index += 4
					continue
				}
			}
			if let marker = markerAt(chars, at: index) {
				let contentStart = index + marker.count
				let nextIsSpace = contentStart >= chars.count || chars[contentStart].isWhitespace
				if !nextIsSpace, let close = findClosing(marker, in: chars, from: contentStart, singleMarker: marker.count == 1) {
					flush()
					var innerStyle = style
					if marker.count == 3 {
						innerStyle.bold = true
						innerStyle.italic = true
					} else if marker.count == 2, marker[0] == "~" {
						innerStyle.strike = true
					} else if marker.count == 2 {
						innerStyle.bold = true
					} else if marker[0] == "~" {
						innerStyle.strike = true
					} else {
						innerStyle.italic = true
					}
					var inner = String(chars[contentStart..<close])
					if marker.count == 1, inner.hasPrefix(" "), inner.hasSuffix(" "), inner.count >= 2 {
						inner = String(inner.dropFirst().dropLast())
					}
					parse(Array(inner), baseFont: baseFont, color: color, style: innerStyle, linksEnabled: linksEnabled, into: output)
					index = close + marker.count
					continue
				}
			}
			buffer.append(character)
			index += 1
		}
		flush()
	}
	
	private static func countRun(of character: Character, in chars: [Character], from start: Int) -> Int {
		var count = 0
		var index = start
		while index < chars.count, chars[index] == character {
			count += 1
			index += 1
		}
		return count
	}
	
	private static func findRun(of character: Character, count: Int, in chars: [Character], from start: Int) -> Int? {
		var index = start
		while index < chars.count {
			if chars[index] == character {
				let run = countRun(of: character, in: chars, from: index)
				if run == count { return index }
				index += run
			} else {
				index += 1
			}
		}
		return nil
	}
	
	private static func markerAt(_ chars: [Character], at index: Int) -> [Character]? {
		let character = chars[index]
		guard character == "*" || character == "_" || character == "~" else { return nil }
		let count = min(3, countRun(of: character, in: chars, from: index))
		if character == "~" {
			return count >= 2 ? ["~", "~"] : nil
		}
		if count >= 3 { return [character, character, character] }
		if count == 2 { return [character, character] }
		return [character]
	}
	
	private static func findClosing(_ marker: [Character], in chars: [Character], from start: Int, singleMarker: Bool) -> Int? {
		let length = marker.count
		guard length > 0, start < chars.count else { return nil }
		var index = start
		while index + length <= chars.count {
			if chars[index] == "\\" {
				index += 2
				continue
			}
			var matches = true
			for offset in 0..<length where chars[index + offset] != marker[offset] {
				matches = false
				break
			}
			if matches {
				let previousIsMarker = index > 0 && chars[index - 1] == marker[0]
				let nextIsMarker = index + length < chars.count && chars[index + length] == marker[0]
				if singleMarker && (previousIsMarker || nextIsMarker) {
					index += 1
					continue
				}
				let previousIsSpace = index == 0 || chars[index - 1].isWhitespace
				if !previousIsSpace { return index }
			}
			index += 1
		}
		return nil
	}
	
	private static func matchLink(_ chars: [Character], from start: Int) -> (label: String, url: String, end: Int)? {
		guard start < chars.count, chars[start] == "[" else { return nil }
		var index = start + 1
		var depth = 1
		var labelChars: [Character] = []
		while index < chars.count {
			let character = chars[index]
			if character == "\\", index + 1 < chars.count {
				labelChars.append(character)
				labelChars.append(chars[index + 1])
				index += 2
				continue
			}
			if character == "[" { depth += 1 }
			if character == "]" {
				depth -= 1
				if depth == 0 { break }
			}
			labelChars.append(character)
			index += 1
		}
		guard index + 1 < chars.count, chars[index] == "]", chars[index + 1] == "(" else { return nil }
		var cursor = index + 2
		var parentheses = 1
		var urlChars: [Character] = []
		while cursor < chars.count {
			let character = chars[cursor]
			if character == "(" { parentheses += 1 }
			if character == ")" {
				parentheses -= 1
				if parentheses == 0 { break }
			}
			urlChars.append(character)
			cursor += 1
		}
		guard cursor < chars.count, chars[cursor] == ")" else { return nil }
		let label = String(labelChars)
		var url = String(urlChars).trimmingCharacters(in: .whitespaces)
		if url.hasPrefix("<"), url.hasSuffix(">"), url.count >= 2 {
			url = String(url.dropFirst().dropLast())
		}
		return (label, url, cursor + 1)
	}
}

// MARK: - Markdown to attributed text and back

enum MarkdownDocument {
	static let bodyFont = UIFont.systemFont(ofSize: 17)
	static let secondaryColor = UIColor.secondaryLabel
	
	static var defaultTypingAttributes: [NSAttributedString.Key: Any] {
		[
			.font: bodyFont,
			.foregroundColor: UIColor.label,
			.paragraphStyle: bodyParagraphStyle()
		]
	}
	
	static func headingFont(_ level: Int) -> UIFont {
		let sizes: [CGFloat] = [28, 22, 20, 18, 16, 14]
		let index = min(max(level, 1), 6) - 1
		return UIFont.systemFont(ofSize: sizes[index], weight: .bold)
	}
	
	static func bodyParagraphStyle() -> NSParagraphStyle {
		let style = NSMutableParagraphStyle()
		style.lineSpacing = 4
		style.paragraphSpacing = 6
		return style
	}
	
	private static func headingParagraphStyle(_ level: Int) -> NSParagraphStyle {
		let style = NSMutableParagraphStyle()
		style.lineSpacing = 3
		style.paragraphSpacingBefore = level <= 2 ? 12 : 8
		style.paragraphSpacing = 6
		return style
	}
	
	private static func listParagraphStyle(kind: MarkdownListKind, level: Int) -> NSParagraphStyle {
		let style = NSMutableParagraphStyle()
		style.lineSpacing = 3
		style.firstLineHeadIndent = CGFloat(level) * 18
		style.headIndent = CGFloat(level) * 18 + 22
		let marker: NSTextList.MarkerFormat = kind == .decimal ? .decimal : .disc
		style.textLists = Array(repeating: NSTextList(markerFormat: marker, options: 0), count: level + 1)
		return style
	}
	
	static func attributedString(fromMarkdown markdown: String) -> NSAttributedString {
		let lines = MarkdownParsing.normalizedLines(markdown)
		let output = NSMutableAttributedString()
		var index = 0
		
		func appendBlock(_ block: NSAttributedString) {
			if output.length > 0 {
				output.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
			}
			output.append(block)
		}
		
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
					let candidate = lines[index].trimmingCharacters(in: .whitespaces)
					if candidate.hasPrefix(fence) {
						index += 1
						break
					}
					codeLines.append(lines[index])
					index += 1
				}
				let code = codeLines.joined(separator: "\n")
				if !code.isEmpty {
					let style = NSMutableParagraphStyle()
					style.lineSpacing = 2
					style.paragraphSpacing = 2
					let attributes: [NSAttributedString.Key: Any] = [
						.font: UIFont.monospacedSystemFont(ofSize: 15, weight: .regular),
						.foregroundColor: UIColor.label,
						.paragraphStyle: style,
						.markdownCodeBlock: language
					]
					appendBlock(NSAttributedString(string: code, attributes: attributes))
				}
				continue
			}
			if let heading = MarkdownParsing.heading(line) {
				let style = headingParagraphStyle(heading.level)
				let inline = MarkdownInlineParser.attributedString(from: heading.text, baseFont: headingFont(heading.level), color: .label)
				let block = NSMutableAttributedString(attributedString: inline)
				if block.length == 0 {
					block.append(NSAttributedString(string: " ", attributes: [.font: headingFont(heading.level), .foregroundColor: UIColor.label]))
				}
				block.addAttributes([.paragraphStyle: style, .markdownHeading: heading.level], range: NSRange(location: 0, length: block.length))
				appendBlock(block)
				index += 1
				continue
			}
			if MarkdownParsing.isThematicBreak(trimmed) {
				let attributes: [NSAttributedString.Key: Any] = [
					.font: bodyFont,
					.foregroundColor: secondaryColor,
					.markdownRule: true
				]
				appendBlock(NSAttributedString(string: "───", attributes: attributes))
				index += 1
				continue
			}
			if MarkdownParsing.isTableStart(lines, at: index) {
				var rawLines: [String] = [lines[index], lines[index + 1]]
				index += 2
				while index < lines.count {
					let candidate = lines[index].trimmingCharacters(in: .whitespaces)
					if candidate.isEmpty || !candidate.contains("|") { break }
					rawLines.append(lines[index])
					index += 1
				}
				let style = NSMutableParagraphStyle()
				style.lineSpacing = 2
				let attributes: [NSAttributedString.Key: Any] = [
					.font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular),
					.foregroundColor: UIColor.label,
					.paragraphStyle: style,
					.markdownLiteral: true
				]
				appendBlock(NSAttributedString(string: rawLines.joined(separator: "\n"), attributes: attributes))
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
				let style = NSMutableParagraphStyle()
				style.lineSpacing = 3
				style.headIndent = 12
				style.firstLineHeadIndent = 12
				style.paragraphSpacing = 6
				let block = NSMutableAttributedString()
				for (offset, quote) in quoteLines.enumerated() {
					if offset > 0 {
						block.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont, .foregroundColor: secondaryColor, .paragraphStyle: style, .markdownBlockquote: true]))
					}
					let inline = MarkdownInlineParser.attributedString(from: quote, baseFont: bodyFont, color: secondaryColor)
					let lineBlock = NSMutableAttributedString(attributedString: inline)
					if lineBlock.length == 0 {
						lineBlock.append(NSAttributedString(string: " ", attributes: [.font: bodyFont, .foregroundColor: secondaryColor]))
					}
					lineBlock.addAttributes([.paragraphStyle: style, .markdownBlockquote: true], range: NSRange(location: 0, length: lineBlock.length))
					block.append(lineBlock)
				}
				if block.length > 0 { appendBlock(block) }
				continue
			}
			if MarkdownParsing.listMatch(line) != nil {
				while index < lines.count, let item = MarkdownParsing.listMatch(lines[index]) {
					let kind: MarkdownListKind = item.ordered ? .decimal : .disc
					let level = min(6, item.level)
					let style = listParagraphStyle(kind: kind, level: level)
					let content = item.content.isEmpty ? " " : item.content
					let inline = MarkdownInlineParser.attributedString(from: content, baseFont: bodyFont, color: .label)
					let block = NSMutableAttributedString(attributedString: inline)
					block.addAttributes([
						.paragraphStyle: style,
						.markdownListKind: kind.rawValue,
						.markdownListLevel: level
					], range: NSRange(location: 0, length: block.length))
					appendBlock(block)
					index += 1
				}
				continue
			}
			if MarkdownParsing.imageMatch(trimmed) != nil {
				let style = NSMutableParagraphStyle()
				style.lineSpacing = 2
				let attributes: [NSAttributedString.Key: Any] = [
					.font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular),
					.foregroundColor: secondaryColor,
					.paragraphStyle: style,
					.markdownLiteral: true
				]
				appendBlock(NSAttributedString(string: trimmed, attributes: attributes))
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
			let text = paragraphLines.joined(separator: " ")
			let inline = MarkdownInlineParser.attributedString(from: text, baseFont: bodyFont, color: .label)
			let block = NSMutableAttributedString(attributedString: inline)
			if block.length == 0 {
				block.append(NSAttributedString(string: " ", attributes: [.font: bodyFont, .foregroundColor: UIColor.label]))
			}
			block.addAttribute(.paragraphStyle, value: bodyParagraphStyle(), range: NSRange(location: 0, length: block.length))
			appendBlock(block)
		}
		return output
	}
	
	static func markdown(fromAttributedString attributed: NSAttributedString) -> String {
		let source = attributed.string as NSString
		let fullLength = attributed.length
		guard fullLength > 0 else { return "" }
		var blocks: [String] = []
		var codeGroup: (language: String, lines: [String])?
		var quoteLines: [String] = []
		var literalLines: [String] = []
		
		func flushCode() {
			if let group = codeGroup {
				blocks.append("```\(group.language)\n\(group.lines.joined(separator: "\n"))\n```")
				codeGroup = nil
			}
		}
		func flushQuote() {
			if !quoteLines.isEmpty {
				blocks.append(quoteLines.map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n"))
				quoteLines.removeAll()
			}
		}
		func flushLiteral() {
			if !literalLines.isEmpty {
				blocks.append(literalLines.joined(separator: "\n"))
				literalLines.removeAll()
			}
		}
		func flushAll() {
			flushCode()
			flushQuote()
			flushLiteral()
		}
		
		var location = 0
		while location < fullLength {
			let lineRange = source.lineRange(for: NSRange(location: location, length: 0))
			var contentRange = lineRange
			while contentRange.length > 0 {
				let character = source.character(at: contentRange.location + contentRange.length - 1)
				if character == 10 || character == 13 {
					contentRange.length -= 1
				} else {
					break
				}
			}
			let nextLocation = lineRange.location + lineRange.length
			location = nextLocation > location ? nextLocation : location + 1
			if contentRange.length == 0 { continue }
			let lineText = source.substring(with: contentRange)
			if lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
			let attributes = attributed.attributes(at: contentRange.location, effectiveRange: nil)
			
			if attributes[.markdownRule] != nil {
				flushAll()
				blocks.append("---")
				continue
			}
			if let language = attributes[.markdownCodeBlock] as? String {
				flushQuote()
				flushLiteral()
				if codeGroup == nil || codeGroup?.language != language {
					flushCode()
					codeGroup = (language, [])
				}
				if var group = codeGroup {
					group.lines.append(lineText)
					codeGroup = group
				}
				continue
			}
			if attributes[.markdownBlockquote] != nil {
				flushCode()
				flushLiteral()
				quoteLines.append(lineText)
				continue
			}
			if attributes[.markdownLiteral] != nil {
				flushCode()
				flushQuote()
				literalLines.append(lineText)
				continue
			}
			flushAll()
			
			let font = attributes[.font] as? UIFont
			let headingLevel: Int
			if let level = attributes[.markdownHeading] as? Int {
				headingLevel = max(0, min(6, level))
			} else {
				headingLevel = inferredHeadingLevel(font: font)
			}
			var prefix = headingLevel > 0 ? String(repeating: "#", count: headingLevel) + " " : ""
			var listKind = attributes[.markdownListKind] as? String
			var listLevel = (attributes[.markdownListLevel] as? Int) ?? 0
			if listKind == nil, let style = attributes[.paragraphStyle] as? NSParagraphStyle, !style.textLists.isEmpty {
				listKind = style.textLists[0].markerFormat == .decimal ? MarkdownListKind.decimal.rawValue : MarkdownListKind.disc.rawValue
				listLevel = max(0, style.textLists.count - 1)
			}
			var content = inlineMarkdown(from: attributed, range: contentRange)
			if content.trimmingCharacters(in: .whitespaces).isEmpty { continue }
			if headingLevel == 0, listKind == nil {
				content = escapedParagraphStart(content)
			}
			if let listKind {
				let level = max(0, min(6, listLevel))
				let indent = String(repeating: "  ", count: level)
				let marker = listKind == MarkdownListKind.decimal.rawValue ? "1. " : "- "
				prefix = indent + marker
			}
			blocks.append(prefix + content)
		}
		flushAll()
		guard !blocks.isEmpty else { return "" }
		return blocks.joined(separator: "\n\n") + "\n"
	}
	
	private static func inferredHeadingLevel(font: UIFont?) -> Int {
		guard let font else { return 0 }
		guard font.fontDescriptor.symbolicTraits.contains(.traitBold) else { return 0 }
		let size = font.pointSize
		if size >= 26 { return 1 }
		if size >= 21 { return 2 }
		if size >= 19 { return 3 }
		if size >= 17.8 { return 4 }
		if size >= 15.5 { return 5 }
		if size >= 13.5 { return 6 }
		return 0
	}
	
	private static func inlineMarkdown(from attributed: NSAttributedString, range: NSRange) -> String {
		let source = attributed.string as NSString
		var result = ""
		var index = range.location
		let end = range.location + range.length
		while index < end {
			var effective = NSRange(location: 0, length: 0)
			let attributes = attributed.attributes(at: index, longestEffectiveRange: &effective, in: NSRange(location: range.location, length: range.length))
			let runEnd = min(effective.location + effective.length, end)
			let runRange = NSRange(location: index, length: max(0, runEnd - index))
			if runRange.length == 0 { break }
			result += serializeRun(source.substring(with: runRange), attributes: attributes)
			index = runRange.location + runRange.length
		}
		return result
	}
	
	private static func serializeRun(_ text: String, attributes: [NSAttributedString.Key: Any]) -> String {
		guard !text.isEmpty else { return "" }
		let font = attributes[.font] as? UIFont
		let traits = font?.fontDescriptor.symbolicTraits ?? []
		let isCode = attributes[.markdownInlineCode] != nil || traits.contains(.traitMonoSpace)
		let (leading, core, trailing) = splitWhitespace(text)
		guard !core.isEmpty else { return text }
		if isCode {
			let fence = core.contains("`") ? "``" : "`"
			let padding = core.contains("`") ? " " : ""
			var wrapped = fence + padding + core + padding + fence
			if let link = linkString(attributes) {
				wrapped = "[\(wrapped)](\(link))"
			}
			return leading + wrapped + trailing
		}
		let bold = traits.contains(.traitBold)
		let italic = traits.contains(.traitItalic)
		let strike = ((attributes[.strikethroughStyle] as? Int) ?? 0) != 0
		let underline = ((attributes[.underlineStyle] as? Int) ?? 0) != 0
		var result = escapeInline(core)
		if underline { result = "<u>\(result)</u>" }
		if strike { result = "~~\(result)~~" }
		if italic { result = "*\(result)*" }
		if bold { result = "**\(result)**" }
		if let link = linkString(attributes) {
			result = "[\(result)](\(link))"
		}
		return leading + result + trailing
	}
	
	private static func linkString(_ attributes: [NSAttributedString.Key: Any]) -> String? {
		if let url = attributes[.link] as? URL { return url.absoluteString }
		if let string = attributes[.link] as? String { return string }
		return nil
	}
	
	private static func splitWhitespace(_ text: String) -> (leading: String, core: String, trailing: String) {
		let characters = Array(text)
		var start = 0
		var end = characters.count
		while start < end, characters[start].isWhitespace { start += 1 }
		while end > start, characters[end - 1].isWhitespace { end -= 1 }
		guard start < end else { return (text, "", "") }
		let leading = String(characters[0..<start])
		let core = String(characters[start..<end])
		let trailing = String(characters[end..<characters.count])
		return (leading, core, trailing)
	}
	
	private static func escapeInline(_ text: String) -> String {
		var output = ""
		for character in text {
			switch character {
			case "\\", "*", "_", "`", "~", "[", "]", "<", ">", "|":
				output.append("\\")
				output.append(character)
			default:
				output.append(character)
			}
		}
		return output
	}
	
	private static func escapedParagraphStart(_ text: String) -> String {
		if let first = text.first, ["#", ">", "-", "+"].contains(first) {
			return "\\" + text
		}
		let characters = Array(text)
		var index = 0
		while index < characters.count, characters[index].isNumber { index += 1 }
		if index > 0, index < characters.count, characters[index] == "." || characters[index] == ")" {
			var copy = characters
			copy.insert("\\", at: index)
			return String(copy)
		}
		return text
	}
}

// MARK: - Formatting helpers

enum MarkdownFormatting {
	static let bodyFont = MarkdownDocument.bodyFont
	
	static func clamp(_ range: NSRange, length: Int) -> NSRange? {
		guard range.location != NSNotFound, length >= 0 else { return nil }
		let location = min(max(0, range.location), length)
		let maxLength = max(0, length - location)
		return NSRange(location: location, length: min(max(0, range.length), maxLength))
	}
	
	private static func mutate(_ textView: UITextView, range: NSRange, onChange: () -> Void, _ body: (NSMutableAttributedString, NSRange) -> Void) {
		let mutable = NSMutableAttributedString(attributedString: textView.attributedText)
		body(mutable, range)
		let selected = textView.selectedRange
		textView.attributedText = mutable
		let location = min(selected.location, mutable.length)
		let length = min(selected.length, max(0, mutable.length - location))
		textView.selectedRange = NSRange(location: location, length: length)
		refreshTypingAttributes(textView)
		onChange()
	}
	
	private static func refreshTypingAttributes(_ textView: UITextView) {
		let length = textView.attributedText.length
		guard length > 0 else { return }
		let location = min(textView.selectedRange.location, length - 1)
		var attributes = textView.attributedText.attributes(at: location, effectiveRange: nil)
		attributes.removeValue(forKey: .link)
		textView.typingAttributes = attributes
	}
	
	private static func paragraphRange(for textView: UITextView, range: NSRange) -> NSRange? {
		let length = textView.attributedText.length
		guard length > 0, var target = clamp(range, length: length) else { return nil }
		if target.length == 0, target.location >= length {
			target = NSRange(location: length - 1, length: 1)
		}
		return (textView.attributedText.string as NSString).paragraphRange(for: target)
	}
	
	private static func updatedFont(_ font: UIFont, trait: UIFontDescriptor.SymbolicTraits, enabled: Bool) -> UIFont {
		var traits = font.fontDescriptor.symbolicTraits
		if enabled { traits.insert(trait) } else { traits.remove(trait) }
		guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
		return UIFont(descriptor: descriptor, size: font.pointSize)
	}
	
	static func currentFontAndAttributes(_ textView: UITextView) -> (font: UIFont, attributes: [NSAttributedString.Key: Any]) {
		let length = textView.attributedText.length
		let selected = textView.selectedRange
		if selected.length > 0, length > 0, let clamped = clamp(selected, length: length), clamped.length > 0 {
			let attributes = textView.attributedText.attributes(at: clamped.location, effectiveRange: nil)
			return (attributes[.font] as? UIFont ?? bodyFont, attributes)
		}
		let attributes = textView.typingAttributes
		return (attributes[.font] as? UIFont ?? bodyFont, attributes)
	}
	
	static func setTrait(_ trait: UIFontDescriptor.SymbolicTraits, enabled: Bool, textView: UITextView, range: NSRange, onChange: () -> Void) {
		let length = textView.attributedText.length
		guard let target = clamp(range, length: length) else { return }
		if target.length == 0 || length == 0 {
			var attributes = textView.typingAttributes
			let font = attributes[.font] as? UIFont ?? bodyFont
			attributes[.font] = updatedFont(font, trait: trait, enabled: enabled)
			textView.typingAttributes = attributes
			return
		}
		mutate(textView, range: target, onChange: onChange) { mutable, range in
			mutable.enumerateAttribute(.font, in: range, options: []) { value, runRange, _ in
				let font = value as? UIFont ?? bodyFont
				mutable.addAttribute(.font, value: updatedFont(font, trait: trait, enabled: enabled), range: runRange)
			}
		}
	}
	
	static func toggleTrait(_ trait: UIFontDescriptor.SymbolicTraits, textView: UITextView, onChange: () -> Void) {
		let font = currentFontAndAttributes(textView).font
		let isOn = font.fontDescriptor.symbolicTraits.contains(trait)
		setTrait(trait, enabled: !isOn, textView: textView, range: textView.selectedRange, onChange: onChange)
	}
	
	static func setUnderline(_ on: Bool, textView: UITextView, range: NSRange, onChange: () -> Void) {
		let length = textView.attributedText.length
		guard let target = clamp(range, length: length) else { return }
		if target.length == 0 || length == 0 {
			var attributes = textView.typingAttributes
			if on {
				attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
			} else {
				attributes.removeValue(forKey: .underlineStyle)
			}
			textView.typingAttributes = attributes
			return
		}
		mutate(textView, range: target, onChange: onChange) { mutable, range in
			if on {
				mutable.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
			} else {
				mutable.removeAttribute(.underlineStyle, range: range)
			}
		}
	}
	
	static func toggleUnderline(textView: UITextView, onChange: () -> Void) {
		let attributes = currentFontAndAttributes(textView).attributes
		let isOn = ((attributes[.underlineStyle] as? Int) ?? 0) != 0
		setUnderline(!isOn, textView: textView, range: textView.selectedRange, onChange: onChange)
	}
	
	static func setStrikethrough(_ on: Bool, textView: UITextView, range: NSRange, onChange: () -> Void) {
		let length = textView.attributedText.length
		guard let target = clamp(range, length: length) else { return }
		if target.length == 0 || length == 0 {
			var attributes = textView.typingAttributes
			if on {
				attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
			} else {
				attributes.removeValue(forKey: .strikethroughStyle)
			}
			textView.typingAttributes = attributes
			return
		}
		mutate(textView, range: target, onChange: onChange) { mutable, range in
			if on {
				mutable.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
			} else {
				mutable.removeAttribute(.strikethroughStyle, range: range)
			}
		}
	}
	
	static func toggleStrikethrough(textView: UITextView, onChange: () -> Void) {
		let attributes = currentFontAndAttributes(textView).attributes
		let isOn = ((attributes[.strikethroughStyle] as? Int) ?? 0) != 0
		setStrikethrough(!isOn, textView: textView, range: textView.selectedRange, onChange: onChange)
	}
	
	static func setFont(_ newFont: UIFont, textView: UITextView, range: NSRange, onChange: () -> Void) {
		let length = textView.attributedText.length
		guard let target = clamp(range, length: length) else { return }
		if target.length == 0 || length == 0 {
			var attributes = textView.typingAttributes
			attributes[.font] = newFont
			textView.typingAttributes = attributes
			return
		}
		mutate(textView, range: target, onChange: onChange) { mutable, range in
			mutable.addAttribute(.font, value: newFont, range: range)
		}
	}
	
	static func setFontSize(_ size: CGFloat, textView: UITextView, range: NSRange, onChange: () -> Void) {
		let clampedSize = max(8, min(96, size))
		let length = textView.attributedText.length
		guard let target = clamp(range, length: length) else { return }
		if target.length == 0 || length == 0 {
			var attributes = textView.typingAttributes
			let font = attributes[.font] as? UIFont ?? bodyFont
			attributes[.font] = UIFont(descriptor: font.fontDescriptor, size: clampedSize)
			textView.typingAttributes = attributes
			return
		}
		mutate(textView, range: target, onChange: onChange) { mutable, range in
			mutable.enumerateAttribute(.font, in: range, options: []) { value, runRange, _ in
				let font = value as? UIFont ?? bodyFont
				mutable.addAttribute(.font, value: UIFont(descriptor: font.fontDescriptor, size: clampedSize), range: runRange)
			}
		}
	}
	
	static func adjustFontSize(_ delta: CGFloat, textView: UITextView, range: NSRange, onChange: () -> Void) {
		let length = textView.attributedText.length
		guard let target = clamp(range, length: length) else { return }
		if target.length == 0 || length == 0 {
			var attributes = textView.typingAttributes
			let font = attributes[.font] as? UIFont ?? bodyFont
			let size = max(8, min(96, font.pointSize + delta))
			attributes[.font] = UIFont(descriptor: font.fontDescriptor, size: size)
			textView.typingAttributes = attributes
			return
		}
		mutate(textView, range: target, onChange: onChange) { mutable, range in
			mutable.enumerateAttribute(.font, in: range, options: []) { value, runRange, _ in
				let font = value as? UIFont ?? bodyFont
				let size = max(8, min(96, font.pointSize + delta))
				mutable.addAttribute(.font, value: UIFont(descriptor: font.fontDescriptor, size: size), range: runRange)
			}
		}
	}
	
	static func setTextColor(_ color: UIColor, textView: UITextView, range: NSRange, onChange: () -> Void) {
		let length = textView.attributedText.length
		guard let target = clamp(range, length: length) else { return }
		if target.length == 0 || length == 0 {
			var attributes = textView.typingAttributes
			attributes[.foregroundColor] = color
			textView.typingAttributes = attributes
			return
		}
		mutate(textView, range: target, onChange: onChange) { mutable, range in
			mutable.addAttribute(.foregroundColor, value: color, range: range)
		}
	}
	
	private static func applyListAttributes(kind: MarkdownListKind, level: Int, style: NSMutableParagraphStyle, mutable: NSMutableAttributedString, range: NSRange) {
		let marker: NSTextList.MarkerFormat = kind == .decimal ? .decimal : .disc
		style.textLists = Array(repeating: NSTextList(markerFormat: marker, options: 0), count: level + 1)
		style.firstLineHeadIndent = CGFloat(level) * 18
		style.headIndent = CGFloat(level) * 18 + 22
		style.alignment = .natural
		mutable.addAttribute(.markdownListKind, value: kind.rawValue, range: range)
		mutable.addAttribute(.markdownListLevel, value: level, range: range)
	}
	
	private static func removeListAttributes(style: NSMutableParagraphStyle, mutable: NSMutableAttributedString, range: NSRange) {
		style.textLists = []
		style.firstLineHeadIndent = 0
		style.headIndent = 0
		mutable.removeAttribute(.markdownListKind, range: range)
		mutable.removeAttribute(.markdownListLevel, range: range)
	}
	
	static func applyList(kind: MarkdownListKind?, level explicitLevel: Int? = nil, textView: UITextView, range: NSRange, onChange: () -> Void) {
		guard let paragraph = paragraphRange(for: textView, range: range) else { return }
		mutate(textView, range: paragraph, onChange: onChange) { mutable, range in
			let existing = mutable.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
			let style = existing?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
			if let kind {
				let currentLevel = (mutable.attribute(.markdownListLevel, at: range.location, effectiveRange: nil) as? Int) ?? max(0, style.textLists.count - 1)
				let level = min(6, max(0, explicitLevel ?? currentLevel))
				applyListAttributes(kind: kind, level: level, style: style, mutable: mutable, range: range)
			} else {
				removeListAttributes(style: style, mutable: mutable, range: range)
			}
			mutable.addAttribute(.paragraphStyle, value: style, range: range)
		}
	}
	
	static func toggleList(_ kind: MarkdownListKind, textView: UITextView, onChange: () -> Void) {
		guard let paragraph = paragraphRange(for: textView, range: textView.selectedRange) else { return }
		let current = textView.attributedText.attribute(.markdownListKind, at: paragraph.location, effectiveRange: nil) as? String
		applyList(kind: current == kind.rawValue ? nil : kind, textView: textView, range: textView.selectedRange, onChange: onChange)
	}
	
	static func applyAlignment(_ alignment: NSTextAlignment, textView: UITextView, range: NSRange, onChange: () -> Void) {
		guard let paragraph = paragraphRange(for: textView, range: range) else { return }
		mutate(textView, range: paragraph, onChange: onChange) { mutable, range in
			let existing = mutable.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
			let style = existing?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
			style.alignment = alignment
			mutable.addAttribute(.paragraphStyle, value: style, range: range)
		}
	}
	
	static func cycleAlignment(textView: UITextView, onChange: () -> Void) {
		guard let paragraph = paragraphRange(for: textView, range: textView.selectedRange) else { return }
		let existing = textView.attributedText.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
		let current = existing?.alignment ?? .natural
		let next: NSTextAlignment
		switch current {
		case .left, .natural: next = .center
		case .center: next = .right
		default: next = .left
		}
		applyAlignment(next, textView: textView, range: textView.selectedRange, onChange: onChange)
	}
	
	static func setLineHeight(_ value: CGFloat, textView: UITextView, range: NSRange, onChange: () -> Void) {
		guard let paragraph = paragraphRange(for: textView, range: range) else { return }
		let height = max(0, min(120, value))
		mutate(textView, range: paragraph, onChange: onChange) { mutable, range in
			let existing = mutable.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
			let style = existing?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
			style.minimumLineHeight = height
			style.maximumLineHeight = height
			mutable.addAttribute(.paragraphStyle, value: style, range: range)
		}
	}
	
	static func adjustIndent(_ delta: Int, textView: UITextView, range: NSRange, onChange: () -> Void) {
		guard let paragraph = paragraphRange(for: textView, range: range) else { return }
		mutate(textView, range: paragraph, onChange: onChange) { mutable, range in
			let existing = mutable.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
			let style = existing?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
			if let kindRaw = mutable.attribute(.markdownListKind, at: range.location, effectiveRange: nil) as? String,
			   let kind = MarkdownListKind(rawValue: kindRaw) {
				let current = (mutable.attribute(.markdownListLevel, at: range.location, effectiveRange: nil) as? Int) ?? 0
				let level = min(6, max(0, current + delta))
				applyListAttributes(kind: kind, level: level, style: style, mutable: mutable, range: range)
			} else {
				style.firstLineHeadIndent = max(0, style.firstLineHeadIndent + CGFloat(delta) * 18)
				style.headIndent = max(0, style.headIndent + CGFloat(delta) * 18)
			}
			mutable.addAttribute(.paragraphStyle, value: style, range: range)
		}
	}
	
	static func applyStyle(key: String, textView: UITextView, range: NSRange, onChange: () -> Void) {
		let level: Int
		let font: UIFont
		switch key.lowercased() {
		case "title":
			level = 1
			font = UIFont.systemFont(ofSize: 28, weight: .bold)
		case "subtitle":
			level = 2
			font = UIFont.systemFont(ofSize: 22, weight: .bold)
		case "body":
			level = 0
			font = UIFont.systemFont(ofSize: 17, weight: .regular)
		case "caption":
			level = 0
			font = UIFont.systemFont(ofSize: 12, weight: .regular)
		default:
			return
		}
		guard let paragraph = paragraphRange(for: textView, range: range) else {
			if textView.attributedText.length == 0 {
				var attributes = textView.typingAttributes
				attributes[.font] = font
				textView.typingAttributes = attributes
			}
			return
		}
		mutate(textView, range: paragraph, onChange: onChange) { mutable, range in
			if level > 0 {
				mutable.addAttribute(.markdownHeading, value: level, range: range)
			} else {
				mutable.removeAttribute(.markdownHeading, range: range)
			}
			mutable.removeAttribute(.markdownInlineCode, range: range)
			mutable.addAttribute(.font, value: font, range: range)
		}
	}
	
	static func cycleHeading(textView: UITextView, onChange: () -> Void) {
		guard let paragraph = paragraphRange(for: textView, range: textView.selectedRange) else { return }
		let current = (textView.attributedText.attribute(.markdownHeading, at: paragraph.location, effectiveRange: nil) as? Int) ?? 0
		let next: Int
		switch current {
		case 1: next = 2
		case 2: next = 0
		default: next = 1
		}
		let key: String
		switch next {
		case 1: key = "title"
		case 2: key = "subtitle"
		default: key = "body"
		}
		applyStyle(key: key, textView: textView, range: textView.selectedRange, onChange: onChange)
	}
	
	@available(iOS 18.0, *)
	static func apply(_ change: UITextFormattingViewController.ChangeValue, to textView: UITextView, fallbackRange: NSRange, onChange: () -> Void) {
		let saved = textView.selectedRange.length > 0 ? textView.selectedRange : fallbackRange
		switch change {
		case .undefined:
			return
		case .bold(let on):
			setTrait(.traitBold, enabled: on, textView: textView, range: saved, onChange: onChange)
		case .italic(let on):
			setTrait(.traitItalic, enabled: on, textView: textView, range: saved, onChange: onChange)
		case .underline(let on):
			setUnderline(on, textView: textView, range: saved, onChange: onChange)
		case .strikethrough(let on):
			setStrikethrough(on, textView: textView, range: saved, onChange: onChange)
		case .font(let font):
			setFont(font, textView: textView, range: saved, onChange: onChange)
		case .fontSize(let size):
			setFontSize(CGFloat(size), textView: textView, range: saved, onChange: onChange)
		case .increaseFontSize:
			adjustFontSize(1, textView: textView, range: saved, onChange: onChange)
		case .decreaseFontSize:
			adjustFontSize(-1, textView: textView, range: saved, onChange: onChange)
		case .textColor(let color):
			setTextColor(color, textView: textView, range: saved, onChange: onChange)
		case .textList(let list):
			applyNativeList(list, textView: textView, range: saved, onChange: onChange)
		case .textAlignment(let alignment):
			applyAlignment(alignment.nsTextAlignment, textView: textView, range: saved, onChange: onChange)
		case .lineHeightPointSize(let value):
			setLineHeight(CGFloat(value), textView: textView, range: saved, onChange: onChange)
		case .increaseIndentation:
			adjustIndent(1, textView: textView, range: saved, onChange: onChange)
		case .decreaseIndentation:
			adjustIndent(-1, textView: textView, range: saved, onChange: onChange)
		case .highlight:
			break
		case .formattingStyle(let key):
			applyStyle(key: key, textView: textView, range: saved, onChange: onChange)
		@unknown default:
			break
		}
	}
	
	@available(iOS 18.0, *)
	private static func applyNativeList(_ list: UITextFormattingViewController.TextList?, textView: UITextView, range: NSRange, onChange: () -> Void) {
		guard let list else {
			applyList(kind: nil, textView: textView, range: range, onChange: onChange)
			return
		}
		if list == .decimal {
			applyList(kind: .decimal, textView: textView, range: range, onChange: onChange)
		} else if list == .disc || list == .hyphen {
			applyList(kind: .disc, textView: textView, range: range, onChange: onChange)
		} else {
			applyList(kind: .disc, textView: textView, range: range, onChange: onChange)
		}
	}
	
	@available(iOS 18.0, *)
	static func makeConfiguration() -> UITextFormattingViewController.Configuration {
		let styles: [UITextFormattingViewController.FormattingStyle] = [
			.init(styleKey: "title", title: "Title", attributes: [.font: UIFont.systemFont(ofSize: 28, weight: .bold)]),
			.init(styleKey: "subtitle", title: "Subtitle", attributes: [.font: UIFont.systemFont(ofSize: 22, weight: .bold)]),
			.init(styleKey: "body", title: "Body", attributes: [.font: UIFont.systemFont(ofSize: 17, weight: .regular)]),
			.init(styleKey: "caption", title: "Caption", attributes: [.font: UIFont.systemFont(ofSize: 12, weight: .regular)])
		]
		let groups: [UITextFormattingViewController.ComponentGroup] = [
			.init(components: [
				.init(componentKey: .formattingStyles, preferredSize: .regular)
			]),
			.init(components: [
				.init(componentKey: .fontAttributes, preferredSize: .regular),
				.init(componentKey: .textColor, preferredSize: .regular)
			]),
			.init(components: [
				.init(componentKey: .fontPicker, preferredSize: .regular),
				.init(componentKey: .fontSize, preferredSize: .regular)
			]),
			.init(components: [
				.init(componentKey: .listStyles, preferredSize: .regular),
				.init(componentKey: .textAlignment, preferredSize: .regular),
				.init(componentKey: .textIndentation, preferredSize: .regular),
				.init(componentKey: .lineHeight, preferredSize: .regular)
			])
		]
		let configuration = UITextFormattingViewController.Configuration(groups: groups)
		configuration.formattingStyles = styles
		return configuration
	}
}

@available(iOS 18.0, *)
@MainActor
final class MarkdownFormattingDelegate: NSObject, UITextFormattingViewController.Delegate {
	private weak var textView: UITextView?
	private let onChange: () -> Void
	var fallbackRange: NSRange = NSRange(location: 0, length: 0)
	
	init(textView: UITextView, onChange: @escaping () -> Void) {
		self.textView = textView
		self.onChange = onChange
	}
	
	func textFormattingViewController(_ viewController: UITextFormattingViewController, didChangeValue changeValue: UITextFormattingViewController.ChangeValue) {
		guard let textView else { return }
		MarkdownFormatting.apply(changeValue, to: textView, fallbackRange: fallbackRange, onChange: onChange)
	}
}

// MARK: - Rich text editor wrapper

struct MarkdownRichTextEditor: UIViewRepresentable {
	@Binding var attributedText: NSAttributedString
	
	func makeCoordinator() -> Coordinator {
		Coordinator(self)
	}
	
	func makeUIView(context: Context) -> UITextView {
		let textView = UITextView()
		textView.delegate = context.coordinator
		textView.isEditable = true
		textView.isSelectable = true
		textView.isScrollEnabled = true
		textView.alwaysBounceVertical = true
		textView.allowsEditingTextAttributes = true
		textView.backgroundColor = .clear
		textView.textColor = .label
		textView.font = MarkdownDocument.bodyFont
		textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 32, right: 12)
		textView.autocapitalizationType = .sentences
		textView.autocorrectionType = .yes
		textView.spellCheckingType = .yes
		textView.keyboardDismissMode = .interactive
		textView.attributedText = attributedText
		if attributedText.length == 0 {
			textView.typingAttributes = MarkdownDocument.defaultTypingAttributes
		}
		if #available(iOS 18.0, *) {
			textView.textFormattingConfiguration = MarkdownFormatting.makeConfiguration()
		}
		context.coordinator.configureAccessory(for: textView)
		return textView
	}
	
	func updateUIView(_ textView: UITextView, context: Context) {
		context.coordinator.parent = self
		if !textView.attributedText.isEqual(to: attributedText) {
			let selected = textView.selectedRange
			textView.attributedText = attributedText
			let location = min(selected.location, textView.attributedText.length)
			textView.selectedRange = NSRange(location: location, length: 0)
			if textView.attributedText.length == 0 {
				textView.typingAttributes = MarkdownDocument.defaultTypingAttributes
			}
		}
	}
	
	final class Coordinator: NSObject, UITextViewDelegate {
		var parent: MarkdownRichTextEditor
		private weak var textView: UITextView?
		private var formattingDelegate: AnyObject?
		
		init(_ parent: MarkdownRichTextEditor) {
			self.parent = parent
		}
		
		func textViewDidChange(_ textView: UITextView) {
			parent.attributedText = NSAttributedString(attributedString: textView.attributedText)
		}
		
		private func syncFromTextView() {
			guard let textView else { return }
			parent.attributedText = NSAttributedString(attributedString: textView.attributedText)
		}
		
		func configureAccessory(for textView: UITextView) {
			self.textView = textView
			if #available(iOS 18.0, *) {
				let formatAction = UIAction(title: "Format", image: UIImage(systemName: "textformat.alt")) { [weak self, weak textView] _ in
					guard let self, let textView else { return }
					self.presentFormatPanel(for: textView)
				}
				let formatItem = UIBarButtonItem(primaryAction: formatAction)
				formatItem.accessibilityLabel = "Format"
				let dismissAction = UIAction(title: "Dismiss Keyboard", image: UIImage(systemName: "keyboard.chevron.compact.down")) { [weak textView] _ in
					textView?.resignFirstResponder()
				}
				let dismissItem = UIBarButtonItem(primaryAction: dismissAction)
				dismissItem.accessibilityLabel = "Dismiss Keyboard"
				let spacer = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
				let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 44))
				toolbar.items = [spacer, formatItem, dismissItem]
				toolbar.sizeToFit()
				textView.inputAccessoryView = toolbar
			} else {
				textView.inputAccessoryView = makeLegacyAccessory()
			}
		}
		
		@available(iOS 18.0, *)
		private func presentFormatPanel(for textView: UITextView) {
			let configuration: UITextFormattingViewController.Configuration
			if let existing = textView.textFormattingConfiguration {
				configuration = existing
			} else {
				let created = MarkdownFormatting.makeConfiguration()
				textView.textFormattingConfiguration = created
				configuration = created
			}
			let delegate = MarkdownFormattingDelegate(textView: textView) { [weak self] in
				self?.syncFromTextView()
			}
			delegate.fallbackRange = textView.selectedRange
			formattingDelegate = delegate
			let panel = UITextFormattingViewController(configuration: configuration)
			panel.delegate = delegate
			let length = textView.attributedText.length
			if length > 0 {
				var targetRange = textView.selectedRange
				if targetRange.length == 0 {
					let location = min(targetRange.location, length - 1)
					targetRange = (textView.attributedText.string as NSString).paragraphRange(for: NSRange(location: location, length: 1))
				}
				if let clamped = MarkdownFormatting.clamp(targetRange, length: length), clamped.length > 0 {
					var descriptor = UITextFormattingViewController.FormattingDescriptor(string: textView.attributedText, range: clamped)
					let attributes = textView.attributedText.attributes(at: clamped.location, effectiveRange: nil)
					let font = attributes[.font] as? UIFont
					let headingLevel = (attributes[.markdownHeading] as? Int) ?? ((font?.fontDescriptor.symbolicTraits.contains(.traitBold) ?? false) ? (font!.pointSize >= 26 ? 1 : font!.pointSize >= 21 ? 2 : 0) : 0)
					descriptor.formattingStyleKey = headingLevel == 1 ? "title" : headingLevel == 2 ? "subtitle" : "body"
					panel.formattingDescriptor = descriptor
				}
			}
			topViewController(from: textView)?.present(panel, animated: true)
		}
		
		private func topViewController(from view: UIView) -> UIViewController? {
			var controller = view.window?.rootViewController
			while let presented = controller?.presentedViewController {
				controller = presented
			}
			return controller
		}
		
		private func makeLegacyAccessory() -> UIView {
			let container = UIInputView(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 46), inputViewStyle: .keyboard)
			let scrollView = UIScrollView()
			scrollView.translatesAutoresizingMaskIntoConstraints = false
			scrollView.showsHorizontalScrollIndicator = false
			let stackView = UIStackView()
			stackView.axis = .horizontal
			stackView.spacing = 2
			stackView.alignment = .center
			stackView.translatesAutoresizingMaskIntoConstraints = false
			let buttons: [(symbol: String, label: String, action: Selector)] = [
				("bold", "Bold", #selector(legacyBold)),
				("italic", "Italic", #selector(legacyItalic)),
				("underline", "Underline", #selector(legacyUnderline)),
				("strikethrough", "Strikethrough", #selector(legacyStrikethrough)),
				("textformat.size", "Heading", #selector(legacyHeading)),
				("list.bullet", "Bullet List", #selector(legacyBullet)),
				("list.number", "Numbered List", #selector(legacyNumbered)),
				("text.alignleft", "Alignment", #selector(legacyAlignment)),
				("decrease.indent", "Decrease Indent", #selector(legacyOutdent)),
				("increase.indent", "Increase Indent", #selector(legacyIndent)),
				("keyboard.chevron.compact.down", "Dismiss Keyboard", #selector(legacyDismiss))
			]
			for item in buttons {
				let button = UIButton(type: .system)
				button.setImage(UIImage(systemName: item.symbol), for: .normal)
				button.accessibilityLabel = item.label
				button.tintColor = .label
				button.widthAnchor.constraint(equalToConstant: 40).isActive = true
				button.heightAnchor.constraint(equalToConstant: 40).isActive = true
				button.addTarget(self, action: item.action, for: .touchUpInside)
				stackView.addArrangedSubview(button)
			}
			scrollView.addSubview(stackView)
			container.addSubview(scrollView)
			NSLayoutConstraint.activate([
				scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
				scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
				scrollView.topAnchor.constraint(equalTo: container.topAnchor),
				scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
				stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
				stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
				stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
				stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
				stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
			])
			return container
		}
		
		private func legacyRange() -> NSRange {
			textView?.selectedRange ?? NSRange(location: 0, length: 0)
		}
		
		@objc private func legacyBold() {
			guard let textView else { return }
			MarkdownFormatting.toggleTrait(.traitBold, textView: textView) { [weak self] in self?.syncFromTextView() }
		}
		
		@objc private func legacyItalic() {
			guard let textView else { return }
			MarkdownFormatting.toggleTrait(.traitItalic, textView: textView) { [weak self] in self?.syncFromTextView() }
		}
		
		@objc private func legacyUnderline() {
			guard let textView else { return }
			MarkdownFormatting.toggleUnderline(textView: textView) { [weak self] in self?.syncFromTextView() }
		}
		
		@objc private func legacyStrikethrough() {
			guard let textView else { return }
			MarkdownFormatting.toggleStrikethrough(textView: textView) { [weak self] in self?.syncFromTextView() }
		}
		
		@objc private func legacyHeading() {
			guard let textView else { return }
			MarkdownFormatting.cycleHeading(textView: textView) { [weak self] in self?.syncFromTextView() }
		}
		
		@objc private func legacyBullet() {
			guard let textView else { return }
			MarkdownFormatting.toggleList(.disc, textView: textView) { [weak self] in self?.syncFromTextView() }
		}
		
		@objc private func legacyNumbered() {
			guard let textView else { return }
			MarkdownFormatting.toggleList(.decimal, textView: textView) { [weak self] in self?.syncFromTextView() }
		}
		
		@objc private func legacyAlignment() {
			guard let textView else { return }
			MarkdownFormatting.cycleAlignment(textView: textView) { [weak self] in self?.syncFromTextView() }
		}
		
		@objc private func legacyOutdent() {
			guard let textView else { return }
			MarkdownFormatting.adjustIndent(-1, textView: textView, range: legacyRange()) { [weak self] in self?.syncFromTextView() }
		}
		
		@objc private func legacyIndent() {
			guard let textView else { return }
			MarkdownFormatting.adjustIndent(1, textView: textView, range: legacyRange()) { [weak self] in self?.syncFromTextView() }
		}
		
		@objc private func legacyDismiss() {
			textView?.resignFirstResponder()
		}
	}
}

// MARK: - Markdown editor screen

struct MarkdownEditorView: View {
	enum EditorMode: String, CaseIterable, Identifiable {
		case edit = "Edit"
		case preview = "Preview"
		var id: String { rawValue }
	}
	
	let fileURL: URL
	@Environment(\.dismiss) private var dismiss
	@State private var attributedText = NSAttributedString()
	@State private var originalMarkdown = ""
	@State private var mode: EditorMode
	@State private var isLoaded = false
	@State private var errorMessage: String?
	
	init(fileURL: URL, initialMode: EditorMode = .edit) {
		self.fileURL = fileURL
		_mode = State(initialValue: initialMode)
	}
	
	private var currentMarkdown: String {
		MarkdownDocument.markdown(fromAttributedString: attributedText)
	}
	
	private var hasChanges: Bool {
		isLoaded && currentMarkdown != originalMarkdown
	}
	
	var body: some View {
		NavigationStack {
			Group {
				switch mode {
				case .edit:
					MarkdownRichTextEditor(attributedText: $attributedText)
				case .preview:
					MarkdownPreviewView(markdown: currentMarkdown, baseURL: fileURL.deletingLastPathComponent())
				}
			}
			.navigationTitle(fileURL.lastPathComponent)
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Close") { dismiss() }
				}
				ToolbarItem(placement: .principal) {
					Picker("Mode", selection: $mode) {
						ForEach(EditorMode.allCases) { option in
							Text(option.rawValue).tag(option)
						}
					}
					.pickerStyle(.segmented)
					.frame(width: 170)
				}
				ToolbarItem(placement: .confirmationAction) {
					Button("Save", action: save)
						.disabled(!hasChanges)
				}
			}
			.alert("Could Not Save File", isPresented: Binding(
				get: { errorMessage != nil },
				set: { if !$0 { errorMessage = nil } }
			)) {
				Button("OK", role: .cancel) { errorMessage = nil }
			} message: {
				Text(errorMessage ?? "")
			}
		}
		.task { load() }
		.onChange(of: mode) { newValue in
			if newValue == .preview {
				UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
			}
		}
	}
	
	private func load() {
		do {
			let contents = try String(contentsOf: fileURL, encoding: .utf8)
			originalMarkdown = contents
			attributedText = MarkdownDocument.attributedString(fromMarkdown: contents)
			isLoaded = true
		} catch {
			errorMessage = error.localizedDescription
			attributedText = NSAttributedString()
			isLoaded = true
		}
	}
	
	private func save() {
		let markdown = currentMarkdown
		do {
			try Data(markdown.utf8).write(to: fileURL, options: .atomic)
			originalMarkdown = markdown
		} catch {
			errorMessage = error.localizedDescription
		}
	}
}
