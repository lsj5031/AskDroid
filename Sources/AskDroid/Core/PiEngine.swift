import Foundation

actor PiEngine: EngineClient {
    private let launcher: any ProcessLaunching
    private let fileExists: @Sendable (String) -> Bool
    /// The session established by `begin`. A new `begin` retires it — one
    /// live CLI per engine.
    private var activeHandle: SessionHandle?
    /// Legacy one-shot runs keyed by run id so `cancel(runID:)` keeps working.
    private var legacyRuns: [UUID: SessionHandle] = [:]
    private let turnTimeoutSeconds: Int
    private let abortGraceSeconds: Int
    private let resetTimeoutSeconds: Int

    init(
        launcher: any ProcessLaunching = FoundationProcessLauncher(),
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        turnTimeoutSeconds: Int = 600,
        abortGraceSeconds: Int = 30,
        resetTimeoutSeconds: Int = 30
    ) {
        self.launcher = launcher
        self.fileExists = fileExists
        self.turnTimeoutSeconds = turnTimeoutSeconds
        self.abortGraceSeconds = abortGraceSeconds
        self.resetTimeoutSeconds = resetTimeoutSeconds
    }

    func begin(
        settings: AppSettings,
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async throws -> SessionHandle {
        try await start(settings: settings, resuming: nil, onEvent: onEvent)
    }

    func resume(
        _ session: SessionSummary,
        settings: AppSettings,
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async throws -> SessionHandle {
        guard session.engine == .pi else {
            throw EngineError.failed("That session belongs to \(session.engine.title).")
        }
        // Pi treats a missing --session path as "create it", which would
        // look like a successful resume of an empty conversation.
        guard fileExists(session.reference) else {
            throw EngineError.failed("That Pi session file no longer exists.")
        }
        let handle = try await start(settings: settings, resuming: session, onEvent: onEvent)
        do {
            try await handle.awaitReady()
        } catch {
            await close(handle)
            throw error
        }
        return handle
    }

    private func start(
        settings: AppSettings,
        resuming session: SessionSummary?,
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async throws -> SessionHandle {
        guard let executable = BinaryDiscovery.resolve(
            engine: .pi,
            override: settings.piPath,
            fileExists: fileExists
        ) else {
            throw EngineError.binaryNotFound(.pi)
        }

        let cwd: String
        if let session {
            cwd = session.workingDirectory
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw EngineError.failed("The session's folder no longer exists: \(cwd)")
            }
        } else {
            cwd = settings.resolvedWorkingDirectory
            try FileManager.default.createDirectory(
                atPath: cwd,
                withIntermediateDirectories: true
            )
        }
        try FileManager.default.createDirectory(
            atPath: settings.resolvedAnswersDirectory,
            withIntermediateDirectories: true
        )

        if let stale = activeHandle {
            activeHandle = nil
            await stale.terminateProcess()
        }

        let isResume = session != nil
        let abortGrace = abortGraceSeconds
        let config = EngineProcessRunner.Configuration(
            engine: .pi,
            initialActivity: "Opening a Pi session…",
            initializeSession: { process, state in
                // A fresh Pi process accepts prompts immediately. A resumed
                // one is probed with get_state so a session Pi can't load
                // fails at pick time.
                guard isResume else { return }
                let id = await state.registerRequest(as: .initialize)
                try process.write(try Self.encodeJSON(["id": id, "type": "get_state"]))
            },
            acceptTimeoutMessage: isResume ? "Pi did not load that session in time." : "Pi did not accept the prompt in time.",
            turnTimeoutSeconds: turnTimeoutSeconds,
            turnTimeoutMessage: "Pi did not finish in 10 minutes.",
            // Fresh sessions are ready at once; prompt acceptance is guarded
            // by the per-turn timer instead.
            isInitialAccepted: { state in isResume ? await state.didInitialize : true },
            isAuthError: { line in
                line.localizedCaseInsensitiveContains("not authenticated")
                    || line.localizedCaseInsensitiveContains("auth_unavailable")
                    || line.localizedCaseInsensitiveContains("no auth available")
                    || line.localizedCaseInsensitiveContains("invalid api key")
                    || line.localizedCaseInsensitiveContains("missing api key")
                    || line.localizedCaseInsensitiveContains("no api key found")
                    || line.localizedCaseInsensitiveContains("no models available")
            },
            handleLine: { [weak self] line, process, session, turn, turnEnded in
                await self?.handle(
                    line: line,
                    process: process,
                    session: session,
                    turn: turn,
                    turnEnded: turnEnded,
                    onEvent: onEvent
                )
            },
            composeTurnMessage: { process, session, turn in
                let id = await session.registerRequest(as: .userMessage)
                try process.write(try Self.encodeJSON(Self.promptParams(id: id, from: turn.request)))
                onEvent(.log(turn.turnID, "prompt sent"))
                onEvent(.activity(turn.turnID, "Waiting for Pi…"))
            },
            turnDidEnd: { process, session in
                // Footer meta: ask for context fill after every settled turn.
                let id = await session.registerRequest(as: .contextStats)
                do {
                    try process.write(try Self.encodeJSON(["id": id, "type": "get_session_stats"]))
                } catch {
                    await session.fulfillRequest(id: id)
                }
            },
            onTurnEnd: { _, _ in
                // Engine-side bookkeeping (context stats) rides the runner's
                // turnDidEnd hook.
            },
            onProcessExit: { _ in
                // The handle owns exit bookkeeping; nothing engine-side to do.
            },
            // Confirmed stop: clear the queue first (docs prescribe this so
            // queued work does not continue after abort), restore cleared
            // texts to the composer, then abort and await pi's idle
            // confirmation within the grace bound.
            abortTurn: { process, session, _ in
                let clearID = await session.registerRequest(as: .clearQueue)
                try? process.write(try Self.encodeJSON(["id": clearID, "type": "clear_queue"]))
                let cleared = await session.awaitCommandResponse(id: clearID, timeoutSeconds: 5, process: process)
                let texts = ((cleared?.steering) ?? []) + ((cleared?.followUp) ?? [])
                if !texts.isEmpty {
                    onEvent(.queueRestored(texts))
                }
                let abortID = await session.registerRequest(as: .abort)
                try? process.write(try Self.encodeJSON(["id": abortID, "type": "abort"]))
                let resp = await session.awaitCommandResponse(id: abortID, timeoutSeconds: abortGrace, process: process)
                return EngineProcessRunner.AbortResult(confirmed: resp?.success == true, clearedTexts: texts)
            },
            abortGraceSeconds: abortGrace
        )

        let handle = SessionHandle(
            engine: .pi,
            settings: settings,
            sink: onEvent,
            config: config,
            workingDirectory: cwd,
            makeProcess: {
                try self.launcher.launch(
                    executable: executable,
                    arguments: Self.arguments(from: settings, sessionPath: session?.reference),
                    environment: EngineSupport.augmentedEnvironment(),
                    cwd: cwd
                )
            }
        )
        activeHandle = handle
        try await handle.open()
        onEvent(.sessionReady(handle, model: nil))
        return handle
    }

    /// Wire steering (plan 008 Phase 7, verified against the CLI): a prompt
    /// sent while a turn is streaming must carry `streamingBehavior: "steer"`
    /// or Pi rejects it. Pi acknowledges on the stream and emits
    /// `queue_update` as the queue changes.
    func queue(_ request: EngineRequest, to handle: SessionHandle) async throws {
        guard let state = await handle.state else {
            throw EngineError.failed("No live \(Engine.pi.title) session.")
        }
        guard await handle.liveTurnExists() else {
            throw EngineError.failed("The Pi turn has ended — your message was not delivered.")
        }
        let id = await state.registerRequest(as: .steer(request.prompt))
        var params = Self.promptParams(id: id, from: request)
        params["streamingBehavior"] = "steer"
        do {
            try await handle.writeLine(Self.encodeJSON(params))
        } catch {
            await state.fulfillRequest(id: id)
            throw error
        }
    }

    nonisolated var steersOnWire: Bool { true }

    /// Names the session in-process (verified against the RPC spec). The
    /// name is readable back via `get_state`'s `sessionName`.
    func setName(_ name: String, to handle: SessionHandle) async {
        guard let state = await handle.state else { return }
        let id = await state.registerRequest(as: .sessionName)
        do {
            try await handle.writeLine(Self.encodeJSON(["id": id, "type": "set_session_name", "name": name]))
        } catch {
            await state.fulfillRequest(id: id)
            AskLog.line("set_session_name write failed: \(error.localizedDescription)")
        }
    }

    func interrupt(_ handle: SessionHandle) async {
        // Confirmed stop (clear_queue + abort, awaited by the handle): no
        // direct abort write, no terminate — the process keeps running and
        // queued steers cannot leak into the next turn.
        await handle.stopCurrentTurn(.interrupted)
    }

    func reset(_ handle: SessionHandle) async -> Bool {
        // Verified against the CLI: new_session clears context in-process,
        // no relaunch needed. Extensions can veto the switch, so only a
        // confirmed, uncancelled response clears local state.
        guard let process = await handle.process, let state = await handle.state else { return false }
        let id = await state.registerRequest(as: .newSession)
        do {
            try process.write(try Self.encodeJSON(["id": id, "type": "new_session"]))
        } catch {
            await state.forgetCommandResponse(id: id)
            return false
        }
        guard let resp = await state.awaitCommandResponse(id: id, timeoutSeconds: resetTimeoutSeconds, process: process),
              resp.success, resp.cancelled == false
        else { return false }
        await handle.clearConversationContext()
        return true
    }

    func close(_ handle: SessionHandle) async {
        await handle.shutdown()
        if activeHandle === handle { activeHandle = nil }
    }

    /// Legacy one-shot convenience: `begin` → one turn → `close`.
    func run(
        _ request: EngineRequest,
        runID: UUID = UUID(),
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async {
        onEvent(.started(runID))
        onEvent(.activity(runID, "Starting Pi…"))
        onEvent(.log(runID, "Looking for the pi CLI…"))

        do {
            let handle = try await begin(settings: request.settings, onEvent: onEvent)
            legacyRuns[runID] = handle
            await handle.send(request, turnID: runID, lifetime: .oneShot)
            legacyRuns[runID] = nil
            await close(handle)
        } catch is CancellationError {
            onEvent(.failed(runID, EngineError.cancelled.localizedDescription))
        } catch {
            onEvent(.failed(runID, error.localizedDescription))
        }
    }

    /// Legacy cancel for one-shot runs: abort, then kill the process. The
    /// abort-then-terminate race noted in plans/README.md only ever applied
    /// here; persistent sessions use `interrupt(_:)`, which never terminates.
    func cancel(runID: UUID) async {
        guard let handle = legacyRuns[runID] else { return }
        legacyRuns[runID] = nil
        if let line = try? Self.encodeJSON(["type": "abort"]) {
            try? await handle.writeLine(line)
        }
        await handle.terminateProcess()
    }

    private func handle(
        line: String,
        process: any ProcessIO,
        session: EngineSession,
        turn: TurnState,
        turnEnded: TurnEnder,
        onEvent: @escaping @Sendable (EngineEvent) -> Void
    ) async {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return }

        let turnID = turn.turnID

        // A steered prompt's ack is correlated by its registered request id;
        // it must take the session-scoped path so a rejection cannot tear
        // down the turn that is still streaming.
        var correlatedKind: EngineSession.RequestKind?
        if json["type"] as? String == "response",
           json["command"] as? String == "prompt",
           let id = json["id"] as? String,
           let kind = await session.requestKind(for: id)
        {
            await session.fulfillRequest(id: id)
            if case .steer(let steerText) = kind {
                if json["success"] as? Bool == true {
                    onEvent(.log(turnID, "steer accepted"))
                    // Delivery confirmation: the session clears the steered
                    // chip on this, falling back to settle-time cleanup.
                    onEvent(.steerAccepted)
                } else {
                    let error = (json["error"] as? String) ?? (json["message"] as? String) ?? "Pi rejected the steered message."
                    onEvent(.log(turnID, error))
                    onEvent(.steerRejected(text: steerText, error: error))
                }
                return
            }
            correlatedKind = kind
        }

        // Session-scoped responses can arrive after the turn ended (context
        // stats); dispatch them before the turn gates.
        if json["type"] as? String == "response",
           let command = json["command"] as? String,
           command != "prompt"
        {
            switch command {
            case "get_session_stats":
                guard let id = json["id"] as? String,
                      await session.requestKind(for: id) == .contextStats else { return }
                await session.fulfillRequest(id: id)
                guard json["success"] as? Bool == true,
                      let data = json["data"] as? [String: Any] else {
                    if let error = json["error"] as? String {
                        onEvent(.log(turnID, error))
                    }
                    return
                }
                if let sid = (data["sessionId"] as? String).flatMap({ $0.trimmedOrNil }) {
                    await session.setSessionID(sid)
                }
                // Per spec, contextUsage can be absent and its fields can be
                // null right after compaction — emit only when both fill in.
                if let usage = data["contextUsage"] as? [String: Any],
                   let tokens = Self.statValue(usage["tokens"]),
                   let window = Self.statValue(usage["contextWindow"])
                {
                    onEvent(.contextStats(used: tokens, limit: window))
                }
                return
            case "set_session_name":
                guard let id = json["id"] as? String,
                      await session.requestKind(for: id) == .sessionName else { return }
                await session.fulfillRequest(id: id)
                if json["success"] as? Bool != true, let error = json["error"] as? String {
                    onEvent(.log(turnID, error))
                }
                return
            case "get_state":
                guard let id = json["id"] as? String,
                      await session.requestKind(for: id) == .initialize
                else { return }
                await session.fulfillRequest(id: id)
                if json["success"] as? Bool == true {
                    let data = json["data"] as? [String: Any]
                    if let sid = (data?["sessionId"] as? String).flatMap({ $0.trimmedOrNil }) {
                        await session.setSessionID(sid)
                    }
                    if let model = Self.modelName(data?["model"]) {
                        await session.setModel(model)
                        await session.markInitialized()
                        onEvent(.log(turnID, "session loaded"))
                    } else {
                        // No model selected: AskDroid has no set_model UI, so
                        // this resume is unusable — fail at pick time.
                        await session.failInitialize("Pi loaded that session without a model. Check the model/provider configuration and try again.")
                        process.terminate()
                    }
                } else {
                    let error = (json["error"] as? String) ?? "Pi could not load that session."
                    await session.failInitialize(error)
                    process.terminate()
                }
                return
            case "abort", "clear_queue", "new_session":
                // Correlated confirmations for stopCurrentTurn/reset. Only
                // registered ids count; late responses are dropped silently.
                guard let id = json["id"] as? String else { return }
                let expected: EngineSession.RequestKind =
                    command == "abort" ? .abort : command == "clear_queue" ? .clearQueue : .newSession
                guard await session.requestKind(for: id) == expected else { return }
                let success = json["success"] as? Bool ?? false
                var cancelled: Bool?
                var steering: [String] = []
                var followUp: [String] = []
                if let data = json["data"] as? [String: Any] {
                    cancelled = data["cancelled"] as? Bool
                    steering = (data["steering"] as? [Any])?.compactMap { $0 as? String } ?? []
                    followUp = (data["followUp"] as? [Any])?.compactMap { $0 as? String } ?? []
                }
                // A success without an explicit cancelled field is treated
                // as cancelled (safe direction for reset).
                if success, cancelled == nil, command == "new_session" { cancelled = true }
                await session.recordCommandResponse(
                    id: id,
                    EngineSession.CommandResponse(
                        success: success,
                        error: json["error"] as? String,
                        cancelled: cancelled,
                        steering: steering,
                        followUp: followUp
                    )
                )
                await session.fulfillRequest(id: id)
                return
            default:
                break // unknown commands fall through to the logged-failure path
            }
        }

        if json["type"] as? String == "session_info_changed" {
            if let name = json["name"] as? String,
               !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onEvent(.sessionTitle(name))
            }
            return
        }

        guard let type = json["type"] as? String else { return }

        // The turn is over; ignore stragglers. The reader keeps running for
        // the life of the process. This runs before the error gate: a marked
        // (failed) turn must still be able to settle via agent_settled, and
        // queue_update must reconcile chips after a queue clear — otherwise
        // marked turns hang until the timeout path.
        if await turn.isEnded { return }
        if await turn.lastError != nil, type != "agent_settled", type != "queue_update" { return }

        switch type {
        case "response":
            let command = json["command"] as? String
            let success = json["success"] as? Bool ?? false
            if command == "prompt" {
                if correlatedKind != .userMessage {
                    // Uncorrelated ack (id-less/unknown/stale): log only. No
                    // markAccepted, no handled-completion, no failure.
                    let error = (json["error"] as? String) ?? "Ignoring uncorrelated prompt response from Pi."
                    onEvent(.log(turnID, error))
                } else if success {
                    await session.markAccepted()
                    // disposition "handled" (e.g. /reload) starts no run, so
                    // no agent_settled will ever arrive; end the turn now
                    // instead of hanging until the turn timeout.
                    if let data = json["data"] as? [String: Any],
                       data["disposition"] as? String == "handled"
                    {
                        await turnEnded(turn, .completed)
                    } else {
                        onEvent(.activity(turnID, "Pi is working…"))
                    }
                } else {
                    let error = (json["error"] as? String) ?? (json["message"] as? String) ?? "Pi rejected the prompt."
                    onEvent(.log(turnID, error))
                    await turn.appendLog(error)
                    await turn.mark(error: error)
                    // Rejected before acceptance: no run started and no
                    // agent_settled will follow, so end the turn now. The
                    // process stays alive for the next turn.
                    await turnEnded(turn, .failed)
                }
            } else if !success {
                let error = (json["error"] as? String) ?? "Pi command failed."
                onEvent(.log(turnID, error))
                await turn.appendLog(error)
            }

        case "extension_error":
            // Per pi's JSONL docs an extension-handler error is reported and
            // later handlers still run; pi itself keeps running. Failing the
            // turn is enough — terminating would force a relaunch that loses
            // the in-memory session context.
            let error = (json["error"] as? String) ?? "Extension error."
            onEvent(.log(turnID, error))
            await turn.appendLog(error)
            await turn.mark(error: error)

        case "auto_retry_start":
            let attempt = json["attempt"] as? Int ?? 1
            let maxAttempts = json["maxAttempts"] as? Int ?? 3
            let errMsg = json["errorMessage"] as? String ?? ""
            let line = "Retry \(attempt)/\(maxAttempts): \(errMsg)"
            onEvent(.log(turnID, line))
            await turn.appendLog(line)
            onEvent(.activity(turnID, "Retrying… (\(attempt)/\(maxAttempts))"))

        case "auto_retry_end":
            let success = json["success"] as? Bool ?? false
            if success {
                await turn.clearPendingError()
            } else {
                let finalError = (json["finalError"] as? String) ?? (json["errorMessage"] as? String) ?? "Auto retry failed."
                onEvent(.log(turnID, finalError))
                await turn.appendLog(finalError)
                if finalError == "Retry cancelled" {
                    // Pi-internal cancellation from our own abort; the turn
                    // outcome is decided by stopOutcome at agent_settled.
                } else if finalError.localizedCaseInsensitiveContains("auth_unavailable")
                    || finalError.localizedCaseInsensitiveContains("no auth available")
                    || finalError.localizedCaseInsensitiveContains("not authenticated")
                    || finalError.localizedCaseInsensitiveContains("no api key found")
                    || finalError.localizedCaseInsensitiveContains("no models available")
                {
                    await turn.mark(error: EngineError.notAuthenticated(Engine.pi).localizedDescription)
                } else {
                    await turn.mark(error: finalError)
                }
                // No terminate: the run settles via agent_settled next; the
                // process stays alive for a subsequent turn.
            }

        case "agent_start", "turn_start":
            onEvent(.activity(turnID, "Pi is working…"))

        case "message_start", "message_end", "turn_end":
            if let msg = json["message"] as? [String: Any],
               msg["role"] as? String == "assistant"
            {
                if let model = msg["model"] as? String, !model.isEmpty {
                    await session.setModel(model)
                }
                if let usageDict = msg["usage"] as? [String: Any],
                   let usage = Self.tokenUsage(from: usageDict)
                {
                    await turn.setUsage(usage)
                }
                if let stopReason = msg["stopReason"] as? String, stopReason == "stop" || stopReason == "toolUse" {
                    await turn.clearPendingError()
                }
                if let stopReason = msg["stopReason"] as? String, stopReason == "error" {
                    // Not terminal in pi: retryable errors retry and overflow
                    // errors compact-and-retry. Defer to agent_settled
                    // (committed there only if still pending); no terminate.
                    let errMsg = (msg["errorMessage"] as? String) ?? "Model error occurred."
                    onEvent(.log(turnID, errMsg))
                    await turn.appendLog(errMsg)
                    await turn.setPendingError(errMsg)
                }
            }

        case "message_update":
            if let usageDict = json["usage"] as? [String: Any],
               let usage = Self.tokenUsage(from: usageDict)
            {
                await turn.setUsage(usage)
            }
            if let assistantEvent = json["assistantMessageEvent"] as? [String: Any],
               let eventType = assistantEvent["type"] as? String
            {
                switch eventType {
                case "text_delta":
                    if let delta = assistantEvent["delta"] as? String, !delta.isEmpty {
                        await turn.append(delta)
                        onEvent(.textDelta(turnID, delta))
                    }
                case "thinking_delta":
                    if let delta = assistantEvent["delta"] as? String, !delta.isEmpty {
                        onEvent(.thinking(turnID, delta))
                    }
                default:
                    break
                }
            }

        case "tool_execution_start":
            let toolName = (json["toolName"] as? String) ?? "tool"
            let label = Self.activityLabel(for: toolName)
            onEvent(.activity(turnID, label))
            if let args = json["args"] as? [String: Any],
               let detail = Self.toolDetail(from: args)
            {
                let line = "\(label) \(detail)"
                onEvent(.log(turnID, line))
                await turn.appendLog(line)
            } else {
                onEvent(.log(turnID, label))
                await turn.appendLog(label)
            }

        case "tool_execution_update":
            let toolName = (json["toolName"] as? String) ?? "tool"
            let label = Self.activityLabel(for: toolName)
            onEvent(.activity(turnID, label))

        case "tool_execution_end":
            if let isError = json["isError"] as? Bool, isError {
                onEvent(.log(turnID, "Tool execution error"))
                await turn.appendLog("Tool execution error")
            }

        case "agent_end":
            if let messages = json["messages"] as? [[String: Any]] {
                for msg in messages where msg["role"] as? String == "assistant" {
                    if let model = msg["model"] as? String, !model.isEmpty {
                        await session.setModel(model)
                    }
                    if let usageDict = msg["usage"] as? [String: Any],
                       let usage = Self.tokenUsage(from: usageDict)
                    {
                        await turn.setUsage(usage)
                    }
                }
            }

        case "agent_settled":
            // The real turn boundary. agent_end above is only one low-level
            // run; retries and compaction may follow it before this point.
            // Precedence: an explicit stop request (interrupt/timeout) wins,
            // then a still-pending assistant error fails the turn, then a
            // pi-initiated abort ends it interrupted; otherwise the marked
            // error (if any) decides failed vs completed.
            if let stop = await turn.stopOutcome {
                await turnEnded(turn, stop)
            } else if (await turn.lastError) == nil, let pending = await turn.pendingError {
                await turn.mark(error: pending)
                await turnEnded(turn, .failed)
            } else if (await turn.lastError) == nil, json["aborted"] as? Bool == true {
                await turnEnded(turn, .interrupted)
            } else {
                await turnEnded(turn, (await turn.lastError) == nil ? .completed : .failed)
            }

        case "queue_update":
            // Authoritative steering/follow-up queue state (plan 008
            // Phase 7). The session mirrors this as the pending list.
            let steering = json["steering"] as? [String] ?? []
            let followUp = json["followUp"] as? [String] ?? []
            onEvent(.queueChanged(steering + followUp))

        case "extension_ui_request":
            if let id = json["id"] as? String,
               let method = json["method"] as? String,
               ["select", "confirm", "input", "editor"].contains(method)
            {
                let resp: [String: Any] = ["type": "extension_ui_response", "id": id, "cancelled": true]
                if let payload = try? Self.encodeJSON(resp) {
                    try? process.write(payload)
                }
            }

        case "compaction_start":
            onEvent(.activity(turnID, "Compacting context…"))

        case "compaction_end":
            // Surface-only: compaction never ends the turn; agent_settled
            // remains the boundary (overflow willRetry means pi retries
            // the prompt itself).
            if json["aborted"] as? Bool == true {
                let line = "Compaction stopped."
                onEvent(.log(turnID, line))
                await turn.appendLog(line)
                onEvent(.activity(turnID, "Pi is working…"))
            } else if let result = json["result"] as? [String: Any] {
                if let before = Self.intValue(result["tokensBefore"]),
                   let after = Self.intValue(result["estimatedTokensAfter"]) {
                    onEvent(.log(turnID, "Compaction: \(before) → \(after) tokens"))
                }
                let willRetry = json["willRetry"] as? Bool ?? false
                onEvent(.activity(turnID, willRetry ? "Context compacted — retrying…" : "Context compacted"))
            } else if let error = json["errorMessage"] as? String {
                onEvent(.log(turnID, error))
                await turn.appendLog(error)
                onEvent(.activity(turnID, "Pi is working…"))
            }

        case "summarization_retry_scheduled":
            let attempt = json["attempt"] as? Int ?? 1
            let maxAttempts = json["maxAttempts"] as? Int ?? 3
            let errMsg = json["errorMessage"] as? String ?? ""
            let line = "Summarization retry \(attempt)/\(maxAttempts): \(errMsg)"
            onEvent(.log(turnID, line))
            await turn.appendLog(line)
            onEvent(.activity(turnID, "Retrying compaction… (\(attempt)/\(maxAttempts))"))

        case "summarization_retry_attempt_start":
            onEvent(.activity(turnID, json["source"] as? String == "branchSummary" ? "Summarizing branch…" : "Compacting context…"))

        case "summarization_retry_finished":
            onEvent(.activity(turnID, "Pi is working…"))

        default:
            break
        }
    }

    /// Pi persists sessions under `~/.pi/agent/sessions` so AskDroid's own
    /// conversations show up in session history and can be resumed.
    static func arguments(from settings: AppSettings, sessionPath: String? = nil) -> [String] {
        var arguments = ["--mode", "rpc"]
        if let sessionPath {
            arguments += ["--session", sessionPath]
        }
        if let model = settings.modelOverride.trimmedOrNil {
            arguments += ["--model", model]
        }
        if let thinking = settings.reasoning.piProtocolValue {
            arguments += ["--thinking", thinking]
        }
        return arguments
    }

    static func promptParams(id: String, from request: EngineRequest) -> [String: Any] {
        var params: [String: Any] = [
            "id": id,
            "type": "prompt",
            "message": request.prompt,
        ]
        if !request.images.isEmpty {
            params["images"] = request.images.map { image in
                [
                    "type": "image",
                    "data": image.data.base64EncodedString(),
                    "mimeType": image.mediaType,
                ] as [String: Any]
            }
        }
        return params
    }

    static func encodeJSON(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard let line = String(data: data, encoding: .utf8) else {
            throw EngineError.protocolFailure("Could not encode JSON line.")
        }
        return line
    }

    static func activityLabel(for toolName: String) -> String {
        EngineSupport.activityLabel(for: toolName)
    }

    static func toolDetail(from input: [String: Any]) -> String? {
        for key in ["command", "path", "file_path", "filePath", "pattern", "query", "url", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty {
                return truncate(value, limit: 120)
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8)
        {
            return truncate(text, limit: 120)
        }
        return nil
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        let cleaned = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(limit)) + "…"
    }

    static func tokenUsage(from value: Any?) -> TokenUsage? {
        guard let object = value as? [String: Any] else { return nil }
        return TokenUsage(
            inputTokens: intValue(object["inputTokens"] ?? object["input"]),
            outputTokens: intValue(object["outputTokens"] ?? object["output"])
        )
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? Double { return Int(number) }
        return nil
    }

    private static func statValue(_ value: Any?) -> Int? {
        intValue(value)
    }

    /// get_state.model is either a model object (id/provider/name) or, on
    /// older builds, a bare id string. Display format is provider/id,
    /// matching --model syntax; the human name is never used as identity.
    private static func modelName(_ value: Any?) -> String? {
        if let s = value as? String { return s.trimmedOrNil }
        guard let object = value as? [String: Any],
              let id = (object["id"] as? String).flatMap({ $0.trimmedOrNil }) else { return nil }
        if let provider = (object["provider"] as? String).flatMap({ $0.trimmedOrNil }) {
            return "\(provider)/\(id)"
        }
        return id
    }
}
