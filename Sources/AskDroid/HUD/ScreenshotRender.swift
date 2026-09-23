import AppKit
import SwiftUI

/// Off-process README captures. Not wired into the running accessory.
@MainActor
public enum ScreenshotRender {
    /// README captures, plus (with `includeReviewScenes`) states worth
    /// eyeballing after HUD changes but not shipped in the README.
    public static func write(to directory: URL, includeReviewScenes: Bool = false) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let metrics = NotchMetrics.marketing
        write(name: "composer", directory: directory, metrics: metrics) { session in
            session.present()
            session.prompt = "Summarise what a notch HUD is in two sentences."
            session.phase = .composing
        }
        write(name: "progress", directory: directory, metrics: metrics) { session in
            session.present()
            session.phase = .running
            session.activity = "Working…"
            session.elapsed = 6.8
            session.tokenSummary = "351 in · 9 out"
            session.answer = "A notch HUD is a heads-up display overlay that renders UI in and around the camera notch cutout at the top of a screen."
            stageTurn(session, question: "Summarise what a notch HUD is in two sentences.", status: .running)
        }
        write(name: "answer", directory: directory, metrics: metrics) { session in
            session.present()
            session.phase = .completed
            session.activity = "Done"
            session.answer = "A notch HUD is a heads-up display overlay that renders UI in and around the camera notch cutout. It turns that otherwise dead pixel area into a live surface for controls, status, and answers."
            session.durationText = "5.6s"
            session.tokenSummary = "353 in · 142 out"
            session.archiveURL = URL(fileURLWithPath: "/tmp/droid-demo.md")
            stageTurn(session, question: "Summarise what a notch HUD is in two sentences.", status: .completed)
        }
        write(name: "settings", directory: directory, metrics: metrics) { session in
            session.present()
            session.isSettingsOpen = true
            session.phase = .completed
            session.settings.workingDirectory = "~/Library/Application Support/AskDroid/workspace"
            session.settings.answersDirectory = "~/Library/Application Support/AskDroid/answers"
        }
        write(name: "pill", directory: directory, metrics: metrics) { session in
            session.dismiss()
            session.phase = .running
            session.activity = "Thinking…"
            session.elapsed = 4.6
        }
        write(name: "history", directory: directory, metrics: metrics) { session in
            session.present()
            session.historyIncludesAllWorkspaces = true
            session.stageForScreenshot(history: sampleHistory(workspace: session.settings.resolvedWorkingDirectory))
        }
        guard includeReviewScenes else { return }
        write(name: "pill-done", directory: directory, metrics: metrics) { session in
            session.dismiss()
            session.phase = .completed
            session.durationText = "12.4s"
            session.stageForScreenshot(unseenResult: true)
        }
        write(name: "resumed", directory: directory, metrics: metrics) { session in
            session.present()
            session.phase = .composing
            session.stageForScreenshot(resumed: sampleHistory(workspace: session.settings.resolvedWorkingDirectory)[0])
        }
        write(name: "queued", directory: directory, metrics: metrics) { session in
            session.present()
            session.phase = .running
            session.activity = "Working…"
            session.elapsed = 9.2
            session.answer = "A notch HUD is a heads-up display overlay that renders UI in and around the camera notch cutout."
            session.pending = [
                PendingMessage(id: UUID(), text: "Keep it under forty words.", mode: .steering, images: []),
                PendingMessage(id: UUID(), text: "Then give one example app that does this well.", mode: .queued, images: []),
            ]
            stageTurn(session, question: "Summarise what a notch HUD is in two sentences.", status: .running)
        }
        write(name: "markdown", directory: directory, metrics: metrics) { session in
            session.present()
            session.phase = .completed
            session.activity = "Done"
            session.answer = """
            Pi stores one JSONL file per session:

            ```bash
            ls -t ~/.pi/agent/sessions/*/*.jsonl | head -5
            ```

            | Engine | Store |
            | --- | --- |
            | Pi | `~/.pi/agent/sessions` |
            | Droid | `~/.factory/sessions` |
            """
            session.durationText = "3.1s"
            session.tokenSummary = "410 in · 96 out"
            stageTurn(session, question: "How do I list Pi's saved sessions?", status: .completed)
        }
        write(name: "hotkey-error", directory: directory, metrics: metrics) { session in
            session.present()
            session.isSettingsOpen = true
            session.phase = .completed
            session.hotkeyError = "⌃⌘D is already used by another app. Choose another shortcut."
            session.settings.workingDirectory = "~/Library/Application Support/AskDroid/workspace"
            session.settings.answersDirectory = "~/Library/Application Support/AskDroid/answers"
        }
    }

    /// The HUD renders the conversation from `transcript`; the session's
    /// flat answer fields are only mirrors of its newest turn.
    private static func stageTurn(_ session: AskSession, question: String, status: Turn.Status) {
        session.transcript = [Turn(
            id: UUID(), question: question, images: [],
            answer: session.answer, thinking: "", log: [], status: status,
            durationText: session.durationText, tokenSummary: session.tokenSummary,
            archiveURL: session.archiveURL
        )]
    }

    private static func sampleHistory(workspace: String) -> [SessionSummary] {
        let now = Date()
        return [
            SessionSummary(
                engine: .pi, reference: "/s/1.jsonl", title: "Notch HUD copy for the README",
                firstPrompt: "Summarise what a notch HUD is in two sentences.",
                lastActivity: now.addingTimeInterval(-600), workingDirectory: workspace,
                messageCount: 6, isAvailable: true
            ),
            SessionSummary(
                engine: .pi, reference: "/s/2.jsonl", title: "Why does the pill flicker on wake?",
                firstPrompt: nil, lastActivity: now.addingTimeInterval(-7_200),
                workingDirectory: NSHomeDirectory() + "/Code/AskDroid", messageCount: 24, isAvailable: true
            ),
            SessionSummary(
                engine: .pi, reference: "/s/3.jsonl", title: "Pelican wingspan",
                firstPrompt: "how wide can a pelican's wings get?", lastActivity: now.addingTimeInterval(-90_000),
                workingDirectory: workspace, messageCount: 2, isAvailable: true
            ),
            SessionSummary(
                engine: .pi, reference: "/s/4.jsonl", title: "Migrate the old scraper",
                firstPrompt: "port scrape.py to async httpx", lastActivity: now.addingTimeInterval(-400_000),
                workingDirectory: NSHomeDirectory() + "/Code/old-scraper", messageCount: 41, isAvailable: false
            ),
        ]
    }

    private static func write(name: String, directory: URL, metrics: NotchMetrics, mutate: (AskSession) -> Void) {
        let session = AskSession()
        mutate(session)
        let size = session.isExpanded
            ? metrics.expandedSize(contentHeight: contentHeight(session))
            : metrics.compactSize
        let view = HUDRootView(session: session, metrics: metrics)
            .frame(width: size.width, height: size.height, alignment: .top)
        guard let data = rasterize(view, size: size) else {
            fputs("screenshot failed \(name)\n", stderr)
            return
        }
        let url = directory.appendingPathComponent("\(name).png")
        try? data.write(to: url)
        fputs("wrote \(url.path) \(data.count) bytes\n", stderr)
    }

    private static func contentHeight(_ session: AskSession) -> CGFloat {
        if session.isSettingsOpen { return Theme.settingsContentHeight }
        if session.phase != .running {
            let probe = NSHostingView(
                rootView: HUDRootView(session: session, metrics: .marketing)
                    .frame(width: Theme.panelWidth)
            )
            probe.safeAreaRegions = []
            probe.layoutSubtreeIfNeeded()
            let measured = probe.fittingSize.height
            if measured > 0, measured.isFinite, measured < Theme.maxExpandedHeight {
                // The probe includes the notch spacer; expandedSize re-adds it.
                return PanelLayout.expandedContentHeight(fromHostingHeight: measured, metrics: .marketing)
            }
        }
        return PanelLayout.fallbackContentHeight(for: session)
    }

    private static func rasterize<V: View>(_ view: V, size: CGSize) -> Data? {
        let hosting = NSHostingView(rootView: view)
        hosting.wantsLayer = true
        hosting.layer?.isOpaque = false
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.safeAreaRegions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        hosting.display()

        let scale: CGFloat = 2
        guard let paper = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int((size.width * scale).rounded()),
            pixelsHigh: Int((size.height * scale).rounded()),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        paper.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: paper)
        NSColor.clear.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        hosting.cacheDisplay(in: hosting.bounds, to: paper)
        NSGraphicsContext.restoreGraphicsState()
        return paper.representation(using: .png, properties: [:])
    }
}
