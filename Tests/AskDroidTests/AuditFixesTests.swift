import AppKit
import Foundation
import XCTest
@testable import AskDroidKit

private final class NotificationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func inc() { lock.lock(); n += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return n }
}

@MainActor
final class AuditFixesTests: XCTestCase {
    // MARK: C1 normalizedPath case folding

    func testNormalizedPathInjectedCaseSensitivity() {
        let base = FileManager.default.temporaryDirectory.path + "/Foo/Bar"
        XCTAssertEqual(SessionHistory.normalizedPath(base, volumeIsCaseInsensitive: false), base)
        XCTAssertEqual(SessionHistory.normalizedPath("/tmp/Foo/Bar", volumeIsCaseInsensitive: true), SessionHistory.normalizedPath("/tmp/Foo/Bar", volumeIsCaseInsensitive: false).lowercased())
    }

    // MARK: C1 summarize scan cap

    private func sessionFile(lines: [String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("s.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private var padLine: String {
        "{\"type\":\"pad\",\"data\":\"" + String(repeating: "x", count: 400) + "\"}"
    }

    func testSummarizeCapCountsPrefixOnly() throws {
        let header = "{\"type\":\"session\",\"id\":\"s1\",\"cwd\":\"/tmp\"}"
        let msg1 = "{\"type\":\"message\",\"message\":{\"role\":\"user\",\"content\":\"hello\"}}"
        let msg2 = "{\"type\":\"message\",\"message\":{\"role\":\"user\",\"content\":\"second\"}}"
        let url = try sessionFile(lines: [header, msg1, padLine, msg2])
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let summary = SessionHistory.summarize(url, engine: .pi, modified: Date(), maxScannedBytes: 256)
        XCTAssertEqual(summary?.messageCount, 1)
        XCTAssertEqual(summary?.firstPrompt, "hello")
    }

    func testSummarizeCapMissesRenameBeyondCap() throws {
        let header = "{\"type\":\"session\",\"id\":\"s1\",\"cwd\":\"/tmp\"}"
        let msg1 = "{\"type\":\"message\",\"message\":{\"role\":\"user\",\"content\":\"hello\"}}"
        let rename = "{\"type\":\"session_info\",\"name\":\"Renamed\"}"
        let url = try sessionFile(lines: [header, msg1, padLine, rename])
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let summary = SessionHistory.summarize(url, engine: .pi, modified: Date(), maxScannedBytes: 256)
        XCTAssertEqual(summary?.title, "hello")
    }

    func testSummarizeCapFirstMessageBeyondCapReturnsNil() throws {
        let header = "{\"type\":\"session\",\"id\":\"s1\",\"cwd\":\"/tmp\"}"
        let msg1 = "{\"type\":\"message\",\"message\":{\"role\":\"user\",\"content\":\"hello\"}}"
        let url = try sessionFile(lines: [header, padLine, msg1])
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertNil(SessionHistory.summarize(url, engine: .pi, modified: Date(), maxScannedBytes: 256))
    }

    // MARK: C2 legacy directory migration

    func testLegacyDirectoryHelpersNormalizedVariants() {
        let home = "/tmp/fake-home-audit"
        XCTAssertTrue(AppSettings.isLegacyHomeWorkingDirectory("~/"))
        XCTAssertTrue(AppSettings.isLegacyHomeWorkingDirectory(home + "/", home: home))
        XCTAssertTrue(AppSettings.isLegacyHomeWorkingDirectory(home + "/.", home: home))
        XCTAssertFalse(AppSettings.isLegacyHomeWorkingDirectory(home + "/other", home: home))
        XCTAssertTrue(AppSettings.isLegacyHomeAnswersDirectory("~/Droid-Answers/"))
        XCTAssertTrue(AppSettings.isLegacyHomeAnswersDirectory(home + "/Droid-Answers/", home: home))
        XCTAssertFalse(AppSettings.isLegacyHomeAnswersDirectory(home + "/Droid-Answers-other", home: home))
    }

    func testLegacyDirectoryMigrationRunsOnceOnly() throws {
        let name = "AskDroidTests.c2.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        suite.set("~/", forKey: "workingDirectory")
        suite.set("~/Droid-Answers/", forKey: "answersDirectory")
        let first = SettingsStore.load(from: suite)
        XCTAssertEqual(first.workingDirectory, AppSettings.defaultWorkingDirectory)
        XCTAssertEqual(first.answersDirectory, AppSettings.defaultAnswersDirectory)
        suite.set("~", forKey: "workingDirectory")
        suite.set("~/Droid-Answers", forKey: "answersDirectory")
        let second = SettingsStore.load(from: suite)
        XCTAssertEqual(second.workingDirectory, "~")
        XCTAssertEqual(second.answersDirectory, "~/Droid-Answers")
    }

    // MARK: C3 attached image pixel cap + sniff-or-decode

    private func pngHeader(width: Int, height: Int) -> Data {
        func be(_ v: Int) -> [UInt8] { [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)] }
        var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        d += Data([0, 0, 0, 13])
        d += Data("IHDR".utf8)
        d += Data(be(width))
        d += Data(be(height))
        d += Data([8, 2, 0, 0, 0, 0, 0, 0, 0])
        return d
    }

    func testAttachedImageRejectsHintedNonImages() throws {
        XCTAssertNil(AttachedImage.fromData(Data("hello".utf8), hintedType: "image/png"))
        XCTAssertNil(AttachedImage.fromData(Data("%PDF-1.4 not a real pdf".utf8), hintedType: "image/png"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("x.png")
        try Data("plain text".utf8).write(to: fake)
        XCTAssertNil(AttachedImage.fromFileURL(fake))
    }

    func testAttachedImageSniffWinsOverHint() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let jpeg = try XCTUnwrap(rep.representation(using: .jpeg, properties: [:]))
        let image = AttachedImage.fromData(jpeg, hintedType: "image/png")
        XCTAssertEqual(image?.mediaType, "image/jpeg")
    }

    func testAttachedImagePixelCapFromHeader() {
        XCTAssertTrue(AttachedImage.exceedsPixelCap(pngHeader(width: 20000, height: 20000)))
        XCTAssertFalse(AttachedImage.exceedsPixelCap(pngHeader(width: 10000, height: 5000)))
        XCTAssertTrue(AttachedImage.exceedsPixelCap(pngHeader(width: 10001, height: 5000)))
        XCTAssertNil(AttachedImage.fromData(pngHeader(width: 20000, height: 20000), hintedType: "image/png"))
        XCTAssertFalse(AttachedImage.exceedsPixelCap(Data("garbage".utf8)))
    }

    // MARK: C4 answer archive

    private func tempArchiveDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testAnswerArchiveRejectsTraversalBases() throws {
        for bad in ["../evil", "a/b", "a\\b", "", ".hidden", "a b"] {
            let parent = try tempArchiveDir()
            defer { try? FileManager.default.removeItem(at: parent) }
            let dir = parent.appendingPathComponent("answers")
            XCTAssertThrowsError(try AnswerArchive.write(directory: dir, turns: [], model: nil, base: bad)) { error in
                XCTAssertTrue(error is AnswerArchiveError, "bad base \(bad) threw \(error)")
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path), "nothing may be created for base \(bad)")
        }
        XCTAssertThrowsError(try AnswerArchive.containedURL(directory: URL(fileURLWithPath: "/tmp"), name: "../evil"))
    }

    func testAnswerArchiveUnicodeTitleRoundTrips() throws {
        let dir = try tempArchiveDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let turn = ArchivedTurn(question: "q", answer: "a", images: [], durationText: nil)
        let first = try AnswerArchive.write(directory: dir, turns: [turn], model: nil, engine: "pi", title: "café menu")
        XCTAssertTrue(AnswerArchive.isValidBaseName(first.baseName), "generated base must validate: \(first.baseName)")
        XCTAssertTrue(first.baseName.contains("caf-menu"), "\(first.baseName)")
        let second = try AnswerArchive.write(directory: dir, turns: [turn], model: nil, engine: "pi", title: "café menu", base: first.baseName)
        XCTAssertEqual(second.markdownURL, first.markdownURL)
    }

    func testAnswerArchiveHeaderSingleLining() {
        let turn = ArchiveTurnContent(question: "q", answer: "body\n## Turn 99", imageNames: [], durationText: "1m\nforged")
        let md = AnswerArchive.markdown(turns: [turn], model: "x\n## Turn 99\n- Engine: forged", engine: "pi\n# forged", title: "t\n## Evil")
        let lines = md.components(separatedBy: "\n")
        let headerPart = md.components(separatedBy: "## Turn 1").first ?? md
        XCTAssertEqual(headerPart.components(separatedBy: "\n").filter { $0.hasPrefix("## Turn 99") }.count, 0)
        XCTAssertEqual(lines.filter { $0.hasPrefix("- Model:") }.count, 1)
        XCTAssertEqual(lines.filter { $0.hasPrefix("- Engine:") }.count, 1)
        XCTAssertEqual(lines.filter { $0.hasPrefix("- Title:") }.count, 1)
        XCTAssertTrue(md.contains("body\n## Turn 99"), "turn body stays verbatim (no-fence decision)")
        let noModel = AnswerArchive.markdown(turns: [], model: "\n")
        XCTAssertFalse(noModel.contains("- Model:"))
    }

    func testUniqueBaseNameExactStems() {
        XCTAssertEqual(AnswerArchive.uniqueBaseName(root: "root", existingNames: ["root-20.png"]), "root-2")
        XCTAssertEqual(AnswerArchive.uniqueBaseName(root: "root", existingNames: ["rootx.md"]), "root")
        XCTAssertEqual(AnswerArchive.uniqueBaseName(root: "root", existingNames: ["root.md", "root-2.md"]), "root-3")
        XCTAssertEqual(AnswerArchive.uniqueBaseName(root: "root", existingNames: ["root-2.png"]), "root-3")
    }

    func testAnswerArchiveOrphanSweep() throws {
        let dir = try tempArchiveDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func img(_ type: String) -> AttachedImage {
            AttachedImage(id: UUID(), data: Data([0x89, 0x50]), mediaType: type, filename: "x")
        }
        let turn3 = ArchivedTurn(question: "q", answer: "a", images: [img("image/png"), img("image/png"), img("image/png")], durationText: nil)
        _ = try AnswerArchive.write(directory: dir, turns: [turn3], model: nil, base: "pi-test")
        try Data("keep".utf8).write(to: dir.appendingPathComponent("pi-test-99.txt"))
        try Data("keep".utf8).write(to: dir.appendingPathComponent("other-5.png"))
        let turn1 = ArchivedTurn(question: "q", answer: "a", images: [img("image/jpeg")], durationText: nil)
        _ = try AnswerArchive.write(directory: dir, turns: [turn1], model: nil, base: "pi-test")
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(names, ["other-5.png", "pi-test-1.jpg", "pi-test-99.txt", "pi-test.md"])
    }

    // MARK: C10 settings semantics

    private func freshSuite() throws -> (UserDefaults, String) {
        let name = "AskDroidTests.c10.\(UUID().uuidString)"
        return (try XCTUnwrap(UserDefaults(suiteName: name)), name)
    }

    private func makeC10Session(suite: UserDefaults) -> AskSession {
        var s = SettingsStore.load(from: suite)
        s.launchAtLogin = false
        return AskSession(settings: s, settingsSuite: suite)
    }

    private func hotkeyCounter() -> (NotificationCounter, NSObjectProtocol) {
        let counter = NotificationCounter()
        let token = NotificationCenter.default.addObserver(forName: .askDroidHotkeyChanged, object: nil, queue: nil) { _ in counter.inc() }
        return (counter, token)
    }

    func testPresentWhileSettingsOpenPersistsEdits() throws {
        let (suite, name) = try freshSuite()
        defer { suite.removePersistentDomain(forName: name) }
        let session = makeC10Session(suite: suite)
        session.isSettingsOpen = true
        session.settings.modelOverride = "persisted-model"
        session.present()
        XCTAssertFalse(session.isSettingsOpen)
        XCTAssertEqual(SettingsStore.load(from: suite).modelOverride, "persisted-model")
    }

    func testPresentWithoutSettingsOpenDoesNotPersistOrPost() throws {
        let (suite, name) = try freshSuite()
        defer { suite.removePersistentDomain(forName: name) }
        let session = makeC10Session(suite: suite)
        let (counter, token) = hotkeyCounter()
        defer { NotificationCenter.default.removeObserver(token) }
        session.settings.modelOverride = "unsaved"
        session.present()
        XCTAssertEqual(SettingsStore.load(from: suite).modelOverride, "")
        XCTAssertEqual(counter.count, 0)
    }

    func testSaveSettingsPostsHotkeyOnlyWhenChanged() throws {
        let (suite, name) = try freshSuite()
        defer { suite.removePersistentDomain(forName: name) }
        let session = makeC10Session(suite: suite)
        let (counter, token) = hotkeyCounter()
        defer { NotificationCenter.default.removeObserver(token) }
        session.saveSettings()
        XCTAssertEqual(counter.count, 0)
        session.settings.hotkeyKeyCode = 99
        session.applyHotkey()
        XCTAssertEqual(counter.count, 1)
        session.saveSettings()
        XCTAssertEqual(counter.count, 1)
        session.settings.hotkeyModifiers = 999
        session.saveSettings()
        XCTAssertEqual(counter.count, 2)
    }

    func testPersistSettingsDoesNotPostHotkey() throws {
        let (suite, name) = try freshSuite()
        defer { suite.removePersistentDomain(forName: name) }
        let session = makeC10Session(suite: suite)
        let (counter, token) = hotkeyCounter()
        defer { NotificationCenter.default.removeObserver(token) }
        session.settings.modelOverride = "z-model"
        session.settings.hotkeyKeyCode = 99
        session.persistSettings()
        XCTAssertEqual(SettingsStore.load(from: suite).modelOverride, "z-model")
        XCTAssertEqual(counter.count, 0)
        session.applyHotkey()
        XCTAssertEqual(counter.count, 1)
    }

    func testInvalidateAppliedHotkeyRetriesOnceOnSave() throws {
        let (suite, name) = try freshSuite()
        defer { suite.removePersistentDomain(forName: name) }
        let session = makeC10Session(suite: suite)
        let (counter, token) = hotkeyCounter()
        defer { NotificationCenter.default.removeObserver(token) }
        session.settings.hotkeyKeyCode = 99
        session.applyHotkey()
        XCTAssertEqual(counter.count, 1)
        session.invalidateAppliedHotkey()
        session.saveSettings()
        XCTAssertEqual(counter.count, 2)
        session.saveSettings()
        XCTAssertEqual(counter.count, 2)
    }

    func testResetHotkeyPostsOnceAndPersistsOnClose() throws {
        let (suite, name) = try freshSuite()
        defer { suite.removePersistentDomain(forName: name) }
        let session = makeC10Session(suite: suite)
        let (counter, token) = hotkeyCounter()
        defer { NotificationCenter.default.removeObserver(token) }
        session.isSettingsOpen = true
        session.settings.hotkeyKeyCode = 99
        session.settings.hotkeyModifiers = 0
        session.applyHotkey()
        let before = counter.count
        session.resetHotkey()
        XCTAssertEqual(counter.count, before + 1)
        session.closeSettings()
        let loaded = SettingsStore.load(from: suite)
        XCTAssertEqual(loaded.hotkeyKeyCode, AppSettings.defaultHotkeyKeyCode)
        XCTAssertEqual(loaded.hotkeyModifiers, AppSettings.defaultHotkeyModifiers)
    }

    // MARK: C11/C12 predicates and labels

    func testSurfaceGuardTimedHideShouldExpire() {
        let d = Date()
        XCTAssertTrue(SurfaceGuard.timedHideShouldExpire(expected: d, current: d))
        XCTAssertFalse(SurfaceGuard.timedHideShouldExpire(expected: d, current: d.addingTimeInterval(8)))
        XCTAssertFalse(SurfaceGuard.timedHideShouldExpire(expected: d, current: nil))
        XCTAssertFalse(SurfaceGuard.timedHideShouldExpire(expected: nil, current: nil))
    }

    func testShouldDismissOnEscapeTable() {
        typealias F = NSEvent.ModifierFlags
        XCTAssertTrue(NotchPanelController.shouldDismissOnEscape(keyCode: 53, flags: [], isARepeat: false, isSettingsTextFieldFocused: false))
        XCTAssertFalse(NotchPanelController.shouldDismissOnEscape(keyCode: 53, flags: [.command], isARepeat: false, isSettingsTextFieldFocused: false))
        XCTAssertFalse(NotchPanelController.shouldDismissOnEscape(keyCode: 53, flags: [.control], isARepeat: false, isSettingsTextFieldFocused: false))
        XCTAssertFalse(NotchPanelController.shouldDismissOnEscape(keyCode: 53, flags: [.option], isARepeat: false, isSettingsTextFieldFocused: false))
        XCTAssertFalse(NotchPanelController.shouldDismissOnEscape(keyCode: 53, flags: [.shift], isARepeat: false, isSettingsTextFieldFocused: false))
        XCTAssertFalse(NotchPanelController.shouldDismissOnEscape(keyCode: 53, flags: [], isARepeat: true, isSettingsTextFieldFocused: false))
        XCTAssertFalse(NotchPanelController.shouldDismissOnEscape(keyCode: 53, flags: [], isARepeat: false, isSettingsTextFieldFocused: true))
        XCTAssertFalse(NotchPanelController.shouldDismissOnEscape(keyCode: 36, flags: [], isARepeat: false, isSettingsTextFieldFocused: false))
        XCTAssertTrue(NotchPanelController.shouldDismissOnEscape(keyCode: 53, flags: [.capsLock], isARepeat: false, isSettingsTextFieldFocused: false))
    }

    func testPlaceholderSetsAccessibilityLabel() {
        let tv = InputTextView()
        tv.placeholder = "Ask Pi anything"
        XCTAssertEqual(tv.accessibilityLabel(), "Ask Pi anything")
        tv.placeholder = "Message Pi"
        XCTAssertEqual(tv.accessibilityLabel(), "Message Pi")
    }

    func testNotchMotionScrollRespectsReduceMotion() {
        XCTAssertNil(NotchMotion.scroll(reduceMotion: true))
        XCTAssertNotNil(NotchMotion.scroll(reduceMotion: false))
    }

    func testPrimedKeyUsesMarketingVersionOnly() {
        XCTAssertEqual(LocalNetworkPermission.primedKey(shortVersion: "0.2.0"), LocalNetworkPermission.primedKey(shortVersion: "0.2.0"))
        XCTAssertNotEqual(LocalNetworkPermission.primedKey(shortVersion: "0.2.0"), LocalNetworkPermission.primedKey(shortVersion: "0.3.0"))
    }
}
