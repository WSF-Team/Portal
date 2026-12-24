import Foundation
import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import UIKit
import NimbleExtensions
import NimbleViews
import Zip
import SWCompression

private struct ManagedFile: Identifiable, Hashable {
	let url: URL
	let isDirectory: Bool
	let byteCount: Int64
	let creationDate: Date?
	var id: String { url.path }
	var name: String { url.lastPathComponent }
	var fileExtension: String { url.pathExtension.lowercased() }
}

private enum FilesSheet: Identifiable {
	case rename(ManagedFile)
	case move([ManagedFile])
	
	var id: String {
		switch self {
		case .rename(let item): "rename-\(item.id)"
		case .move(let items): "move-\(items.map(\.id).joined(separator: ","))"
		}
	}
}

struct FileBrowserView: View {
	let directory: URL
	@State private var items = [ManagedFile]()
	@State private var searchText = ""
	@State private var isImporting = false
	@State private var isCreatingFolder = false
	@State private var folderName = ""
	@State private var isCreatingTextFile = false
	@State private var textFileName = "Untitled.txt"
	@State private var activeSheet: FilesSheet?
	@State private var renameText = ""
	@State private var deleteTargets: [ManagedFile] = []
	@State private var previewURL: URL?
	@State private var editor: ManagedFileEditor?
	@State private var certificateFile: ManagedFile?
	@State private var provisionFileURL: URL?
	@State private var certificatePassword = ""
	@State private var isCertificatePasswordPromptPresented = false
	@State private var isWorking = false
	@State private var errorMessage: String?
	
	private var documentsRoot: URL { URL.documentsDirectory.resolvingSymlinksInPath().standardizedFileURL }
	
