import Darwin
import Foundation
import XCTest
@testable import AskDroidKit

final class FoundationProcessTests: XCTestCase {
    func testWritingAfterCLIExitThrowsInsteadOfSendingSIGPIPE() throws {
        let process = try FoundationProcessLauncher().launch(
            executable: "/usr/bin/true",
            arguments: [],
            environment: ProcessInfo.processInfo.environment,
            cwd: FileManager.default.currentDirectoryPath
        ) as! FoundationProcess
        XCTAssertEqual(process.waitUntilExit(), 0)
        // Check before writing so the unfixed test reports a failure, not a dead test runner.
        guard fcntl(process.stdin.fileDescriptor, F_GETNOSIGPIPE) == 1 else {
            XCTFail("CLI stdin must suppress SIGPIPE on this descriptor")
            return
        }
        XCTAssertThrowsError(try process.write("get_session_stats"))
        process.closeReaders()
    }

    func testRepeatedTerminateSignalsOnce() async throws {
        // The helper must be the process that receives the signal, so use the
        // real system shell. /usr/bin/python3 is Apple's xcode-select shim, not
        // an interpreter: it resolves the tool through xcrun, so the signal can
        // land on a wrapper (or the shim can exit before we signal it) and
        // nothing records the SIGTERM. The helper also reports readiness, so the
        // test never races its start-up.
        let script = """
        trap 'echo term >> "$2"' TERM
        echo ready > "$1"
        while :; do sleep 0.05; done
        """
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let readyFile = dir.appendingPathComponent("ready.txt")
        let counterFile = dir.appendingPathComponent("terms.txt")
        let process = try FoundationProcessLauncher().launch(
            executable: "/bin/sh",
            arguments: ["-c", script, "askdroid-term-helper", readyFile.path, counterFile.path],
            environment: ProcessInfo.processInfo.environment,
            cwd: FileManager.default.currentDirectoryPath
        ) as! FoundationProcess
        defer { Darwin.kill(process.process.processIdentifier, SIGKILL) }

        let ready = await waitForContent(of: readyFile)
        guard ready == "ready\n" else {
            let state = process.process.isRunning
                ? "still running"
                : "exited with status \(process.process.terminationStatus)"
            XCTFail("SIGTERM helper never armed its trap (\(state), ready file: \(ready.debugDescription))")
            return
        }

        process.terminate()
        process.terminate()
        process.terminate()
        _ = await waitForContent(of: counterFile)
        // The trap runs between the helper's 50 ms sleeps, so let any duplicate
        // signal land before counting.
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(process.terminateRequested)
        let terms = (try? String(contentsOf: counterFile, encoding: .utf8)) ?? ""
        XCTAssertEqual(terms.components(separatedBy: "\n").filter { !$0.isEmpty }.count, 1, "SIGTERM must be sent exactly once: \(terms)")
        Darwin.kill(process.process.processIdentifier, SIGKILL)
        _ = process.waitUntilExit()
    }

    /// Polls a file until it holds text, so a test waits for a helper's own
    /// report instead of guessing how long start-up takes.
    private func waitForContent(of url: URL, attempts: Int = 500) async -> String {
        for _ in 0..<attempts {
            if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
                return text
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return ""
    }

    func testTerminateAndCloseReadersAreIdempotent() throws {
        let process = try FoundationProcessLauncher().launch(
            executable: "/usr/bin/true",
            arguments: [],
            environment: ProcessInfo.processInfo.environment,
            cwd: FileManager.default.currentDirectoryPath
        ) as! FoundationProcess
        XCTAssertEqual(process.waitUntilExit(), 0)
        process.terminate()
        process.terminate()
        process.closeReaders()
        XCTAssertTrue(process.terminateRequested)
    }
}
