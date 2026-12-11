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
        let script = "import signal,sys,time\nsignal.signal(signal.SIGTERM, lambda *a: open(sys.argv[1],'a').write('term' + chr(10)))\nwhile True: time.sleep(0.05)"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let counterFile = dir.appendingPathComponent("terms.txt")
        let process = try FoundationProcessLauncher().launch(
            executable: "/usr/bin/python3",
            arguments: ["-c", script, counterFile.path],
            environment: ProcessInfo.processInfo.environment,
            cwd: FileManager.default.currentDirectoryPath
        ) as! FoundationProcess
        defer { Darwin.kill(process.process.processIdentifier, SIGKILL) }
        try? await Task.sleep(for: .seconds(1))
        process.terminate()
        process.terminate()
        process.terminate()
        try? await Task.sleep(for: .seconds(1))
        XCTAssertTrue(process.terminateRequested)
        let terms = (try? String(contentsOf: counterFile, encoding: .utf8)) ?? ""
        XCTAssertEqual(terms.components(separatedBy: "\n").filter { !$0.isEmpty }.count, 1, "SIGTERM must be sent exactly once: \(terms)")
        Darwin.kill(process.process.processIdentifier, SIGKILL)
        _ = process.waitUntilExit()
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
