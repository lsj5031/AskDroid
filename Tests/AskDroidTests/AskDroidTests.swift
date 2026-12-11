import AppKit
import SwiftUI
import XCTest
@testable import AskDroidKit

final class JSONRPCTests: XCTestCase {
    func testRequestEnvelopeContainsFactoryVersions() throws {
        let line = try JSONRPC.encodeLine(JSONRPC.request(
            id: "1",
            method: "droid.initialize_session",
            params: ["machineId": "askdroid", "cwd": "/tmp"]
        ))
        let parsed = try JSONRPC.parse(line)
        XCTAssertEqual(parsed["jsonrpc"] as? String, "2.0")
        XCTAssertEqual(parsed["factoryApiVersion"] as? String, "1.0.0")
        XCTAssertEqual(parsed["factoryProtocolVersion"] as? String, "1.1.0")
        XCTAssertEqual(parsed["type"] as? String, "request")
        XCTAssertEqual(parsed["method"] as? String, "droid.initialize_session")
    }

    func testNotificationParserReadsTextDeltaAndToolCall() {
        let delta: [String: Any] = [
            "type": "notification",
            "method": "droid.session_notification",
            "params": ["type": "assistant_text_delta", "textDelta": "Hello"],
        ]
        if case .assistantTextDelta(let text) = DroidNotificationParser.parse(delta) {
            XCTAssertEqual(text, "Hello")
        } else {
            XCTFail("expected text delta")
        }

        let tool: [String: Any] = [
            "params": [
                "type": "tool_call",
                "toolUse": ["name": "Read", "id": "1", "input": [:]],
            ],
        ]
        if case .toolCall(let name, _) = DroidNotificationParser.parse(tool) {
            XCTAssertEqual(name, "Read")
        } else {
            XCTFail("expected tool call")
        }

        let thinking: [String: Any] = [
            "params": ["type": "thinking_text_delta", "textDelta": "hmm"],
        ]
        if case .thinking(let text) = DroidNotificationParser.parse(thinking) {
            XCTAssertEqual(text, "hmm")
        } else {
            XCTFail("expected thinking")
        }
    }

    func testInitializeParamsOmitInvalidSessionSource() {
        let params = DroidEngine.initializeParams(from: .default)
        XCTAssertEqual(params["machineId"] as? String, "askdroid")
        XCTAssertNil(params["sessionSource"])
        XCTAssertEqual(params["autoRejectPermissionRequests"] as? Bool, true)
    }

    func testNotificationParserReadsToolResultAndTokenUsage() {
        let result: [String: Any] = [
            "params": [
                "type": "tool_result",
                "content": "Error: Tool execution cancelled by user",
                "isError": true,
            ],
        ]
        if case .toolResult(let text) = DroidNotificationParser.parse(result) {
            XCTAssertTrue(text.contains("cancelled"))
        } else {
            XCTFail("expected tool result")
        }

        let usage: [String: Any] = [
            "params": [
                "type": "session_token_usage_changed",
                "tokenUsage": ["inputTokens": 353, "outputTokens": 479],
            ],
        ]
        if case .tokenUsage(let tokens) = DroidNotificationParser.parse(usage) {
            XCTAssertEqual(tokens.inputTokens, 353)
            XCTAssertEqual(tokens.outputTokens, 479)
        } else {
            XCTFail("expected token usage")
        }
    }

    func testNotificationParserMapsSessionMilestones() {
        let mcp: [String: Any] = [
            "method": "droid.session_notification",
            "params": ["notification": [
                "type": "mcp_status_changed",
                "summary": ["total": 0, "connected": 0, "connecting": 0, "failed": 0, "disabled": 0],
            ]],
        ]
        if case .milestone(let text) = DroidNotificationParser.parse(mcp) {
            XCTAssertEqual(text, "No MCP servers configured")
        } else {
            XCTFail("expected mcp milestone")
        }

        let hookStart: [String: Any] = [
            "method": "droid.session_notification",
            "params": ["notification": ["type": "hook_execution_started", "hookEventName": "SessionStart"]],
        ]
        if case .milestone(let text) = DroidNotificationParser.parse(hookStart) {
            XCTAssertEqual(text, "Running SessionStart hook…")
        } else {
            XCTFail("expected hook milestone")
        }

        let hookDone: [String: Any] = [
            "method": "droid.session_notification",
            "params": ["notification": [
                "type": "hook_execution_completed",
                "hookEventName": "SessionStart",
                "hookStatus": "completed",
            ]],
        ]
        if case .milestone(let text) = DroidNotificationParser.parse(hookDone) {
            XCTAssertEqual(text, "SessionStart hook completed")
        } else {
            XCTFail("expected hook completed milestone")
        }

        let settings: [String: Any] = [
            "method": "droid.session_notification",
            "params": ["notification": ["type": "settings_updated", "settings": [:]]],
        ]
        if case .milestone(let text) = DroidNotificationParser.parse(settings) {
            XCTAssertEqual(text, "Session settings loaded")
        } else {
            XCTFail("expected settings milestone")
        }

        let createMessage: [String: Any] = [
            "method": "droid.session_notification",
            "params": ["notification": ["type": "create_message", "message": [:]]],
        ]
        guard case .ignored = DroidNotificationParser.parse(createMessage) else {
            XCTFail("create_message should stay ignored")
            return
        }
    }

    func testNotificationParserReadsToolCallDetail() {
        let tool: [String: Any] = [
            "params": [
                "type": "tool_call",
                "toolUse": ["name": "Execute", "id": "1", "input": ["command": "ls -la"]],
            ],
        ]
        if case .toolCall(let name, let detail) = DroidNotificationParser.parse(tool) {
            XCTAssertEqual(name, "Execute")
            XCTAssertEqual(detail, "ls -la")
        } else {
            XCTFail("expected tool call with detail")
        }
    }

    func testUserMessageImagesUseBase64Shape() {
        let image = AttachedImage(
            id: UUID(),
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            mediaType: "image/png",
            filename: "paste.png"
        )
        let request = DroidRunRequest(
            prompt: "explain",
            images: [image],
            settings: .default
        )
        let params = DroidEngine.userMessageParams(from: request)
        let images = params["images"] as? [[String: Any]]
        XCTAssertEqual(images?.count, 1)
        XCTAssertEqual(images?.first?["type"] as? String, "base64")
        XCTAssertEqual(images?.first?["mediaType"] as? String, "image/png")
        XCTAssertNotNil(images?.first?["data"] as? String)
    }

    func testActivityLabels() {
        XCTAssertEqual(DroidEngine.activityLabel(for: "Read"), "Reading files…")
        XCTAssertEqual(DroidEngine.activityLabel(for: "Grep"), "Searching…")
        XCTAssertEqual(DroidEngine.activityLabel(for: "CustomTool"), "Using CustomTool…")
    }
}

final class ArchiveTests: XCTestCase {
    func testUniqueNameAddsSuffixOnCollision() {
        let date = Date(timeIntervalSince1970: 1_787_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let first = AnswerArchive.uniqueBaseName(date: date, existingNames: [], calendar: calendar)
        XCTAssertTrue(first.hasPrefix("droid-"))
        let second = AnswerArchive.uniqueBaseName(date: date, existingNames: ["\(first).md"], calendar: calendar)
        XCTAssertEqual(second, "\(first)-2")
        let third = AnswerArchive.uniqueBaseName(
            date: date,
            existingNames: ["\(first).md", "\(first)-2.png"],
            calendar: calendar
        )
        XCTAssertEqual(third, "\(first)-3")
    }

    func testDefaultWorkingDirectoryIsNotHome() {
        XCTAssertNotEqual(AppSettings.default.resolvedWorkingDirectory, NSHomeDirectory())
        XCTAssertTrue(AppSettings.default.resolvedWorkingDirectory.contains("AskDroid/workspace"))
        XCTAssertTrue(AppSettings.isLegacyHomeWorkingDirectory("~"))
        XCTAssertTrue(AppSettings.isLegacyHomeWorkingDirectory(NSHomeDirectory()))
        XCTAssertFalse(AppSettings.isLegacyHomeWorkingDirectory(AppSettings.defaultWorkingDirectory))
    }

    func testDefaultAnswersDirectoryIsApplicationSupport() {
        XCTAssertTrue(AppSettings.default.resolvedAnswersDirectory.contains("AskDroid/answers"))
        XCTAssertFalse(AppSettings.default.resolvedAnswersDirectory.hasSuffix("/Droid-Answers"))
        XCTAssertTrue(AppSettings.isLegacyHomeAnswersDirectory("~/Droid-Answers"))
        XCTAssertTrue(AppSettings.isLegacyHomeAnswersDirectory(
            (NSHomeDirectory() as NSString).appendingPathComponent("Droid-Answers")
        ))
        XCTAssertFalse(AppSettings.isLegacyHomeAnswersDirectory(AppSettings.defaultAnswersDirectory))
    }

    func testDefaultAutonomyIsHigh() {
        XCTAssertEqual(AppSettings.default.autonomy, .high)
        let params = DroidEngine.initializeParams(from: .default)
        XCTAssertEqual(params["autonomyLevel"] as? String, "high")
    }

    func testWriteCreatesMissingAnswersDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("askdroid-archive-\(UUID().uuidString)", isDirectory: true)
        let directory = root.appendingPathComponent("answers", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let archived = try AnswerArchive.write(
            directory: directory,
            turns: [ArchivedTurn(question: "What is this?", answer: "A square.", images: [], durationText: nil)],
            model: nil
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: archived.markdownURL.path))
        XCTAssertTrue(archived.markdownURL.path.hasPrefix(directory.path))
    }

    private static func makeImage() -> AttachedImage {
        AttachedImage(
            id: UUID(),
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            mediaType: "image/png",
            filename: "paste.png"
        )
    }

    func testMarkdownIncludesQuestionAnswerAndImages() {
        let body = AnswerArchive.markdown(
            turns: [ArchiveTurnContent(
                question: "What is this?",
                answer: "A square.",
                imageNames: ["droid-x-1.png"],
                durationText: AnswerArchive.formatDuration(3.2)
            )],
            model: "claude-opus-5"
        )
        XCTAssertTrue(body.contains("## Turn 1"))
        XCTAssertTrue(body.contains("### Question"))
        XCTAssertTrue(body.contains("What is this?"))
        XCTAssertTrue(body.contains("### Answer"))
        XCTAssertTrue(body.contains("A square."))
        XCTAssertTrue(body.contains("![](droid-x-1.png)"))
        XCTAssertTrue(body.contains("claude-opus-5"))
        XCTAssertTrue(body.contains("- Duration: 3.2s"))
    }

    func testMarkdownIncludesEngineAndTitle() {
        let body = AnswerArchive.markdown(
            turns: [ArchiveTurnContent(question: "What is this?", answer: "A square.", imageNames: [], durationText: nil)],
            model: "claude-opus-5",
            engine: "pi",
            title: "fix the login bug"
        )
        XCTAssertTrue(body.contains("- Engine: Pi"))
        XCTAssertTrue(body.contains("- Model: claude-opus-5"))
        XCTAssertTrue(body.contains("- Title: fix the login bug"))
    }

    func testConversationMarkdownGrowsOneSectionPerTurn() {
        let body = AnswerArchive.markdown(
            turns: [
                ArchiveTurnContent(question: "first?", answer: "one", imageNames: [], durationText: nil),
                ArchiveTurnContent(question: "second?", answer: "two", imageNames: [], durationText: nil),
            ],
            model: nil
        )
        XCTAssertTrue(body.contains("## Turn 1"))
        XCTAssertTrue(body.contains("## Turn 2"))
        XCTAssertFalse(body.contains("## Turn 3"))
        // Turn order is preserved.
        let turn1 = body.range(of: "## Turn 1")!.lowerBound
        let turn2 = body.range(of: "## Turn 2")!.lowerBound
        XCTAssertTrue(turn1 < turn2)
        XCTAssertTrue(body.contains("first?"))
        XCTAssertTrue(body.contains("two"))
    }

    func testWriteRewritesSameFilePerTurn() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("askdroid-archive-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = try AnswerArchive.write(
            directory: directory,
            turns: [ArchivedTurn(question: "first?", answer: "one", images: [], durationText: nil)],
            model: nil
        )
        XCTAssertTrue(first.markdownURL.lastPathComponent.hasSuffix(".md"))

        // The rewrite passes the resolved base back in and lands on the SAME
        // file, now containing both turns.
        let second = try AnswerArchive.write(
            directory: directory,
            turns: [
                ArchivedTurn(question: "first?", answer: "one", images: [], durationText: nil),
                ArchivedTurn(question: "second?", answer: "two", images: [], durationText: nil),
            ],
            model: nil,
            base: first.baseName
        )
        XCTAssertEqual(second.markdownURL, first.markdownURL)
        let body = try String(contentsOf: second.markdownURL, encoding: .utf8)
        XCTAssertTrue(body.contains("## Turn 1"))
        XCTAssertTrue(body.contains("## Turn 2"))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.hasSuffix(".md") }.count,
            1,
            "rewriting spawned extra archive files"
        )
    }

    func testImageNamesContinueAcrossTurns() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("askdroid-archive-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let archived = try AnswerArchive.write(
            directory: directory,
            turns: [
                ArchivedTurn(question: "a", answer: "b", images: [Self.makeImage()], durationText: nil),
                ArchivedTurn(question: "c", answer: "d", images: [Self.makeImage(), Self.makeImage()], durationText: nil),
            ],
            model: nil,
            base: "pi-test"
        )
        XCTAssertEqual(archived.imageURLs.map(\.lastPathComponent), ["pi-test-1.png", "pi-test-2.png", "pi-test-3.png"])
        let body = try String(contentsOf: archived.markdownURL, encoding: .utf8)
        XCTAssertTrue(body.contains("![](pi-test-1.png)"))
        XCTAssertTrue(body.contains("![](pi-test-3.png)"))
    }

    func testTitleSanitizesIntoFilename() {
        XCTAssertEqual(AnswerArchive.sanitizeTitle("Fix the login bug!"), "Fix-the-login-bug")
        XCTAssertEqual(AnswerArchive.sanitizeTitle("  ///  "), "")
        XCTAssertEqual(AnswerArchive.sanitizeTitle(String(repeating: "x", count: 100)).count, 40)
        let name = AnswerArchive.uniqueBaseName(
            root: "pi-\(AnswerArchive.sanitizeTitle("my/feature:v2"))",
            existingNames: []
        )
        XCTAssertEqual(name, "pi-my-feature-v2")
        // Collision suffixes still apply to title-derived roots.
        let suffixed = AnswerArchive.uniqueBaseName(root: name, existingNames: ["\(name).md"])
        XCTAssertEqual(suffixed, "\(name)-2")
    }

    func testUniqueNameWithPiPrefix() {
        let date = Date(timeIntervalSince1970: 1_787_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let name = AnswerArchive.uniqueBaseName(date: date, existingNames: [], prefix: "pi", calendar: calendar)
        XCTAssertTrue(name.hasPrefix("pi-"))
    }
}

final class BinaryDiscoveryTests: XCTestCase {
    func testOverrideWinsWhenPresent() {
        let resolved = BinaryDiscovery.resolve(override: "/opt/custom/droid") { $0 == "/opt/custom/droid" }
        XCTAssertEqual(resolved, "/opt/custom/droid")
    }

    func testOverrideMissingReturnsNil() {
        let resolved = BinaryDiscovery.resolve(override: "/missing/droid") { _ in false }
        XCTAssertNil(resolved)
    }

    func testPathThenFallbacks() {
        let resolved = BinaryDiscovery.firstOnPath(
            named: "droid",
            path: "/tmp/bin:/opt/bin",
            fileExists: { $0 == "/opt/bin/droid" }
        )
        XCTAssertEqual(resolved, "/opt/bin/droid")
    }

    func testPiDiscoveryOverrideAndFallbacks() {
        let resolvedOverride = BinaryDiscovery.resolve(
            binaryName: "pi",
            override: "/opt/custom/pi",
            fallbackCandidates: BinaryDiscovery.piFallbackCandidates,
            fileExists: { $0 == "/opt/custom/pi" }
        )
        XCTAssertEqual(resolvedOverride, "/opt/custom/pi")

        let resolvedFallback = BinaryDiscovery.resolve(
            binaryName: "pi",
            override: "",
            fallbackCandidates: ["/home/.local/bin/pi"],
            fileExists: { $0 == "/home/.local/bin/pi" }
        )
        XCTAssertEqual(resolvedFallback, "/home/.local/bin/pi")
    }
}

final class AttachedImageTests: XCTestCase {
    func testSniffsPngJpegGifAndWebP() {
        XCTAssertEqual(AttachedImage.sniffMediaType(Data([0x89, 0x50, 0x4E, 0x47])), "image/png")
        XCTAssertEqual(AttachedImage.sniffMediaType(Data([0xFF, 0xD8, 0xFF, 0xE0])), "image/jpeg")
        XCTAssertEqual(AttachedImage.sniffMediaType(Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])), "image/gif")
        let webp = Data([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50])
        XCTAssertEqual(AttachedImage.sniffMediaType(webp), "image/webp")
        XCTAssertNil(AttachedImage.sniffMediaType(Data([0x00, 0x01])))
    }

    func testPasteboardPNGBecomesAttachedImage() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setData(png, forType: .png))
        let images = AttachedImage.fromPasteboard(pasteboard)
        XCTAssertEqual(images.count, 1)
        XCTAssertEqual(images.first?.mediaType, "image/png")
        XCTAssertEqual(images.first?.filename, "paste.png")
    }

    func testTIFFBytesAreSniffed() {
        XCTAssertEqual(AttachedImage.sniffMediaType(Data([0x49, 0x49, 0x2A, 0x00])), "image/tiff")
        XCTAssertEqual(AttachedImage.sniffMediaType(Data([0x4D, 0x4D, 0x00, 0x2A])), "image/tiff")
    }
}

final class NotchMetricsTests: XCTestCase {
    func testNotchedScreenUsesAuxiliaryAreas() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let metrics = NotchMetrics.from(
            screenFrame: screen,
            visibleFrame: visible,
            auxiliaryTopLeft: 650,
            auxiliaryTopRight: 650,
            safeAreaTop: 32
        )
        XCTAssertTrue(metrics.hasNotch)
        XCTAssertEqual(metrics.notchWidth, 212)
        XCTAssertEqual(metrics.notchHeight, 32)
        XCTAssertEqual(metrics.compactSize.height, metrics.notchHeight)
        XCTAssertEqual(metrics.notchFrame.origin.y, screen.maxY - 32)
        XCTAssertEqual(metrics.notchFrame.midX, screen.midX, accuracy: 0.5)

        let compact = metrics.frame(for: metrics.compactSize, expanded: false)
        XCTAssertEqual(compact.maxY, screen.maxY)
        XCTAssertEqual(compact.minX, screen.midX - metrics.notchWidth / 2 - metrics.compactLeadingWidth, accuracy: 0.5)

        let expanded = metrics.frame(for: metrics.expandedSize(contentHeight: 400), expanded: true)
        XCTAssertEqual(expanded.maxY, screen.maxY)
        XCTAssertEqual(expanded.midX, screen.midX, accuracy: 0.5)
        XCTAssertEqual(expanded.height, 432)
    }

    func testNonNotchedScreenFallsBackToVisibleFrame() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let visible = CGRect(x: 0, y: 0, width: 1920, height: 1055)
        let metrics = NotchMetrics.from(
            screenFrame: screen,
            visibleFrame: visible,
            auxiliaryTopLeft: nil,
            auxiliaryTopRight: nil,
            safeAreaTop: 0
        )
        XCTAssertFalse(metrics.hasNotch)
        let compact = metrics.frame(for: metrics.compactSize, expanded: false)
        XCTAssertLessThan(compact.maxY, visible.maxY + 0.1)
        XCTAssertEqual(compact.midX, visible.midX, accuracy: 0.5)
        XCTAssertEqual(metrics.compactSize.width, Theme.pillWidth)
    }

    func testMarketingMetricsAreNotched() {
        XCTAssertTrue(NotchMetrics.marketing.hasNotch)
        XCTAssertEqual(NotchMetrics.marketing.notchHeight, 32)
        XCTAssertGreaterThan(NotchMetrics.marketing.notchWidth, 100)
    }

    func testNotchFrameUsesMeasuredEdgesNotAssumedCentering() {
        // Asymmetric ears: the lens is not at screen midX, and the frame must
        // be measured from the ear edges instead of centered.
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let metrics = NotchMetrics.from(
            screenFrame: screen,
            visibleFrame: visible,
            auxiliaryTopLeft: 700,
            auxiliaryTopRight: 600,
            safeAreaTop: 32
        )
        XCTAssertTrue(metrics.hasNotch)
        XCTAssertEqual(metrics.notchLeftEdge, 700, accuracy: 0.5)
        XCTAssertEqual(metrics.notchFrame.minX, 700, accuracy: 0.5)
        XCTAssertEqual(metrics.notchFrame.width, 212, accuracy: 0.5)
        XCTAssertEqual(metrics.notchFrame.midX, 806, accuracy: 0.5)
        XCTAssertNotEqual(metrics.notchFrame.midX, screen.midX, accuracy: 0.5)

        let compact = metrics.frame(for: metrics.compactSize, expanded: false)
        XCTAssertEqual(compact.minX, metrics.notchFrame.minX - metrics.compactLeadingWidth, accuracy: 0.5)
    }

    func testMenuBarSafeAreaIsNotANotch() {
        XCTAssertFalse(NotchMetrics.looksLikeHardwareNotch(
            left: 12, right: 12, safeAreaTop: 24, screenWidth: 1920
        ))
        XCTAssertFalse(NotchMetrics.looksLikeHardwareNotch(
            left: 650, right: 650, safeAreaTop: 8, screenWidth: 1512
        ))
        XCTAssertTrue(NotchMetrics.looksLikeHardwareNotch(
            left: 650, right: 650, safeAreaTop: 32, screenWidth: 1512
        ))
    }
}

