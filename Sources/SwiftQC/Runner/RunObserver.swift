// RunObserver.swift
// SwiftQC — task-local channel for streaming RunEvents to an external observer.
//
// Usage (TUI or test spy):
//
//   let (stream, continuation) = AsyncStream<RunEvent>.makeStream()
//   Task { for await event in stream { await renderer.process(event) } }
//   await RunObserver.$continuation.withValue(continuation) {
//       _ = await forAll("my property", count: 1000) { ... }
//   }
//   continuation.finish()
//
// When `continuation` is nil (the default) every `emit` call is a no-op:
// a single branch, no allocation, no overhead for library users who don't
// attach an observer.

/// Task-local observation channel for `PropertyRunner` events.
public enum RunObserver {
    @TaskLocal public static var continuation: AsyncStream<RunEvent>.Continuation? = nil

    /// Yields `event` to the current observer, or does nothing if none is set.
    @inlinable
    static func emit(_ event: RunEvent) {
        continuation?.yield(event)
    }
}
