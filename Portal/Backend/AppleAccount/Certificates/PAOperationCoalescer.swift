//
//  PAOperationCoalescer.swift
//  Portal
//
//  Runs one operation per key at a time. Concurrent callers with the same key
//  wait for the same result, so simultaneous signing requests share one
//  certificate creation.
//

import Foundation

/// A box that lets a non-Sendable result cross a task boundary inside one
/// MainActor-owned operation. The owner keeps the value on the main actor.
struct PASendableBox<Value>: @unchecked Sendable {
	let value: Value
}

actor PAOperationCoalescer<Value> {
	private var _tasks: [String: Task<PASendableBox<Value>, Error>] = [:]

	func run(key: String, operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
		if let existing = _tasks[key] {
			return try await existing.value.value
		}

		let task = Task {
			PASendableBox(value: try await operation())
		}
		_tasks[key] = task
		defer { _tasks[key] = nil }
		return try await task.value.value
	}

	func isRunning(key: String) -> Bool {
		_tasks[key] != nil
	}
}