final class DisplayOccupationTests: XCTestCase {
    func testForeignFullscreenIgnoresOurPID() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertFalse(DisplayOccupation.isForeignFullscreen(
            bounds: screen, screen: screen, layer: 0, ownerPID: 42, ourPID: 42
        ))
        XCTAssertTrue(DisplayOccupation.isForeignFullscreen(
            bounds: screen, screen: screen, layer: 0, ownerPID: 99, ourPID: 42
        ))
        XCTAssertFalse(DisplayOccupation.isForeignFullscreen(
            bounds: CGRect(x: 0, y: 0, width: 400, height: 300),
            screen: screen, layer: 0, ownerPID: 99, ourPID: 42
        ))
    }

    func testSameSizeSecondDisplayIsNotFullscreen() {
        // A fullscreen window on an identical display beside or above the
        // pinned one must not count as covering it (width/height match).
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let beside = CGRect(x: 1512, y: 0, width: 1512, height: 982)
        XCTAssertFalse(DisplayOccupation.isForeignFullscreen(
            bounds: beside, screen: screen, layer: 0, ownerPID: 99, ourPID: 42
        ))
        let above = CGRect(x: 0, y: -982, width: 1512, height: 982)
        XCTAssertFalse(DisplayOccupation.isForeignFullscreen(
            bounds: above, screen: screen, layer: 0, ownerPID: 99, ourPID: 42
        ))
        // The same window positioned over this screen still counts.
        XCTAssertTrue(DisplayOccupation.isForeignFullscreen(
            bounds: screen, screen: screen, layer: 0, ownerPID: 99, ourPID: 42
        ))
    }

    func testTouchingEdgeIsNotFullscreen() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let touching = CGRect(x: 1512 - 1, y: 0, width: 1512, height: 982)
        XCTAssertFalse(DisplayOccupation.isForeignFullscreen(
            bounds: touching, screen: screen, layer: 0, ownerPID: 99, ourPID: 42
        ))
    }
}

final class LaunchContextTests: XCTestCase {
    func testMissingAppleEventIsNotLogin() {
        XCTAssertFalse(LaunchContext.isLoginLaunch(event: nil))
    }
}

final class SurfaceGuardTests: XCTestCase {
    func testScreenshotChords() {
        XCTAssertTrue(SurfaceGuard.isScreenshotChord(keyCode: 20, flags: [.command, .shift]))
        XCTAssertTrue(SurfaceGuard.isScreenshotChord(keyCode: 21, flags: [.command, .shift]))
        XCTAssertTrue(SurfaceGuard.isScreenshotChord(keyCode: 23, flags: [.command, .shift]))
        XCTAssertFalse(SurfaceGuard.isScreenshotChord(keyCode: 20, flags: [.command]))
        XCTAssertFalse(SurfaceGuard.isScreenshotChord(keyCode: 20, flags: [.command, .shift, .option]))
        XCTAssertFalse(SurfaceGuard.isScreenshotChord(keyCode: 0, flags: [.command, .shift]))
    }

    func testOnlyScreenshotAppsHideThePassiveSurface() {
        XCTAssertTrue(SurfaceGuard.shouldHideForBundle("com.apple.screencaptureui"))
        XCTAssertFalse(SurfaceGuard.shouldHideForBundle("us.zoom.xos"))
        XCTAssertFalse(SurfaceGuard.shouldHideForBundle("com.apple.Safari"))
        XCTAssertFalse(SurfaceGuard.shouldHideForBundle("com.apple.ControlCenter"))
        XCTAssertFalse(SurfaceGuard.shouldHideForBundle(nil))
    }

    func testUserSummonBypassesPassiveHide() {
        XCTAssertTrue(SurfaceGuard.shouldHidePassiveSurface(
            captureHidden: true, fullscreenCovered: false, userSummoned: false
        ))
        XCTAssertFalse(SurfaceGuard.shouldHidePassiveSurface(
            captureHidden: true, fullscreenCovered: true, userSummoned: true
        ))
    }

    func testCaptureHideDurations() {
        XCTAssertEqual(SurfaceGuard.captureHideDuration(for: 20), 1.4) // ⌘⇧3
        XCTAssertEqual(SurfaceGuard.captureHideDuration(for: 21), 8)   // ⌘⇧4 region selection
        XCTAssertEqual(SurfaceGuard.captureHideDuration(for: 23), 1.4) // ⌘⇧5
        XCTAssertEqual(SurfaceGuard.captureHideDuration(for: 0), 1.4)  // not a chord
    }
}

final class LineReaderTests: XCTestCase {
    func testSplitsCompleteLinesAndKeepsRemainder() {
        let reader = LineReader()
        let first = reader.push(Data("hello\nwor".utf8))
        XCTAssertEqual(first, ["hello"])
        let second = reader.push(Data("ld\n".utf8))
        XCTAssertEqual(second, ["world"])
    }
}

// MARK: - Engine state machine

private final class MockProcess: DroidProcessIO, @unchecked Sendable {
    let standardOutput: FileHandle
    let standardError: FileHandle
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let lock = NSLock()
    private let exitSemaphore = DispatchSemaphore(value: 0)
    private var exitStatus: Int32 = 0
    private var exited = false
    private(set) var written: [String] = []
    private(set) var terminated = false
    private(set) var terminateCount = 0
    var holdsPipesOpenAfterExit = false
    private var readersClosed = false
    /// When set, closeReaders() marks readers closed but keeps pipes open,
    /// so the death-watch blocks joining readers until EOF is released.
    var holdReaderEOF = false

    init() {
        standardOutput = stdoutPipe.fileHandleForReading
        standardError = stderrPipe.fileHandleForReading
    }

    var readersAreClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return readersClosed
    }

    var didExit: Bool {
        lock.lock()
        defer { lock.unlock() }
        return exited
    }

    func write(_ line: String) throws {
        lock.lock()
        written.append(line)
        lock.unlock()
    }

    func terminate() {
        lock.lock()
        terminated = true
        let needsSignal = !exited
        if !exited {
            exited = true
            exitStatus = SIGTERM
            terminateCount += 1
        }
        let holdPipes = holdsPipesOpenAfterExit
        lock.unlock()
        if !holdPipes {
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
        }
        if needsSignal { exitSemaphore.signal() }
    }

    func waitUntilExit() -> Int32 {
        exitSemaphore.wait()
        lock.lock()
        defer { lock.unlock() }
        return exitStatus
    }

    func feedStdout(_ line: String) {
        guard !didExit else { return }
        stdoutPipe.fileHandleForWriting.write(Data((line + "\n").utf8))
    }

    func feedStderr(_ line: String) {
        guard !didExit else { return }
        stderrPipe.fileHandleForWriting.write(Data((line + "\n").utf8))
    }

    func closeStdout() { try? stdoutPipe.fileHandleForWriting.close() }
    func closeStderr() { try? stderrPipe.fileHandleForWriting.close() }

    /// Mirrors FoundationProcess: force EOF on our side once the process is
    /// known dead. For the mock, closing the write ends delivers real EOF.
    func closeReaders() {
        lock.lock()
        readersClosed = true
        let hold = holdReaderEOF
        lock.unlock()
        guard !hold else { return }
        closeStdout()
        closeStderr()
    }

    func setExit(_ status: Int32) {
        lock.lock()
        if !exited {
            exited = true
            exitStatus = status
        }
        lock.unlock()
        exitSemaphore.signal()
    }
}

private final class MockLauncher: DroidProcessLaunching, @unchecked Sendable {
    struct Launch {
        let arguments: [String]
        let cwd: String
        let executable: String
        let environment: [String: String]
    }

    private let lock = NSLock()
    private var storage: [MockProcess] = []
    private var launchStorage: [Launch] = []

    var processes: [MockProcess] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var launches: [Launch] {
        lock.lock()
        defer { lock.unlock() }
        return launchStorage
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }

    func launch(executable: String, arguments: [String], environment: [String: String], cwd: String) throws -> any DroidProcessIO {
        let process = MockProcess()
        lock.lock()
        storage.append(process)
        launchStorage.append(Launch(arguments: arguments, cwd: cwd, executable: executable, environment: environment))
        lock.unlock()
        return process
    }
}

private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [DroidRunEvent] = []

    func record(_ event: DroidRunEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }

    func recorder() -> @Sendable (DroidRunEvent) -> Void {
        { event in self.record(event) }
    }

    func snapshot() -> [DroidRunEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private func waitForProcesses(_ launcher: MockLauncher, count: Int) async {
    for _ in 0..<300 {
        if launcher.count >= count { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

private func runEngine(
    _ engine: any EngineClient,
    request: EngineRequest,
    runID: UUID = UUID(),
    box: EventBox
) async {
    await engine.run(request, runID: runID) { event in
        box.record(event)
    }
}

// MARK: Multi-turn harness (start session -> drive turns -> close)
// `runEngine` blocks until run() returns, so it cannot drive a session that
// survives its first turn. These helpers keep the process alive between turns.

private func startSession(
    _ engine: any EngineClient,
    settings: AppSettings,
    box: EventBox
) async throws -> SessionHandle {
    try await engine.begin(settings: settings, onEvent: box.recorder())
}

/// Polls `MockProcess.written` for a marker so tests feed protocol lines only
/// after the engine actually wrote the preceding request.
private func waitForWritten(_ process: MockProcess, contains needle: String, timeoutSeconds: Double = 5) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if process.written.joined().contains(needle) { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

private func waitFor(_ condition: @escaping @Sendable () -> Bool, timeoutSeconds: Double = 5) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

private func writtenCount(_ process: MockProcess, containing needle: String) -> Int {
    process.written.filter { $0.contains(needle) }.count
}

final class EngineStateMachineTests: XCTestCase {
    private static func makeSettings() -> AppSettings {
        var s = AppSettings.default
        s.droidPath = "/tmp/droid"
        return s
    }

    func testErrorFromServerSurfacesNotCancelled() async {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()

        let driver = Task.detached {
            await waitForProcesses(launcher, count: 1)
            let process = launcher.processes[0]
            process.feedStdout(#"{"jsonrpc":"2.0","id":"1","error":{"message":"invalid API key"}}"#)
            process.closeStdout()
            process.closeStderr()
            process.setExit(1)
        }

        await runEngine(engine, request: DroidRunRequest(prompt: "hi", images: [], settings: Self.makeSettings()), box: box)
        await driver.value

        let failure = box.snapshot().compactMap { event -> String? in
            if case .failed(_, let message) = event { return message }
            return nil
        }.last
        XCTAssertEqual(failure, "invalid API key")
    }

    func testAuthErrorOnStderrSurfacesNotCancelled() async {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()

        let driver = Task.detached {
            await waitForProcesses(launcher, count: 1)
            let process = launcher.processes[0]
            process.feedStderr("Error: not authenticated. Set FACTORY_API_KEY.")
            process.closeStdout()
            process.closeStderr()
            process.setExit(1)
        }

        await runEngine(engine, request: DroidRunRequest(prompt: "hi", images: [], settings: Self.makeSettings()), box: box)
        await driver.value

        let failure = box.snapshot().compactMap { event -> String? in
            if case .failed(_, let message) = event { return message }
            return nil
        }.last
        XCTAssertEqual(failure, DroidEngineError.notAuthenticated.localizedDescription)
    }

    func testCompletedTurnEmitsResult() async {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let answers = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var settings = Self.makeSettings()
        settings.answersDirectory = answers.path

        let driver = Task.detached {
            await waitForProcesses(launcher, count: 1)
            let process = launcher.processes[0]
            process.feedStdout(#"{"jsonrpc":"2.0","id":"1","result":{"session":{"settings":{"modelId":"gpt-5"}}}}"#)
            try? await Task.sleep(for: .milliseconds(150))
            process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"assistant_text_delta","textDelta":"Hello"}}"#)
            process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","durationMs":1200,"tokenUsage":{"inputTokens":3,"outputTokens":4}}}"#)
            process.closeStdout()
            process.closeStderr()
            process.setExit(0)
        }

        await runEngine(engine, request: DroidRunRequest(prompt: "hi", images: [], settings: settings), box: box)
        await driver.value

        let result = box.snapshot().compactMap { event -> DroidRunResult? in
            if case .completed(_, let r) = event { return r }
            return nil
        }.last
        XCTAssertEqual(result?.text, "Hello")
        XCTAssertEqual(result?.model, "gpt-5")
        // Archiving is conversation-level since plan 008 Phase 8: engines
        // emit completions without files; AskSession owns the archive.
        XCTAssertNil(result?.archiveURL)
        try? FileManager.default.removeItem(at: answers)
    }

    func testLargeInitResponseLineIsProcessed() async {
        // Regression: the real initialize response is a single ~20 KB line, larger
        // than the old 16 KB read chunk. read(upToCount:) blocked waiting for a full
        // chunk and the run deadlocked; availableData must deliver it in pieces.
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let answers = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var settings = Self.makeSettings()
        settings.answersDirectory = answers.path

        let bigModel = String(repeating: "x", count: 20_000)
        let initLine = #"{"jsonrpc":"2.0","id":"1","result":{"session":{"settings":{"modelId":""#
            + bigModel + #""}}}}"#

        let driver = Task.detached {
            await waitForProcesses(launcher, count: 1)
            let process = launcher.processes[0]
            process.feedStdout(initLine)
            try? await Task.sleep(for: .milliseconds(300))
            process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"assistant_text_delta","textDelta":"ok"}}"#)
            process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","durationMs":5}}"#)
            process.closeStdout()
            process.closeStderr()
            process.setExit(0)
        }

        await runEngine(engine, request: DroidRunRequest(prompt: "hi", images: [], settings: settings), box: box)
        await driver.value

        let written = launcher.processes[0].written.joined()
        XCTAssertTrue(written.contains(#""id":"2"#), "engine never answered the large init response")
        let result = box.snapshot().compactMap { event -> DroidRunResult? in
            if case .completed(_, let r) = event { return r }
            return nil
        }.last
        XCTAssertEqual(result?.text, "ok")
        try? FileManager.default.removeItem(at: answers)
    }

    func testRunIDsAreUniquePerRun() async {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()

        let driver = Task.detached {
            for _ in 0..<400 {
                for process in launcher.processes where !process.didExit {
                    process.closeStdout()
                    process.closeStderr()
                    process.setExit(0)
                }
                if launcher.count >= 2 { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
            for process in launcher.processes where !process.didExit {
                process.closeStdout()
                process.closeStderr()
                process.setExit(0)
            }
        }

        await runEngine(engine, request: DroidRunRequest(prompt: "a", images: [], settings: Self.makeSettings()), box: box)
        await runEngine(engine, request: DroidRunRequest(prompt: "b", images: [], settings: Self.makeSettings()), box: box)
        await driver.value

        let ids = box.snapshot().compactMap { event -> UUID? in
            if case .started(let id) = event { return id }
            return nil
        }
        XCTAssertEqual(ids.count, 2)
        XCTAssertNotEqual(ids[0], ids[1])
    }

    func testCancelMidRunReportsCancelled() async {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let runID = UUID()

        let driver = Task.detached {
            await waitForProcesses(launcher, count: 1)
            await engine.cancel(runID: runID)
        }

        await runEngine(
            engine,
            request: DroidRunRequest(prompt: "hi", images: [], settings: Self.makeSettings()),
            runID: runID,
            box: box
        )
        await driver.value

        XCTAssertEqual(launcher.processes.count, 1)
        XCTAssertTrue(launcher.processes[0].terminated)
        let failure = box.snapshot().compactMap { event -> String? in
            if case .failed(_, let message) = event { return message }
            return nil
        }.last
        XCTAssertEqual(failure, DroidEngineError.cancelled.localizedDescription)
    }

    func testCancelDoesNotKillNewerRun() async {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let boxA = EventBox()
        let boxB = EventBox()
        let idA = UUID()
        let idB = UUID()
        let answers = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var settings = Self.makeSettings()
        settings.answersDirectory = answers.path
        let requestA = DroidRunRequest(prompt: "a", images: [], settings: settings)
        let requestB = DroidRunRequest(prompt: "b", images: [], settings: settings)
        let recordA = boxA.recorder()
        let recordB = boxB.recorder()

        let runA = Task.detached {
            await engine.run(requestA, runID: idA, onEvent: recordA)
        }
        await waitForProcesses(launcher, count: 1)

        let runB = Task.detached {
            await engine.run(requestB, runID: idB, onEvent: recordB)
        }
        await waitForProcesses(launcher, count: 2)

        // Starting B retires A's process; a stray cancel for A must not touch B.
        XCTAssertTrue(launcher.processes[0].terminated)
        await engine.cancel(runID: idA)
        let processB = launcher.processes[1]
        XCTAssertFalse(processB.terminated)

        processB.feedStdout(#"{"jsonrpc":"2.0","id":"1","result":{"session":{"settings":{"modelId":"gpt-5"}}}}"#)
        try? await Task.sleep(for: .milliseconds(150))
        processB.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"assistant_text_delta","textDelta":"B answer"}}"#)
        processB.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","durationMs":5}}"#)
        processB.closeStdout()
        processB.closeStderr()
        processB.setExit(0)

        await runA.value
        await runB.value

        let failureA = boxA.snapshot().compactMap { event -> String? in
            if case .failed(_, let message) = event { return message }
            return nil
        }.last
        XCTAssertEqual(failureA, DroidEngineError.cancelled.localizedDescription)

        let resultB = boxB.snapshot().compactMap { event -> DroidRunResult? in
            if case .completed(_, let r) = event { return r }
            return nil
        }.last
        XCTAssertEqual(resultB?.text, "B answer")
        try? FileManager.default.removeItem(at: answers)
    }

    // MARK: Multi-turn on one process

    private static func makeMultiTurnSettings() -> AppSettings {
        var settings = AppSettings.default
        settings.droidPath = "/tmp/droid"
        settings.answersDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).path
        return settings
    }

    private static let droidInitResponse =
        #"{"jsonrpc":"2.0","id":"1","result":{"session":{"settings":{"modelId":"gpt-5"}}}}"#

    func testDroidServesTwoTurnsOnOneProcess() async throws {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()

        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        process.feedStdout(Self.droidInitResponse)

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(DroidRunRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        await waitForWritten(process, contains: "add_user_message")
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"assistant_text_delta","textDelta":"Hello"}}"#)
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","reason":"completed","durationMs":5}}"#)
        await send1.value

        // Turn 2 rides the same process — no relaunch, no terminate between.
        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(DroidRunRequest(prompt: "two", images: [], settings: settings), turnID: turn2, to: handle)
        }
        let sawSecondMessage = await waitFor { writtenCount(process, containing: "add_user_message") >= 2 }
        XCTAssertTrue(sawSecondMessage, "second turn never sent add_user_message")
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"assistant_text_delta","textDelta":"World"}}"#)
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","reason":"completed","durationMs":5}}"#)
        await send2.value

        XCTAssertEqual(launcher.count, 1, "a second CLI process was launched")
        XCTAssertFalse(process.terminated, "process was killed between turns")

        let completions = box.snapshot().compactMap { event -> (UUID, String)? in
            if case .completed(let id, let result) = event { return (id, result.text) }
            return nil
        }
        XCTAssertEqual(completions.map(\.1), ["Hello", "World"])
        XCTAssertEqual(completions.map(\.0), [turn1, turn2])
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: settings.answersDirectory))
        await engine.close(handle)
    }

    func testDroidErrorReasonFailsTurnButKeepsSessionAlive() async throws {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()

        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        process.feedStdout(Self.droidInitResponse)

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(DroidRunRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        await waitForWritten(process, contains: "add_user_message")
        // The error notification is captured this turn; agent_turn_completed
        // then reports reason "error" and must fail the turn with that text.
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"error","message":"Connection error."}}"#)
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","reason":"error","durationMs":5,"tokenUsage":{"inputTokens":0,"outputTokens":0}}}"#)
        await send1.value

        let failure = box.snapshot().compactMap { event -> String? in
            if case .failed(_, let message) = event { return message }
            return nil
        }.last
        XCTAssertEqual(failure, "Connection error.")
        XCTAssertFalse(process.terminated, "an errored turn tore the session down")

        // The session is still usable: a follow-up turn completes in-process.
        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(DroidRunRequest(prompt: "two", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: "add_user_message") >= 2 }
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"assistant_text_delta","textDelta":"Recovered"}}"#)
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","reason":"completed","durationMs":5}}"#)
        await send2.value

        XCTAssertEqual(launcher.count, 1)
        let recovery = box.snapshot().compactMap { event -> String? in
            if case .completed(_, let result) = event { return result.text }
            return nil
        }.last
        XCTAssertEqual(recovery, "Recovered")
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: settings.answersDirectory))
        await engine.close(handle)
    }

    /// Droid has no wire-steer path: its mid-turn `add_user_message` queue
    /// auto-executes as an engine-initiated turn whose output the handle can
    /// never settle, so `queue` refuses with the typed error and steering is
    /// delivered client-side by AskSession instead.
    func testDroidQueueThrowsTypedUnsupported() async throws {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: EventBox())
        do {
            try await engine.queue(DroidRunRequest(prompt: "x", images: [], settings: settings), to: handle)
            XCTFail("droid queue must throw")
        } catch let error as EngineError {
            XCTAssertEqual(error, .steeringUnsupported(.droid))
        }
        await engine.close(handle)
    }

    func testDroidInterruptDoesNotTerminateProcess() async throws {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()

        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        process.feedStdout(Self.droidInitResponse)

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(DroidRunRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        await waitForWritten(process, contains: "add_user_message")

        await engine.interrupt(handle)

        // The interrupt is protocol bytes, not a kill.
        XCTAssertTrue(process.written.joined().contains("droid.interrupt_session"))
        XCTAssertFalse(process.terminated, "interrupt terminated the process")
        await send1.value

        let interruptions = box.snapshot().compactMap { event -> UUID? in
            if case .interrupted(let id) = event { return id }
            return nil
        }
        XCTAssertEqual(interruptions, [turn1])
        XCTAssertEqual(launcher.count, 1)
        await engine.close(handle)
    }

    func testUnexpectedProcessExitFailsTurnAndMarksSessionDead() async throws {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()

        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        process.feedStdout(Self.droidInitResponse)

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(DroidRunRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        await waitForWritten(process, contains: "add_user_message")
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"assistant_text_delta","textDelta":"partial"}}"#)
        // Crash mid-turn.
        process.closeStdout()
        process.closeStderr()
        process.setExit(1)
        await send1.value

        let failure = box.snapshot().compactMap { event -> String? in
            if case .failed(_, let message) = event { return message }
            return nil
        }.last
        XCTAssertEqual(failure, "Droid exited with status 1.")

        // The next send relaunches instead of talking into a dead pipe.
        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(DroidRunRequest(prompt: "two", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { launcher.count >= 2 }
        let replacement = launcher.processes[1]
        replacement.feedStdout(Self.droidInitResponse)
        _ = await waitForWritten(replacement, contains: "add_user_message")
        replacement.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"assistant_text_delta","textDelta":"back"}}"#)
        replacement.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","reason":"completed","durationMs":5}}"#)
        await send2.value

        XCTAssertEqual(launcher.count, 2)
        let recovery = box.snapshot().compactMap { event -> String? in
            if case .completed(_, let result) = event { return result.text }
            return nil
        }.last
        XCTAssertEqual(recovery, "back")
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: settings.answersDirectory))
        await engine.close(handle)
    }
}

