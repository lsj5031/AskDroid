import Darwin
import Foundation

/// A backend that can hold a multi-turn conversation by driving a CLI process.
///
/// The lifecycle is `begin` once per conversation, then any number of
/// `send`/`interrupt`/`reset` rounds, then `close`. A turn ending is not a
/// session ending: only `close` (or an unexpected process exit) retires the
/// CLI process.
protocol EngineClient: AnyObject, Sendable {
    /// Launch the CLI and initialize a session. Idempotent per engine: a new
    /// `begin` retires the previous session.
    func begin(
        settings: AppSettings,
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async throws -> SessionHandle

    /// Launch the CLI on a saved session instead of a fresh one. Returns
    /// only once the engine confirmed the session loaded, so a bad pick
    /// fails here rather than on the next turn. The process runs in the
    /// session's own working directory.
    func resume(
        _ session: SessionSummary,
        settings: AppSettings,
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async throws -> SessionHandle

    /// Run a new turn on an existing session. Returns when the turn settles;
    /// the session stays usable.
    func send(_ request: EngineRequest, turnID: UUID, to handle: SessionHandle) async

    /// Stop the current turn. The session stays usable.
    func interrupt(_ handle: SessionHandle) async

    /// Deliver input while a turn is streaming (plan 008 Phase 7). Engines
    /// without a usable wire path throw `.steeringUnsupported`; the session
    /// then queues the message client-side instead.
    func queue(_ request: EngineRequest, to handle: SessionHandle) async throws

    /// Whether `queue(_:)` injects input into the live turn on the wire.
    /// Engines without wire steering have their steered messages queued
    /// client-side by the session and sent as the next turn instead.
    var steersOnWire: Bool { get }

    /// Names the session where the engine supports it (Pi's
    /// `set_session_name`). Engines that derive titles themselves (droid's
    /// `session_title_updated`) ignore this; their titles arrive as events.
    func setName(_ name: String, to handle: SessionHandle) async

    /// Clear conversation context without dropping the session where the
    /// engine supports it.
    func reset(_ handle: SessionHandle) async -> Bool

    /// Graceful shutdown.
    func close(_ handle: SessionHandle) async

    /// Legacy one-shot convenience: `begin` → one turn → `close`. Retained so
    /// existing call sites and tests keep working; new code should hold a
    /// `SessionHandle` instead.
    func run(
        _ request: EngineRequest,
        runID: UUID,
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async

    /// Legacy cancel for one-shot `run`s: kills the process. Superseded by
    /// `interrupt(_:)`, which ends the turn and keeps the session.
    func cancel(runID: UUID) async
}

extension EngineClient {
    /// Runs a turn on an existing session. Identical for every engine — the
    /// per-turn pipeline lives on the handle.
    func send(_ request: EngineRequest, turnID: UUID, to handle: SessionHandle) async {
        await handle.send(request, turnID: turnID)
    }

    func queue(_ request: EngineRequest, to handle: SessionHandle) async throws {
        throw EngineError.steeringUnsupported(await handle.engine)
    }

    var steersOnWire: Bool { false }

    func setName(_ name: String, to handle: SessionHandle) async {}
}

enum Engine: String, CaseIterable, Identifiable, Sendable {
    case pi = "pi"
    case droid = "droid"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pi: "Pi"
        case .droid: "Droid"
        }
    }

    var binaryName: String {
        switch self {
        case .pi: "pi"
        case .droid: "droid"
        }
    }
}

enum EngineError: LocalizedError, Equatable {
    case binaryNotFound(Engine)
    case notAuthenticated(Engine)
    case protocolFailure(String)
    case cancelled
    case failed(String)
    /// The engine has no wire path for mid-turn input (plan 008 Phase 7).
    case steeringUnsupported(Engine)

    // Backwards-compatibility helpers for legacy call sites
    static var binaryNotFound: EngineError { .binaryNotFound(.droid) }
    static var notAuthenticated: EngineError { .notAuthenticated(.droid) }

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let engine):
            "\(engine.title) was not found. Install the CLI or set its path in Settings."
        case .notAuthenticated(let engine):
            "\(engine.title) is not authenticated. Run `\(engine.binaryName)` in Terminal and sign in."
        case .protocolFailure(let message):
            message
        case .cancelled:
            "Cancelled."
        case .failed(let message):
            message
        case .steeringUnsupported(let engine):
            "Steering isn't supported on \(engine.title) yet. Wait for the current turn to finish."
        }
    }
}

struct EngineRequest: Sendable {
    var prompt: String
    var images: [AttachedImage]
    var settings: AppSettings
}

struct EngineResult: Sendable {
    var text: String
    var model: String?
    var duration: TimeInterval
    var tokenUsage: TokenUsage?
    var archiveURL: URL?
    var archiveError: String?
}

enum EngineEvent: Sendable {
    case started(UUID)
    case activity(UUID, String)
    case thinking(UUID, String)
    case textDelta(UUID, String)
    case log(UUID, String)
    case completed(UUID, EngineResult)
    case failed(UUID, String)
    /// The turn stopped without completing; the session stays usable.
    case interrupted(UUID)
    /// Context-window fill reported by the engine after a turn.
    case contextStats(used: Int, limit: Int)
    /// Steering queue changes (plan 008 Phase 7).
    case queueChanged([String])
    /// Pi cleared its queue during an abort; texts restored to the composer.
    case queueRestored([String])
    /// The engine accepted a steered prompt: it is now in the live turn.
    case steerAccepted
    /// Pi rejected a steered prompt; the text was not delivered.
    case steerRejected(text: String, error: String)
    /// The engine named the session (droid's `session_title_updated`).
    case sessionTitle(String)
    /// The CLI process is gone. `nil` reason means we closed it ourselves.
    case sessionEnded(String?)
    /// A session was established and is ready for turns.
    case sessionReady(SessionHandle, model: String?)
}