	private var visibleItems: [ManagedFile] {
		items
			.filter { searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText) }
			.sorted { left, right in
				if left.isDirectory != right.isDirectory { return left.isDirectory }
				return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
			}
	}
	
	var body: some View {
		List {
			if visibleItems.isEmpty {
				if #available(iOS 17.0, *) {
					ContentUnavailableView("No Files", systemImage: "folder", description: Text("Import files or create a folder to get started."))
				} else {
					Text("This folder is empty.").foregroundStyle(.secondary)
				}
			} else {
				ForEach(visibleItems) { item in
					Group {
						if item.isDirectory {
							NavigationLink(destination: FileBrowserView(directory: item.url).navigationTitle(item.name)) {
								_fileRow(item)
							}
						} else {
							Button { previewURL = item.url } label: { _fileRow(item) }
								.buttonStyle(.plain)
						}
					}
					.swipeActions(edge: .trailing, allowsFullSwipe: false) {
						if !_isProtectedRoot(item.url) {
							Button(role: .destructive) {
								deleteTargets = [item]
							} label: {
								Label(.localized("Delete"), systemImage: "trash")
							}
						}
						Button {
							UIActivityViewController.show(activityItems: [item.url])
						} label: {
							Label(.localized("Share"), systemImage: "square.and.arrow.up")
						}
						.tint(Color.accentColor)
					}
					.swipeActions(edge: .leading, allowsFullSwipe: false) {
						if !_isProtectedRoot(item.url) {
							Button {
								renameText = item.name
								activeSheet = .rename(item)
							} label: {
								Label(.localized("Rename"), systemImage: "pencil")
							}
							.tint(.orange)
						}
					}
				}
			}
		}
		.listStyle(.insetGrouped)
		.guidanceTip(.filePreview)
		.searchable(text: $searchText, prompt: "Search Files")
		.refreshable { _reload() }
		.toolbar {
			ToolbarItemGroup(placement: .topBarTrailing) {
				Menu {
					Button { isImporting = true } label: { Label("Import Files", systemImage: "square.and.arrow.down") }
					Button { isCreatingFolder = true } label: { Label("New Folder", systemImage: "folder.badge.plus") }
					Button { isCreatingTextFile = true } label: { Label("New Text File", systemImage: "doc.badge.plus") }
								} label: {
					Image(systemName: "plus")
				}
				.accessibilityLabel("Add File")
				.guidanceTip(.files)
			}
		}
		.overlay {
			if isWorking { ProgressView().padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) }
		}
		.onAppear(perform: _reload)
		.sheet(isPresented: $isImporting) {
			FileImporterRepresentableView(
				allowedContentTypes: [.item],
				allowsMultipleSelection: true,
				onDocumentsPicked: { urls in
					_importFiles(.success(urls))
				}
			)
			.ignoresSafeArea()
		}
		.alert("New Folder", isPresented: $isCreatingFolder) {
			TextField("Folder name", text: $folderName)
			Button("Create", action: _createFolder)
			Button("Cancel", role: .cancel) { folderName = "" }
		} message: {
			Text("Create a folder in this location.")
		}
		.alert("New Text File", isPresented: $isCreatingTextFile) {
			TextField("File name", text: $textFileName)
			Button("Create", action: _createTextFile)
			Button("Cancel", role: .cancel) { textFileName = "Untitled.txt" }
		} message: {
			Text("Create an empty text file in this folder.")
		}
		.sheet(item: $activeSheet) { sheet in
			switch sheet {
			case .rename(let item):
				NavigationStack {
					Form { TextField("Name", text: $renameText) }
						.navigationTitle("Rename")
						.toolbar {
							ToolbarItem(placement: .cancellationAction) { Button("Cancel") { activeSheet = nil } }
							ToolbarItem(placement: .confirmationAction) {
								Button("Save") { _rename(item) }
									.disabled(!_isValidChildName(renameText.trimmingCharacters(in: .whitespacesAndNewlines)))
							}
						}
				}
				.presentationDetents([.medium])
			case .move(let movingItems):
				NavigationStack {
					List(_destinationFolders(for: movingItems), id: \.path) { folder in
						Button { _move(movingItems, to: folder) } label: {
							Label(_folderLabel(folder), systemImage: "folder")
						}
					}
					.navigationTitle("Move to…")
					.navigationBarTitleDisplayMode(.inline)
					.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { activeSheet = nil } } }
				}
				.presentationDetents([.medium, .large])
			}
		}
		.confirmationDialog("Delete \(deleteTargets.count == 1 ? deleteTargets.first?.name ?? "item" : "\(deleteTargets.count) items")?", isPresented: Binding(
			get: { !deleteTargets.isEmpty },
			set: { if !$0 { deleteTargets = [] } }
		), titleVisibility: .visible) {
			Button("Delete", role: .destructive) { _deleteFiles(deleteTargets) }
			Button("Cancel", role: .cancel) { deleteTargets = [] }
		}
		.alert("File Management", isPresented: Binding(
			get: { errorMessage != nil },
			set: { if !$0 { errorMessage = nil } }
		)) {
			Button("OK", role: .cancel) { errorMessage = nil }
		} message: {
			Text(errorMessage ?? "")
		}
		.sheet(isPresented: $isCertificatePasswordPromptPresented) {
			NavigationStack {
				Form {
					SecureField("Certificate Password", text: $certificatePassword)
					Text("Leave the password blank if the certificate does not require one.")
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
				.navigationTitle("Import Certificate")
				.toolbar {
					ToolbarItem(placement: .cancellationAction) {
						Button("Cancel") { _cancelCertificateImport() }
					}
					ToolbarItem(placement: .confirmationAction) {
						Button("Import", action: _importCertificate)
					}
				}
			}
			.presentationDetents([.medium])
		}
		.quickLookPreview($previewURL)
		.fullScreenCover(item: $editor) { target in
			switch target.kind {
			case .text: ManagedTextEditor(fileURL: target.url, isPropertyList: false)
			case .markdown: MarkdownEditorView(fileURL: target.url)
			case .markdownPreview: MarkdownEditorView(fileURL: target.url, initialMode: .preview)
			case .propertyList: ManagedTextEditor(fileURL: target.url, isPropertyList: true)
			case .hexadecimal: ManagedHexViewer(fileURL: target.url)
			}
		}
	}
	
	private func _fileRow(_ item: ManagedFile) -> some View {
		HStack(spacing: 12) {
			Image(systemName: _symbol(for: item))
				.font(.title3)
				.foregroundStyle(item.isDirectory || item.fileExtension == "p12" ? Color.accentColor : Color.secondary)
				.frame(width: 28)
			VStack(alignment: .leading, spacing: 3) {
				Text(item.name).lineLimit(1).truncationMode(.middle)
				Text(item.isDirectory ? String.localized("Folder") : ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file))
					.font(.caption)
					.foregroundStyle(.secondary)
			}
			Spacer(minLength: 0)
			if item.isDirectory {
				Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
			}
		}
		.contentShape(Rectangle())
	}
	
	@ViewBuilder
	private func _fileActions(_ item: ManagedFile) -> some View {
		if !item.isDirectory {
			if _isMarkdownFile(item) {
				Button { editor = ManagedFileEditor(kind: .markdownPreview, url: item.url) } label: { Label("Preview", systemImage: "eye") }
				Button { editor = ManagedFileEditor(kind: .markdown, url: item.url) } label: { Label("Markdown", systemImage: "textformat") }
			} else {
				Button { previewURL = item.url } label: { Label("Preview", systemImage: "eye") }
				if _isTextFile(item) {
					Button { editor = ManagedFileEditor(kind: .text, url: item.url) } label: { Label("Text Editor", systemImage: "doc.plaintext") }
				}
			}
			if item.fileExtension == "plist" {
				Button { editor = ManagedFileEditor(kind: .propertyList, url: item.url) } label: { Label("Plist Editor", systemImage: "list.bullet.rectangle") }
			}
			Button { editor = ManagedFileEditor(kind: .hexadecimal, url: item.url) } label: { Label("Hex Editor", systemImage: "number") }
			if item.fileExtension == "p12" {
				Button { _prepareCertificateImport(item) } label: { Label("Import Certificate", systemImage: "key") }
			}
			if item.fileExtension == "ipa" || item.fileExtension == "tipa" {
				Button { _importPackage(item) } label: { Label("Import to Library", systemImage: "square.grid.2x2.fill") }
			}
			if ["zip", "ipa", "tipa", "deb"].contains(item.fileExtension) {
				Button { _extractArchive(item) } label: { Label("Extract", systemImage: "doc.zipper") }
			}
		}
		if item.isDirectory && item.fileExtension == "app" {
			Button { _packageApp(item) } label: { Label("Package as IPA", systemImage: "archivebox") }
		}
		Button { UIActivityViewController.show(activityItems: [item.url]) } label: { Label("Share", systemImage: "square.and.arrow.up") }
		if !_isProtectedRoot(item.url) {
			Button { renameText = item.name; activeSheet = .rename(item) } label: { Label("Rename", systemImage: "pencil") }
			Button { activeSheet = .move([item]) } label: { Label("Move to…", systemImage: "folder") }
			Button(role: .destructive) { deleteTargets = [item] } label: { Label("Delete", systemImage: "trash") }
		}
	}
	
	private func _reload() {
		guard _isInsideDocuments(directory) else { errorMessage = "This folder is outside Portal's documents."; return }
		do {
			items = try FileManager.default.contentsOfDirectory(
				at: directory,
				includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey, .creationDateKey],
				options: [.skipsHiddenFiles]
			)
			.compactMap { url in
				let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey, .creationDateKey])
				guard values?.isSymbolicLink != true, _isInsideDocuments(url) else { return nil }
				let isDirectory = values?.isDirectory ?? url.hasDirectoryPath
				let size = isDirectory ? FileManager.default.directorySize(at: url) : Int64(values?.fileSize ?? 0)
				return ManagedFile(url: url, isDirectory: isDirectory, byteCount: size, creationDate: values?.creationDate)
			}
		} catch {
			errorMessage = error.localizedDescription
		}
	}
	
	private func _importFiles(_ result: Result<[URL], Error>) {
		do {
			for source in try result.get() {
				let hasAccess = source.startAccessingSecurityScopedResource()
				defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }
				let destination = _uniqueDestination(for: directory.appendingPathComponent(source.lastPathComponent))
				guard _isInsideDocuments(destination) else { throw CocoaError(.fileWriteInvalidFileName) }
				try FileManager.default.copyItem(at: source, to: destination)
			}
			_reload()
		} catch {
			errorMessage = error.localizedDescription
		}
	}
	
	private func _createFolder() {
		let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
		guard _isValidChildName(name) else { errorMessage = "Enter a valid folder name."; return }
		do {
			try FileManager.default.createDirectory(at: directory.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: false)
			folderName = ""
			_reload()
		} catch { errorMessage = error.localizedDescription }
	}
	
	private func _createTextFile() {
		let name = textFileName.trimmingCharacters(in: .whitespacesAndNewlines)
		guard _isValidChildName(name) else { errorMessage = "Enter a valid file name."; return }
		do {
			let destination = _uniqueDestination(for: directory.appendingPathComponent(name))
			try Data().write(to: destination, options: .atomic)
			textFileName = "Untitled.txt"
			_reload()
		} catch { errorMessage = error.localizedDescription }
	}
	
	private func _rename(_ item: ManagedFile) {
		let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
		guard _isValidChildName(name) else { errorMessage = "Enter a valid name."; return }
		let destination = item.url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: item.isDirectory)
		guard _isInsideDocuments(destination) else { errorMessage = "This location is outside Portal's documents."; return }
		guard !FileManager.default.fileExists(atPath: destination.path) || destination.standardizedFileURL == item.url.standardizedFileURL else {
			errorMessage = "An item with that name already exists."
			return
		}
		do {
			if destination.standardizedFileURL != item.url.standardizedFileURL { try FileManager.default.moveItem(at: item.url, to: destination) }
			activeSheet = nil
			_reload()
		} catch { errorMessage = error.localizedDescription }
	}
	
	private func _deleteFiles(_ files: [ManagedFile]) {
		guard !files.isEmpty else { return }
		do {
			for file in files { try FileManager.default.removeItem(at: file.url) }
			deleteTargets = []
			_reload()
		} catch { errorMessage = error.localizedDescription }
	}
	
	private func _destinationFolders(for movingItems: [ManagedFile]) -> [URL] {
		var folders = [documentsRoot]
		if let enumerator = FileManager.default.enumerator(at: documentsRoot, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
			for case let url as URL in enumerator {
				guard
					let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
					values.isDirectory == true,
					values.isSymbolicLink != true,
					_isInsideDocuments(url)
				else { continue }
				let path = url.standardizedFileURL.path
				let isInsideMovingDirectory = movingItems.contains { item in
					item.isDirectory && (path == item.url.path || path.hasPrefix(item.url.path + "/"))
				}
				if !isInsideMovingDirectory { folders.append(url) }
			}
		}
		return folders.sorted { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
	}
	
	private func _move(_ files: [ManagedFile], to folder: URL) {
		guard _isInsideDocuments(folder) else { errorMessage = "This location is outside Portal's documents."; return }
		do {
			for item in files {
				let destination = folder.appendingPathComponent(item.name, isDirectory: item.isDirectory)
				guard _isInsideDocuments(destination) else { throw CocoaError(.fileWriteInvalidFileName) }
				guard !FileManager.default.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
			}
			for item in files {
				let destination = folder.appendingPathComponent(item.name, isDirectory: item.isDirectory)
				try FileManager.default.moveItem(at: item.url, to: destination)
			}
			activeSheet = nil
			_reload()
		} catch { errorMessage = error.localizedDescription }
	}
	
	private func _prepareCertificateImport(_ file: ManagedFile) {
		do {
			let siblings = try FileManager.default.contentsOfDirectory(at: file.url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
				.filter { $0.pathExtension.lowercased() == "mobileprovision" }
			guard siblings.count == 1, let provision = siblings.first else {
				throw NSError(domain: "PortalFiles", code: 1, userInfo: [NSLocalizedDescriptionKey: siblings.isEmpty ? "No .mobileprovision file was found beside this certificate." : "More than one .mobileprovision file was found. Import this certificate from Settings > Certificates instead."])
			}
			certificateFile = file
			provisionFileURL = provision
			certificatePassword = ""
			isCertificatePasswordPromptPresented = true
		} catch { errorMessage = error.localizedDescription }
	}
	
	private func _importCertificate() {
		guard let certificateFile, let provisionFileURL else { return }
		guard FR.checkPasswordForCertificate(for: certificateFile.url, with: certificatePassword, using: provisionFileURL) else {
			errorMessage = "The certificate password is incorrect."
			isCertificatePasswordPromptPresented = false
			return
		}
		FR.handleCertificateFiles(p12URL: certificateFile.url, provisionURL: provisionFileURL, p12Password: certificatePassword, certificateName: certificateFile.name.replacingOccurrences(of: ".p12", with: "")) { error in
			if let error { self.errorMessage = error.localizedDescription }
			self._cancelCertificateImport()
		}
	}
	
	private func _cancelCertificateImport() {
		isCertificatePasswordPromptPresented = false
		certificateFile = nil
		provisionFileURL = nil
		certificatePassword = ""
	}
	
	private func _importPackage(_ item: ManagedFile) {
		let id = "PortalDownload_\(UUID().uuidString)"
		let download = DownloadManager.shared.startArchive(from: item.url, id: id)
		do {
			try DownloadManager.shared.handlePachageFile(url: item.url, dl: download)
		} catch { errorMessage = error.localizedDescription }
	}
	
	private func _extractArchive(_ item: ManagedFile) {
		let name = item.url.deletingPathExtension().lastPathComponent
		let destination = directory.appendingPathComponent(name, isDirectory: true)
		guard !FileManager.default.fileExists(atPath: destination.path) else {
			errorMessage = "A folder named \(name) already exists. Rename the file to continue."
			return
		}
		isWorking = true
		Task {
			defer { isWorking = false }
			do {
				try await Task.detached(priority: .userInitiated) {
					try ManagedFileOperations.extractArchive(item.url, to: destination)
				}.value
				_reload()
			} catch { errorMessage = error.localizedDescription }
		}
	}
	
	private func _packageApp(_ item: ManagedFile) {
		isWorking = true
		Task {
			defer { isWorking = false }
			do {
				try await Task.detached(priority: .userInitiated) {
					try await ManagedFileOperations.packageApp(item.url, into: directory)
				}.value
				_reload()
			} catch { errorMessage = error.localizedDescription }
		}
	}
	
	private func _isProtectedRoot(_ url: URL) -> Bool {
		url.deletingLastPathComponent().standardizedFileURL == documentsRoot
			&& ["Archives", "Signed", "Unsigned", "Certificates"].contains(url.lastPathComponent)
	}
	
	private func _isInsideDocuments(_ url: URL) -> Bool {
		let path = url.resolvingSymlinksInPath().standardizedFileURL.path
		return path == documentsRoot.path || path.hasPrefix(documentsRoot.path + "/")
	}
	
	private func _isValidChildName(_ name: String) -> Bool {
		!name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
	}
	
	private func _uniqueDestination(for url: URL) -> URL {
		guard FileManager.default.fileExists(atPath: url.path) else { return url }
		let directory = url.deletingLastPathComponent()
		let baseName = url.deletingPathExtension().lastPathComponent
		let ext = url.pathExtension
		for index in 1..<1_000 {
			let name = ext.isEmpty ? "\(baseName) (\(index))" : "\(baseName) (\(index)).\(ext)"
			let candidate = directory.appendingPathComponent(name, isDirectory: url.hasDirectoryPath)
			if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
		}
		return url
	}
	
	private func _folderLabel(_ folder: URL) -> String {
		folder.standardizedFileURL == documentsRoot
			? "Documents"
			: String(folder.path.dropFirst(documentsRoot.path.count + 1))
	}
	
	private func _isMarkdownFile(_ item: ManagedFile) -> Bool {
		["md", "markdown", "mdown", "mkd"].contains(item.fileExtension)
	}
	
	private func _isTextFile(_ item: ManagedFile) -> Bool {
		["txt", "json", "xml", "html", "css", "js", "ts", "swift", "c", "cpp", "h", "m", "mm", "py", "rb", "sh", "yml", "yaml"].contains(item.fileExtension)
	}
	
	private func _symbol(for item: ManagedFile) -> String {
		if item.isDirectory { return item.fileExtension == "app" ? "app.badge" : "folder.fill" }
		return switch item.fileExtension {
		case "zip", "ipa", "tipa", "deb": "doc.zipper"
		case "p12", "mobileprovision": "checkmark.seal"
		case "pdf": "doc.richtext"
		case "png", "jpg", "jpeg", "gif", "bmp", "heic", "tiff": "photo"
		case "md", "markdown", "mdown", "mkd": "textformat"
		case "txt", "json", "xml", "html", "css", "js", "swift", "plist": "doc.text"
		default: "doc"
		}
	}
}

private enum ManagedFileOperations {
	static func extractArchive(_ fileURL: URL, to destinationURL: URL) throws {
		try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: false)
		do {
			if fileURL.pathExtension.lowercased() == "deb" {
				try _extractDebArchive(fileURL, to: destinationURL)
			} else {
				if ["ipa", "tipa"].contains(fileURL.pathExtension.lowercased()) {
					Zip.addCustomFileExtension(fileURL.pathExtension.lowercased())
				}
				try Zip.unzipFile(fileURL, destination: destinationURL, overwrite: false, password: nil)
			}
		} catch {
			try? FileManager.default.removeItem(at: destinationURL)
			throw error
		}
	}
	
	static func packageApp(_ appURL: URL, into destinationDirectory: URL) async throws {
		let fileManager = FileManager.default
		let workDirectory = fileManager.temporaryDirectory.appendingPathComponent("PortalPackage-\(UUID().uuidString)", isDirectory: true)
		defer { try? fileManager.removeItem(at: workDirectory) }
		let payloadDirectory = workDirectory.appendingPathComponent("Payload", isDirectory: true)
		try fileManager.createDirectory(at: payloadDirectory, withIntermediateDirectories: true)
		try fileManager.copyItem(at: appURL, to: payloadDirectory.appendingPathComponent(appURL.lastPathComponent, isDirectory: true))
		let zipURL = workDirectory.appendingPathComponent("\(appURL.deletingPathExtension().lastPathComponent).zip")
		let ipaURL = destinationDirectory.appendingPathComponent("\(appURL.deletingPathExtension().lastPathComponent).ipa")
		try await Zip.zipFiles(paths: [payloadDirectory], zipFilePath: zipURL, password: nil, compression: .BestCompression, progress: { _ in })
		if fileManager.fileExists(atPath: ipaURL.path) { try fileManager.removeItem(at: ipaURL) }
		try fileManager.moveItem(at: zipURL, to: ipaURL)
	}
	
	private static func _extractDebArchive(_ archiveURL: URL, to destinationURL: URL) throws {
		let data = try Data(contentsOf: archiveURL)
		let signature = Data("!<arch>\n".utf8)
		guard data.starts(with: signature) else { throw CocoaError(.fileReadCorruptFile) }
		var offset = signature.count
		var didExtractData = false
		while offset + 60 <= data.count {
			let header = data.subdata(in: offset..<(offset + 60))
			let name = String(decoding: header[0..<16], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
			let sizeText = String(decoding: header[48..<58], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
			guard let size = Int(sizeText), size >= 0 else { throw CocoaError(.fileReadCorruptFile) }
			let payloadStart = offset + 60
			let payloadEnd = payloadStart + size
			guard payloadEnd <= data.count else { throw CocoaError(.fileReadCorruptFile) }
			let payload = data.subdata(in: payloadStart..<payloadEnd)
			if name.hasPrefix("data.tar") {
				let tarData = try _decompressTar(payload, memberName: name)
				try _writeTar(tarData, to: destinationURL)
				didExtractData = true
			}
			offset = payloadEnd + (size % 2)
		}
		guard didExtractData else { throw CocoaError(.fileReadCorruptFile) }
	}
	
	private static func _decompressTar(_ data: Data, memberName: String) throws -> Data {
		if memberName.hasSuffix(".xz") { return try SWCompression.XZArchive.unarchive(archive: data) }
		if memberName.hasSuffix(".gz") { return try SWCompression.GzipArchive.unarchive(archive: data) }
		if memberName.hasSuffix(".bz2") { return try SWCompression.BZip2.decompress(data: data) }
		if memberName.hasSuffix(".lzma") { return try SWCompression.LZMA.decompress(data: data) }
		return data
	}
	
	private static func _writeTar(_ data: Data, to destinationURL: URL) throws {
		let entries = try SWCompression.TarContainer.open(container: data)
		for entry in entries {
			let components = entry.info.name.split(separator: "/").filter { !$0.isEmpty && $0 != "." }
			guard !components.isEmpty, !components.contains("..") else { continue }
			let outputURL = components.reduce(destinationURL) { $0.appendingPathComponent(String($1)) }.standardizedFileURL
			guard outputURL.path.hasPrefix(destinationURL.standardizedFileURL.path + "/") else { continue }
			if entry.info.type == .directory {
				try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
			} else if entry.info.type == .regular {
				try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
				try entry.data?.write(to: outputURL)
			}
		}
	}
}
