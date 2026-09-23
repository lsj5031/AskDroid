import SwiftUI

/// In-panel list of the current engine's saved sessions. Picking one
/// continues it; the panel returns to the composer once the engine loads it.
struct SessionHistoryPane: View {
    @ObservedObject var session: AskSession
    @State private var listContentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                // Segmented like Settings' engine picker; a checkbox would
                // bring in the system blue accent.
                Picker("Sessions from", selection: $session.historyIncludesAllWorkspaces) {
                    Text("This workspace").tag(false)
                    Text("All workspaces").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .onChange(of: session.historyIncludesAllWorkspaces) { _, _ in
                    session.reloadHistory()
                }
                Spacer()
                if session.isHistoryLoading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Loading sessions")
                }
                IconButton(systemName: "arrow.clockwise", label: "Refresh") {
                    session.reloadHistory()
                }
                .help("Refresh")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            if let error = session.historyError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }

            Divider().overlay(Theme.hairline)

            if session.history.isEmpty {
                Text(emptyText)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mute)
                    // A first load usually finds a full list; reserving the
                    // cap keeps the panel from growing under the pointer.
                    .frame(
                        maxWidth: .infinity,
                        minHeight: session.isHistoryLoading ? Theme.historyListMaxHeight : 88
                    )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(session.history) { summary in
                            SessionHistoryRow(
                                summary: summary,
                                workspaceLabel: workspaceLabel(for: summary),
                                isResuming: session.resumingSessionID == summary.id,
                                isEnabled: summary.isAvailable && session.resumingSessionID == nil
                            ) {
                                session.resume(summary)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: HistoryListHeightKey.self, value: proxy.size.height)
                        }
                    }
                }
                // Hug short lists so the panel doesn't carry a dead band;
                // long ones scroll inside the cap.
                .frame(height: ExpandedHUD.transcriptScrollHeight(
                    content: listContentHeight,
                    cap: Theme.historyListMaxHeight
                ))
                .onPreferenceChange(HistoryListHeightKey.self) { listContentHeight = $0 }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var emptyText: String {
        if session.isHistoryLoading { return "Looking for saved sessions…" }
        let scope = session.historyIncludesAllWorkspaces ? "anywhere" : "in this workspace"
        return "No saved \(session.settings.engine.title) sessions \(scope)."
    }

    private func workspaceLabel(for summary: SessionSummary) -> String {
        if SessionHistory.normalizedPath(summary.workingDirectory)
            == SessionHistory.normalizedPath(session.settings.resolvedWorkingDirectory)
        {
            return "This workspace"
        }
        return (summary.workingDirectory as NSString).abbreviatingWithTildeInPath
    }
}

struct SessionHistoryRow: View {
    let summary: SessionSummary
    let workspaceLabel: String
    let isResuming: Bool
    let isEnabled: Bool
    var onSelect: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let prompt = summary.firstPrompt, prompt != summary.title {
                        Text(prompt)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.mute)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Text(metaLine)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.mute)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if isResuming {
                    ProgressView()
                        .controlSize(.small)
                } else if hovering, isEnabled {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background(
                hovering && isEnabled ? Theme.wellHover : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // `.disabled` already dims a plain button; extra opacity made
        // missing-folder rows unreadable.
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .help(summary.isAvailable ? "Continue this session" : "The session's folder no longer exists")
        .accessibilityLabel("\(summary.title), \(metaLine)")
        .accessibilityHint(summary.isAvailable ? "Continues this session" : "Unavailable")
    }

    private var metaLine: String {
        let when = summary.lastActivity.formatted(.relative(presentation: .named))
        let count = summary.messageCount == 1 ? "1 message" : "\(summary.messageCount) messages"
        let place = summary.isAvailable ? workspaceLabel : "Folder missing · \(workspaceLabel)"
        return "\(when) · \(count) · \(place)"
    }
}

private struct HistoryListHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