// Legacy typealiases for backwards compatibility
typealias DroidRunRequest = EngineRequest
typealias DroidRunResult = EngineResult
typealias DroidRunEvent = EngineEvent
typealias DroidEngineError = EngineError
typealias DroidProcessIO = ProcessIO
typealias DroidProcessLaunching = ProcessLaunching

protocol ProcessLaunching: Sendable {
    func launch(
        executable: String,
        arguments: [String],
        environment: [String: String],
        cwd: String
    ) throws -> any ProcessIO
}

protocol ProcessIO: AnyObject, Sendable {
    var standardOutput: FileHandle { get }
    var standardError: FileHandle { get }
    var readersAreClosed: Bool { get }
    func write(_ line: String) throws
    func terminate()
    func waitUntilExit() -> Int32

    /// Forces EOF on our side once the process is known dead (fold-in of plan
    /// 002): a surviving grandchild holding the pipe's write end would
    /// otherwise block the stdout/stderr readers forever.
    func closeReaders()
}

final class FoundationProcess: ProcessIO, @unchecked Sendable {
    let process: Process
    let stdin: FileHandle
    let standardOutput: FileHandle
    let standardError: FileHandle
    private let stateLock = NSLock()
    private var readersClosed = false
    private var terminateRequestedStorage = false
    private var stdinClosed = false

    /// Test observability (read under stateLock).
    var terminateRequested: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return terminateRequestedStorage
    }

    init(process: Process, stdin: FileHandle, stdout: FileHandle, stderr: FileHandle) {
        self.process = process
        self.stdin = stdin
        self.standardOutput = stdout
        self.standardError = stderr
    }

    var readersAreClosed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return readersClosed
    }

    func write(_ line: String) throws {
        var payload = line
        if !payload.hasSuffix("\n") {
            payload.append("\n")
        }
        guard let data = payload.data(using: .utf8) else { return }
        try stdin.write(contentsOf: data)
    }

    func terminate() {
        // Once only: pi treats a second signal during shutdown as an
        // immediate exit skipping dispose, and several callers (stderr-auth,
        // shutdown, timeout fallback) can race here.
        stateLock.lock()
        if terminateRequestedStorage { stateLock.unlock(); return }
        terminateRequestedStorage = true
        stateLock.unlock()
        if process.isRunning {
            process.terminate()
        }
        closeStdinOnce()
    }

    private func closeStdinOnce() {
        stateLock.lock()
        if stdinClosed { stateLock.unlock(); return }
        stdinClosed = true
        stateLock.unlock()
        try? stdin.close()
    }

    func waitUntilExit() -> Int32 {
        process.waitUntilExit()
        return process.terminationStatus
    }

    func closeReaders() {
        // Deliberately does NOT close the stdout/stderr read handles: a
        // reader parked in availableData() would raise on a closed descriptor,
        // and close(2) does not wake a blocked read on Darwin anyway. The
        // kernel delivers real EOF once the process's own write ends die with
        // it; this call closes our stdin half and records that teardown ran.
        // (Full force-EOF semantics remain plan 002's scope.)
        stateLock.lock()
        readersClosed = true
        stateLock.unlock()
        closeStdinOnce()
    }
}

struct FoundationProcessLauncher: ProcessLaunching {
    func launch(
        executable: String,
        arguments: [String],
        environment: [String: String],
        cwd: String
    ) throws -> any ProcessIO {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.environment = environment

        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        // A CLI can exit between any two RPC writes. Return EPIPE, not a fatal SIGPIPE.
        guard fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try process.run()
        return FoundationProcess(
            process: process,
            stdin: stdin.fileHandleForWriting,
            stdout: stdout.fileHandleForReading,
            stderr: stderr.fileHandleForReading
        )
    }
}

/// How a turn reached its terminal state. A turn ending is not a session
/// ending: every outcome leaves the CLI process alive unless a caller
/// explicitly closes it.
enum TurnOutcome: Equatable, Sendable {
    case completed
    case failed
    case interrupted
}

/// Signals that a turn reached a terminal state. The runner supplies the
/// implementation; engines call it from their line handler.
typealias TurnEnder = @Sendable (TurnState, TurnOutcome) async -> Void

