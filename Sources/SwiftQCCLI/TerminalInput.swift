// TerminalInput.swift
// SwiftQC — raw terminal mode and async keyboard event stream.
//
// Uses POSIX tcsetattr (works on macOS and Linux).
// ESC-sequence detection uses poll() with a 10ms timeout to distinguish
// a plain Escape keypress from the start of an arrow-key sequence
// (ESC [ A/B/C/D). Arrow keys arrive as three bytes in rapid succession;
// a real Escape arrives alone. poll() makes this distinction reliably
// on both platforms without busy-waiting.

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Sendability helper

/// Wraps a non-Sendable value for use in @Sendable closures where the caller
/// guarantees the wrapped value is used safely (e.g., only to call cancel()).
private struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
}

// MARK: - Key events

enum KeyEvent: Sendable, Equatable {
    case up, down, left, right
    case enter, escape, tab, backspace
    case char(Character)
    case ctrl(UInt8)      // e.g. ctrl+C = 3, ctrl+Q = 17
    case unknown(UInt8)
}

// MARK: - Terminal control

enum Terminal {
    private nonisolated(unsafe) static var saved = termios()
    private nonisolated(unsafe) static var savedValid = false

    /// Enters raw mode, runs `body`, then restores the terminal.
    static func withRawMode<T>(_ body: () async throws -> T) async rethrows -> T {
        enter(); defer { restore() }
        return try await body()
    }

    static func enter() {
        savedValid = (tcgetattr(STDIN_FILENO, &saved) == 0)
        var raw = saved
        cfmakeraw(&raw)
        raw.c_oflag |= tcflag_t(OPOST)   // keep output processing (\n → \r\n)
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        // Enter alternate screen buffer + hide cursor
        print("\u{1B}[?1049h\u{1B}[?25l", terminator: "")
        fflush(stdout)
    }

    static func restore() {
        // Leave alternate screen + show cursor
        print("\u{1B}[?1049l\u{1B}[?25h", terminator: "")
        fflush(stdout)
        if savedValid {
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved)
        }
    }

    /// Current terminal dimensions.
    static var size: (cols: Int, rows: Int) {
        var ws = winsize()
        if ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &ws) == 0,
           ws.ws_col > 0, ws.ws_row > 0 {
            return (Int(ws.ws_col), Int(ws.ws_row))
        }
        return (
            Int(ProcessInfo.processInfo.environment["COLUMNS"] ?? "80") ?? 80,
            Int(ProcessInfo.processInfo.environment["LINES"]   ?? "24") ?? 24
        )
    }

    /// An AsyncStream of keyboard events read from stdin.
    /// Runs a detached POSIX thread for blocking reads so the Swift
    /// cooperative thread pool is never blocked.
    static func keyStream() -> AsyncStream<KeyEvent> {
        AsyncStream(bufferingPolicy: .unbounded) { cont in
            let t = Thread { readLoop(cont) }
            t.name = "SwiftQC.KeyReader"
            t.qualityOfService = .userInteractive
            t.start()
            let tRef = UncheckedSendable(value: t)
            cont.onTermination = { _ in tRef.value.cancel() }
        }
    }

    // MARK: - Private read loop

    private static func readLoop(_ cont: AsyncStream<KeyEvent>.Continuation) {
        while !Thread.current.isCancelled {
            var b: UInt8 = 0
            guard read(STDIN_FILENO, &b, 1) == 1 else { break }

            let event: KeyEvent = switch b {
            case 27:       escapeSequence() ?? .escape
            case 13, 10:   .enter
            case 9:        .tab
            case 127:      .backspace
            case 1...26:   .ctrl(b)
            case 32...126: .char(Character(UnicodeScalar(b)))
            default:       .unknown(b)
            }
            cont.yield(event)
        }
        cont.finish()
    }

    /// Reads the remainder of an ANSI escape sequence.
    /// Uses poll() with 10 ms timeout: arrow keys arrive within microseconds;
    /// a real Escape keypress times out.
    private static func escapeSequence() -> KeyEvent? {
        var pfd = pollfd()
        pfd.fd = STDIN_FILENO
        pfd.events = Int16(POLLIN)
        guard poll(&pfd, 1, 10) > 0 else { return nil }   // timeout → plain ESC

        var next: UInt8 = 0
        guard read(STDIN_FILENO, &next, 1) == 1, next == 91 else { return nil } // '['

        var fin: UInt8 = 0
        guard read(STDIN_FILENO, &fin, 1) == 1 else { return nil }

        return switch fin {
        case 65: .up
        case 66: .down
        case 67: .right
        case 68: .left
        default: nil
        }
    }
}
