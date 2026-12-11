import Foundation
import XCTest
@testable import AskDroidKit

/// Regression tests for the pi-session environment leak: when AskDroid is
/// launched from inside a pi session, pi's session env (PI_CODING_AGENT_DIR
/// and friends) must not redirect the child pi CLI away from ~/.pi/agent,
/// where the user's models.json/auth live.
final class EnvironmentScrubTests: XCTestCase {
    private let home = "/Users/tester"

    private func poisonedBase() -> [String: String] {
        [
            "HOME": home,
            "PATH": "\(home)/.free-pi/agent/bin:/usr/bin:/bin",
            "PI_SESSION_ID": "sess-1",
            "PI_SESSION_FILE": "\(home)/.free-pi/agent/sessions/s.jsonl",
            "PI_PROVIDER": "free-pi",
            "PI_MODEL": "deepseek-v4.1-flash",
            "PI_REASONING_LEVEL": "medium",
            "PI_CODING_AGENT_DIR": "\(home)/.free-pi/agent",
            "PI_CODING_AGENT_SESSION_DIR": "\(home)/.free-pi/agent/sessions",
            "PI_PACKAGE_DIR": "\(home)/.free-pi/packages",
            "PI_MANAGED_INSTALL_ROOT": "\(home)/.free-pi/install",
            "TAU_CODING_AGENT_DIR": "\(home)/.tau/agent",
            "TAU_CODING_AGENT_SESSION_DIR": "\(home)/.tau/agent/sessions",
            "ANTHROPIC_API_KEY": "sk-test",
            "PI_OFFLINE": "1",
        ]
    }

    func testPoisonedPiShellEnvIsScrubbed() {
        let env = EngineSupport.augmentedEnvironment(base: poisonedBase(), home: home)
        for key in EngineSupport.piSessionEnvironmentKeys + EngineSupport.piConfigEnvironmentKeys {
            XCTAssertNil(env[key], "\(key) must not leak into the child CLI")
        }
        let pathEntries = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        XCTAssertFalse(pathEntries.contains("\(home)/.free-pi/agent/bin"), "stale foreign agent bin must be dropped")
        XCTAssertEqual(pathEntries.first, "\(home)/.local/bin")
        XCTAssertTrue(pathEntries.contains("/usr/bin"))
        // Deliberate user config survives the scrub.
        XCTAssertEqual(env["ANTHROPIC_API_KEY"], "sk-test")
        XCTAssertEqual(env["PI_OFFLINE"], "1")
    }

    func testDeliberateLaunchctlAgentDirIsHonored() {
        var base = poisonedBase()
        for key in EngineSupport.piSessionEnvironmentKeys { base.removeValue(forKey: key) }
        let env = EngineSupport.augmentedEnvironment(base: base, home: home)
        XCTAssertEqual(env["PI_CODING_AGENT_DIR"], "\(home)/.free-pi/agent")
        XCTAssertEqual(env["PI_PACKAGE_DIR"], "\(home)/.free-pi/packages")
    }

    func testCleanEnvKeepsConfigAndCredentials() {
        let base = ["HOME": home, "PATH": "/usr/bin:/bin", "FACTORY_API_KEY": "fk", "PI_TELEMETRY": "0"]
        let env = EngineSupport.augmentedEnvironment(base: base, home: home)
        XCTAssertEqual(env["FACTORY_API_KEY"], "fk")
        XCTAssertEqual(env["PI_TELEMETRY"], "0")
        XCTAssertEqual(env["HOME"], home)
    }

    func testHomeFilledOnlyWhenMissing() {
        var env = EngineSupport.augmentedEnvironment(base: ["PATH": "/bin"], home: home)
        XCTAssertEqual(env["HOME"], home)
        env = EngineSupport.augmentedEnvironment(base: ["PATH": "/bin", "HOME": ""], home: home)
        XCTAssertEqual(env["HOME"], home)
        env = EngineSupport.augmentedEnvironment(base: ["PATH": "/bin", "HOME": "/custom"], home: home)
        XCTAssertEqual(env["HOME"], "/custom")
    }