/// Lives as long as the CLI process. Session-scoped identity and negotiation
/// state; nothing here describes a single turn.
actor EngineSession {
    /// What a claimed JSON-RPC request id was spent on, so responses can be
    /// correlated now that ids are monotonic instead of hardcoded.
    enum RequestKind: Equatable {
        case initialize
        case userMessage
        case interrupt
        case contextStats
        case closeSession
        /// A steered prompt sent while another turn is streaming; carries
        /// the prompt text so a rejection can restore it to the composer.
        case steer(String)
        /// Droid's `load_session` handshake for a resumed session.
        case loadSession
        /// Droid's `update_session_settings`, re-applying AskDroid's
        /// overrides on a resumed session.
        case updateSettings
        /// Pi abort confirmation (waits for idle before responding).
        case abort
        /// Pi clear_queue before abort; returns the cleared texts.
        case clearQueue
        /// Pi new_session confirmation; may be vetoed by extensions.
        case newSession
        /// Pi set_session_name; confirmation arrives as session_info_changed.
        case sessionName
    }

    /// A correlated command response (abort/clear_queue/new_session) kept
    /// until its waiter consumes it, so a fast response is never lost.
    struct CommandResponse: Sendable {
        var success: Bool
        var error: String?
        var cancelled: Bool?
        var steering: [String] = []
        var followUp: [String] = []
    }

    let engine: Engine
    let settings: AppSettings
    private(set) var sessionID: String?
    private(set) var model: String?
    private(set) var didInitialize = false
    private(set) var didAccept = false
    private(set) var isClosed = false
    /// Why the initialization handshake was refused (e.g. droid's "Session
    /// not found"). Readiness waits fail fast on this instead of timing out.
    private(set) var initializeError: String?
    private(set) var nextRequestID = 1
    private var pendingRequests: [String: RequestKind] = [:]
    private var commandResponses: [String: CommandResponse] = [:]

    init(engine: Engine, settings: AppSettings) {
        self.engine = engine
        self.settings = settings
        // Seed with the operator override; the engine's reported model
        // replaces it once known.
        self.model = settings.modelOverride.trimmedOrNil
    }

    /// Monotonic JSON-RPC request id so responses correlate across turns.
    func claimRequestID() -> String {
        defer { nextRequestID += 1 }
        return String(nextRequestID)
    }

    /// Claims the next request id and remembers what it was for.
    func registerRequest(as kind: RequestKind) -> String {
        let id = claimRequestID()
        pendingRequests[id] = kind
        return id
    }

    func requestKind(for id: String) -> RequestKind? {
        pendingRequests[id]
    }

    func fulfillRequest(id: String) {
        pendingRequests[id] = nil
    }

    func recordCommandResponse(id: String, _ response: CommandResponse) {
        commandResponses[id] = response
    }

    func forgetCommandResponse(id: String) {
        commandResponses[id] = nil
        pendingRequests[id] = nil
    }

    /// Polls for a correlated command response (same idiom as awaitReady).
    /// Returns nil on timeout or when the process's readers are closed;
    /// consumes the store entry either way.
    func awaitCommandResponse(id: String, timeoutSeconds: Int, process: any ProcessIO) async -> CommandResponse? {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while true {
            if let response = commandResponses[id] {
                forgetCommandResponse(id: id)
                return response
            }
            if process.readersAreClosed || Date() >= deadline {
                forgetCommandResponse(id: id)
                return nil
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func setSessionID(_ id: String) {
        guard let id = id.trimmedOrNil else { return }
        sessionID = id
    }

    func setModel(_ model: String) {
        guard let model = model.trimmedOrNil else { return }
        self.model = model
    }

    func markInitialized() {
        didInitialize = true
    }

    func failInitialize(_ message: String) {
        if initializeError == nil { initializeError = message }
    }

    func markAccepted() {
        didAccept = true
    }

    func markClosed() {
        isClosed = true
    }

    /// Forgets conversation-scoped identity after an in-process reset (Pi's
    /// `new_session`). Request ids stay monotonic so late responses can never
    /// collide with new ones.
    func resetContext() {
        sessionID = nil
    }
}

/// Lives for exactly one turn. Everything the HUD shows about a turn —
/// answer, usage, timing, diagnostics — is scoped here so one turn's state
/// can never bleed into the next.
actor TurnState {
    let turnID: UUID
    let request: EngineRequest
    private(set) var startedAt: Date
    private(set) var answer = ""
    private(set) var tokenUsage: TokenUsage?
    private(set) var lastError: String?
    /// Assistant error deferred until agent_settled: pi may retry or
    /// compact-and-retry it away, so it must not fail the turn eagerly.
    private(set) var pendingError: String?
    /// First stop request (interrupt vs timeout) wins; settled honors it.
    private(set) var stopOutcome: TurnOutcome?
    private(set) var outcome: TurnOutcome?
    private(set) var log: [String] = []

    init(turnID: UUID, request: EngineRequest, startedAt: Date) {
        self.turnID = turnID
        self.request = request
        self.startedAt = startedAt
    }

    var isEnded: Bool { outcome != nil }

    func append(_ text: String) {
        answer.append(text)
    }

    func setUsage(_ usage: TokenUsage) {
        tokenUsage = usage
    }

    /// Rewinds the turn clock from an engine-reported duration (droid sends
    /// `durationMs` on completion).
    func applyDuration(durationMs: Double) {
        startedAt = Date().addingTimeInterval(-(durationMs / 1000))
    }

    func mark(error: String) {
        // First error wins: a later mark (e.g. from a timeout racing process
        // teardown) would only mask the real cause.
        if lastError == nil { lastError = error }
    }

    func setPendingError(_ error: String) {
        if pendingError == nil { pendingError = error }
    }

    func clearPendingError() {
        pendingError = nil
    }

    @discardableResult
    func requestStop(_ outcome: TurnOutcome) -> Bool {
        guard stopOutcome == nil else { return false }
        stopOutcome = outcome
        return true
    }

    /// Ends the turn. The first outcome wins; later calls are no-ops so a
    /// timeout racing a protocol completion cannot flip the result.
    @discardableResult
    func end(_ result: TurnOutcome, tokenUsage usage: TokenUsage? = nil) -> Bool {
        if outcome != nil { return false }
        if let usage { tokenUsage = usage }
        outcome = result
        return true
    }

    func appendLog(_ line: String) {
        let cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if log.last == cleaned { return }
        log.append(cleaned)
        if log.count > 40 {
            log.removeFirst(log.count - 40)
        }
    }

    func snapshot() -> (
        request: EngineRequest,
        startedAt: Date,
        answer: String,
        tokenUsage: TokenUsage?,
        lastError: String?,
        outcome: TurnOutcome?,
        log: [String]
    ) {
        (request, startedAt, answer, tokenUsage, lastError, outcome, log)
    }
}

enum EngineSupport {
    /// Shared terminal flow for a completed turn: emit `.completed`. Called
    /// by the runner when a turn ends — never by the engines themselves.
    /// Archiving lives in `AskSession` (plan 008 Phase 8): only it sees the
    /// whole transcript, and the archive is one file per conversation,
    /// rewritten as turns complete.
    static func emitCompletion(
        session: EngineSession,
        turn: TurnState,
        turnID: UUID,
        engine: Engine,
        onEvent: @Sendable (EngineEvent) -> Void
    ) async {
        let snapshot = await turn.snapshot()
        let model = await session.model
        let duration = Date().timeIntervalSince(snapshot.startedAt)
        if snapshot.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onEvent(.log(turnID, "\(engine.title) ended the run with no text answer."))
        }
        onEvent(.completed(turnID, EngineResult(
            text: snapshot.answer,
            model: model,
            duration: duration,
            tokenUsage: snapshot.tokenUsage,
            archiveURL: nil,
            archiveError: nil
        )))
    }

    /// Shared activity label mapping across engines
    static func activityLabel(for toolName: String) -> String {
        switch toolName.lowercased() {
        case "read", "readfile", "read_file":
            "Reading files…"
        case "grep", "rg", "search", "search_files", "find":
            "Searching…"
        case "glob", "ls", "list", "list_files":
            "Listing files…"
        case "execute", "execute-cli", "bash", "shell":
            "Running a command…"
        case "applypatch", "apply_patch", "edit", "write":
            "Editing…"
        case "web_search":
            "Searching the web…"
        default:
            toolName.isEmpty ? "Working…" : "Using \(toolName)…"
        }
    }

    /// Session-state variables pi injects into shells it spawns (see pi's
    /// environment-variables docs). A fresh child session is never the
    /// parent pi session, so these are always scrubbed — mirroring pi's own
    /// deletion list for nested processes. Inert for pi startup, but stale
    /// and misleading for extensions and droid's shell tools.
    static let piSessionEnvironmentKeys = [
        "PI_SESSION_ID", "PI_SESSION_FILE",
        "PI_PROVIDER", "PI_MODEL", "PI_REASONING_LEVEL",
    ]

    /// Config-redirection variables. Scrubbed only when pi session markers
    /// are present in `base` (i.e. AskDroid was launched from inside a pi
    /// session, whose agent dir must not become the child's). A deliberate
    /// launchctl-set agent dir arrives without session markers and is
    /// honored. TAU_* included: pi derives these names from its app name,
    /// so a fork binary discovered as `pi` would read them.
    static let piConfigEnvironmentKeys = [
        "PI_CODING_AGENT_DIR", "PI_CODING_AGENT_SESSION_DIR",
        "PI_PACKAGE_DIR", "PI_MANAGED_INSTALL_ROOT",
        "TAU_CODING_AGENT_DIR", "TAU_CODING_AGENT_SESSION_DIR",
    ]

    static func isFromPiSession(base: [String: String]) -> Bool {
        piSessionEnvironmentKeys.contains { !(base[$0] ?? "").isEmpty }
    }

    /// PATH entries pi prepends for its own agent dir (e.g.
    /// `~/.free-pi/agent/bin`) when AskDroid is launched from a pi session.
    /// The default `~/.pi/agent/bin` is pi's legitimate managed-shim dir
    /// and is never treated as stale.
    static func stalePiAgentBins(
        base: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> [String] {
        guard isFromPiSession(base: base) else { return [] }
        let ownBin = "\(home)/.pi/agent/bin"
        var stale: [String] = []
        for key in ["PI_CODING_AGENT_DIR", "TAU_CODING_AGENT_DIR"] {
            guard let dir = base[key], !dir.isEmpty else { continue }
            let bin = (dir as NSString).expandingTildeInPath + "/bin"
            if bin != ownBin { stale.append(bin) }
        }
        return stale
    }

    /// Environment for a child CLI process: inherited env minus pi
    /// session-state leakage, plus PATH augmentation so CLIs installed
    /// outside the GUI session's PATH are found, plus a HOME guarantee
    /// (filled only when missing/empty; a deliberate value is preserved).
    static func augmentedEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> [String: String] {
        var environment = base
        for key in piSessionEnvironmentKeys {
            environment.removeValue(forKey: key)
        }
        let staleBins = stalePiAgentBins(base: base, home: home)
        if isFromPiSession(base: base) {
            for key in piConfigEnvironmentKeys {
                environment.removeValue(forKey: key)
            }
        }
        if (environment["HOME"] ?? "").isEmpty {
            environment["HOME"] = home
        }
        let extras = [
            "\(home)/.local/bin",
            "\(home)/.local/share/mise/shims",
            "\(home)/.npm-global/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
        let current = (environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
            .filter { !staleBins.contains($0) }
            .joined(separator: ":")
        environment["PATH"] = (extras + [current]).joined(separator: ":")
        return environment
    }
}

enum EngineProcessRunner {
    /// Outcome of an engine-confirmed abort (clear_queue + abort for pi).
    struct AbortResult: Sendable {
        var confirmed: Bool
        var clearedTexts: [String]
    }

    typealias LineHandler = @Sendable (
        _ line: String,
        _ process: any ProcessIO,
        _ session: EngineSession,
        _ turn: TurnState,
        _ turnEnded: TurnEnder
    ) async -> Void

    struct Configuration: Sendable {
        let engine: Engine
        let initialActivity: String
        /// Sent once per session right after launch (droid's
        /// `initialize_session`; Pi has no handshake).
        let initializeSession: @Sendable (any ProcessIO, EngineSession) async throws -> Void
        // Session-scoped guard for initialization.
        let acceptTimeoutSeconds: Int
        let acceptTimeoutMessage: String
        let isInitialAccepted: @Sendable (EngineSession) async -> Bool
        // Per-turn timeout. Internal until a plan exposes these knobs
        // (absorbs plan 003).
        let turnTimeoutSeconds: Int
        let turnTimeoutMessage: String
        let isAuthError: @Sendable (String) -> Bool
        let handleLine: LineHandler
        /// Writes one turn's user message (droid `add_user_message`, Pi
        /// `prompt`). Called after the initialization handshake is accepted.
        let composeTurnMessage: @Sendable (any ProcessIO, EngineSession, TurnState) async throws -> Void
        /// Bookkeeping fired on the process after every settled turn in a
        /// persistent session (context-stats requests). Failures are ignored.
        let turnDidEnd: (@Sendable (any ProcessIO, EngineSession) async -> Void)?
        /// Called by the engine's line handler when a turn reaches a terminal
        /// state. The handle finalizes the turn and returns to idle — the
        /// process keeps running.
        let onTurnEnd: TurnEnder
        /// Called once the process has exited and readers have joined
        /// (or the join timed out).
        let onProcessExit: @Sendable (_ status: Int32) async -> Void
        /// Confirmed stop for the running turn (pi: clear_queue then abort,
        /// awaiting responses). Nil preserves immediate-end semantics (droid).
        let abortTurn: (@Sendable (any ProcessIO, EngineSession, TurnState) async -> AbortResult)?
        /// Client grace for an abort confirmation before giving up.
        let abortGraceSeconds: Int

        init(
            engine: Engine,
            initialActivity: String,
            initializeSession: @escaping @Sendable (any ProcessIO, EngineSession) async throws -> Void,
            acceptTimeoutSeconds: Int = 25,
            acceptTimeoutMessage: String,
            turnTimeoutSeconds: Int = 600,
            turnTimeoutMessage: String,
            isInitialAccepted: @escaping @Sendable (EngineSession) async -> Bool,
            isAuthError: @escaping @Sendable (String) -> Bool,
            handleLine: @escaping LineHandler,
            composeTurnMessage: @escaping @Sendable (any ProcessIO, EngineSession, TurnState) async throws -> Void,
            turnDidEnd: (@Sendable (any ProcessIO, EngineSession) async -> Void)? = nil,
            onTurnEnd: @escaping TurnEnder,
            onProcessExit: @escaping @Sendable (_ status: Int32) async -> Void,
            abortTurn: (@Sendable (any ProcessIO, EngineSession, TurnState) async -> AbortResult)? = nil,
            abortGraceSeconds: Int = 30
        ) {
            self.engine = engine
            self.initialActivity = initialActivity
            self.initializeSession = initializeSession
            self.acceptTimeoutSeconds = acceptTimeoutSeconds
            self.acceptTimeoutMessage = acceptTimeoutMessage
            self.turnTimeoutSeconds = turnTimeoutSeconds
            self.turnTimeoutMessage = turnTimeoutMessage
            self.isInitialAccepted = isInitialAccepted
            self.isAuthError = isAuthError
            self.handleLine = handleLine
            self.composeTurnMessage = composeTurnMessage
            self.turnDidEnd = turnDidEnd
            self.onTurnEnd = onTurnEnd
            self.onProcessExit = onProcessExit
            self.abortTurn = abortTurn
            self.abortGraceSeconds = abortGraceSeconds
        }
    }
}

/// A live, multi-turn conversation with one CLI process. Returned by
/// `EngineClient.begin(settings:onEvent:)`; callers hold it and pass it back
/// for every turn.
///
/// The handle owns the process-lifetime supervision that used to live in the
/// one-shot runner: stdout/stderr readers that exit on EOF only, a death watch
/// that classifies unexpected exits, and a per-turn pipeline (readiness gate,
/// user message, timer, settlement, finalization). A turn ending is a protocol
/// event; only `shutdown` — or the process itself dying — ends the session.
actor SessionHandle {
    /// One-shot runs terminate the process as soon as the turn settles (the
    /// legacy `run(_:)` convenience); persistent sessions keep it alive for
    /// the next turn.
    enum TurnLifetime {
        case persistent
        case oneShot
    }

    let engine: Engine
    /// Where the CLI runs. A resumed session runs in its own folder, which
    /// may differ from the settings' working directory.
    let workingDirectory: String

    private let settings: AppSettings
    private let config: EngineProcessRunner.Configuration
    private let sink: @Sendable (EngineEvent) -> Void
    private let makeProcess: @Sendable () async throws -> any ProcessIO

    private struct Connection {
        let id = UUID()
        let process: any ProcessIO
        let state: EngineSession
    }

    private var connection: Connection?
    private var readers: [Task<Void, Never>] = []
    private var deathWatch: Task<Void, Never>?
    private(set) var currentTurn: TurnState?
    /// Most recent turn, kept after it ends so session-scoped traffic (late
    /// RPC responses, context stats) still has somewhere to dispatch.
    private var lastTurn: TurnState?
    private var settler: TurnSettler?
    /// True from send() entry until it returns; concurrent sends fail fast
    /// instead of overwriting currentTurn/settler/turnTimer.
    private var isSendingTurn = false
    private var turnTimer: Task<Void, Never>?
    /// Bound on joining stdout/stderr readers after process exit; a
    /// grandchild holding the pipes must not hang the death-watch forever.
    var readerJoinTimeout: Duration = .milliseconds(500)
    private(set) var lastExitStatus: Int32?
    private(set) var didClose = false
    /// Set synchronously inside `open()` so concurrent callers can't launch
    /// twice while the first open is suspended in the launcher.
    private var isOpening = false

    init(
        engine: Engine,
        settings: AppSettings,
        sink: @escaping @Sendable (EngineEvent) -> Void,
        config: EngineProcessRunner.Configuration,
        workingDirectory: String? = nil,
        makeProcess: @escaping @Sendable () async throws -> any ProcessIO
    ) {
        self.engine = engine
        self.workingDirectory = workingDirectory ?? settings.resolvedWorkingDirectory
        self.settings = settings
        self.sink = sink
        self.config = config
        self.makeProcess = makeProcess
    }

    // MARK: Accessors for engines

    var process: (any ProcessIO)? { connection?.process }
    var state: EngineSession? { connection?.state }

    func writeLine(_ line: String) throws {
        guard let connection else {
            throw EngineError.failed("The \(engine.title) session is not connected.")
        }
        try connection.process.write(line)
    }

    func liveTurnExists() async -> Bool {
        guard let turn = currentTurn else { return false }
        return await !turn.isEnded
    }

    // MARK: Lifecycle

    /// Launches the CLI, starts the process-lifetime readers and death watch,
    /// and sends the engine's initialization handshake. Readiness is awaited
    /// per turn (see `send`) so cancelling never blocks `begin`.
    func open() async throws {
        guard connection == nil, !isOpening else { return }
        isOpening = true
        defer { isOpening = false }
        lastExitStatus = nil
        let process = try await makeProcess()
        let state = EngineSession(engine: engine, settings: settings)
        let conn = Connection(process: process, state: state)
        connection = conn
        if currentTurn == nil {
            // stdout routing needs a turn to dispatch against. Without this
            // placeholder, a handshake response that beats the first turn
            // (always, for a resume awaited before any send) is dropped.
            lastTurn = TurnState(
                turnID: UUID(),
                request: EngineRequest(prompt: "", images: [], settings: settings),
                startedAt: Date()
            )
        }
        startSupervision(process: process, state: state, connectionID: conn.id)
        do {
            try await config.initializeSession(process, state)
        } catch {
            process.terminate()
            throw error
        }
    }

    /// Runs one turn to completion. Returns when the turn settles; unless
    /// `lifetime` is `.oneShot`, the process stays alive for the next turn.
    func send(_ request: EngineRequest, turnID: UUID, lifetime: TurnLifetime = .persistent) async {
        guard !isSendingTurn else {
            sink(.failed(turnID, EngineError.failed("A \(engine.title) turn is already running.").localizedDescription))
            return
        }
        isSendingTurn = true
        defer { isSendingTurn = false }
        if didClose {
            sink(.failed(turnID, EngineError.failed("The \(engine.title) session is closed.").localizedDescription))
            return
        }

        // A dead connection is replaced before the turn starts so a crash on
        // turn N doesn't poison turn N+1. `readersAreClosed` is set by the
        // death watch after `waitUntilExit` returns, so it proves the process
        // is gone even if `lastExitStatus` hasn't landed yet.
        if let conn = connection, conn.process.readersAreClosed || lastExitStatus != nil {
            connection = nil
        }
        // A reset/relaunch may be mid-flight; ride along instead of opening a
        // second process.
        while connection == nil, isOpening, !didClose {
            try? await Task.sleep(for: .milliseconds(10))
        }
        if connection == nil {
            guard lifetime == .persistent else {
                sink(.failed(turnID, EngineError.failed("The \(engine.title) session has exited.").localizedDescription))
                return
            }
            do {
                try await open()
            } catch {
                sink(.failed(turnID, error.localizedDescription))
                return
            }
        }
        guard let conn = connection else {
            sink(.failed(turnID, "Could not start a \(engine.title) session."))
            return
        }

        sink(.activity(turnID, config.initialActivity))
        sink(.log(turnID, "cwd \(workingDirectory)"))

        let turn = TurnState(turnID: turnID, request: request, startedAt: Date())
        currentTurn = turn
        lastTurn = turn
        let settle = TurnSettler()
        settler = settle

        let timeoutSeconds = config.turnTimeoutSeconds
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled else { return }
            await self?.timeOut(turn)
        }
        turnTimer = timer

        let ready = await waitForReady(state: conn.state, process: conn.process, turn: turn)
        if ready, !(await turn.isEnded) {
            do {
                try await config.composeTurnMessage(conn.process, conn.state, turn)
            } catch {
                await turn.mark(error: error.localizedDescription)
                await endTurn(turn, .failed)
            }
        }

        await settle.wait()
        timer.cancel()
        turnTimer = nil

        if lifetime == .oneShot {
            // Legacy epilogue: the run owns the process, so shut it down now
            // that the turn has settled.
            conn.process.terminate()
            if let deathWatch { _ = await deathWatch.value }
        } else if let turnDidEnd = config.turnDidEnd {
            // Post-turn bookkeeping (context stats). Failures are noise.
            await turnDidEnd(conn.process, conn.state)
        }

        await finalize(turn, state: conn.state)

        if currentTurn?.turnID == turnID {
            currentTurn = nil
            settler = nil
        }
    }

    /// Ends the in-flight turn as `.interrupted`. The session — and the
    /// process — stay usable for the next turn.
    func interruptCurrentTurn() async {
        guard let turn = currentTurn, await !turn.isEnded else { return }
        await endTurn(turn, .interrupted)
    }

    /// Confirmed stop for the running turn (pi): asks the engine to clear
    /// its queue and abort, awaiting confirmation before the turn ends, so
    /// no queued work leaks into the next turn. First stop request wins
    /// between interrupt and timeout; the loser rides the winner's outcome
    /// for a bounded time. Unconfirmed aborts still end the turn locally:
    /// timeouts (.failed) terminate a wedged process as a last resort,
    /// interrupts keep the session (the next prompt is then a recoverable
    /// rejection if pi is still busy).
    func stopCurrentTurn(_ outcome: TurnOutcome, markError: String? = nil) async {
        guard let turn = currentTurn, await !turn.isEnded else { return }
        let wonStop = await turn.requestStop(outcome)
        if let markError {
            await turn.mark(error: markError)
        }
        guard wonStop else {
            await waitForTurnEnd(turn, timeoutSeconds: config.abortGraceSeconds + 15)
            return
        }
        sink(.activity(turn.turnID, outcome == .interrupted ? "Stopping…" : "Stopping timed-out turn…"))
        guard let conn = connection, let abortTurn = config.abortTurn else {
            await endTurn(turn, outcome)
            return
        }
        let result = await abortTurn(conn.process, conn.state, turn)
        if result.confirmed {
            // agent_settled normally already ended the turn (pi emits it
            // before the abort response); an idle abort produces none.
            await waitForTurnEnd(turn, timeoutSeconds: 5)
        }
        if await !turn.isEnded {
            if !result.confirmed, outcome == .failed {
                conn.process.terminate()
            }
            await endTurn(turn, outcome)
        }
    }

    private func waitForTurnEnd(_ turn: TurnState, timeoutSeconds: Int) async {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while !(await turn.isEnded), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Forgets conversation-scoped identity after an in-process reset.
    func clearConversationContext() async {
        await connection?.state.resetContext()
    }

    /// Tears the current process down and launches a fresh one in its place.
    /// Used by engines whose reset semantics require a new process (droid).
    func relaunch() async throws {
        await shutdown()
        didClose = false
        try await open()
    }

    /// Graceful shutdown: stops timers, terminates the process, joins the
    /// death watch.
    func shutdown() async {
        turnTimer?.cancel()
        turnTimer = nil
        currentTurn = nil
        settler = nil
        didClose = true
        guard let conn = connection else { return }
        connection = nil
        conn.process.terminate()
        if let deathWatch { _ = await deathWatch.value }
        readers = []
        deathWatch = nil
    }

    /// Immediate teardown without graceful-close bookkeeping. The legacy
    /// `cancel(runID:)` path uses this; the death watch classifies the turn.
    func terminateProcess() async {
        didClose = true
        connection?.process.terminate()
        connection = nil
    }

    // MARK: Turn pipeline

    /// Waits for the engine's initialization handshake. Returns false when
    /// the turn was ended while waiting (cancel, process death, timeout) —
    /// the caller then skips composing the turn message.
    private func waitForReady(state: EngineSession, process: any ProcessIO, turn: TurnState) async -> Bool {
        if await config.isInitialAccepted(state) { return true }
        let deadline = Date().addingTimeInterval(TimeInterval(config.acceptTimeoutSeconds))
        while !(await config.isInitialAccepted(state)) {
            if await turn.isEnded { return false }
            if let refusal = await state.initializeError {
                await turn.mark(error: refusal)
                await endTurn(turn, .failed)
                return false
            }
            if process.readersAreClosed || lastExitStatus != nil { return false }
            if Date() >= deadline {
                await turn.mark(error: config.acceptTimeoutMessage)
                process.terminate()
                await endTurn(turn, .failed)
                return false
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// Waits for the initialization handshake outside any turn. Used by
    /// resume so a session that won't load is reported where it was picked.
    func awaitReady() async throws {
        guard let conn = connection else {
            throw EngineError.failed("Could not start a \(engine.title) session.")
        }
        let deadline = Date().addingTimeInterval(TimeInterval(config.acceptTimeoutSeconds))
        while !(await config.isInitialAccepted(conn.state)) {
            if let refusal = await conn.state.initializeError {
                throw EngineError.failed(refusal)
            }
            if conn.process.readersAreClosed || lastExitStatus != nil {
                throw EngineError.failed("\(engine.title) exited before the session loaded.")
            }
            if Date() >= deadline {
                conn.process.terminate()
                throw EngineError.failed(config.acceptTimeoutMessage)
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func timeOut(_ turn: TurnState) async {
        guard currentTurn === turn, await !turn.isEnded, await turn.stopOutcome == nil else { return }
        await stopCurrentTurn(.failed, markError: config.turnTimeoutMessage)
    }

    /// The `TurnEnder` implementation. The first terminal state wins the
    /// outcome, but losing that race must never prevent settlement: whenever
    /// a terminal outcome is reported for this handle's turn, the waiting
    /// `send` wakes up. Only the winner drives `onTurnEnd` bookkeeping.
    func endTurn(_ turn: TurnState, _ outcome: TurnOutcome) async {
        let wonRace = await turn.end(outcome)
        guard currentTurn === turn || lastTurn === turn else { return }
        if wonRace {
            await config.onTurnEnd(turn, outcome)
        }
        settler?.settle()
    }

    private func finalize(_ turn: TurnState, state: EngineSession) async {
        guard let outcome = await turn.outcome else { return }
        switch outcome {
        case .completed:
            await EngineSupport.emitCompletion(
                session: state,
                turn: turn,
                turnID: turn.turnID,
                engine: engine,
                onEvent: sink
            )
        case .failed:
            let message = (await turn.lastError) ?? EngineError.failed("The turn ended without a result.").localizedDescription
            sink(.failed(turn.turnID, message))
        case .interrupted:
            sink(.interrupted(turn.turnID))
        }
    }

    // MARK: Process supervision

    private func startSupervision(process: any ProcessIO, state: EngineSession, connectionID: UUID) {
        let turnEnder: TurnEnder = { [weak self] turn, outcome in
            await self?.endTurn(turn, outcome)
        }
        // Blocking `availableData` reads must not occupy Swift's cooperative
        // thread pool: a persistent session parks its readers for the life of
        // the process, and parked pool threads starve every other task. The
        // reads run on GCD utility threads and hand lines to an ordered
        // AsyncStream consumed on the pool.
        func makeLineStream(_ handle: FileHandle) -> AsyncStream<String> {
            AsyncStream { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let reader = LineReader()
                    while true {
                        let data = handle.availableData
                        if data.isEmpty { break }
                        for line in reader.push(data) {
                            continuation.yield(line)
                        }
                    }
                    continuation.finish()
                }
            }
        }

        let stdoutLines = makeLineStream(process.standardOutput)
        let stderrLines = makeLineStream(process.standardError)

        let stdoutTask = Task.detached { [weak self] in
            for await line in stdoutLines {
                await self?.route(line, process: process, state: state, turnEnder: turnEnder, isStdout: true, connectionID: connectionID)
            }
        }
        let stderrTask = Task.detached { [weak self] in
            for await line in stderrLines {
                await self?.route(line, process: process, state: state, turnEnder: turnEnder, isStdout: false, connectionID: connectionID)
            }
        }
        readers = [stdoutTask, stderrTask]
        deathWatch = Task.detached { [weak self] in
            let status = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: process.waitUntilExit())
                }
            }
            process.closeReaders()
            await self?.joinReadersWithTimeout(stdoutTask, stderrTask, timeout: self?.readerJoinTimeout ?? .milliseconds(500))
            await self?.processDidExit(status, connectionID: connectionID)
        }
    }

    private func isCurrentConnection(_ id: UUID) -> Bool {
        // Conditional form: only a *replaced* connection is stale. A nil
        // connection means teardown (shutdown/terminateProcess) already
        // ran; that exit must still land to settle the awaiting send.
        guard let conn = connection else { return true }
        return conn.id == id
    }

    /// Joins both reader tasks, but resumes after the timeout if a
    /// grandchild keeps the pipes open past process exit. Ordering is
    /// preserved (join-then-classify); only the wait is bounded.
    private func joinReadersWithTimeout(
        _ a: Task<Void, Never>, _ b: Task<Void, Never>, timeout: Duration
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            Task.detached {
                _ = await a.result
                _ = await b.result
                once.resume()
            }
            let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1_000_000_000_000_000_000
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.resume() }
        }
    }

    private func route(
        _ line: String,
        process: any ProcessIO,
        state: EngineSession,
        turnEnder: TurnEnder,
        isStdout: Bool,
        connectionID: UUID
    ) async {
        // Lines from a replaced connection's readers must not dispatch
        // into the new turn.
        guard isCurrentConnection(connectionID) else { return }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if isStdout {
            // `lastTurn` keeps session-scoped traffic dispatchable between
            // turns; handlers gate turn-scoped work on `turn.isEnded`.
            guard let turn = currentTurn ?? lastTurn else { return }
            await config.handleLine(trimmed, process, state, turn, turnEnder)
        } else {
            guard let turn = currentTurn else {
                if config.isAuthError(trimmed) {
                    await state.failInitialize(EngineError.notAuthenticated(engine).localizedDescription)
                    process.terminate()
                }
                return
            }
            await turn.appendLog(trimmed)
            sink(.log(turn.turnID, trimmed))
            if config.isAuthError(trimmed) {
                // Keep the process: the failure surfaces via the assistant
                // message error at agent_settled (see PiEngine). Terminating
                // here also double-SIGTERMs during shutdown races.
                await turn.mark(error: EngineError.notAuthenticated(engine).localizedDescription)
            }
        }
    }

    private func processDidExit(_ status: Int32, connectionID: UUID) async {
        // A replaced connection's late exit must not classify the new
        // turn/session. Conditional (not strict equality): shutdown and
        // terminateProcess nil the connection before death and depend on
        // that exit still landing.
        if let conn = connection, conn.id != connectionID { return }
        lastExitStatus = status
        // An exit that arrives before the protocol ended the turn classifies it.
        if let turn = currentTurn, await !turn.isEnded {
            // Actor reentrancy: a replacement send may have interleaved.
            guard isCurrentConnection(connectionID) else { return }
            if await turn.lastError != nil {
                await endTurn(turn, .failed)
            } else if status == SIGTERM || status == SIGKILL {
                await turn.mark(error: EngineError.cancelled.localizedDescription)
                await endTurn(turn, .failed)
            } else if status != 0 {
                await turn.mark(error: "\(engine.title) exited with status \(status).")
                await endTurn(turn, .failed)
            } else {
                await endTurn(turn, .completed)
            }
        }
        guard isCurrentConnection(connectionID) else { return }
        await config.onProcessExit(status)
        guard isCurrentConnection(connectionID) else { return }
        // An exit always wakes a waiting send, even if the protocol had
        // already settled the turn.
        settler?.settle()
        sink(.sessionEnded(didClose ? nil : "The \(engine.title) process exited."))
    }

    /// Resumes a CheckedContinuation exactly once (reader-join timeout race).
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?

        init(_ continuation: CheckedContinuation<Void, Never>) {
            self.continuation = continuation
        }

        func resume() {
            lock.lock(); defer { lock.unlock() }
            continuation?.resume()
            continuation = nil
        }
    }

    /// Resumes the awaiting turn exactly once, when the first of
    /// {turn end, process exit} settles it.
    private final class TurnSettler: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var settled = false

        func wait() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                if settled {
                    lock.unlock()
                    continuation.resume()
                    return
                }
                self.continuation = continuation
                lock.unlock()
            }
        }

        func settle() {
            lock.lock()
            defer { lock.unlock() }
            guard !settled else { return }
            settled = true
            continuation?.resume()
            continuation = nil
        }
    }
}

final class LineReader: @unchecked Sendable {
    private var buffer = Data()

    func push(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let range = buffer.range(of: Data([0x0A])) {
            let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
            buffer.removeSubrange(buffer.startIndex...range.lowerBound)
            if let line = String(data: lineData, encoding: .utf8) {
                let cleaned = line.hasSuffix("\r") ? String(line.dropLast()) : line
                if !cleaned.isEmpty {
                    lines.append(cleaned)
                }
            }
        }
        return lines
    }
}

extension String {
    var trimmedOrNil: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