final class MainMenuTests: XCTestCase {
    /// The composer lives in a borderless window; without a main menu AppKit
    /// never dispatches standard editing key equivalents to the text view.
    func testMainMenuProvidesEditingKeyEquivalents() {
        let menu = MainMenuBuilder.build()
        let edit = menu.items.compactMap(\.submenu).first
        XCTAssertNotNil(edit, "expected an Edit submenu")
        let equivalents = Dictionary(
            edit?.items.compactMap { item -> (String, Selector)? in
                guard let action = item.action else { return nil }
                return (item.keyEquivalent, action)
            }.map { ($0.0, $0.1) } ?? [],
            uniquingKeysWith: { first, _ in first }
        )
        XCTAssertEqual(equivalents["a"], #selector(NSText.selectAll(_:)))
        XCTAssertEqual(equivalents["c"], #selector(NSText.copy(_:)))
        XCTAssertEqual(equivalents["v"], #selector(NSText.paste(_:)))
        XCTAssertEqual(equivalents["x"], #selector(NSText.cut(_:)))
        XCTAssertEqual(equivalents["z"], Selector(("undo:")))
        XCTAssertEqual(equivalents["Z"], Selector(("redo:")))
    }
}

final class TranscriptSizingTests: XCTestCase {
    /// The transcript scroll hugs short conversations instead of shipping a
    /// dead band under the newest turn.
    func testTranscriptScrollHugsContentUntilCap() {
        XCTAssertEqual(ExpandedHUD.transcriptScrollHeight(content: 96, cap: 280), 96)
        XCTAssertEqual(ExpandedHUD.transcriptScrollHeight(content: 279.5, cap: 280), 279.5)
        // Long conversations cap exactly as the old open-ended frame did.
        XCTAssertEqual(ExpandedHUD.transcriptScrollHeight(content: 520, cap: 280), 280)
        XCTAssertEqual(ExpandedHUD.transcriptScrollHeight(content: 280, cap: 280), 280)
        // Unmeasured content (first layout pass) reserves the cap rather
        // than collapsing the scroll to zero height.
        XCTAssertEqual(ExpandedHUD.transcriptScrollHeight(content: 0, cap: 280), 280)
    }
}

final class RealDroidIntegrationTests: XCTestCase {
    /// Runs the real droid CLI through the production engine and launcher.
    /// Skipped unless ASKDROID_INTEGRATION=1 is set.
    func testRealDroidEndToEnd() async throws {
        guard ProcessInfo.processInfo.environment["ASKDROID_INTEGRATION"] == "1" else {
            throw XCTSkip("Set ASKDROID_INTEGRATION=1 to run against the real droid CLI")
        }
        let engine = DroidEngine()
        let box = EventBox()
        var settings = AppSettings.default
        settings.answersDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).path

        await runEngine(
            engine,
            request: DroidRunRequest(prompt: "Reply with exactly: ok", images: [], settings: settings),
            box: box
        )

        let failure = box.snapshot().compactMap { event -> String? in
            if case .failed(_, let message) = event { return message }
            return nil
        }.last
        XCTAssertNil(failure, "run failed: \(failure ?? "")")
        let result = box.snapshot().compactMap { event -> DroidRunResult? in
            if case .completed(_, let r) = event { return r }
            return nil
        }.last
        let logLines = box.snapshot().compactMap { event -> String? in
            if case .log(_, let text) = event { return text }
            return nil
        }
        XCTAssertNotNil(result, "no completion event; log: \(logLines)")
        XCTAssertFalse(result?.text.isEmpty ?? true, "empty answer")
    }
}

@MainActor
final class RealPiIntegrationTests: XCTestCase {
    /// Real pi through the production engine/launcher with a poisoned
    /// pi-shell environment. Skipped unless ASKDROID_INTEGRATION=1 and
    /// ASKDROID_REAL_PI_MODEL is set (no portable default model).
    func testRealPiIgnoresInheritedAgentDir() async throws {
        let processEnv = ProcessInfo.processInfo.environment
        guard processEnv["ASKDROID_INTEGRATION"] == "1" else {
            throw XCTSkip("Set ASKDROID_INTEGRATION=1 to run against the real pi CLI")
        }
        guard let model = processEnv["ASKDROID_REAL_PI_MODEL"], !model.isEmpty else {
            throw XCTSkip("Set ASKDROID_REAL_PI_MODEL (e.g. provider/model) for the real-pi test")
        }
        guard BinaryDiscovery.resolve(engine: .pi, override: processEnv["ASKDROID_REAL_PI_PATH"] ?? "",
                                      fileExists: { FileManager.default.fileExists(atPath: $0) }) != nil else {
            throw XCTSkip("pi binary not found")
        }
        // Poison inherited env (the P0-1 repro): empty agent dir + stale session vars.
        let poisonDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(atPath: poisonDir.path, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: poisonDir) }
        let poisoned = ["PI_CODING_AGENT_DIR": poisonDir.path, "PI_MODEL": "stale/model", "PI_SESSION_ID": "probe"]
        let saved = poisoned.keys.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        for (k, v) in poisoned { setenv(k, v, 1) }
        defer { for (k, old) in saved { if let old { setenv(k, old, 1) } else { unsetenv(k) } } }

        let engine = PiEngine()
        let box = EventBox()
        var settings = AppSettings.default
        settings.modelOverride = model
        settings.answersDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).path
        await runEngine(engine, request: EngineRequest(prompt: "Reply with exactly: ok", images: [], settings: settings), box: box)

        let failure = box.snapshot().compactMap { event -> String? in
            if case .failed(_, let m) = event { return m }; return nil }.last
        XCTAssertNil(failure, "run failed: \(failure ?? "")")
        let result = box.snapshot().compactMap { event -> EngineResult? in
            if case .completed(_, let r) = event { return r }; return nil }.last
        let logLines = box.snapshot().compactMap { event -> String? in
            if case .log(_, let t) = event { return t }; return nil }
        XCTAssertNotNil(result, "no completion event; log: \(logLines)")
        XCTAssertFalse(result?.text.isEmpty ?? true, "empty answer")
    }
}

@MainActor
final class AskSessionTests: XCTestCase {
    override func setUp() {
        super.setUp()
        AskLog.setDirectoryOverrideForTesting(
            FileManager.default.temporaryDirectory.appendingPathComponent("AskDroidTests-logs", isDirectory: true)
        )
    }

    /// Every launcher handed to `makeSession`, so teardown can release the
    /// threads its processes are holding.
    private var launchers: [MockLauncher] = []

    override func tearDown() {
        // A live session parks three OS threads: two readers blocked in
        // `FileHandle.availableData` and the death watch blocked in
        // `waitUntilExit`. They unblock only on pipe EOF and process exit, so
        // a session left open at test end leaks all three. The dispatch pool
        // is finite: leak enough of them and a later test can no longer get a
        // thread to read its own process, which reads as an unrelated hang.
        for launcher in launchers {
            for process in launcher.processes {
                process.closeStdout()
                process.closeStderr()
                process.terminate()
            }
        }
        launchers = []
        AskLog.setDirectoryOverrideForTesting(nil)
        super.tearDown()
    }

    private func makeSession(launcher: MockLauncher, engine: Engine = .droid) -> AskSession {
        launchers.append(launcher)
        var settings = AppSettings.default
        settings.engine = engine
        settings.droidPath = "/tmp/droid"
        settings.piPath = "/tmp/pi"
        let temp = FileManager.default.temporaryDirectory
        settings.answersDirectory = temp.appendingPathComponent(UUID().uuidString).path
        settings.workingDirectory = temp.appendingPathComponent(UUID().uuidString).path
        return AskSession(
            settings: settings,
            droidEngine: DroidEngine(launcher: launcher, fileExists: { _ in true }),
            piEngine: PiEngine(launcher: launcher, fileExists: { _ in true })
        )
    }

    func testInjectedPiEngineWinsOverSettings() {
        var settings = AppSettings.default
        settings.engine = .droid
        let injected = PiEngine()
        let session = AskSession(settings: settings, engine: injected)
        XCTAssertEqual(session.settings.engine, .pi)
        XCTAssertIdentical(session.engine as? PiEngine, injected)
    }

    func testInjectedDroidEngineWinsOverSettings() {
        var settings = AppSettings.default
        settings.engine = .pi
        let injected = DroidEngine()
        let session = AskSession(settings: settings, engine: injected)
        XCTAssertEqual(session.settings.engine, .droid)
        XCTAssertIdentical(session.engine as? DroidEngine, injected)
    }

    func testStaleEventsDroppedAfterInterrupt() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "hello"
        session.submit()

        for _ in 0..<300 where launcher.count == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(launcher.count, 1)
        let idA = session.currentRunID
        XCTAssertNotNil(idA)
        XCTAssertEqual(session.phase, .running)
        // Sends gate on droid's initialization handshake.
        feedDroidInit(launcher.processes[0])
        _ = await waitForWritten(launcher.processes[0], contains: "add_user_message")

        session.interruptTurn()
        XCTAssertEqual(session.phase, .interrupted)
        XCTAssertNil(session.errorMessage, "interrupting is not an error")

        // Stale events from the interrupted turn must not mutate the UI.
        session.handle(.started(idA!))
        session.handle(.textDelta(idA!, "late text"))
        session.handle(.log(idA!, "late log"))
        session.handle(.activity(idA!, "late activity"))
        session.handle(.failed(idA!, "boom"))
        session.handle(.completed(idA!, DroidRunResult(
            text: "late", model: nil, duration: 1,
            tokenUsage: nil, archiveURL: nil, archiveError: nil
        )))

        XCTAssertEqual(session.answer, "")
        XCTAssertFalse(session.runLog.contains("late log"))
        XCTAssertEqual(session.phase, .interrupted)
        XCTAssertEqual(session.transcript.first?.status, .interrupted)
    }

    func testImagePayloadCapSkipsOversized() {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        let big = AttachedImage(
            id: UUID(),
            data: Data(repeating: 0xFF, count: AskSession.maxImageBytes + 1),
            mediaType: "image/png",
            filename: "big.png"
        )
        let small = AttachedImage(
            id: UUID(),
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            mediaType: "image/png",
            filename: "small.png"
        )
        let added = session.attach(images: [big, small])
        XCTAssertTrue(added)
        XCTAssertEqual(session.images.count, 1)
        XCTAssertEqual(session.images.first?.filename, "small.png")
        XCTAssertNotNil(session.notice)
    }

    func testPresentDoesNotResetCompletedPhase() {
        let session = makeSession(launcher: MockLauncher())
        session.phase = .completed
        session.present()
        XCTAssertTrue(session.isExpanded)
        XCTAssertEqual(session.phase, .completed)
        session.dismiss()
        XCTAssertFalse(session.isExpanded)
        XCTAssertEqual(session.phase, .completed)
    }

    func testFailedCompactTitleStaysScannable() {
        let session = makeSession(launcher: MockLauncher())
        session.phase = .failed
        session.errorMessage = "Droid hit a connection error and could not reach the model."
        XCTAssertEqual(session.compactTitle, "Failed")
    }

    // MARK: Multi-turn transcript

    @MainActor
    private func waitForSession(_ condition: @escaping () -> Bool, timeoutSeconds: Double = 5) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private func feedDroidInit(_ process: MockProcess) {
        process.feedStdout(#"{"jsonrpc":"2.0","id":"1","result":{"session":{"settings":{"modelId":"gpt-5"}}}}"#)
    }

    private func feedDroidTurn(_ process: MockProcess, delta: String?, reason: String = "completed") {
        if let delta {
            process.feedStdout(
                #"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"assistant_text_delta","textDelta":"\#(delta)"}}"#
            )
        }
        process.feedStdout(
            #"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","reason":"\#(reason)","durationMs":5}}"#
        )
    }

    private func feedPiTurn(_ process: MockProcess, delta: String?) {
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        if let delta {
            process.feedStdout(
                #"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"\#(delta)"}}"#
            )
        }
        process.feedStdout(#"{"type":"agent_settled"}"#)
    }

    func testFollowUpKeepsPriorTurnsInTranscript() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "first"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")
        feedDroidTurn(process, delta: "Answer one")
        _ = await waitForSession { session.transcript.first?.status == .completed }
        XCTAssertEqual(session.transcript.count, 1)
        XCTAssertEqual(session.transcript[0].answer, "Answer one")

        // A follow-up must not wipe history.
        session.prompt = "second"
        session.submit()
        let sawSecondMessage = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        XCTAssertTrue(sawSecondMessage)
        feedDroidTurn(process, delta: "Answer two")
        _ = await waitForSession { session.transcript.count == 2 && session.transcript[1].status == .completed }

        XCTAssertEqual(session.transcript.count, 2)
        XCTAssertEqual(session.transcript[0].question, "first")
        XCTAssertEqual(session.transcript[0].answer, "Answer one")
        XCTAssertEqual(session.transcript[1].answer, "Answer two")
        XCTAssertEqual(session.answer, "Answer two", "mirror should show the newest turn")
        XCTAssertEqual(launcher.count, 1, "follow-up relaunched the CLI")
        XCTAssertFalse(process.terminated)
    }

    func testFailedTurnRestoresImagesToComposer() async {
        // A failed turn consumed the composer's images; the next attempt
        // (typed follow-up or "Try again") must not silently drop them.
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        let image = AttachedImage(
            id: UUID(),
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            mediaType: "image/png",
            filename: "diagram.png"
        )
        session.attach(images: [image])
        session.prompt = "explain this"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")
        XCTAssertTrue(session.images.isEmpty, "composer should empty on submit")

        // Fail the turn (droid reports agent_turn_completed with reason error).
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"error","message":"Connection error."}}"#)
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","reason":"error","durationMs":5,"tokenUsage":{"inputTokens":0,"outputTokens":0}}}"#)
        _ = await waitForSession { session.phase == .failed }

