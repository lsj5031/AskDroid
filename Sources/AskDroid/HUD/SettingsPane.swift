import SwiftUI

struct SettingsPane: View {
    @ObservedObject var session: AskSession
    @State private var hotkeyRejection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            labeled("Engine") {
                Picker("", selection: $session.settings.engine) {
                    ForEach(Engine.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .onChange(of: session.settings.engine) { _, newEngine in
                    // Sessions are engine-specific: close the live one.
                    session.engineDidChange()
                    if newEngine == .droid && session.settings.reasoning.droidProtocolValue == nil && session.settings.reasoning != .defaultLevel {
                        session.settings.reasoning = .defaultLevel
                    }
                }
            }
            labeled("Hotkey") {
                HStack(spacing: 8) {
                    HotkeyRecorder(
                        keyCode: $session.settings.hotkeyKeyCode,
                        modifiers: $session.settings.hotkeyModifiers,
                        onFeedback: { hotkeyRejection = $0 }
                    )
                    if !session.settings.hasDefaultHotkey {
                        Button("Reset") {
                            hotkeyRejection = nil
                            session.resetHotkey()
                        }
                        .buttonStyle(GhostButtonStyle())
                        .help("Restore \(HotkeyCodec.display(keyCode: AppSettings.defaultHotkeyKeyCode, modifiers: AppSettings.defaultHotkeyModifiers))")
                    }
                }
            }
            .onChange(of: session.settings.hotkeyKeyCode) { _, _ in session.applyHotkey() }
            .onChange(of: session.settings.hotkeyModifiers) { _, _ in session.applyHotkey() }
            if let problem = hotkeyRejection ?? session.hotkeyError {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Click the field, then hold the modifiers and press a key. Needs ⌘, ⌃, or ⌥.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.mute)
            }
            labeled("Model override") {
                SettingsTextField(placeholder: "Leave blank for \(session.settings.engine.title) default", text: $session.settings.modelOverride)
            }
            HStack(spacing: 12) {
                labeled("Reasoning") {
                    SettingsMenu(
                        items: ReasoningSetting.cases(for: session.settings.engine),
                        title: \.title,
                        selection: $session.settings.reasoning
                    )
                }
                labeled("Autonomy") {
                    SettingsMenu(
                        items: AutonomySetting.allCases,
                        title: \.title,
                        selection: $session.settings.autonomy
                    )
                    .disabled(session.settings.engine == .pi)
                    .opacity(session.settings.engine == .pi ? 0.5 : 1.0)
                }
            }
            if session.settings.engine == .droid {
                Text("Default is High: Droid can edit files, run commands, and push inside the working directory. Choose Read-only to disable tools.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.mute)
            } else {
                Text("Autonomy is configurable for Droid only. Pi runs tools based on prompt context.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.mute)
            }
            labeled("Working directory") {
                SettingsTextField(placeholder: AppSettings.defaultWorkingDirectory, text: $session.settings.workingDirectory)
            }
            Text("\(session.settings.engine.title) starts in a sandbox, not your home folder. Change this only if a question needs another directory.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.mute)
            labeled("Answers folder") {
                SettingsTextField(placeholder: AppSettings.defaultAnswersDirectory, text: $session.settings.answersDirectory)
            }
            Text("Answers are saved under Application Support, not your home folder.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.mute)
            labeled("\(session.settings.engine.title) binary") {
                if session.settings.engine == .droid {
                    SettingsTextField(placeholder: "Discover automatically", text: $session.settings.droidPath)
                } else {
                    SettingsTextField(placeholder: "Discover automatically", text: $session.settings.piPath)
                }
            }
            Toggle("Launch at login", isOn: $session.settings.launchAtLogin)
                .toggleStyle(.switch)
                .settingsControlStyle(showsWell: false)
                .tint(Theme.accent)
            if session.settings.engine == .droid {
                Link("Droid documentation", destination: URL(string: "https://docs.factory.ai/droid-exec/overview")!)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.accent)
            } else {
                Link("Pi documentation", destination: URL(string: "https://pi.dev/docs/latest")!)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
            HStack {
                Button("Quit", action: session.quit)
                    .buttonStyle(GhostButtonStyle())
                Spacer()
                Button("Save") {
                    session.saveSettings()
                    session.isSettingsOpen = false
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .foregroundStyle(Theme.ink)
        .font(.system(size: 13))
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.mute)
            content()
        }
    }
}

/// Settings text field styled like the composer: a well fill with a hairline
/// border that brightens on focus, instead of the system focus ring.
private struct SettingsTextField: View {
    let placeholder: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .focused($focused)
            .padding(Theme.settingsControlPadding)
            .settingsControlStyle(isActive: focused)
    }
}

/// Popup styled like the settings text fields. A `.menu` picker draws the
/// system-blue stepper badge, the one off-palette accent in the HUD.
private struct SettingsMenu<Item: Identifiable & Hashable>: View {
    let items: [Item]
    let title: (Item) -> String
    @Binding var selection: Item

    var body: some View {
        Menu {
            Picker("", selection: $selection) {
                ForEach(items) { item in
                    Text(title(item)).tag(item)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(title(selection))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.mute)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(Theme.settingsControlPadding)
        .settingsControlStyle()
    }
}
