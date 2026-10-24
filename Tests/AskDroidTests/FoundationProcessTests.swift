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
}