        XCTAssertEqual(session.transcript.first?.status, .failed)
        XCTAssertEqual(session.transcript.first?.images, [image], "failed turn keeps its images")
        XCTAssertEqual(session.images, [image], "failed turn must restore its images to the composer")
        XCTAssertEqual(session.prompt, "", "prompt stays cleared; only images are restored")
    }

    func testInterruptLeavesSessionUsableForNextTurn() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "first"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")

        session.interruptTurn()
        XCTAssertEqual(session.phase, .interrupted)
        XCTAssertEqual(session.transcript.first?.status, .interrupted)
        XCTAssertNil(session.errorMessage)

        // The same session serves the next turn.
        session.prompt = "second"
        session.submit()
        let sawSecondMessage = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        XCTAssertTrue(sawSecondMessage)
        feedDroidTurn(process, delta: "Answer two")
        _ = await waitForSession { session.transcript.count == 2 && session.transcript[1].status == .completed }

        XCTAssertEqual(session.transcript[0].status, .interrupted)
        XCTAssertEqual(session.transcript[1].status, .completed)
        XCTAssertEqual(launcher.count, 1)
        XCTAssertFalse(process.terminated)
    }

    func testStartNewConversationClearsTranscript() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.prompt = "first"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        feedPiTurn(process, delta: "One")
        _ = await waitForSession { session.transcript.first?.status == .completed }
        XCTAssertEqual(session.transcript.count, 1)

        session.startNewConversation()
        _ = await waitForWritten(process, contains: #""type":"new_session""#)
        XCTAssertFalse(session.transcript.isEmpty, "transcript cleared before reset confirmed")
        let resetID = requestID(process, containing: #""type":"new_session""#)
        XCTAssertNotNil(resetID)
        process.feedStdout("{\"id\":\"\(resetID ?? "")\",\"type\":\"response\",\"command\":\"new_session\",\"success\":true,\"data\":{\"cancelled\":false}}")
        let cleared = await waitForSession { session.transcript.isEmpty }
        XCTAssertTrue(cleared, "transcript survived a confirmed new conversation")
        XCTAssertEqual(session.phase, .composing)
        XCTAssertEqual(launcher.count, 1, "reset relaunched the CLI")
        XCTAssertFalse(process.terminated, "reset killed the process")

        // The conversation is usable again on the same process.
        session.prompt = "second"
        session.submit()
        let sawSecondPrompt = await waitForSession { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        XCTAssertTrue(sawSecondPrompt)
        feedPiTurn(process, delta: "Two")
        _ = await waitForSession { session.transcript.count == 1 && session.transcript[0].status == .completed }
        XCTAssertEqual(session.transcript[0].answer, "Two")
        XCTAssertEqual(launcher.count, 1)
    }

    func testSubmitDuringPendingResetSurvivesConfirmedReset() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.prompt = "first"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        feedPiTurn(process, delta: "One")
        _ = await waitForSession { session.transcript.first?.status == .completed }

        session.startNewConversation()
        _ = await waitForWritten(process, contains: #""type":"new_session""#)
        // Submit while the reset is still unconfirmed.
        session.prompt = "during reset"
        session.submit()
        XCTAssertEqual(session.transcript.count, 2)

        let resetID = requestID(process, containing: #""type":"new_session""#)
        process.feedStdout("{\"id\":\"\(resetID ?? "")\",\"type\":\"response\",\"command\":\"new_session\",\"success\":true,\"data\":{\"cancelled\":false}}")
        let sent = await waitForWritten(process, contains: "during reset")
        XCTAssertTrue(sent, "the queued prompt must follow the confirmed reset")
        let dropped = await waitForSession { session.transcript.count == 1 }
        XCTAssertTrue(dropped, "only the pre-reset turn may be dropped")
        XCTAssertEqual(session.transcript.first?.question, "during reset")

        feedPiTurn(process, delta: "Two")
        _ = await waitForSession { session.transcript.first?.status == .completed }
        XCTAssertEqual(session.transcript.first?.answer, "Two")
        XCTAssertEqual(session.transcript.count, 1)
    }

    func testPiStartNewConversationCancelledRetainsTranscript() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.prompt = "first"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        feedPiTurn(process, delta: "One")
        _ = await waitForSession { session.transcript.first?.status == .completed }
        XCTAssertEqual(session.transcript.count, 1)

        session.startNewConversation()
        _ = await waitForWritten(process, contains: #""type":"new_session""#)
        let resetID = requestID(process, containing: #""type":"new_session""#)
        process.feedStdout("{\"id\":\"\(resetID ?? "")\",\"type\":\"response\",\"command\":\"new_session\",\"success\":true,\"data\":{\"cancelled\":true}}")
        let noticed = await waitForSession { session.notice != nil }
        XCTAssertTrue(noticed, "vetoed reset must surface a notice")
        XCTAssertEqual(session.transcript.count, 1, "vetoed reset must retain the transcript")
        XCTAssertEqual(session.transcript.first?.answer, "One")
        XCTAssertEqual(launcher.count, 1)
        XCTAssertFalse(process.terminated)
    }

    func testPerTurnLogDoesNotLeakIntoNextTurnDiagnostics() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "one"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")
        // Turn 1 hits a connection error: tool noise, error notification,
        // then agent_turn_completed with reason "error".
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"tool_call","toolUse":{"name":"Read","id":"9","input":{"path":"x.swift"}}}}"#)
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"error","message":"Connection error."}}"#)
        feedDroidTurn(process, delta: nil, reason: "error")
        _ = await waitForSession { session.transcript.first?.status == .failed }
        XCTAssertEqual(session.errorMessage?.lowercased().contains("connection error"), true)

        // Turn 2 completes with no text; its diagnostics must be generic.
        session.prompt = "two"
        session.submit()
        _ = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        feedDroidTurn(process, delta: nil, reason: "completed")
        _ = await waitForSession { session.transcript.count == 2 && session.transcript[1].status != .running }

        XCTAssertEqual(session.transcript[1].status, .failed)
        XCTAssertNotNil(session.transcript[1].errorMessage, "empty-answer turn should carry an explanation")
        XCTAssertFalse(session.errorMessage?.lowercased().contains("connection error") ?? true,
                       "turn 1's connection error leaked into turn 2's diagnostics")
        XCTAssertTrue(session.errorMessage?.contains("without writing an answer") ?? false)
    }

    func testEngineSwitchClosesSession() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.prompt = "first"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        feedPiTurn(process, delta: "One")
        _ = await waitForSession { session.transcript.first?.status == .completed }

        session.engineDidChange()
        XCTAssertTrue(session.transcript.isEmpty, "transcript should not follow a new engine")
        _ = await waitForSession { process.terminated }
        XCTAssertEqual(launcher.count, 1)

        // The next submit starts a fresh session for the (same) engine.
        session.prompt = "second"
        session.submit()
        _ = await waitForSession { launcher.count >= 2 }
        let fresh = launcher.processes[1]
        _ = await waitForWritten(fresh, contains: #""type":"prompt""#)
        feedPiTurn(fresh, delta: "Two")
        _ = await waitForSession { session.transcript.first?.status == .completed }
        XCTAssertEqual(session.transcript.count, 1)
        XCTAssertEqual(session.transcript[0].answer, "Two")
        XCTAssertEqual(launcher.count, 2)
    }

    // MARK: Transcript surface (plan 008 Phase 6)

    func testContextStatsSurfacesForFooterMeta() {
        let session = makeSession(launcher: MockLauncher())
        XCTAssertNil(session.contextStats)
        session.handle(.contextStats(used: 14_601, limit: 922_000))
        XCTAssertEqual(session.contextStats, ContextStats(used: 14_601, limit: 922_000))
        XCTAssertEqual(session.contextStats?.label, "ctx 14.6k / 922k")
    }

    func testContextStatsReplacementNeverMixesPairs() {
        // Pi can change its reported window mid-conversation (model switch).
        // Each reading replaces the previous one whole — a new turn's tokens
        // must never pair with an older turn's window.
        let session = makeSession(launcher: MockLauncher())
        session.handle(.contextStats(used: 11_400, limit: 922_000))
        session.handle(.contextStats(used: 11_400, limit: 262_144))
        XCTAssertEqual(session.contextStats, ContextStats(used: 11_400, limit: 262_144))
    }

    func testContextStatsLabelHandlesSmallAndHugeFills() {
        XCTAssertEqual(ContextStats(used: 512, limit: 200_000).label, "ctx 512 / 200k")
        XCTAssertEqual(ContextStats(used: 60_000, limit: 200_000).label, "ctx 60.0k / 200k")
    }

    func testToggleExpandedRowTracksPriorTurns() {
        let session = makeSession(launcher: MockLauncher())
        let id = UUID()
        XCTAssertTrue(session.expandedTurnIDs.isEmpty)
        session.toggleExpandedRow(id)
        XCTAssertEqual(session.expandedTurnIDs, [id])
        session.toggleExpandedRow(id)
        XCTAssertTrue(session.expandedTurnIDs.isEmpty)
    }

    // MARK: Header lines (operator fix batch)

    func testHeaderPrimaryLeadsWithNewestQuestion() {
        XCTAssertEqual(
            HeaderLines.primary(isSettingsOpen: true, newestQuestion: "q?", sessionTitle: "title"),
            "Settings"
        )
        // While a conversation is on screen, the visible topic leads even
        // when a session title names an earlier one.
        XCTAssertEqual(
            HeaderLines.primary(isSettingsOpen: false, newestQuestion: "and its wingspan?", sessionTitle: "what is a pelican?"),
            "and its wingspan?"
        )
        XCTAssertEqual(
            HeaderLines.primary(isSettingsOpen: false, newestQuestion: "", sessionTitle: "what is a pelican?"),
            "Look at the attached image(s)."
        )
        // No live turn: the title (or app name) stands.
        XCTAssertEqual(
            HeaderLines.primary(isSettingsOpen: false, newestQuestion: nil, sessionTitle: "what is a pelican?"),
            "what is a pelican?"
        )
        XCTAssertEqual(
            HeaderLines.primary(isSettingsOpen: false, newestQuestion: nil, sessionTitle: nil),
            "AskDroid"
        )
    }

    func testHeaderSecondaryDemotesTitleOnlyWhenItDiffers() {
        // Live activity wins while streaming, even when a title differs.
        XCTAssertEqual(
            HeaderLines.secondary(
                isSettingsOpen: false, phase: .running, activity: "Reading files…",
                newestQuestion: "and its wingspan?", sessionTitle: "what is a pelican?",
                hotkeyDisplay: "⌥Space", engineTitle: "Pi"
            ),
            "Reading files…"
        )
        // Settled: the title drops to the secondary line.
        XCTAssertEqual(
            HeaderLines.secondary(
                isSettingsOpen: false, phase: .completed, activity: "Done",
                newestQuestion: "and its wingspan?", sessionTitle: "what is a pelican?",
                hotkeyDisplay: "⌥Space", engineTitle: "Pi"
            ),
            "what is a pelican?"
        )
        // Title identical to the primary disappears; the hint returns.
        XCTAssertEqual(
            HeaderLines.secondary(
                isSettingsOpen: false, phase: .completed, activity: "",
                newestQuestion: "what is a pelican?", sessionTitle: "what is a pelican?",
                hotkeyDisplay: "⌥Space", engineTitle: "Pi"
            ),
            "⌥Space · ⌘↩ ask · Esc hide"
        )
        // No title at all → hint.
        XCTAssertEqual(
            HeaderLines.secondary(
                isSettingsOpen: false, phase: .idle, activity: "",
                newestQuestion: nil, sessionTitle: nil,
                hotkeyDisplay: "⌥Space", engineTitle: "Pi"
            ),
            "⌥Space · ⌘↩ ask · Esc hide"
        )
    }

    func testThinkingPreviewIsTailOfCollapsedText() {
        XCTAssertEqual(ThinkingPreview.line(from: "short thought"), "short thought")
        XCTAssertEqual(ThinkingPreview.line(from: "a\n b\t\tc"), "a b c")
        let long = String(repeating: "x", count: 200)
        let preview = ThinkingPreview.line(from: long)
        XCTAssertEqual(preview.count, ThinkingPreview.characterLimit + 1, "ellipsis plus the tail")
        XCTAssertTrue(preview.hasPrefix("…"))
        XCTAssertTrue(long.hasSuffix(String(preview.dropFirst())), "preview must come from the end")
    }

    func testRetryFailedTurnResubmitsItsQuestion() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "find the bug"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")
        feedDroidTurn(process, delta: nil, reason: "error")
        _ = await waitForSession { session.transcript.first?.status == .failed }
        XCTAssertTrue(session.prompt.isEmpty, "composer should have emptied on submit")

        // Try again restores the failed question as a NEW turn.
        session.retryFailedTurn()
        XCTAssertEqual(session.transcript.count, 2, "retry must not wipe the failed turn")
        XCTAssertEqual(session.transcript[0].status, .failed)
        XCTAssertEqual(session.transcript[1].question, "find the bug")
        XCTAssertEqual(session.transcript[1].status, .running)
        let sawSecondMessage = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        XCTAssertTrue(sawSecondMessage, "retry never sent the question")
        feedDroidTurn(process, delta: "fixed")
        _ = await waitForSession { session.transcript[1].status == .completed }
        XCTAssertEqual(session.transcript[1].answer, "fixed")
    }

    // MARK: Steering and queueing (plan 008 Phase 7 + fix batch)

    private func pendingTexts(_ session: AskSession) -> [String] {
        session.pending.map(\.text)
    }

    func testSteeredMessageQueuesWhileTurnIsRunning() async {
        // Pi steers on the wire: the steered prompt must carry
        // streamingBehavior "steer" and mirror the remote queue.
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.prompt = "long running question"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        _ = await waitForSession { session.phase == .running && session.transcript[0].status == .running }

        // Type while the turn streams: no new transcript turn, message pends
        // as steering (the engine default on a wire-steering engine).
        session.prompt = "actually focus on the error path"
        session.submit()
        XCTAssertEqual(session.transcript.count, 1, "steering must not append a turn")
        XCTAssertTrue(session.prompt.isEmpty, "composer should empty once queued")
        XCTAssertEqual(pendingTexts(session), ["actually focus on the error path"])
        XCTAssertEqual(session.pending.first?.mode, .steering)

        let sawSteer = await waitForWritten(process, contains: #""streamingBehavior":"steer""#)
        XCTAssertTrue(sawSteer, "steered prompt was never sent with streamingBehavior")
        let promptsBeforeSettle = writtenCount(process, containing: #""type":"prompt""#)
        XCTAssertEqual(promptsBeforeSettle, 2, "steering must ride the live session, not a new turn")

        // Pi's queue_update is the authoritative steered list.
        session.handle(.queueChanged(["actually focus on the error path", "and also add tests"]))
        XCTAssertEqual(pendingTexts(session), ["actually focus on the error path", "and also add tests"])
        XCTAssertTrue(session.pending.allSatisfy { $0.mode == .steering })

        // Settling delivers steered input into the finished turn; leftover
        // steered chips clear and no follow-up turn auto-sends. The delta is
        // required: a turn that settles without one has an empty answer,
        // which the session reports as a failure, so `.completed` would never
        // arrive and the wait below would burn its whole timeout instead.
        process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"answer"}}"#)
        process.feedStdout(#"{"type":"agent_settled"}"#)
        let settled = await waitForSession { session.transcript[0].status == .completed }
        XCTAssertTrue(settled, "steered turn never completed")
        let chipsCleared = await waitForSession { session.pending.isEmpty }
        XCTAssertTrue(chipsCleared, "steered chips must clear once the turn settles")
        XCTAssertEqual(session.transcript.count, 1)
        let promptsAfterSettle = writtenCount(process, containing: #""type":"prompt""#)
        XCTAssertEqual(promptsAfterSettle, 2, "settle must not re-send steered messages")
    }

    func testSteerAndQueuePostComposerReset() async {
        // The steer/queue path consumes the prompt but must also tell the
        // AppKit editor to clear: PromptEditor.updateNSView refuses to sync
        // a *focused* field, and the field is focused right after typing, so
        // without the notification the typed text stays visible in the box.
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.prompt = "long running question"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        _ = await waitForSession { session.phase == .running }

        var resets = 0
        let token = NotificationCenter.default.addObserver(
            forName: .askDroidResetComposer, object: nil, queue: .main
        ) { _ in resets += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        // Steer (Pi's engine default while a turn runs).
        session.prompt = "steer me"
        session.submit()
        XCTAssertTrue(session.prompt.isEmpty, "steer must consume the prompt")
        XCTAssertEqual(resets, 1, "steer must post .askDroidResetComposer so the focused field clears")

        // Explicit queue intent also consumes the prompt.
        session.prompt = "queue me"
        session.submit(.queue)
        XCTAssertTrue(session.prompt.isEmpty, "queue must consume the prompt")
        XCTAssertEqual(resets, 2, "queue must post .askDroidResetComposer too")
    }

    func testExplicitQueueIntentHoldsOnWireEngine() async {
        // On Pi the operator can choose Queue instead of Steer: the message
        // must NOT touch the wire mid-turn; it auto-sends as the next turn.
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.prompt = "long running question"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        _ = await waitForSession { session.phase == .running }

        session.prompt = "hold this for later"
        session.submit(.queue)
        XCTAssertEqual(session.transcript.count, 1)
        XCTAssertEqual(pendingTexts(session), ["hold this for later"])
        XCTAssertEqual(session.pending.first?.mode, .queued)

        // Proving absence costs the whole timeout, so keep it short: the wire
        // write would happen within a poll or two of submit if it happened.
        let sawHold = await waitForWritten(process, contains: "hold this for later", timeoutSeconds: 0.3)
        XCTAssertFalse(sawHold, "queued intent leaked to the wire mid-turn")
        XCTAssertFalse(
            process.written.joined().contains(#""streamingBehavior""#),
            "queued intent must not steer"
        )

        // Settle drains the held message as a proper next turn. Turn one needs
        // a delta so it completes rather than failing as an empty answer.
        process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"first answer"}}"#)
        process.feedStdout(#"{"type":"agent_settled"}"#)
        let sawSecondPrompt = await waitForSession { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        XCTAssertTrue(sawSecondPrompt, "queued message never auto-sent")
        XCTAssertTrue(session.pending.isEmpty, "queued chip clears when its turn starts")
        XCTAssertEqual(session.transcript.count, 2)
        XCTAssertEqual(session.transcript[1].question, "hold this for later")
        XCTAssertEqual(session.transcript[1].status, .running)
        process.feedStdout(#"{"id":"2","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"second answer"}}"#)
        process.feedStdout(#"{"type":"agent_settled"}"#)
        let secondSettled = await waitForSession { session.transcript[1].status == .completed }
        XCTAssertTrue(secondSettled, "auto-sent turn never completed")
    }

    func testDroidSteerIntentFallsBackToClientQueue() async {
        // Steering is probed-unsafe on droid and never offered; an explicit
        // .steer intent must defensively fall back to the client-side queue.
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "long running question"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")

        session.prompt = "pivot the search"
        session.submit(.steer)
        XCTAssertEqual(session.transcript.count, 1)
        XCTAssertEqual(pendingTexts(session), ["pivot the search"])
        XCTAssertEqual(session.pending.first?.mode, .queued, "droid steer must fall back to client-queue")
        XCTAssertFalse(
            process.written.joined().contains("pivot the search"),
            "droid steer fallback must not write mid-turn bytes"
        )

        feedDroidTurn(process, delta: "answer one")
        let sawSecondMessage = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        XCTAssertTrue(sawSecondMessage, "fallback-queued message never auto-sent")
        XCTAssertEqual(session.transcript.last?.question, "pivot the search")
        feedDroidTurn(process, delta: "answer two")
        _ = await waitForSession { session.transcript[1].status == .completed }
        XCTAssertEqual(launcher.count, 1)
    }

    func testSteeredChipClearsOnAckAndQueuedSurvives() async {
        // Delivery confirmation: the ack clears the steered chip while the
        // turn is still streaming; queued entries are untouched. Without an
        // ack, settle is the fallback cleanup.
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.prompt = "long running question"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        _ = await waitForSession { session.phase == .running }

        // One of each mode.
        session.prompt = "hold this"
        session.submit(.queue)
        session.prompt = "inject this"
        session.submit(.steer)
        XCTAssertEqual(pendingTexts(session), ["hold this", "inject this"])
        XCTAssertEqual(session.pending.map(\.mode), [.queued, .steering])

        // The steer must actually be on the wire (and its request id
        // registered) before an ack can exist.
        let sawSteer = await waitForWritten(process, contains: "inject this")
        XCTAssertTrue(sawSteer)

        // The wire queue mirrors only the steered entry; reconciliation
        // groups steered entries ahead of queued ones. The queued entry
        // survives.
        session.handle(.queueChanged(["inject this"]))
        XCTAssertEqual(pendingTexts(session), ["inject this", "hold this"])
        XCTAssertEqual(session.pending.map(\.mode), [.steering, .queued])

        // Ack arrives while still streaming: steered chip clears.
        process.feedStdout(#"{"id":"2","type":"response","command":"prompt","success":true}"#)
        let ackCleared = await waitForSession {
            session.pending.count == 1 && session.pending.first?.mode == .queued
        }
        XCTAssertTrue(ackCleared, "ack did not clear the steered chip")
        XCTAssertEqual(pendingTexts(session), ["hold this"])

        // Settle: no steered leftovers; the queued message auto-sends.
        process.feedStdout(#"{"type":"agent_settled"}"#)
        // Wait for the settlement chain (complete -> drain -> new turn)
        // rather than for wire bytes alone, so the asserts below read a
        // settled state instead of racing it.
        let settledAndDrained = await waitForSession {
            session.transcript.count == 2 && session.pending.isEmpty
        }
        XCTAssertTrue(settledAndDrained, "settle did not drain the queued message")
        let drained = await waitForSession { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        XCTAssertTrue(drained)
        XCTAssertTrue(session.pending.isEmpty)
        XCTAssertEqual(session.transcript.count, 2)
        XCTAssertEqual(session.transcript[1].question, "hold this")
    }

    func testDrainsOneQueuedMessagePerSettle() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "long running question"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")

        session.prompt = "first follow-up"
        session.submit(.queue)
        session.prompt = "second follow-up"
        session.submit(.queue)
        XCTAssertEqual(pendingTexts(session), ["first follow-up", "second follow-up"])

        // Turn 1 settles: exactly ONE queued message becomes turn 2.
        feedDroidTurn(process, delta: "answer one")
        let sawSecond = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        XCTAssertTrue(sawSecond)
        XCTAssertEqual(session.transcript.count, 2)
        XCTAssertEqual(session.transcript[1].question, "first follow-up")
        XCTAssertEqual(pendingTexts(session), ["second follow-up"], "drain must be one per settle")

        // Turn 2 settles: the last one becomes turn 3.
        feedDroidTurn(process, delta: "answer two")
        let sawThird = await waitForSession { writtenCount(process, containing: "add_user_message") >= 3 }
        XCTAssertTrue(sawThird)
        XCTAssertEqual(session.transcript.count, 3)
        XCTAssertEqual(session.transcript[2].question, "second follow-up")
        XCTAssertTrue(session.pending.isEmpty)

        feedDroidTurn(process, delta: "answer three")
        _ = await waitForSession { session.transcript[2].status == .completed }
        XCTAssertEqual(launcher.count, 1, "chained drains relaunched the CLI")
    }

    func testDroidSubmitWhileRunningPendsAndAutoSendsAsNextTurn() async {
        // Droid has no usable wire-steer path (its queued messages run as an
        // unreachable engine-initiated turn), so the default intent holds
        // the message and sends it through the normal pipeline on settle.
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "long running question"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")

        session.prompt = "what did you find?"
        session.submit()
        XCTAssertEqual(session.transcript.count, 1, "steering must not append a turn")
        XCTAssertTrue(session.prompt.isEmpty)
        XCTAssertEqual(pendingTexts(session), ["what did you find?"])
        XCTAssertEqual(session.pending.first?.mode, .queued)
        XCTAssertFalse(
            process.written.joined().contains("what did you find?"),
            "droid steering must not write mid-turn bytes the engine cannot answer"
        )

        // Turn 1 settles -> the pending message auto-sends as turn 2.
        feedDroidTurn(process, delta: "answer one")
        let sawSecondMessage = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        XCTAssertTrue(sawSecondMessage, "pending message never auto-sent")
        XCTAssertTrue(session.transcript.last?.question == "what did you find?")
        XCTAssertEqual(session.transcript.count, 2)
        XCTAssertEqual(session.transcript[0].status, .completed)
        XCTAssertEqual(session.transcript[1].status, .running)

        feedDroidTurn(process, delta: "answer two")
        _ = await waitForSession { session.transcript[1].status == .completed }
        XCTAssertEqual(session.transcript[1].answer, "answer two")
        XCTAssertTrue(session.pending.isEmpty)
        XCTAssertEqual(launcher.count, 1, "auto-send relaunched the CLI")
    }

    func testQueuedMessagePreservesImagesAcrossSettle() async {
        // A message typed while a turn streams must carry its images into
        // the auto-sent follow-up. Without the images field on
        // PendingMessage the queued path discards them and the next turn
        // sends text only — worst case asking the agent to “look at the
        // attached image(s)” that were never attached.
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "long running question"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")

        let image = AttachedImage(
            id: UUID(),
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            mediaType: "image/png",
            filename: "diagram.png"
        )
        session.attach(images: [image])
        session.prompt = "explain this diagram"
        session.submit(.queue)
        XCTAssertTrue(session.images.isEmpty, "composer should empty once queued")
        XCTAssertEqual(pendingTexts(session), ["explain this diagram"])
        XCTAssertEqual(session.pending.first?.images, [image], "queued message must retain its images")

        // Settle drains the queued message as turn 2 — the images must
        // travel into the new turn's request, not vanish.
        feedDroidTurn(process, delta: "answer one")
        let sawSecond = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        XCTAssertTrue(sawSecond, "queued message never auto-sent")
        XCTAssertEqual(session.transcript.count, 2)
        XCTAssertEqual(session.transcript[1].question, "explain this diagram")
        XCTAssertEqual(session.transcript[1].images, [image], "follow-up turn lost the queued images")

        feedDroidTurn(process, delta: "answer two")
        _ = await waitForSession { session.transcript[1].status == .completed }
    }

    func testQueuedImageOnlyMessageUsesPlaceholderPrompt() async {
        // Attaching an image with no text stores the placeholder prompt so
        // the turn is sent asking the agent to look at images that ARE
        // attached — not the old bug where the placeholder survived but
        // the images were dropped.
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "long running question"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")

        let image = AttachedImage(
            id: UUID(),
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            mediaType: "image/png",
            filename: "photo.png"
        )
        session.attach(images: [image])
        session.submit(.queue)
        XCTAssertEqual(session.pending.first?.text, "Look at the attached image(s).")
        XCTAssertEqual(session.pending.first?.images, [image])

        feedDroidTurn(process, delta: "answer")
        _ = await waitForSession { session.transcript.count == 2 }
        XCTAssertEqual(session.transcript[1].question, "Look at the attached image(s).")
        XCTAssertEqual(session.transcript[1].images, [image])

        feedDroidTurn(process, delta: "done")
        _ = await waitForSession { session.transcript[1].status == .completed }
    }

    func testInterruptKeepsPendingMessageQueuedUntilSettle() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "long running question"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")

        session.prompt = "follow-up anyway"
        session.submit(.queue)
        XCTAssertEqual(pendingTexts(session), ["follow-up anyway"])

        // The interrupt stops the turn, not the queued intent: settling the
        // interrupted turn auto-sends the pending message as the next one.
        session.interruptTurn()
        XCTAssertEqual(session.transcript[0].status, .interrupted)
        XCTAssertEqual(session.transcript.count, 2)
        XCTAssertEqual(session.transcript[1].question, "follow-up anyway")
        XCTAssertEqual(session.phase, .running)
        let sawSecondMessage = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        XCTAssertTrue(sawSecondMessage)
        feedDroidTurn(process, delta: "done anyway")
        _ = await waitForSession { session.transcript[1].status == .completed }
        XCTAssertTrue(session.pending.isEmpty)
    }

    // MARK: Conversation archive and session title (plan 008 Phase 8)

    func testConversationArchiveGrowsAcrossTurns() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "what is a pelican?"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")
        feedDroidTurn(process, delta: "a big bird")
        _ = await waitForSession { session.transcript.first?.status == .completed }

        // One archive file exists after turn 1 and both the turn and the
        // mirror point at it.
        _ = await waitForSession { session.archiveURL != nil }
        let firstURL = session.archiveURL
        XCTAssertNotNil(firstURL)
        XCTAssertEqual(session.transcript[0].archiveURL, firstURL)

        session.prompt = "and its wingspan?"
        session.submit()
        _ = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        feedDroidTurn(process, delta: "about three metres")
        _ = await waitForSession { session.transcript.count == 2 && session.transcript[1].status == .completed }

        // The SAME file was rewritten with both turns.
        XCTAssertEqual(session.archiveURL, firstURL, "turn 2 spawned a second archive file")
        XCTAssertEqual(session.transcript[0].archiveURL, firstURL)
        XCTAssertEqual(session.transcript[1].archiveURL, firstURL)
        let body = (try? String(contentsOf: firstURL!, encoding: .utf8)) ?? ""
        XCTAssertTrue(body.contains("## Turn 1"))
        XCTAssertTrue(body.contains("what is a pelican?"))
        XCTAssertTrue(body.contains("a big bird"))
        XCTAssertTrue(body.contains("## Turn 2"))
        XCTAssertTrue(body.contains("about three metres"))
    }

    func testDroidSessionTitleReachesHeaderAndArchiveName() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "help"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")

        // Droid names the session mid-turn; the raw notification must reach
        // the session even while a turn is live.
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"notification":{"type":"session_title_updated","title":"Fix the login bug!"}}}"#)
        _ = await waitForSession { session.sessionTitle == "Fix the login bug!" }
        XCTAssertEqual(session.sessionTitle, "Fix the login bug!")

        feedDroidTurn(process, delta: "ok")
        _ = await waitForSession { session.transcript.first?.status == .completed }
        _ = await waitForSession { session.archiveURL != nil }

        // The archive filename derives from the title.
        let name = session.archiveURL?.lastPathComponent ?? ""
        XCTAssertTrue(name.hasPrefix("droid-Fix-the-login-bug"), "unexpected archive name: \(name)")
        let body = (try? String(contentsOf: session.archiveURL!, encoding: .utf8)) ?? ""
        XCTAssertTrue(body.contains("- Title: Fix the login bug!"))
    }

    func testPiSessionNamedFromFirstQuestion() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.prompt = "explain the visitor pattern please"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        feedPiTurn(process, delta: "sure")
        _ = await waitForSession { session.transcript.first?.status == .completed }

        // Pi doesn't push titles; AskDroid derives one from the first
        // question and pushes it via set_session_name.
        XCTAssertEqual(session.sessionTitle, "explain the visitor pattern please")
        let sawName = await waitForWritten(process, contains: #""type":"set_session_name""#)
        XCTAssertTrue(sawName, "set_session_name never sent")
        XCTAssertTrue(process.written.joined().contains(#""name":"explain the visitor pattern please""#))
    }

    // MARK: Idle session expiry (operator fix batch)

    func testIdleSessionTimeoutIsSixtyMinutes() {
        XCTAssertEqual(AskSession.idleSessionTimeout, 60 * 60)
    }

    func testPresenceKeepsIdleSessionAlive() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.idleSessionTimeoutOverride = 0.4
        session.isExpanded = true
        session.prompt = "first"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")
        feedDroidTurn(process, delta: "done")
        _ = await waitForSession { session.transcript.first?.status == .completed }

        // Simulate an operator around for well over the timeout window:
        // typing (the view forwards prompt changes as presence) and a
        // panel summon. Without resets the session would close at 0.4 s.
        for _ in 0..<8 {
            session.prompt = "typing \(UUID().uuidString)"
            session.touchPresence()
            if process.terminated { break }
            try? await Task.sleep(for: .milliseconds(100))
            XCTAssertFalse(process.terminated, "presence did not reset the idle clock")
        }
        session.present()
        XCTAssertFalse(process.terminated, "summoning the panel killed the session")

        // Once presence stops, expiry closes the session.
        try? await Task.sleep(for: .milliseconds(700))
        let closed = await waitForSession { process.terminated }
        XCTAssertTrue(closed, "idle session was never closed after presence stopped")
    }

    func testIdleExpiryInsertsFreshSessionMarkerAndNextTurnCompletes() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "what is a pelican?"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")
        feedDroidTurn(process, delta: "a big bird")
        _ = await waitForSession { session.transcript.first?.status == .completed }
        _ = await waitForSession { session.archiveURL != nil }

        // The idle timer fires.
        await session.expireIdleSessionForTesting()
        let closed = await waitForSession { process.terminated }
        XCTAssertTrue(closed, "expired session was not closed")

        // The follow-up starts fresh: the marker row comes first, then the
        // turn — no pretended continuity.
        session.prompt = "and its wingspan?"
        session.submit()
        XCTAssertEqual(session.transcript.count, 3)
        XCTAssertEqual(session.transcript[1].kind, .sessionBreak)
        XCTAssertEqual(session.transcript[1].question, AskSession.sessionBreakNotice)
        XCTAssertEqual(session.transcript[2].question, "and its wingspan?")
        XCTAssertEqual(session.transcript[2].status, .running)

        // A brand-new CLI serves the follow-up.
        let freshLaunched = await waitForSession { launcher.count >= 2 }
        XCTAssertTrue(freshLaunched, "follow-up did not relaunch after idle expiry")
        let fresh = launcher.processes[1]
        feedDroidInit(fresh)
        _ = await waitForWritten(fresh, contains: "add_user_message")
        feedDroidTurn(fresh, delta: "about three metres")
        _ = await waitForSession { session.transcript[2].status == .completed }
        XCTAssertEqual(session.transcript[2].answer, "about three metres")

        // The archive records real turns only — the marker stays out.
        _ = await waitForSession { session.archiveURL != nil }
        let body = (try? String(contentsOf: session.archiveURL!, encoding: .utf8)) ?? ""
        XCTAssertTrue(body.contains("## Turn 1"))
        XCTAssertTrue(body.contains("what is a pelican?"))
        XCTAssertTrue(body.contains("## Turn 2"))
        XCTAssertTrue(body.contains("about three metres"))
        XCTAssertFalse(body.contains(AskSession.sessionBreakNotice), "marker leaked into the archive")
    }
}

final class SettingsStoreTests: XCTestCase {
    /// Ephemeral suite so `swift test` never reads or writes the app's real
    /// UserDefaults.
    private func freshSuite() -> UserDefaults {
        let name = "AskDroidTests-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        return suite
    }

    func testDefaultEngineIsPi() {
        XCTAssertEqual(AppSettings.default.engine, .pi)
    }

    func testSettingsStoreRoundTrip() {
        let suite = freshSuite()
        var settings = AppSettings.default
        settings.engine = .droid
        settings.droidPath = "/custom/droid"
        settings.piPath = "/custom/pi"
        settings.reasoning = .xhigh
        SettingsStore.save(settings, to: suite)

        let loaded = SettingsStore.load(from: suite)
        XCTAssertEqual(loaded.engine, .droid)
        XCTAssertEqual(loaded.droidPath, "/custom/droid")
        XCTAssertEqual(loaded.piPath, "/custom/pi")
        XCTAssertEqual(loaded.reasoning, .xhigh)
    }

    func testLoadWithoutSavedEngineUsesDefault() {
        let suite = freshSuite()
        let loaded = SettingsStore.load(from: suite)
        XCTAssertEqual(loaded.engine, .pi)
    }

    func testReasoningSupersetMapping() {
        XCTAssertEqual(ReasoningSetting.off.piProtocolValue, "off")
        XCTAssertNil(ReasoningSetting.off.droidProtocolValue)

        XCTAssertEqual(ReasoningSetting.minimal.piProtocolValue, "minimal")
        XCTAssertNil(ReasoningSetting.minimal.droidProtocolValue)

        XCTAssertEqual(ReasoningSetting.low.piProtocolValue, "low")
        XCTAssertEqual(ReasoningSetting.low.droidProtocolValue, "low")

        XCTAssertEqual(ReasoningSetting.medium.piProtocolValue, "medium")
        XCTAssertEqual(ReasoningSetting.medium.droidProtocolValue, "medium")

        XCTAssertEqual(ReasoningSetting.high.piProtocolValue, "high")
        XCTAssertEqual(ReasoningSetting.high.droidProtocolValue, "high")

        XCTAssertEqual(ReasoningSetting.xhigh.piProtocolValue, "xhigh")
        XCTAssertNil(ReasoningSetting.xhigh.droidProtocolValue)

        XCTAssertEqual(ReasoningSetting.max.piProtocolValue, "max")
        XCTAssertNil(ReasoningSetting.max.droidProtocolValue)

        XCTAssertNil(ReasoningSetting.defaultLevel.piProtocolValue)
        XCTAssertNil(ReasoningSetting.defaultLevel.droidProtocolValue)
    }
}

final class PiEngineStateMachineTests: XCTestCase {
    private static func makeSettings() -> AppSettings {
        var s = AppSettings.default
        s.engine = .pi
        s.piPath = "/tmp/pi"
        return s
    }

    func testPromptParamsFormat() {
        let image = AttachedImage(
            id: UUID(),
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            mediaType: "image/png",
            filename: "paste.png"
        )
        let request = EngineRequest(
            prompt: "what is in this?",
            images: [image],
            settings: Self.makeSettings()
        )
        let params = PiEngine.promptParams(id: "7", from: request)
        XCTAssertEqual(params["id"] as? String, "7")
        XCTAssertEqual(params["type"] as? String, "prompt")
        XCTAssertEqual(params["message"] as? String, "what is in this?")
        let images = params["images"] as? [[String: Any]]
        XCTAssertEqual(images?.count, 1)
        XCTAssertEqual(images?.first?["type"] as? String, "image")
        XCTAssertEqual(images?.first?["mimeType"] as? String, "image/png")
        XCTAssertNotNil(images?.first?["data"] as? String)
    }

    func testPiHappyPathStreamingAndSettled() async {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let answers = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var settings = Self.makeSettings()
        settings.answersDirectory = answers.path

        let driver = Task.detached {
            await waitForProcesses(launcher, count: 1)
            let process = launcher.processes[0]
            process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
            process.feedStdout(#"{"type":"agent_start"}"#)
            process.feedStdout(#"{"type":"message_start","message":{"role":"assistant","model":"claude-3-5-sonnet-20241022","provider":"anthropic"}}"#)
            try? await Task.sleep(for: .milliseconds(50))
            process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Hello "}}"#)
            process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"from Pi!"}}"#)
            process.feedStdout(#"{"type":"message_update","usage":{"input":12,"output":8}}"#)
            process.feedStdout(#"{"type":"agent_settled"}"#)
            process.closeStdout()
            process.closeStderr()
            process.setExit(0)
        }

        await runEngine(engine, request: EngineRequest(prompt: "hi", images: [], settings: settings), box: box)
        await driver.value

        let textDeltas = box.snapshot().compactMap { event -> String? in
            if case .textDelta(_, let text) = event { return text }
            return nil
        }
        XCTAssertEqual(textDeltas.joined(), "Hello from Pi!")

        let result = box.snapshot().compactMap { event -> EngineResult? in
            if case .completed(_, let r) = event { return r }
            return nil
        }.last
        XCTAssertEqual(result?.text, "Hello from Pi!")
        XCTAssertEqual(result?.model, "claude-3-5-sonnet-20241022")
        XCTAssertEqual(result?.tokenUsage?.inputTokens, 12)
        XCTAssertEqual(result?.tokenUsage?.outputTokens, 8)
        // Archiving is conversation-level since plan 008 Phase 8.
        XCTAssertNil(result?.archiveURL)
        try? FileManager.default.removeItem(at: answers)
    }

    func testPiThinkingDeltasEmitted() async {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()

        let driver = Task.detached {
            await waitForProcesses(launcher, count: 1)
            let process = launcher.processes[0]
            process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
            process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","delta":"thinking hard..."}}"#)
            process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"answer"}}"#)
            process.feedStdout(#"{"type":"agent_settled"}"#)
            process.closeStdout()
            process.closeStderr()
            process.setExit(0)
        }

        await runEngine(engine, request: EngineRequest(prompt: "hi", images: [], settings: Self.makeSettings()), box: box)
        await driver.value

        let thinking = box.snapshot().compactMap { event -> String? in
            if case .thinking(_, let t) = event { return t }
            return nil
        }
        XCTAssertEqual(thinking.joined(), "thinking hard...")
    }

    func testPiToolExecutionActivity() async {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()

        let driver = Task.detached {
            await waitForProcesses(launcher, count: 1)
            let process = launcher.processes[0]
            process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
            process.feedStdout(#"{"type":"tool_execution_start","toolName":"read","args":{"path":"foo.swift"}}"#)
            process.feedStdout(#"{"type":"tool_execution_end","toolName":"read","result":{},"isError":false}"#)
            process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"done"}}"#)
            process.feedStdout(#"{"type":"agent_settled"}"#)
            process.closeStdout()
            process.closeStderr()
            process.setExit(0)
        }

        await runEngine(engine, request: EngineRequest(prompt: "hi", images: [], settings: Self.makeSettings()), box: box)
        await driver.value

        let activities = box.snapshot().compactMap { event -> String? in
            if case .activity(_, let a) = event { return a }
            return nil
        }
        XCTAssertTrue(activities.contains("Reading files…"))
    }

    func testPiPromptRejectedEmitsFailure() async throws {
        // Persistent session: a rejected prompt ends the turn immediately
        // (no agent_settled follows a rejection) and the process survives
        // for the next turn.
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":false,"error":"Invalid model name"}"#)
        await send1.value

        let failures = box.snapshot().compactMap { event -> String? in
            if case .failed(let id, let m) = event, id == turn1 { return m }
            return nil
        }
        XCTAssertEqual(failures, ["Invalid model name"])
        XCTAssertFalse(process.terminated, "prompt rejection must not kill the process")
        XCTAssertEqual(launcher.count, 1)

        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(EngineRequest(prompt: "again", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        feedTurn(process, deltas: ["recovered"])
        await send2.value
        XCTAssertFalse(process.terminated)
        await engine.close(handle)
    }

    func testPiExtensionErrorEmitsFailure() async throws {
        // Persistent session: extension_error fails the turn at
        // agent_settled (not via process exit) and the process survives.
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"extension_error","error":"Hook error in session"}"#)
        try? await Task.sleep(for: .milliseconds(150))
        let failuresBeforeSettled = box.snapshot().compactMap { event -> String? in
            if case .failed(let id, let m) = event, id == turn1 { return m }
            return nil
        }
        XCTAssertTrue(failuresBeforeSettled.isEmpty, "extension_error must not fail before agent_settled: \(failuresBeforeSettled)")
        process.feedStdout(#"{"type":"agent_settled"}"#)
        await send1.value

        let failures = box.snapshot().compactMap { event -> String? in
            if case .failed(let id, let m) = event, id == turn1 { return m }
            return nil
        }
        XCTAssertEqual(failures, ["Hook error in session"])
        XCTAssertFalse(process.terminated, "extension_error must not kill the process")

        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(EngineRequest(prompt: "again", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        feedTurn(process, deltas: ["recovered"])
        await send2.value
        await engine.close(handle)
    }

    func testPiAutoRetryEndFailureEmitsError() async {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()

        let driver = Task.detached {
            await waitForProcesses(launcher, count: 1)
            let process = launcher.processes[0]
            process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
            process.feedStdout(#"{"type":"auto_retry_start","attempt":1,"maxAttempts":3,"errorMessage":"503 overloaded"}"#)
            process.feedStdout(#"{"type":"auto_retry_end","success":false,"finalError":"503 overloaded"}"#)
            process.feedStdout(#"{"type":"agent_settled"}"#)
            process.closeStdout()
            process.closeStderr()
            process.setExit(1)
        }

        await runEngine(engine, request: EngineRequest(prompt: "hi", images: [], settings: Self.makeSettings()), box: box)
        await driver.value

        let failure = box.snapshot().compactMap { event -> String? in
            if case .failed(_, let m) = event { return m }
            return nil
        }.last
        XCTAssertEqual(failure, "503 overloaded")
    }

    func testPiCancelMidRunSendsAbort() async {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let runID = UUID()

        let driver = Task.detached {
            await waitForProcesses(launcher, count: 1)
            await engine.cancel(runID: runID)
        }

        await runEngine(
            engine,
            request: EngineRequest(prompt: "hi", images: [], settings: Self.makeSettings()),
            runID: runID,
            box: box
        )
        await driver.value

        XCTAssertEqual(launcher.processes.count, 1)
        XCTAssertTrue(launcher.processes[0].terminated)
        let written = launcher.processes[0].written.joined()
        XCTAssertTrue(written.contains(#""type":"abort"#))
        let failure = box.snapshot().compactMap { event -> String? in
            if case .failed(_, let m) = event { return m }
            return nil
        }.last
        XCTAssertEqual(failure, EngineError.cancelled.localizedDescription)
    }

    func testPiAuthErrorOnStderr() async throws {
        // Persistent session: mid-turn stderr auth marks the turn but does
        // not terminate; the failure lands at agent_settled.
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStderr("503: auth_unavailable: no auth available")
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(process.terminated, "stderr auth must not terminate mid-turn")
        process.feedStdout(#"{"type":"agent_settled"}"#)
        await send1.value

        let failures = box.snapshot().compactMap { event -> String? in
            if case .failed(let id, let m) = event, id == turn1 { return m }
            return nil
        }
        XCTAssertEqual(failures, [EngineError.notAuthenticated(Engine.pi).localizedDescription])

        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(EngineRequest(prompt: "again", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        feedTurn(process, deltas: ["recovered"])
        await send2.value
        await engine.close(handle)
    }

    // MARK: Multi-turn on one process

    private static func makeMultiTurnSettings() -> AppSettings {
        var settings = AppSettings.default
        settings.engine = .pi
        settings.piPath = "/tmp/pi"
        settings.answersDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).path
        return settings
    }

    /// Feeds a correlated get_session_stats response: waits for the
    /// engine request write, extracts its id, replies with that id.
    private func feedStatsResponse(
        _ process: MockProcess,
        occurrence: Int,
        tokens: Int?,
        window: Int?
    ) async {
        _ = await waitFor { writtenCount(process, containing: "get_session_stats") >= occurrence }
        let lines = process.written.filter { $0.contains("get_session_stats") }
        guard let line = lines.last,
              let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let id = object["id"] as? String else {
            XCTFail("no get_session_stats request id")
            return
        }
        let tokensJSON = tokens.map(String.init) ?? "null"
        let windowJSON = window.map(String.init) ?? "null"
        let response = "{\"id\":\"" + id + "\",\"type\":\"response\",\"command\":\"get_session_stats\",\"success\":true,\"data\":{\"contextUsage\":{\"tokens\":" + tokensJSON + ",\"contextWindow\":" + windowJSON + "}}}"
        process.feedStdout(response)
    }
    private func feedTurn(
        _ process: MockProcess,
        deltas: [String],
        statsResponse: String? = nil
    ) {
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        for delta in deltas {
            process.feedStdout(
                #"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"\#(delta)"}}"#
            )
        }
        process.feedStdout(#"{"type":"agent_settled"}"#)
        if let statsResponse {
            process.feedStdout(statsResponse)
        }
    }

    func testPiServesTwoTurnsOnOneProcess() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()

        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        await waitForWritten(process, contains: #""type":"prompt""#)
        feedTurn(process, deltas: ["Hello ", "from Pi!"])
        await send1.value
        await feedStatsResponse(process, occurrence: 1, tokens: 60000, window: 200000)

        // Turn 2 rides the same process.
        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(EngineRequest(prompt: "two", images: [], settings: settings), turnID: turn2, to: handle)
        }
        let sawSecondPrompt = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        XCTAssertTrue(sawSecondPrompt, "second turn never sent a prompt")
        // Null contextUsage fields right after compaction must not emit.
        feedTurn(process, deltas: ["World"])
        await send2.value
        await feedStatsResponse(process, occurrence: 2, tokens: nil, window: 200000)

        XCTAssertEqual(launcher.count, 1, "a second CLI process was launched")
        XCTAssertFalse(process.terminated, "process was killed between turns")

        let completions = box.snapshot().compactMap { event -> (UUID, String)? in
            if case .completed(let id, let result) = event { return (id, result.text) }
            return nil
        }
        XCTAssertEqual(completions.map(\.1), ["Hello from Pi!", "World"])
        XCTAssertEqual(completions.map(\.0), [turn1, turn2])

        let stats = box.snapshot().compactMap { event -> (Int, Int)? in
            if case .contextStats(let used, let limit) = event { return (used, limit) }
            return nil
        }
        XCTAssertEqual(stats.count, 1)
        XCTAssertEqual(stats.first?.0, 60000)
        XCTAssertEqual(stats.first?.1, 200000)
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: settings.answersDirectory))
        await engine.close(handle)
    }

    func testPiAbortKeepsProcessAlive() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()

        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        await waitForWritten(process, contains: #""type":"prompt""#)

        let interruptTask = Task { await engine.interrupt(handle) }
        _ = await waitForWritten(process, contains: #""type":"clear_queue""#)
        let clearID = requestID(process, containing: #""type":"clear_queue""#)
        process.feedStdout("{\"id\":\"\(clearID ?? "")\",\"type\":\"response\",\"command\":\"clear_queue\",\"success\":true,\"data\":{\"steering\":[],\"followUp\":[]}}")
        _ = await waitForWritten(process, contains: #""type":"abort""#)
        let abortID = requestID(process, containing: #""type":"abort""#)
        process.feedStdout("{\"id\":\"\(abortID ?? "")\",\"type\":\"response\",\"command\":\"abort\",\"success\":true}")
        process.feedStdout(#"{"type":"agent_settled","aborted":true}"#)
        await interruptTask.value

        // Abort is protocol bytes, not a kill; clear_queue precedes abort.
        let joinedWrites = process.written.joined(separator: "\n")
        if let clearRange = joinedWrites.range(of: "clear_queue"), let abortRange = joinedWrites.range(of: #""type":"abort""#) {
            XCTAssertTrue(clearRange.lowerBound < abortRange.lowerBound, "clear_queue must be written before abort")
        } else {
            XCTFail("missing clear_queue/abort writes: \(process.written)")
        }
        XCTAssertFalse(process.terminated, "interrupt terminated the process")
        await send1.value

        let interruptions = box.snapshot().compactMap { event -> UUID? in
            if case .interrupted(let id) = event { return id }
            return nil
        }
        XCTAssertEqual(interruptions, [turn1])
        XCTAssertEqual(launcher.count, 1)
        await engine.close(handle)
    }

    /// Wire steering (plan 008 Phase 7): a queued prompt must carry
    /// streamingBehavior "steer", and Pi's queue_update must surface as
    /// .queueChanged.
    func testPiSteerWritesStreamingBehaviorAndSurfacesQueueUpdate() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()

        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)

        // Steer while turn 1 streams.
        try await engine.queue(EngineRequest(prompt: "look at the logs", images: [], settings: settings), to: handle)
        let sawSteer = await waitForWritten(process, contains: #""streamingBehavior":"steer""#)
        XCTAssertTrue(sawSteer, "queued prompt missing streamingBehavior")

        process.feedStdout(#"{"id":"2","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"queue_update","steering":["look at the logs"],"followUp":["then summarize"]}"#)
        let sawQueueUpdate = await waitFor {
            box.snapshot().contains { event in
                if case .queueChanged = event { return true }
                return false
            }
        }
        XCTAssertTrue(sawQueueUpdate, "queue_update never surfaced as .queueChanged")
        let queues = box.snapshot().compactMap { event -> [String]? in
            if case .queueChanged(let messages) = event { return messages }
            return nil
        }
        XCTAssertEqual(queues.last, ["look at the logs", "then summarize"])

        // A rejected steer must not tear down the running turn.
        try await engine.queue(EngineRequest(prompt: "second steer", images: [], settings: settings), to: handle)
        _ = await waitForWritten(process, contains: "second steer")
        process.feedStdout(#"{"id":"3","type":"response","command":"prompt","success":false,"error":"nope"}"#)
        try? await Task.sleep(for: .milliseconds(150))
        process.feedStdout(#"{"type":"agent_settled"}"#)
        await send1.value

        XCTAssertFalse(process.terminated, "a rejected steer killed the session")
        let failures = box.snapshot().compactMap { event -> String? in
            if case .failed(_, let message) = event { return message }
            return nil
        }
        XCTAssertTrue(failures.isEmpty, "steer rejection surfaced as a turn failure: \(failures)")
        await engine.close(handle)
    }

    /// The contextUsage flip the operator saw (922k → 262k mid-conversation)
    /// is Pi switching its reported window (it mirrors the active model, per
    /// rpc.md). Our contract: parse exactly `data.contextUsage`'s
    /// tokens/contextWindow, omit on nulls/absence, and replace each new
    /// reading wholesale — never merge one turn's tokens with another
    /// turn's window.
    func testPiContextStatsParsesDocumentedShapeAndReplacesWholesale() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()

        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        await waitForWritten(process, contains: #""type":"prompt""#)
        feedTurn(process, deltas: ["one"])
        await send1.value

        // Documented shape, correlated with the post-turn stats request.
        await feedStatsResponse(process, occurrence: 1, tokens: 11400, window: 922000)
        var sawStats = await waitFor {
            box.snapshot().contains { if case .contextStats = $0 { return true }; return false }
        }
        XCTAssertTrue(sawStats)
        // A different window next turn replaces the pair wholesale.
        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(EngineRequest(prompt: "two", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        feedTurn(process, deltas: ["two"])
        await send2.value
        await feedStatsResponse(process, occurrence: 2, tokens: 11400, window: 262144)
        sawStats = await waitFor {
            box.snapshot().compactMap { event -> Bool in
                if case .contextStats(let used, let limit) = event { return used == 11_400 && limit == 262_144 }
                return false
            }.contains(true)
        }
        XCTAssertTrue(sawStats, "new window never landed")

        let stats = box.snapshot().compactMap { event -> String? in
            if case .contextStats(let used, let limit) = event { return "\(used)/\(limit)" }
            return nil
        }
        XCTAssertEqual(stats, ["11400/922000", "11400/262144"], "pairs must be atomic, never field-merged")

        // Null fields right after compaction emit nothing…
        let beforeNulls = stats.count
        // Turn 3: null fields right after compaction emit nothing.
        let turn3 = UUID()
        let send3 = Task.detached {
            await engine.send(EngineRequest(prompt: "three", images: [], settings: settings), turnID: turn3, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 3 }
        feedTurn(process, deltas: ["three"])
        await send3.value
        await feedStatsResponse(process, occurrence: 3, tokens: nil, window: 262144)
        // Turn 4: a response without contextUsage emits nothing either.
        let turn4 = UUID()
        let send4 = Task.detached {
            await engine.send(EngineRequest(prompt: "four", images: [], settings: settings), turnID: turn4, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 4 }
        feedTurn(process, deltas: ["four"])
        await send4.value
        _ = await waitFor { writtenCount(process, containing: "get_session_stats") >= 4 }
        let statsLines4 = process.written.filter { $0.contains("get_session_stats") }
        if let line4 = statsLines4.last,
           let obj4 = (try? JSONSerialization.jsonObject(with: Data(line4.utf8))) as? [String: Any],
           let id4 = obj4["id"] as? String {
            process.feedStdout("{\"id\":\"" + id4 + "\",\"type\":\"response\",\"command\":\"get_session_stats\",\"success\":true,\"data\":{\"sessionId\":\"x\"}}")
        } else {
            XCTFail("no fourth stats request id")
        }
        // …and a response without contextUsage emits nothing either.
        process.feedStdout(
            #"{"type":"response","command":"get_session_stats","success":true,"data":{"sessionId":"x"}}"#
        )
        try? await Task.sleep(for: .milliseconds(150))
        let afterGaps = box.snapshot().compactMap { event -> String? in
            if case .contextStats(let used, let limit) = event { return "\(used)/\(limit)" }
            return nil
        }
        XCTAssertEqual(afterGaps.count, beforeNulls, "null or absent contextUsage must not emit")

        await engine.close(handle)
    }

    func testPiNewSessionClearsContextWithoutRelaunch() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()

        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        await waitForWritten(process, contains: #""type":"prompt""#)
        feedTurn(process, deltas: ["First"])
        await send1.value

        // Reset clears context in-process: new_session bytes, no relaunch.
        // The reset only completes once pi confirms (cancelled:false).
        let resetTask = Task { await engine.reset(handle) }
        _ = await waitForWritten(process, contains: #""type":"new_session""#)
        let resetID = requestID(process, containing: #""type":"new_session""#)
        process.feedStdout("{\"id\":\"\(resetID ?? "")\",\"type\":\"response\",\"command\":\"new_session\",\"success\":true,\"data\":{\"cancelled\":false}}")
        let resetOK = await resetTask.value
        XCTAssertTrue(resetOK)
        XCTAssertTrue(process.written.joined().contains(#""type":"new_session""#))
        XCTAssertEqual(launcher.count, 1, "reset relaunched the CLI")
        XCTAssertFalse(process.terminated, "reset killed the process")

        // The session is still usable after the reset.
        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(EngineRequest(prompt: "two", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        feedTurn(process, deltas: ["Second"])
        await send2.value

        let completions = box.snapshot().compactMap { event -> String? in
            if case .completed(_, let result) = event { return result.text }
            return nil
        }
        XCTAssertEqual(completions, ["First", "Second"])
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: settings.answersDirectory))
        await engine.close(handle)
    }

    // MARK: RPC lifecycle (termination policy, confirmed abort/reset, timeout)

    private func failures(for turnID: UUID, in box: EventBox) -> [String] {
        box.snapshot().compactMap { event -> String? in
            if case .failed(let id, let m) = event, id == turnID { return m }
            return nil
        }
    }

    private func interruptions(for turnID: UUID, in box: EventBox) -> [UUID] {
        box.snapshot().compactMap { event -> UUID? in
            if case .interrupted(let id) = event, id == turnID { return id }
            return nil
        }
    }

    /// Answers a clear_queue write with an empty queue, then waits for abort.
    private func answerClearQueue(_ process: MockProcess, steering: [String] = []) async {
        _ = await waitForWritten(process, contains: #""type":"clear_queue""#)
        let clearID = requestID(process, containing: #""type":"clear_queue""#)
        let steeringJSON = steering.map { "\"" + $0 + "\"" }.joined(separator: ",")
        process.feedStdout("{\"id\":\"\(clearID ?? "")\",\"type\":\"response\",\"command\":\"clear_queue\",\"success\":true,\"data\":{\"steering\":[\(steeringJSON)],\"followUp\":[]}}")
    }

    private func answerAbort(_ process: MockProcess, settledAborted: Bool = true) async {
        _ = await waitForWritten(process, contains: #""type":"abort""#)
        let abortID = requestID(process, containing: #""type":"abort""#)
        if settledAborted {
            process.feedStdout(#"{"type":"agent_settled","aborted":true}"#)
        }
        process.feedStdout("{\"id\":\"\(abortID ?? "")\",\"type\":\"response\",\"command\":\"abort\",\"success\":true}")
    }

    func testPiStopReasonErrorThenSuccessfulRetryCompletes() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"503 overloaded"}}"#)
        process.feedStdout(#"{"type":"auto_retry_start","attempt":1,"maxAttempts":3,"errorMessage":"503 overloaded"}"#)
        process.feedStdout(#"{"type":"auto_retry_end","success":true,"attempt":1}"#)
        process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"recovered"}}"#)
        process.feedStdout(#"{"type":"agent_settled","aborted":false}"#)
        await send1.value
        let completions = box.snapshot().compactMap { event -> String? in
            if case .completed(_, let r) = event { return r.text }
            return nil
        }
        XCTAssertEqual(completions, ["recovered"])
        XCTAssertTrue(failures(for: turn1, in: box).isEmpty)
        XCTAssertFalse(process.terminated)
        await engine.close(handle)
    }

    func testPiStopReasonErrorWithoutRetryFailsAtSettled() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"bad key"}}"#)
        process.feedStdout(#"{"type":"agent_settled","aborted":false}"#)
        await send1.value
        XCTAssertEqual(failures(for: turn1, in: box), ["bad key"])
        XCTAssertFalse(process.terminated, "assistant error must not kill the process")

        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(EngineRequest(prompt: "again", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        feedTurn(process, deltas: ["recovered"])
        await send2.value
        XCTAssertEqual(launcher.count, 1)
        await engine.close(handle)
    }

    func testPiRetryCancelledDoesNotMaskInterrupt() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"auto_retry_start","attempt":1,"maxAttempts":3,"errorMessage":"503 overloaded"}"#)
        let interruptTask = Task { await engine.interrupt(handle) }
        await answerClearQueue(process)
        _ = await waitForWritten(process, contains: #""type":"abort""#)
        process.feedStdout(#"{"type":"auto_retry_end","success":false,"finalError":"Retry cancelled"}"#)
        await answerAbort(process)
        await interruptTask.value
        await send1.value
        XCTAssertEqual(interruptions(for: turn1, in: box), [turn1])
        XCTAssertTrue(failures(for: turn1, in: box).isEmpty, "Retry cancelled must not fail the turn: \(failures(for: turn1, in: box))")
        XCTAssertFalse(process.terminated)
        await engine.close(handle)
    }

    func testPiInterruptClearsQueueBeforeAbortAndRestoresText() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        // Steer a follow-up into the live turn.
        try await engine.queue(EngineRequest(prompt: "fix logs", images: [], settings: settings), to: handle)
        _ = await waitForWritten(process, contains: "streamingBehavior")
        let steerID = requestID(process, containing: "streamingBehavior")
        process.feedStdout("{\"id\":\"\(steerID ?? "")\",\"type\":\"response\",\"command\":\"prompt\",\"success\":true}")
        process.feedStdout(#"{"type":"queue_update","steering":["fix logs"],"followUp":[]}"#)

        let interruptTask = Task { await engine.interrupt(handle) }
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(interruptions(for: turn1, in: box).isEmpty, "interrupt must await confirmation")
        await answerClearQueue(process, steering: ["fix logs"])
        let restored = await waitFor {
            box.snapshot().contains { event in
                if case .queueRestored(let texts) = event { return texts == ["fix logs"] }
                return false
            }
        }
        XCTAssertTrue(restored, "cleared queue texts must surface as queueRestored")
        await answerAbort(process)
        await interruptTask.value
        await send1.value
        let joinedWrites = process.written.joined(separator: "\n")
        if let clearRange = joinedWrites.range(of: "clear_queue"), let abortRange = joinedWrites.range(of: #""type":"abort""#) {
            XCTAssertTrue(clearRange.lowerBound < abortRange.lowerBound)
        } else {
            XCTFail("missing clear/abort writes")
        }
        XCTAssertEqual(interruptions(for: turn1, in: box), [turn1])
        XCTAssertFalse(process.terminated)
        XCTAssertEqual(launcher.count, 1)
        await engine.close(handle)
    }

    func testPiTurnTimeoutAbortsAndFailsWithoutTerminating() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true }, turnTimeoutSeconds: 1, abortGraceSeconds: 2)
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"partial"}}"#)
        await answerClearQueue(process)
        await answerAbort(process)
        await send1.value
        XCTAssertEqual(failures(for: turn1, in: box), ["Pi did not finish in 10 minutes."])
        XCTAssertFalse(process.terminated, "confirmed timeout-abort must not terminate")

        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(EngineRequest(prompt: "again", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        feedTurn(process, deltas: ["recovered"])
        await send2.value
        await engine.close(handle)
    }

    func testPiTurnTimeoutTerminatesWhenAbortNeverResponds() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true }, turnTimeoutSeconds: 1, abortGraceSeconds: 2)
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        await answerClearQueue(process)
        _ = await waitForWritten(process, contains: #""type":"abort""#)
        // Never answer the abort: after grace the handle terminates pi.
        let terminated = await waitFor { process.terminated }
        XCTAssertTrue(terminated, "unconfirmed timeout-abort must terminate as last resort")
        await send1.value
        XCTAssertEqual(failures(for: turn1, in: box), ["Pi did not finish in 10 minutes."])
        await engine.close(handle)
    }

    func testPiTurnTimeoutDuringRetryDelay() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true }, turnTimeoutSeconds: 1, abortGraceSeconds: 2)
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"auto_retry_start","attempt":1,"maxAttempts":3,"errorMessage":"503 overloaded"}"#)
        await answerClearQueue(process)
        _ = await waitForWritten(process, contains: #""type":"abort""#)
        process.feedStdout(#"{"type":"auto_retry_end","success":false,"finalError":"Retry cancelled"}"#)
        await answerAbort(process)
        await send1.value
        XCTAssertEqual(failures(for: turn1, in: box), ["Pi did not finish in 10 minutes."])
        XCTAssertFalse(process.terminated)
        await engine.close(handle)
    }

    func testPiUnconfirmedInterruptKeepsProcess() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true }, abortGraceSeconds: 2)
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        let interruptTask = Task { await engine.interrupt(handle) }
        await answerClearQueue(process)
        _ = await waitForWritten(process, contains: #""type":"abort""#)
        await interruptTask.value
        await send1.value
        XCTAssertEqual(interruptions(for: turn1, in: box), [turn1])
        XCTAssertFalse(process.terminated, "unconfirmed interrupt must keep the process")
        await engine.close(handle)
    }

    func testPiResetCancelledKeepsContext() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        feedTurn(process, deltas: ["First"])
        await send1.value

        let resetTask = Task { await engine.reset(handle) }
        _ = await waitForWritten(process, contains: #""type":"new_session""#)
        let resetID = requestID(process, containing: #""type":"new_session""#)
        process.feedStdout("{\"id\":\"\(resetID ?? "")\",\"type\":\"response\",\"command\":\"new_session\",\"success\":true,\"data\":{\"cancelled\":true}}")
        let ok = await resetTask.value
        XCTAssertFalse(ok, "vetoed reset must report failure")
        XCTAssertFalse(process.terminated)
        XCTAssertEqual(launcher.count, 1)

        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(EngineRequest(prompt: "two", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { writtenCount(process, containing: #""type":"prompt""#) >= 2 }
        feedTurn(process, deltas: ["Second"])
        await send2.value
        await engine.close(handle)
    }

    func testPiResetFailureAndTimeoutReturnFalse() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true }, resetTimeoutSeconds: 1)
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]

        let resetTask = Task { await engine.reset(handle) }
        _ = await waitForWritten(process, contains: #""type":"new_session""#)
        let resetID = requestID(process, containing: #""type":"new_session""#)
        process.feedStdout("{\"id\":\"\(resetID ?? "")\",\"type\":\"response\",\"command\":\"new_session\",\"success\":false,\"error\":\"boom\"}")
        let resetOK = await resetTask.value
        XCTAssertFalse(resetOK)
        XCTAssertEqual(launcher.count, 1)
        XCTAssertFalse(process.terminated)

        // Timeout: no response at all -> false, no relaunch, no terminate.
        let resetTask2 = Task { await engine.reset(handle) }
        _ = await waitForWritten(process, contains: #""type":"new_session""#)
        let resetOK2 = await resetTask2.value
        XCTAssertFalse(resetOK2)
        XCTAssertFalse(process.terminated)
        await engine.close(handle)
    }

    func testPiResetWhileRunningSendsNewSessionOnly() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)

        let resetTask = Task { await engine.reset(handle) }
        _ = await waitForWritten(process, contains: #""type":"new_session""#)
        let writes = process.written.joined(separator: "\n")
        XCTAssertFalse(writes.contains("clear_queue"), "reset must not pre-abort with clear_queue")
        XCTAssertFalse(writes.contains(#""type":"abort""#), "reset must not pre-abort")
        process.feedStdout(#"{"type":"agent_settled","aborted":true}"#)
        let resetID = requestID(process, containing: #""type":"new_session""#)
        process.feedStdout("{\"id\":\"\(resetID ?? "")\",\"type\":\"response\",\"command\":\"new_session\",\"success\":true,\"data\":{\"cancelled\":false}}")
        let resetOK3 = await resetTask.value
        XCTAssertTrue(resetOK3)
        await send1.value
        XCTAssertEqual(interruptions(for: turn1, in: box), [turn1])
        await engine.close(handle)
    }

    func testPiTimeoutSettleRaceEmitsExactlyOneTerminalEvent() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true }, turnTimeoutSeconds: 1, abortGraceSeconds: 2)
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"almost"}}"#)
        try? await Task.sleep(for: .milliseconds(1050))
        process.feedStdout(#"{"type":"agent_settled","aborted":false}"#)
        await answerClearQueue(process)
        await answerAbort(process, settledAborted: false)
        await send1.value
        let terminals = box.snapshot().filter { event in
            switch event {
            case .completed(let id, _), .failed(let id, _), .interrupted(let id):
                return id == turn1
            default:
                return false
            }
        }
        XCTAssertEqual(terminals.count, 1, "exactly one terminal event expected: \(terminals)")
        await engine.close(handle)
    }

    func testStaleProcessExitDoesNotFailReplacementTurn() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let p1 = launcher.processes[0]
        p1.holdReaderEOF = true

        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(p1, contains: #""type":"prompt""#)
        feedTurn(p1, deltas: ["first"])
        await send1.value
        p1.setExit(1)
        let readersClosed = await waitFor { p1.readersAreClosed }
        XCTAssertTrue(readersClosed)

        // Replacement turn relaunches on a fresh process.
        let turn2 = UUID()
        let send2 = Task.detached {
            await engine.send(EngineRequest(prompt: "two", images: [], settings: settings), turnID: turn2, to: handle)
        }
        _ = await waitFor { launcher.count >= 2 }
        let p2 = launcher.processes[1]
        _ = await waitForWritten(p2, contains: #""type":"prompt""#)
        p2.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        p2.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"second"}}"#)

        // Release the old death-watch; its exit must be ignored.
        p1.closeStdout()
        p1.closeStderr()
        try? await Task.sleep(for: .milliseconds(750))
        XCTAssertTrue(failures(for: turn2, in: box).isEmpty, "stale exit must not fail the replacement turn")
        let endedEarly = box.snapshot().contains { event in
            if case .sessionEnded = event { return true }
            return false
        }
        XCTAssertFalse(endedEarly, "stale exit must not emit sessionEnded")

        p2.feedStdout(#"{"type":"agent_settled","aborted":false}"#)
        await send2.value
        let completions = box.snapshot().compactMap { event -> String? in
            if case .completed(let id, let r) = event, id == turn2 { return r.text }
            return nil
        }
        XCTAssertEqual(completions, ["second"])
        await engine.close(handle)
    }

    func testPiGetStateNoModelFailsResume() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let saved = SessionSummary(
            engine: .pi, reference: "/sessions/saved.jsonl", title: "Saved",
            firstPrompt: "earlier", lastActivity: Date(),
            workingDirectory: dir.path, messageCount: 4, isAvailable: true
        )
        let resuming = Task.detached {
            try await engine.resume(saved, settings: settings, onEvent: box.recorder())
        }
        await waitForProcesses(launcher, count: 1)
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: "get_state")
        let stateID = try XCTUnwrap(requestID(process, containing: "get_state"))
        let line = "{\"id\":\"" + stateID + "\",\"type\":\"response\",\"command\":\"get_state\",\"success\":true,\"data\":{\"sessionId\":\"s1\"}}"
        process.feedStdout(line)
        do {
            _ = try await resuming.value
            XCTFail("resume without a model must throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("without a model"), "unexpected error: \(error)")
        }
        XCTAssertTrue(process.terminated)
    }

    func testPiWriteLineThrowsAfterClose() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        await engine.close(handle)
        var threw = false
        do { try await handle.writeLine("{}") } catch { threw = true }
        XCTAssertTrue(threw, "writeLine on a closed session must throw")
    }

    func testPiQueueWithoutLiveTurnThrows() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        do {
            try await engine.queue(EngineRequest(prompt: "x", images: [], settings: settings), to: handle)
            XCTFail("queue with no live turn must throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("turn has ended"), "unexpected error: \(error)")
        }
        XCTAssertEqual(writtenCount(process, containing: "streamingBehavior"), 0)
        await engine.close(handle)
    }

    func testPiSteerRejectedSurfacesEvent() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: "prompt")
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        try await engine.queue(EngineRequest(prompt: "fix logs", images: [], settings: settings), to: handle)
        _ = await waitForWritten(process, contains: "streamingBehavior")
        let steerID = try XCTUnwrap(requestID(process, containing: "streamingBehavior"))
        let rejection = "{\"id\":\"" + steerID + "\",\"type\":\"response\",\"command\":\"prompt\",\"success\":false,\"error\":\"nope\"}"
        process.feedStdout(rejection)
        let rejected = await waitFor {
            box.snapshot().contains { event in
                if case .steerRejected(let text, let error) = event { return text == "fix logs" && error == "nope" }
                return false
            }
        }
        XCTAssertTrue(rejected, "steer rejection must surface as steerRejected")
        XCTAssertTrue(failures(for: turn1, in: box).isEmpty)
        process.feedStdout(#"{"type":"agent_settled","aborted":false}"#)
        await send1.value
        XCTAssertFalse(process.terminated)
        await engine.close(handle)
    }

    func testPiCompactionSurfacesWithoutEndingTurn() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: "prompt")
        process.feedStdout(#"{"id":"1","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"compaction_start","reason":"threshold"}"#)
        process.feedStdout(#"{"type":"compaction_end","result":{"tokensBefore":150000,"estimatedTokensAfter":32000},"aborted":false,"willRetry":false}"#)
        try? await Task.sleep(for: .milliseconds(150))
        let terminals = box.snapshot().filter { event in
            switch event {
            case .completed(let id, _), .failed(let id, _), .interrupted(let id): return id == turn1
            default: return false
            }
        }
        XCTAssertTrue(terminals.isEmpty, "compaction must not end the turn: \(terminals)")
        let logs = box.snapshot().compactMap { event -> String? in
            if case .log(_, let text) = event { return text }
            return nil
        }
        XCTAssertTrue(logs.contains { $0.contains("150000") && $0.contains("32000") }, "compaction token counts must be logged: \(logs)")
        process.feedStdout(#"{"type":"agent_settled","aborted":false}"#)
        await send1.value
        XCTAssertEqual(failures(for: turn1, in: box), [])
        await engine.close(handle)
    }

    func testPiUncorrelatedPromptAckIgnored() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: "prompt")
        process.feedStdout(#"{"id":"999","type":"response","command":"prompt","success":true,"data":{"disposition":"handled"}}"#)
        try? await Task.sleep(for: .milliseconds(150))
        let completionsBefore = box.snapshot().compactMap { event -> String? in
            if case .completed(let id, _) = event, id == turn1 { return "done" }
            return nil
        }
        XCTAssertTrue(completionsBefore.isEmpty, "uncorrelated handled ack must not complete the turn")
        feedTurn(process, deltas: ["real"])
        await send1.value
        let completions = box.snapshot().compactMap { event -> String? in
            if case .completed(let id, let r) = event, id == turn1 { return r.text }
            return nil
        }
        XCTAssertEqual(completions, ["real"])
        await engine.close(handle)
    }

    func testPiConcurrentSendFailsFast() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "one", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: "prompt")
        let turn2 = UUID()
        await engine.send(EngineRequest(prompt: "two", images: [], settings: settings), turnID: turn2, to: handle)
        XCTAssertTrue(failures(for: turn2, in: box).contains { $0.contains("already running") })
        XCTAssertEqual(writtenCount(process, containing: "prompt"), 1)
        feedTurn(process, deltas: ["first"])
        await send1.value
        await engine.close(handle)
    }

    func testGrandchildHoldingPipesStillClassifiesExit() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = Self.makeMultiTurnSettings()
        let handle = try await startSession(engine, settings: settings, box: box)
        let process = launcher.processes[0]
        process.holdReaderEOF = true
        let turn1 = UUID()
        let send1 = Task.detached {
            await engine.send(EngineRequest(prompt: "hi", images: [], settings: settings), turnID: turn1, to: handle)
        }
        _ = await waitForWritten(process, contains: "prompt")
        process.setExit(15)
        let failed = await waitFor({ box.snapshot().contains { if case .failed(let id, _) = $0 { return id == turn1 }; return false } }, timeoutSeconds: 5)
        XCTAssertTrue(failed, "exit must classify the turn despite held pipes (bounded reader join)")
        XCTAssertEqual(failures(for: turn1, in: box), ["Cancelled."])
        await send1.value
        await engine.close(handle)
    }
}

// MARK: - Prompt editor sizing

/// Counts intrinsic-size invalidations. `InputScrollView` itself is final,
/// but the coordinator only talks to `textView.enclosingScrollView`, so a
/// plain NSScrollView subclass is enough to observe the notification that
/// tells SwiftUI to re-measure the field.
@MainActor
private final class CountingScrollView: NSScrollView {
    private(set) var invalidationCount = 0
    override func invalidateIntrinsicContentSize() {
        invalidationCount += 1
        super.invalidateIntrinsicContentSize()
    }
}

@MainActor
final class PromptEditorTests: XCTestCase {
    /// Wires an InputTextView into `scroll` exactly like
    /// `PromptEditor.makeNSView` does, minus the window/SwiftUI plumbing the
    /// sizing math never reads.
    private func attachEditor(to scroll: NSScrollView) -> InputTextView {
        let textView = InputTextView()
        textView.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: Theme.fieldInset, height: Theme.fieldVerticalInset)
        scroll.documentView = textView
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        return textView
    }

    /// Regression: submitting a long prompt cleared the text programmatically
    /// but never re-reported the field's ideal height, so SwiftUI kept the
    /// empty composer near its max height instead of one line.
    func testProgrammaticClearCollapsesIntrinsicHeight() {
        let scroll = InputScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 360, height: Theme.fieldMaxHeight)
        let textView = attachEditor(to: scroll)

        // Empty baseline: the field hugs one line.
        scroll.layoutSubtreeIfNeeded()
        let singleLine = scroll.intrinsicContentSize.height

        // A long prompt wraps into many lines and grows the field.
        textView.string = String(repeating: "pelican wingspan ", count: 40)
        scroll.layoutSubtreeIfNeeded()
        let tall = scroll.intrinsicContentSize.height
        XCTAssertGreaterThan(tall, singleLine * 2, "multi-line text never grew the field")

        // Clear exactly like Coordinator.resetEditor: string swap, selection
        // reset, then the intrinsic-size invalidation.
        textView.string = ""
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.enclosingScrollView?.invalidateIntrinsicContentSize()

        XCTAssertEqual(
            scroll.intrinsicContentSize.height,
            singleLine,
            accuracy: 0.5,
            "cleared field kept its multi-line height"
        )
    }

    /// The real reset path must notify SwiftUI (the invalidation), not just
    /// swap the string — reading `intrinsicContentSize` recomputes either way,
    /// so the invalidation is the observable contract. The geometry itself is
    /// covered by `testProgrammaticClearCollapsesIntrinsicHeight`.
    func testResetEditorInvalidatesClearedField() {
        var prompt = String(repeating: "long running question ", count: 40)
        let coordinator = PromptEditor.Coordinator(
            text: Binding(get: { prompt }, set: { prompt = $0 }),
            onSubmit: {},
            onPasteImages: {},
            onFocusChange: { _ in }
        )
        let scroll = CountingScrollView()
        let textView = attachEditor(to: scroll)
        textView.string = prompt
        coordinator.textView = textView

        prompt = ""
        coordinator.resetEditor()

        XCTAssertEqual(textView.string, "")
        XCTAssertGreaterThanOrEqual(
            scroll.invalidationCount, 1,
            "resetEditor never re-reported the field's ideal size"
        )
    }
}

// MARK: - Hotkey validation

final class HotkeyValidationTests: XCTestCase {
    private let command = HotkeyCodec.command
    private let shift = HotkeyCodec.shift
    private let option = HotkeyCodec.option
    private let control = HotkeyCodec.control

    func testBareAndShiftOnlyChordsAreRejected() {
        XCTAssertNotNil(HotkeyCodec.problem(keyCode: 2, modifiers: 0))
        XCTAssertNotNil(HotkeyCodec.problem(keyCode: 2, modifiers: shift))
    }

    func testSystemChordsAreRejected() {
        XCTAssertNotNil(HotkeyCodec.problem(keyCode: 12, modifiers: command), "⌘Q")
        XCTAssertNotNil(HotkeyCodec.problem(keyCode: 49, modifiers: command), "⌘Space")
        XCTAssertNotNil(HotkeyCodec.problem(keyCode: 21, modifiers: command | shift), "⇧⌘4")
        XCTAssertNotNil(HotkeyCodec.problem(keyCode: 9, modifiers: command), "⌘V")
    }

    func testUsableChordsAreAccepted() {
        XCTAssertNil(HotkeyCodec.problem(keyCode: 2, modifiers: control | command), "⌃⌘D")
        XCTAssertNil(HotkeyCodec.problem(keyCode: 12, modifiers: option | command), "⌥⌘Q")
        let defaults = AppSettings.default
        XCTAssertNil(HotkeyCodec.problem(keyCode: defaults.hotkeyKeyCode, modifiers: defaults.hotkeyModifiers))
        XCTAssertTrue(defaults.hasDefaultHotkey)
    }
}

// MARK: - Session history discovery

final class SessionHistoryTests: XCTestCase {
    private var root: URL!
    private var workspaceA: URL!
    private var workspaceB: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AskDroidHistory-\(UUID().uuidString)")
        root = base.appendingPathComponent("sessions", isDirectory: true)
        workspaceA = base.appendingPathComponent("WorkspaceA", isDirectory: true)
        workspaceB = base.appendingPathComponent("WorkspaceB", isDirectory: true)
        for url in [root!, workspaceA!, workspaceB!] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
        super.tearDown()
    }

    @discardableResult
    private func write(_ lines: [String], to relative: String, modified: Date = Date()) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    private func piHeader(cwd: URL) -> String {
        #"{"type":"session","version":3,"id":"\#(UUID().uuidString)","timestamp":"2025-01-01T00:00:00Z","cwd":"\#(cwd.path)"}"#
    }

    private func piMessage(_ role: String, _ text: String) -> String {
        #"{"type":"message","id":"\#(UUID().uuidString)","message":{"role":"\#(role)","content":[{"type":"text","text":"\#(text)"}]}}"#
    }

    private func droidHeader(cwd: URL, title: String? = nil, parent: String? = nil) -> String {
        var fields = [#""type":"session_start""#, #""id":"x""#, #""cwd":"\#(cwd.path)""#]
        if let title { fields.append(#""title":"\#(title)""#) }
        if let parent { fields.append(#""callingSessionId":"\#(parent)""#) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    private func droidMessage(_ role: String, _ blocks: [String], visibility: String? = nil) -> String {
        let content = blocks.map { #"{"type":"text","text":"\#($0)"}"# }.joined(separator: ",")
        let visibilityField = visibility.map { #","visibility":"\#($0)""# } ?? ""
        return #"{"type":"message","id":"m","message":{"role":"\#(role)","content":[\#(content)]\#(visibilityField)}}"#
    }

    func testPiSummaryUsesLatestNameAndSurvivesCorruptLines() throws {
        let url = try write([
            piHeader(cwd: workspaceA),
            piMessage("user", "  hello\\n  there "),
            "{not json",
            #"{"type":"session_info","name":"First name"}"#,
            piMessage("assistant", "hi"),
            #"{"type":"session_info","name":"Renamed"}"#,
        ], to: "--a--/2025_one.jsonl")

        let found = SessionHistory.discover(engine: .pi, workspace: nil, root: root)
        XCTAssertEqual(found.count, 1)
        let summary = try XCTUnwrap(found.first)
        XCTAssertEqual(URL(fileURLWithPath: summary.reference).resolvingSymlinksInPath(), url.resolvingSymlinksInPath())
        XCTAssertEqual(summary.title, "Renamed")
        XCTAssertEqual(summary.firstPrompt, "hello there")
        XCTAssertEqual(summary.messageCount, 2)
        XCTAssertTrue(summary.isAvailable)
        XCTAssertEqual(summary.id, "pi:\(summary.reference)")
    }

    func testPiWorkspaceFilterAndUntitledFallback() throws {
        try write([piHeader(cwd: workspaceA), piMessage("user", "in A")], to: "--a--/one.jsonl")
        try write([piHeader(cwd: workspaceB), piMessage("assistant", "unprompted")], to: "--b--/two.jsonl")
        try write([piHeader(cwd: workspaceB)], to: "--b--/empty.jsonl")

        let inA = SessionHistory.discover(engine: .pi, workspace: workspaceA.path + "/", root: root)
        XCTAssertEqual(inA.map(\.title), ["in A"])

        let inB = SessionHistory.discover(engine: .pi, workspace: workspaceB.path, root: root)
        XCTAssertEqual(inB.map(\.title), [SessionHistory.untitled], "empty sessions are hidden")
        XCTAssertEqual(inB.first?.messageCount, 1)
    }

    func testDroidSkipsArchivedSubagentAndHiddenMessages() throws {
        let visible = UUID().uuidString.lowercased()
        try write([
            droidHeader(cwd: workspaceA),
            droidMessage("user", ["<system-reminder>injected</system-reminder>", "real question"], visibility: "both"),
            droidMessage("user", ["tool noise"], visibility: "llm_only"),
            droidMessage("assistant", ["answer"]),
        ], to: "-a/\(visible).jsonl")

        let archived = UUID().uuidString.lowercased()
        try write([
            droidHeader(cwd: workspaceA, title: "Archived"),
            droidMessage("user", ["old"], visibility: "both"),
        ], to: "-a/\(archived).jsonl")
        try #"{"archivedAt":"2025-01-01T00:00:00Z"}"#.write(
            to: root.appendingPathComponent("-a/\(archived).settings.json"), atomically: true, encoding: .utf8
        )
        try write([
            droidHeader(cwd: workspaceA, title: "Child", parent: visible),
            droidMessage("user", ["subtask"], visibility: "both"),
        ], to: "-a/\(UUID().uuidString).jsonl")

        let found = SessionHistory.discover(engine: .droid, workspace: nil, root: root)
        XCTAssertEqual(found.count, 1)
        let summary = try XCTUnwrap(found.first)
        XCTAssertEqual(summary.reference, visible)
        XCTAssertEqual(summary.title, "real question", "untitled droid sessions fall back to the typed prompt")
        XCTAssertEqual(summary.firstPrompt, "real question")
        XCTAssertEqual(summary.messageCount, 2)
    }

    func testDroidHeaderTitleWins() throws {
        try write([
            droidHeader(cwd: workspaceA, title: "Plan the trip"),
            droidMessage("user", ["where to?"], visibility: "both"),
        ], to: "-a/\(UUID().uuidString).jsonl")
        XCTAssertEqual(SessionHistory.discover(engine: .droid, workspace: nil, root: root).first?.title, "Plan the trip")
    }

    func testDroidPlaceholderTitleFallsBackToPrompt() throws {
        try write([
            droidHeader(cwd: workspaceA, title: "New Session"),
            droidMessage("user", ["what changed?"], visibility: "both"),
        ], to: "-a/\(UUID().uuidString).jsonl")
        XCTAssertEqual(SessionHistory.discover(engine: .droid, workspace: nil, root: root).first?.title, "what changed?")
    }

    func testDiscoverSortsNewestFirstAndHonorsLimit() throws {
        let now = Date()
        try write([piHeader(cwd: workspaceA), piMessage("user", "old")], to: "--a--/old.jsonl", modified: now.addingTimeInterval(-300))
        try write([piHeader(cwd: workspaceB), piMessage("user", "new")], to: "--b--/new.jsonl", modified: now)
        try write([piHeader(cwd: workspaceA), piMessage("user", "mid")], to: "--a--/mid.jsonl", modified: now.addingTimeInterval(-60))

        let all = SessionHistory.discover(engine: .pi, workspace: nil, root: root)
        XCTAssertEqual(all.map(\.title), ["new", "mid", "old"])
        let limited = SessionHistory.discover(engine: .pi, workspace: nil, root: root, limit: 2)
        XCTAssertEqual(limited.map(\.title), ["new", "mid"])
    }

    func testMissingFolderIsUnavailableAndNotCreated() throws {
        let missing = root.deletingLastPathComponent().appendingPathComponent("Gone", isDirectory: true)
        try write([piHeader(cwd: missing), piMessage("user", "stale")], to: "--gone--/s.jsonl")

        let summary = try XCTUnwrap(SessionHistory.discover(engine: .pi, workspace: nil, root: root).first)
        XCTAssertFalse(summary.isAvailable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path), "discovery must not create folders")
    }

    func testNormalizedPathFoldsCaseSymlinksAndTrailingSlash() {
        let expected = SessionHistory.normalizedPath(workspaceA.path)
        XCTAssertEqual(SessionHistory.normalizedPath(workspaceA.path + "/"), expected)
        XCTAssertEqual(SessionHistory.normalizedPath("/private" + workspaceA.path), expected)
        XCTAssertEqual(SessionHistory.normalizedPath(workspaceA.path.uppercased()), expected)
    }
}

// MARK: - Engine resume

private func requestID(_ process: MockProcess, containing needle: String) -> String? {
    guard let line = process.written.first(where: { $0.contains(needle) }),
          let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    else { return nil }
    if let id = object["id"] as? String { return id }
    return (object["id"] as? Int).map(String.init)
}

final class EngineResumeTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("AskDroidResume-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("project"), withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
        super.tearDown()
    }

    private func settings(_ engine: Engine) -> AppSettings {
        var s = AppSettings.default
        s.engine = engine
        s.piPath = "/tmp/pi"
        s.droidPath = "/tmp/droid"
        s.answersDirectory = scratch.appendingPathComponent("answers").path
        s.workingDirectory = scratch.appendingPathComponent("fresh").path
        return s
    }

    private func summary(_ engine: Engine, reference: String) -> SessionSummary {
        SessionSummary(
            engine: engine,
            reference: reference,
            title: "Saved",
            firstPrompt: "earlier",
            lastActivity: Date(),
            workingDirectory: scratch.appendingPathComponent("project").path,
            messageCount: 4,
            isAvailable: true
        )
    }

    private func completedModels(_ box: EventBox) -> [String?] {
        box.snapshot().compactMap { event -> String?? in
            if case .completed(_, let result) = event { return .some(result.model) }
            return nil
        }
    }

    func testPiPersistsSessionsAndResumesWithSessionFlag() {
        let fresh = PiEngine.arguments(from: settings(.pi))
        XCTAssertFalse(fresh.contains("--no-session"))
        XCTAssertFalse(fresh.contains("--session"))
        let resumed = PiEngine.arguments(from: settings(.pi), sessionPath: "/s/one.jsonl")
        XCTAssertEqual(Array(resumed.prefix(4)), ["--mode", "rpc", "--session", "/s/one.jsonl"])
    }

    func testPiResumeLoadsSessionInItsFolder() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = settings(.pi)
        let saved = summary(.pi, reference: "/sessions/saved.jsonl")

        let resuming = Task.detached {
            try await engine.resume(saved, settings: settings, onEvent: box.recorder())
        }
        await waitForProcesses(launcher, count: 1)
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: "get_state")
        let stateID = try XCTUnwrap(requestID(process, containing: "get_state"))
        process.feedStdout(#"{"id":"\#(stateID)","type":"response","command":"get_state","success":true,"data":{"sessionId":"sess-9","model":{"id":"claude-x","provider":"anthropic"}}}"#)
        let handle = try await resuming.value
        let resumedState = await handle.state
        let resumedSessionID = await resumedState?.sessionID
        XCTAssertEqual(resumedSessionID, "sess-9")

        let launch = launcher.launches[0]
        XCTAssertEqual(Array(launch.arguments.prefix(4)), ["--mode", "rpc", "--session", saved.reference])
        XCTAssertEqual(launch.cwd, saved.workingDirectory)

        let send = Task.detached {
            await engine.send(EngineRequest(prompt: "next", images: [], settings: settings), turnID: UUID(), to: handle)
        }
        _ = await waitForWritten(process, contains: #""type":"prompt""#)
        let promptID = try XCTUnwrap(requestID(process, containing: #""type":"prompt""#))
        process.feedStdout(#"{"id":"\#(promptID)","type":"response","command":"prompt","success":true}"#)
        process.feedStdout(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"continued"}}"#)
        process.feedStdout(#"{"type":"agent_settled"}"#)
        await send.value

        XCTAssertEqual(completedModels(box), ["anthropic/claude-x"])
        await engine.close(handle)
    }

    func testPiResumeRefusesMissingSessionFile() async {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { !$0.hasSuffix("gone.jsonl") })
        do {
            _ = try await engine.resume(summary(.pi, reference: "/sessions/gone.jsonl"), settings: settings(.pi)) { _ in }
            XCTFail("resuming a missing Pi session must throw")
        } catch {}
        XCTAssertEqual(launcher.count, 0, "Pi would create a new session for a missing path")
    }

    func testPiFailedLoadThrowsAndNextBeginIsFresh() async throws {
        let launcher = MockLauncher()
        let engine = PiEngine(launcher: launcher, fileExists: { _ in true })
        let settings = settings(.pi)
        let saved = summary(.pi, reference: "/sessions/broken.jsonl")

        let resuming = Task.detached {
            try await engine.resume(saved, settings: settings) { _ in }
        }
        await waitForProcesses(launcher, count: 1)
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: "get_state")
        let stateID = try XCTUnwrap(requestID(process, containing: "get_state"))
        process.feedStdout(#"{"id":"\#(stateID)","type":"response","command":"get_state","success":false,"error":"bad session"}"#)
        do {
            _ = try await resuming.value
            XCTFail("a refused get_state must fail the resume")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("bad session"), error.localizedDescription)
        }

        let handle = try await engine.begin(settings: settings) { _ in }
        XCTAssertEqual(launcher.count, 2)
        XCTAssertFalse(launcher.launches[1].arguments.contains("--session"))
        XCTAssertEqual(launcher.launches[1].cwd, settings.resolvedWorkingDirectory)
        await engine.close(handle)
    }

    func testDroidResumeLoadsSessionAndReappliesOverrides() async throws {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let box = EventBox()
        let settings = settings(.droid)
        let saved = summary(.droid, reference: "abc-123")

        let resuming = Task.detached {
            try await engine.resume(saved, settings: settings, onEvent: box.recorder())
        }
        await waitForProcesses(launcher, count: 1)
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: "droid.load_session")
        let written = process.written.joined()
        XCTAssertTrue(written.contains(#""sessionId":"abc-123""#))
        XCTAssertFalse(written.contains("initialize_session"), "resume must not start a new session")
        let loadID = try XCTUnwrap(requestID(process, containing: "droid.load_session"))
        process.feedStdout(#"{"jsonrpc":"2.0","id":"\#(loadID)","result":{"settings":{"modelId":"claude-opus"},"session":{"messages":[]}}}"#)
        let handle = try await resuming.value

        XCTAssertEqual(launcher.launches[0].cwd, saved.workingDirectory)
        let sawOverrides = await waitForWritten(process, contains: "droid.update_session_settings")
        XCTAssertTrue(sawOverrides, "AskDroid's autonomy must be re-applied to the loaded session")
        XCTAssertTrue(process.written.joined().contains("autonomyLevel"))

        let send = Task.detached {
            await engine.send(EngineRequest(prompt: "next", images: [], settings: settings), turnID: UUID(), to: handle)
        }
        _ = await waitForWritten(process, contains: "add_user_message")
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"assistant_text_delta","textDelta":"continued"}}"#)
        process.feedStdout(#"{"jsonrpc":"2.0","method":"droid.session_notification","params":{"type":"agent_turn_completed","reason":"completed","durationMs":5}}"#)
        await send.value

        XCTAssertEqual(completedModels(box), ["claude-opus"])
        await engine.close(handle)
    }

    func testDroidUnknownSessionFailsResume() async throws {
        let launcher = MockLauncher()
        let engine = DroidEngine(launcher: launcher, fileExists: { _ in true })
        let settings = settings(.droid)
        let missing = summary(.droid, reference: "missing")

        let resuming = Task.detached {
            try await engine.resume(missing, settings: settings) { _ in }
        }
        await waitForProcesses(launcher, count: 1)
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: "droid.load_session")
        let loadID = try XCTUnwrap(requestID(process, containing: "droid.load_session"))
        process.feedStdout(#"{"jsonrpc":"2.0","id":"\#(loadID)","error":{"code":-32004,"message":"Session not found"}}"#)
        do {
            _ = try await resuming.value
            XCTFail("an unknown session id must fail the resume")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Session not found"), error.localizedDescription)
        }
        let terminated = await waitFor { process.terminated }
        XCTAssertTrue(terminated, "a failed resume must not leave the CLI running")
    }
}

// MARK: - HUD session features (queue removal, pill, history)

extension AskSessionTests {
    func testRemovePendingDropsQueuedMessageBeforeItSends() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.prompt = "first"
        session.submit()

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")

        session.prompt = "never mind"
        session.submit()
        let queued = try? XCTUnwrap(session.pending.first)
        XCTAssertEqual(queued?.mode, .queued)
        session.removePending(queued!.id)
        XCTAssertTrue(session.pending.isEmpty)

        feedDroidTurn(process, delta: "done")
        _ = await waitForSession { session.transcript.first?.status == .completed }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(writtenCount(process, containing: "add_user_message"), 1, "removed message still sent")
        XCTAssertEqual(session.transcript.count, 1)
    }

    func testCompletedPillAutoHidesPausesOnHoverAndFailuresPersist() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.completedPillLifetimeOverride = 0.3
        session.isExpanded = true
        session.prompt = "first"
        session.submit()
        session.isExpanded = false
        XCTAssertTrue(session.showsCompactPill, "running pill must show")

        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")
        feedDroidTurn(process, delta: "done")
        let unseen = await waitForSession { session.hasUnseenResult }
        XCTAssertTrue(unseen)
        session.setPillHovered(true)
        XCTAssertTrue(session.showsCompactPill)

        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(session.showsCompactPill, "hovering must hold the Done pill")
        session.setPillHovered(false)
        let hid = await waitForSession { !session.showsCompactPill }
        XCTAssertTrue(hid, "Done pill never auto-hid")

        session.prompt = "second"
        session.submit()
        _ = await waitForSession { writtenCount(process, containing: "add_user_message") >= 2 }
        feedDroidTurn(process, delta: nil, reason: "error")
        _ = await waitForSession { session.phase == .failed }
        XCTAssertTrue(session.showsCompactPill)
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(session.showsCompactPill, "a failure must wait for the user")

        session.present()
        XCTAssertFalse(session.hasUnseenResult)
    }

    func testCompletedPillHeldByKeyboardAndVoiceOverFocus() async {
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.completedPillLifetimeOverride = 0.3
        session.isExpanded = true
        session.prompt = "first"
        session.submit()
        session.isExpanded = false
        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        feedDroidInit(process)
        _ = await waitForWritten(process, contains: "add_user_message")
        feedDroidTurn(process, delta: "done")
        let unseen = await waitForSession { session.hasUnseenResult }
        XCTAssertTrue(unseen)
        session.setPillKeyboardFocused(true)
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(session.showsCompactPill, "keyboard focus must hold the Done pill")
        session.setPillVoiceOverFocused(true)
        session.setPillKeyboardFocused(false)
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(session.showsCompactPill, "VoiceOver focus must keep holding after keyboard focus clears")
        session.setPillVoiceOverFocused(false)
        let hid = await waitForSession { !session.showsCompactPill }
        XCTAssertTrue(hid, "Done pill never auto-hid after holds released")
    }

    func testResetHotkeyRestoresDefault() {
        let session = makeSession(launcher: MockLauncher())
        session.settings.hotkeyKeyCode = 2
        session.settings.hotkeyModifiers = HotkeyCodec.control | HotkeyCodec.command
        session.resetHotkey()
        XCTAssertTrue(session.settings.hasDefaultHotkey)
    }

    private func makeDroidHistory() throws -> (root: URL, cwd: URL, id: String) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AskDroidHistoryUI-\(UUID().uuidString)")
        let root = base.appendingPathComponent("sessions", isDirectory: true)
        let cwd = base.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("-project"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let lines = [
            #"{"type":"session_start","id":"\#(id)","title":"Pelican research","cwd":"\#(cwd.path)"}"#,
            #"{"type":"message","id":"m1","message":{"role":"user","content":[{"type":"text","text":"what is a pelican?"}],"visibility":"both"}}"#,
            #"{"type":"message","id":"m2","message":{"role":"assistant","content":[{"type":"text","text":"a large seabird"}],"visibility":"both"}}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(
            to: root.appendingPathComponent("-project/\(id).jsonl"), atomically: true, encoding: .utf8
        )
        return (root, cwd, id)
    }

    func testResumeFromHistoryContinuesSavedDroidSession() async throws {
        let fixture = try makeDroidHistory()
        defer { try? FileManager.default.removeItem(at: fixture.root.deletingLastPathComponent()) }
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.historyRootOverride = fixture.root
        session.historyIncludesAllWorkspaces = true
        session.openHistory()
        XCTAssertTrue(session.isHistoryOpen)
        let loaded = await waitForSession { !session.history.isEmpty }
        XCTAssertTrue(loaded, "history never listed the saved session")
        let saved = session.history[0]
        XCTAssertEqual(saved.reference, fixture.id)
        XCTAssertEqual(saved.title, "Pelican research")

        session.resume(saved)
        XCTAssertFalse(session.canBrowseHistory, "history stays locked while a resume is loading")
        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: "droid.load_session")
        XCTAssertEqual(launcher.launches[0].cwd, fixture.cwd.path)
        let loadID = try XCTUnwrap(requestID(process, containing: "droid.load_session"))
        process.feedStdout(#"{"jsonrpc":"2.0","id":"\#(loadID)","result":{"settings":{"modelId":"gpt-5"}}}"#)

        let resumed = await waitForSession { session.resumedSession != nil }
        XCTAssertTrue(resumed, "resume never completed")
        XCTAssertFalse(session.isHistoryOpen)
        XCTAssertNil(session.resumingSessionID)
        XCTAssertEqual(session.sessionTitle, "Pelican research")
        // Hydration: prefix divider + the one restored turn.
        XCTAssertEqual(session.transcript.count, 2)
        XCTAssertEqual(session.transcript[0].kind, .sessionBreak)
        XCTAssertEqual(session.transcript[1].question, "what is a pelican?")
        XCTAssertEqual(session.transcript[1].answer, "a large seabird")
        XCTAssertTrue(session.transcript[1].isRestored)
        XCTAssertEqual(session.answer, "a large seabird")

        session.prompt = "and its wingspan?"
        session.submit()
        _ = await waitForWritten(process, contains: "add_user_message")
        feedDroidTurn(process, delta: "about three metres")
        _ = await waitForSession { session.transcript.count == 3 && session.transcript.last?.status == .completed }
        XCTAssertEqual(session.transcript.count, 3)
        XCTAssertEqual(session.transcript[2].answer, "about three metres")
        XCTAssertEqual(launcher.count, 1, "the follow-up must ride the resumed CLI")
    }

    func testFailedResumeKeepsHistoryOpenWithError() async throws {
        let fixture = try makeDroidHistory()
        defer { try? FileManager.default.removeItem(at: fixture.root.deletingLastPathComponent()) }
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.historyRootOverride = fixture.root
        session.historyIncludesAllWorkspaces = true
        session.openHistory()
        _ = await waitForSession { !session.history.isEmpty }

        session.resume(session.history[0])
        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: "droid.load_session")
        let loadID = try XCTUnwrap(requestID(process, containing: "droid.load_session"))
        process.feedStdout(#"{"jsonrpc":"2.0","id":"\#(loadID)","error":{"code":-32004,"message":"Session not found"}}"#)

        let failed = await waitForSession { session.historyError != nil }
        XCTAssertTrue(failed, "resume failure never surfaced")
        XCTAssertTrue(session.isHistoryOpen)
        XCTAssertNil(session.resumedSession)
        XCTAssertNil(session.resumingSessionID)
        XCTAssertTrue(session.canBrowseHistory)
    }
}

// MARK: - Restored history integration

extension AskSessionTests {
    private func piJSONLine(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }

    private func makePiStore(lines: [String]) throws -> (root: URL, cwd: URL, base: URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AskDroidPiHistory-\(UUID().uuidString)")
        let root = base.appendingPathComponent("sessions", isDirectory: true)
        let cwd = base.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("proj"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: root.appendingPathComponent("proj/sess.jsonl"), atomically: true, encoding: .utf8)
        return (root, cwd, base)
    }

    private func piHistoryLines(cwd: URL, tailAssistantMessage: [String: Any]) -> [String] {
        [
            piJSONLine(["type": "session", "version": 3, "id": "sess-1", "timestamp": "2025-01-01T00:00:00.000Z", "cwd": cwd.path]),
            piJSONLine(["type": "message", "id": "e1", "parentId": NSNull(), "timestamp": "2025-01-01T00:00:01.000Z", "message": ["role": "user", "content": [["type": "text", "text": "earlier q"]]] as [String: Any]]),
            piJSONLine(["type": "message", "id": "e2", "parentId": "e1", "timestamp": "2025-01-01T00:00:02.000Z", "message": tailAssistantMessage])
        ]
    }

    private func drivePiGetState(_ launcher: MockLauncher) async throws -> MockProcess {
        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: "get_state")
        let stateID = try XCTUnwrap(requestID(process, containing: "get_state"))
        process.feedStdout(piJSONLine(["id": stateID, "type": "response", "command": "get_state", "success": true, "data": ["sessionId": "sess-1", "model": ["id": "m1", "provider": "p"]]]))
        return process
    }

    func testPiResumeRestoresTranscriptAndArchivesOnlyLiveTurns() async throws {
        let assistantMessage: [String: Any] = ["role": "assistant", "content": [["type": "text", "text": "earlier a"]], "model": "m1", "provider": "p", "stopReason": "stop", "usage": ["inputTokens": 10, "outputTokens": 5] as [String: Any]]
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AskDroidPiHistory-\(UUID().uuidString)")
        let root = base.appendingPathComponent("sessions", isDirectory: true)
        let cwd = base.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("proj"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let lines = piHistoryLines(cwd: cwd, tailAssistantMessage: assistantMessage)
        try (lines.joined(separator: "\n") + "\n").write(to: root.appendingPathComponent("proj/sess.jsonl"), atomically: true, encoding: .utf8)

        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.historyRootOverride = root
        session.historyIncludesAllWorkspaces = true
        session.openHistory()
        let loaded = await waitForSession { !session.history.isEmpty }
        XCTAssertTrue(loaded, "pi history never listed")
        let saved = session.history[0]
        session.resume(saved)
        let process = try await drivePiGetState(launcher)
        let resumed = await waitForSession { session.resumedSession != nil }
        XCTAssertTrue(resumed, "pi resume never completed")
        XCTAssertNil(session.resumingSessionID)
        XCTAssertFalse(session.isHistoryOpen)
        XCTAssertEqual(session.transcript.count, 2)
        XCTAssertEqual(session.transcript[0].kind, .sessionBreak)
        XCTAssertEqual(session.transcript[1].question, "earlier q")
        XCTAssertEqual(session.transcript[1].answer, "earlier a")
        XCTAssertTrue(session.transcript[1].isRestored)
        XCTAssertEqual(session.answer, "earlier a")
        XCTAssertEqual(session.sessionTitle, saved.title)

        session.prompt = "follow up"
        session.submit()
        _ = await waitForWritten(process, contains: "prompt")
        let promptID = try XCTUnwrap(requestID(process, containing: "prompt"))
        process.feedStdout(piJSONLine(["id": promptID, "type": "response", "command": "prompt", "success": true]))
        process.feedStdout(piJSONLine(["type": "message_update", "assistantMessageEvent": ["type": "text_delta", "delta": "live answer"]]))
        process.feedStdout(piJSONLine(["type": "agent_settled", "aborted": false]))
        let done = await waitForSession { session.transcript.count == 3 && session.transcript.last?.status == .completed }
        XCTAssertTrue(done, "follow-up turn never completed")
        XCTAssertEqual(launcher.count, 1)

        let answersDir = URL(fileURLWithPath: session.settings.resolvedAnswersDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: answersDir.path)) ?? []
        let markdownFiles = files.filter { $0.hasSuffix(".md") }
        XCTAssertEqual(markdownFiles.count, 1)
        let body = try String(contentsOf: answersDir.appendingPathComponent(markdownFiles[0]), encoding: .utf8)
        XCTAssertTrue(body.contains("follow up"))
        XCTAssertFalse(body.contains("earlier a"), "restored turns must not be re-archived")
        XCTAssertEqual(body.components(separatedBy: "earlier q").count - 1, 1, "earlier q may appear only as the archive title: \(body)")
        XCTAssertTrue(body.contains("2025-01-01T00:00:01Z"), "archive date must come from restored start: \(body)")
        XCTAssertNil(session.transcript[1].archiveURL)
    }

    func testPiResumeCorruptHeaderFallsBackToEmptyTranscript() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AskDroidPiCorrupt-\(UUID().uuidString)")
        let cwd = base.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("sess.jsonl")
        try "{\"type\":\"foreign\"}\n".write(to: file, atomically: true, encoding: .utf8)
        let saved = SessionSummary(
            engine: .pi, reference: file.path, title: "Saved", firstPrompt: "earlier",
            lastActivity: Date(), workingDirectory: cwd.path, messageCount: 2, isAvailable: true
        )
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.resume(saved)
        _ = try await drivePiGetState(launcher)
        let resumed = await waitForSession { session.resumedSession != nil }
        XCTAssertTrue(resumed, "resume must succeed despite hydration failure")
        XCTAssertTrue(session.transcript.isEmpty)
        XCTAssertEqual(session.sessionTitle, "Saved")
    }

    func testPiRestoredFailedTailIsNotRetryable() async throws {
        let assistantMessage: [String: Any] = ["role": "assistant", "content": [["type": "text", "text": "partial"]], "model": "m1", "provider": "p", "stopReason": "error", "errorMessage": "provider blew up"]
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AskDroidPiFail-\(UUID().uuidString)")
        let root = base.appendingPathComponent("sessions", isDirectory: true)
        let cwd = base.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("proj"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let lines = piHistoryLines(cwd: cwd, tailAssistantMessage: assistantMessage)
        try (lines.joined(separator: "\n") + "\n").write(to: root.appendingPathComponent("proj/sess.jsonl"), atomically: true, encoding: .utf8)

        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.historyRootOverride = root
        session.historyIncludesAllWorkspaces = true
        session.openHistory()
        _ = await waitForSession { !session.history.isEmpty }
        session.resume(session.history[0])
        _ = try await drivePiGetState(launcher)
        let resumed = await waitForSession { session.resumedSession != nil }
        XCTAssertTrue(resumed)
        XCTAssertEqual(session.transcript.last?.status, .failed)
        XCTAssertEqual(session.newestRestoredFailureMessage, "provider blew up")
        XCTAssertNotEqual(session.phase, .failed)
        session.prompt = "typed"
        let countBefore = session.transcript.count
        session.retryFailedTurn()
        XCTAssertEqual(session.prompt, "typed")
        XCTAssertEqual(session.transcript.count, countBefore)
    }

    func testSecondResumeDuringLoadingIsIgnored() async throws {
        let fixture = try makeDroidHistory()
        defer { try? FileManager.default.removeItem(at: fixture.root.deletingLastPathComponent()) }
        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher)
        session.isExpanded = true
        session.historyRootOverride = fixture.root
        session.historyIncludesAllWorkspaces = true
        session.openHistory()
        _ = await waitForSession { !session.history.isEmpty }
        let saved = session.history[0]
        session.resume(saved)
        _ = await waitFor { launcher.count >= 1 }
        let process = launcher.processes[0]
        _ = await waitForWritten(process, contains: "droid.load_session")
        XCTAssertFalse(session.canBrowseHistory)
        session.resume(saved)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(launcher.count, 1, "second pick during load must be a no-op")
        let loadID = try XCTUnwrap(requestID(process, containing: "droid.load_session"))
        process.feedStdout(piJSONLine(["jsonrpc": "2.0", "id": loadID, "result": ["settings": ["modelId": "gpt-5"]]]))
        let resumed = await waitForSession { session.resumedSession != nil }
        XCTAssertTrue(resumed)
    }
}

extension AskSessionTests {
    private func restoredTurns(_ count: Int) -> [Turn] {
        (1...count).map { Turn(restored: RestoredTurn(question: "q\($0)", answer: "a\($0)")) }
    }

    private func restoredDivider(_ text: String = "Context compacted") -> Turn {
        var dto = RestoredTurn(question: text, answer: "")
        dto.kind = .sessionBreak
        return Turn(restored: dto)
    }

    func testRestoredWindowingSplitsAndPrepends() async throws {
        let session = makeSession(launcher: MockLauncher())
        session.installRestoredHistory(restoredTurns(51))
        XCTAssertEqual(session.transcript.count, 21)
        XCTAssertEqual(session.transcript[0].kind, .sessionBreak)
        XCTAssertEqual(session.transcript[1].question, "q32")
        XCTAssertEqual(session.bufferedRestoredTurnCount, 31)
        let prefixID = session.transcript[0].id
        let chunk1 = session.showEarlierRestoredTurns()
        XCTAssertEqual(chunk1.count, 20)
        XCTAssertEqual(session.transcript.count, 41)
        XCTAssertEqual(session.bufferedRestoredTurnCount, 11)
        XCTAssertEqual(session.transcript[0].id, prefixID)
        XCTAssertEqual(session.transcript[0].question, "Resumed saved session · showing last 40 of 51 turns")
        XCTAssertEqual(session.transcript[1].question, "q12")
        let chunk2 = session.showEarlierRestoredTurns()
        XCTAssertEqual(chunk2.count, 11)
        XCTAssertEqual(session.transcript.count, 52)
        XCTAssertEqual(session.bufferedRestoredTurnCount, 0)
        XCTAssertEqual(session.transcript[0].question, "Resumed saved session · 51 earlier turns restored")
        XCTAssertEqual(session.transcript[1].question, "q1")
        let chunk3 = session.showEarlierRestoredTurns()
        XCTAssertTrue(chunk3.isEmpty)
        XCTAssertEqual(session.transcript.count, 52)
    }

    func testRestoredWindowingDividersDoNotCount() async throws {
        let session = makeSession(launcher: MockLauncher())
        var turns = restoredTurns(20)
        turns.append(restoredDivider())
        turns.append(Turn(restored: RestoredTurn(question: "q21", answer: "a21")))
        session.installRestoredHistory(turns)
        XCTAssertEqual(session.bufferedRestoredTurnCount, 1)
        XCTAssertEqual(session.transcript[1].question, "q2")
        XCTAssertTrue(session.transcript.contains { $0.kind == .sessionBreak && $0.question == "Context compacted" })
    }

    func testRestoredTrailingDividerDropped() async throws {
        let session = makeSession(launcher: MockLauncher())
        var turns = restoredTurns(1)
        turns.append(restoredDivider())
        session.installRestoredHistory(turns)
        XCTAssertEqual(session.transcript.last?.kind, .turn)
        XCTAssertEqual(session.transcript.last?.question, "q1")
    }

    func testRestoredPrefixNoticeCopy() {
        XCTAssertEqual(AskSession.restoredPrefixNotice(totalTurns: 1, bufferedTurns: 0), "Resumed saved session · 1 earlier turn restored")
        XCTAssertEqual(AskSession.restoredPrefixNotice(totalTurns: 20, bufferedTurns: 0), "Resumed saved session · 20 earlier turns restored")
        XCTAssertEqual(AskSession.restoredPrefixNotice(totalTurns: 51, bufferedTurns: 31), "Resumed saved session · showing last 20 of 51 turns")
        XCTAssertEqual(AskSession.restoredPrefixNotice(totalTurns: 51, bufferedTurns: 11), "Resumed saved session · showing last 40 of 51 turns")
        XCTAssertEqual(AskSession.restoredPrefixNotice(totalTurns: 51, bufferedTurns: 0), "Resumed saved session · 51 earlier turns restored")
    }

    func testNewestRestoredFailureMessage() async throws {
        let session = makeSession(launcher: MockLauncher())
        var dto = RestoredTurn(question: "q", answer: "partial")
        dto.status = .failed
        dto.errorMessage = "boom"
        session.installRestoredHistory([Turn(restored: dto)])
        XCTAssertEqual(session.newestRestoredFailureMessage, "boom")
        XCTAssertNotEqual(session.phase, .failed)
        XCTAssertNil(session.errorMessage)
        session.transcript.append(Turn(id: UUID(), question: "live", images: [], answer: "", thinking: "", log: [], status: .running, errorMessage: nil, durationText: nil, tokenSummary: nil, archiveURL: nil))
        XCTAssertNil(session.newestRestoredFailureMessage)
    }

    func testInstallRestoredClearsOnNewConversation() async throws {
        let session = makeSession(launcher: MockLauncher())
        session.installRestoredHistory(restoredTurns(51))
        XCTAssertEqual(session.bufferedRestoredTurnCount, 31)
        session.startNewConversation()
        let cleared = await waitForSession { session.transcript.isEmpty && session.bufferedRestoredTurns.isEmpty }
        XCTAssertTrue(cleared)
    }

    func testPiResume51TurnsWindowsAtTwenty() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AskDroidPi51-\(UUID().uuidString)")
        let root = base.appendingPathComponent("sessions", isDirectory: true)
        let cwd = base.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("proj"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        var lines = [piJSONLine(["type": "session", "version": 3, "id": "sess-51", "timestamp": "2025-01-01T00:00:00.000Z", "cwd": cwd.path])]
        var parent: Any = NSNull()
        for i in 1...51 {
            let uid = "u\(i)"
            let aid = "a\(i)"
            lines.append(piJSONLine(["type": "message", "id": uid, "parentId": parent, "timestamp": "2025-01-01T00:00:01.000Z", "message": ["role": "user", "content": [["type": "text", "text": "q\(i)"]]] as [String: Any]]))
            lines.append(piJSONLine(["type": "message", "id": aid, "parentId": uid, "timestamp": "2025-01-01T00:00:02.000Z", "message": ["role": "assistant", "content": [["type": "text", "text": "a\(i)"]], "stopReason": "stop"] as [String: Any]]))
            parent = aid as NSString
        }
        try (lines.joined(separator: "\n") + "\n").write(to: root.appendingPathComponent("proj/sess.jsonl"), atomically: true, encoding: .utf8)

        let launcher = MockLauncher()
        let session = makeSession(launcher: launcher, engine: .pi)
        session.isExpanded = true
        session.historyRootOverride = root
        session.historyIncludesAllWorkspaces = true
        session.openHistory()
        _ = await waitForSession { !session.history.isEmpty }
        session.resume(session.history[0])
        _ = try await drivePiGetState(launcher)
        let resumed = await waitForSession { session.resumedSession != nil }
        XCTAssertTrue(resumed)
        XCTAssertEqual(session.transcript.count, 21)
        XCTAssertEqual(session.transcript[1].question, "q32")
        XCTAssertEqual(session.bufferedRestoredTurnCount, 31)
        _ = session.showEarlierRestoredTurns()
        _ = session.showEarlierRestoredTurns()
        XCTAssertEqual(session.bufferedRestoredTurnCount, 0)
        XCTAssertEqual(session.transcript.filter { $0.kind == .turn }.count, 51)
        XCTAssertEqual(session.transcript[1].question, "q1")
    }
}


