import Foundation

// MARK: - Progress reporter

public final class WSKProgressReporter: @unchecked Sendable {
    public typealias Handler = @Sendable (Double, String) -> Void
    private let handler: Handler?
    private let lock = NSLock()
    private var _lastProgress: Double = 0

    public init(handler: Handler? = nil) {
        self.handler = handler
    }

    public func report(_ progress: Double, _ stage: String) {
        let clamped = max(0, min(1, progress))
        lock.lock()
        _lastProgress = clamped
        lock.unlock()
        handler?(clamped, stage)
    }

    public var lastProgress: Double {
        lock.lock()
        defer { lock.unlock() }
        return _lastProgress
    }
}