    func testDefaultAgentDirBinIsNeverStale() {
        var base = poisonedBase()
        base["PI_CODING_AGENT_DIR"] = "\(home)/.pi/agent"
        base["PATH"] = "\(home)/.pi/agent/bin:/usr/bin:/bin"
        let env = EngineSupport.augmentedEnvironment(base: base, home: home)
        XCTAssertNil(env["PI_CODING_AGENT_DIR"])
        XCTAssertTrue((env["PATH"] ?? "").split(separator: ":").map(String.init).contains("\(home)/.pi/agent/bin"))
    }

    func testMissingPathStillAugments() {
        let env = EngineSupport.augmentedEnvironment(base: ["HOME": home], home: home)
        XCTAssertTrue((env["PATH"] ?? "").hasPrefix("\(home)/.local/bin:"))
    }

    func testStaleBinsAndDiscoveryExclusion() {
        XCTAssertEqual(
            EngineSupport.stalePiAgentBins(base: poisonedBase(), home: home),
            ["\(home)/.free-pi/agent/bin", "\(home)/.tau/agent/bin"]
        )
        let exists: (String) -> Bool = { _ in true }
        let found = BinaryDiscovery.firstOnPath(
            named: "pi",
            path: "\(home)/.free-pi/agent/bin:/opt/bin",
            excluding: ["\(home)/.free-pi/agent/bin"],
            fileExists: exists
        )
        XCTAssertEqual(found, "/opt/bin/pi")
        // Without session markers, nothing is stale.
        var clean = poisonedBase()
        for key in EngineSupport.piSessionEnvironmentKeys { clean.removeValue(forKey: key) }
        XCTAssertEqual(EngineSupport.stalePiAgentBins(base: clean, home: home), [])
    }

    func testDefaultBaseEnvironmentIsScrubbed() {
        // Engine call sites use the default base (ProcessInfo environment).
        // Simulate launching AskDroid from inside a pi session.
        let keys = EngineSupport.piSessionEnvironmentKeys + EngineSupport.piConfigEnvironmentKeys
        let saved = keys.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        defer { for (k, v) in saved { if let v { setenv(k, v, 1) } else { unsetenv(k) } } }
        for k in keys { setenv(k, "/poisoned", 1) }
        setenv("PI_CODING_AGENT_DIR", "\(home)/.free-pi/agent", 1)
        let env = EngineSupport.augmentedEnvironment(home: home)
        for key in keys {
            XCTAssertNil(env[key], "\(key) must be scrubbed from the default base too")
        }
    }

    func testAutonomyMigrationRunsOnceOnly() throws {
        let suiteName = "AskDroidTests.envscrub.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }
        suite.set("", forKey: "autonomy")
        XCTAssertEqual(SettingsStore.load(from: suite).autonomy, .high, "legacy implicit default migrates once")
        // An explicit later choice of "Droid default" must be respected.
        suite.set("", forKey: "autonomy")
        XCTAssertEqual(SettingsStore.load(from: suite).autonomy, .droidDefault)
    }

    func testAttachedImageRejectsNonFileAndOversizedURLs() throws {
        XCTAssertNil(AttachedImage.fromFileURL(URL(string: "https://example.com/x.png")!))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let big = dir.appendingPathComponent("big.png")
        FileManager.default.createFile(atPath: big.path, contents: Data([0x89, 0x50, 0x4E, 0x47]))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(AttachedImage.maxPasteboardFileBytes + 1))
        try handle.close()
        XCTAssertNil(AttachedImage.fromFileURL(big), "over-cap file must be rejected before a full read")
    }

    func testSessionDiscoverySkipsSymlinksAndExpandsTildeCwd() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let body = "{\"type\":\"session\",\"id\":\"s1\",\"cwd\":\"~\"}\n{\"type\":\"message\",\"message\":{\"role\":\"user\",\"content\":\"hi\"}}\n"
        let real = root.appendingPathComponent("real.jsonl")
        try body.write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.jsonl"), withDestinationURL: real)

        let found = SessionHistory.discover(engine: .pi, workspace: nil, root: root)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found.first?.reference.hasSuffix("/real.jsonl") == true)
        XCTAssertEqual(found.first?.workingDirectory, NSHomeDirectory())
        XCTAssertEqual(found.first?.isAvailable, true)
    }
}
