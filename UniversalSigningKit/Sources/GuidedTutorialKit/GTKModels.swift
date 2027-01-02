import Foundation

public enum GTKTutorialPlatform: String, Codable, Sendable, CaseIterable {
    case watchOS
    case tvOS
    case visionOS
    case iOS
    case universal

    public var displayName: String {
        switch self {
        case .watchOS: return "Apple Watch"
        case .tvOS: return "Apple TV"
        case .visionOS: return "Apple Vision Pro"
        case .iOS: return "iPhone / iPad"
        case .universal: return "All Platforms"
        }
    }
}

public enum GTKDemonstrationStatus: String, Codable, Sendable {
    case recordedFromSimulator
    case demonstrationWithMockData
    case notRecorded

    public var displayName: String {
        switch self {
        case .recordedFromSimulator: return "Simulator recording"
        case .demonstrationWithMockData: return "Demonstration with mock data"
        case .notRecorded: return "Video not recorded yet — written steps shown"
        }
    }
}

public struct GTKTutorial: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let title: String
    public let description: String
    public let platform: GTKTutorialPlatform
    public let videoResourceName: String
    public let posterResourceName: String?
    public let tutorialVersion: Int
    public let connectionMethod: String
    public let demonstrationStatus: GTKDemonstrationStatus
    public let transcript: String
    public let setupFlow: String
    public let writtenInstructions: [String]

    public init(
        id: String,
        title: String,
        description: String,
        platform: GTKTutorialPlatform,
        videoResourceName: String,
        posterResourceName: String? = nil,
        tutorialVersion: Int = 1,
        connectionMethod: String,
        demonstrationStatus: GTKDemonstrationStatus,
        transcript: String,
        setupFlow: String,
        writtenInstructions: [String] = []
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.platform = platform
        self.videoResourceName = videoResourceName
        self.posterResourceName = posterResourceName
        self.tutorialVersion = tutorialVersion
        self.connectionMethod = connectionMethod
        self.demonstrationStatus = demonstrationStatus
        self.transcript = transcript
        self.setupFlow = setupFlow
        self.writtenInstructions = writtenInstructions
    }
}

public struct GTKTutorialManifest: Codable, Sendable {
    public let schemaVersion: Int
    public let tutorials: [GTKTutorial]

    public init(schemaVersion: Int = 1, tutorials: [GTKTutorial]) {
        self.schemaVersion = schemaVersion
        self.tutorials = tutorials
    }
}

public enum GTKTutorialPlaybackState: Equatable, Sendable {
    case idle
    case loading
    case ready
    case playing
    case paused
    case finished
    case failed(String)
    case unavailable(String)
}

public enum GTKError: Error, LocalizedError, Sendable {
    case manifestMissing
    case tutorialNotFound(String)
    case resourceUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .manifestMissing: return "The tutorial manifest could not be loaded."
        case .tutorialNotFound(let id): return "Tutorial \(id) was not found."
        case .resourceUnavailable(let name): return "Tutorial resource \(name) is not available."
        }
    }
}
