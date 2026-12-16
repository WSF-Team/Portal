import Foundation.NSFileManager

extension FileManager {
	var archives: URL {
		URL.documentsDirectory.appendingPathComponent("Archives")
	}
	
	var signed: URL {
		URL.documentsDirectory.appendingPathComponent("Signed")
	}
	
	func signed(_ uuid: String) -> URL {
		signed.appendingPathComponent(uuid)
	}
	
	var unsigned: URL {
		URL.documentsDirectory.appendingPathComponent("Unsigned")
	}
	
	func unsigned(_ uuid: String) -> URL {
		unsigned.appendingPathComponent(uuid)
	}
	
	var certificates: URL {
		URL.documentsDirectory.appendingPathComponent("Certificates")
	}
	func certificates(_ uuid: String) -> URL {
		certificates.appendingPathComponent(uuid)
	}

	func directorySize(at url: URL) -> Int64 {
		guard let enumerator = enumerator(
			at: url,
			includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
			options: []
		) else {
			return 0
		}

		return enumerator.reduce(into: Int64(0)) { size, item in
			guard let url = item as? URL,
				  let allocated = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize
			else {
				return
			}
			size += Int64(allocated)
		}
	}
}
