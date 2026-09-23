import AppKit
import SwiftUI

struct HotkeyRecorder: View {
    @Binding var keyCode: UInt32
    @Binding var modifiers: UInt32
    /// Called with a reason when a pressed chord is refused, and with nil
    /// once a chord is accepted or recording ends.
    var onFeedback: (String?) -> Void = { _ in }
    @State private var listening = false

    var body: some View {
        Button {
            listening.toggle()
            onFeedback(nil)
        } label: {
            Text(listening ? "Press a shortcut…" : HotkeyCodec.display(keyCode: keyCode, modifiers: modifiers))
                .padding(Theme.settingsControlPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsControlStyle(isActive: listening)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Hotkey")
        .accessibilityValue(HotkeyCodec.display(keyCode: keyCode, modifiers: modifiers))
        .background(HotkeyCatcher(
            isActive: $listening,
            keyCode: $keyCode,
            modifiers: $modifiers,
            onFeedback: onFeedback
        ))
    }
}

private struct HotkeyCatcher: NSViewRepresentable {
    @Binding var isActive: Bool
    @Binding var keyCode: UInt32
    @Binding var modifiers: UInt32
    var onFeedback: (String?) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onCapture = { code, mods in
            keyCode = code
            modifiers = mods
            isActive = false
            onFeedback(nil)
        }
        view.onReject = { reason in onFeedback(reason) }
        view.onCancel = { isActive = false }
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.isArmed = isActive
        nsView.onReject = { reason in onFeedback(reason) }
        HotkeyCenter.shared.isRecordingShortcut = isActive
        if isActive {
            nsView.window?.makeFirstResponder(nsView)
        } else if nsView.window?.firstResponder === nsView {
            nsView.window?.makeFirstResponder(nil)
        }
    }

    final class CatcherView: NSView {
        var isArmed = false
        var onCapture: ((UInt32, UInt32) -> Void)?
        var onReject: ((String) -> Void)?
        var onCancel: (() -> Void)?

        override var acceptsFirstResponder: Bool { true }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned, isArmed {
                isArmed = false
                HotkeyCenter.shared.isRecordingShortcut = false
                onCancel?()
            }
            return resigned
        }

        override func keyDown(with event: NSEvent) {
            guard isArmed else {
                super.keyDown(with: event)
                return
            }
            if event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isDisjoint(with: [.command, .control, .option]) {
                isArmed = false
                HotkeyCenter.shared.isRecordingShortcut = false
                onCancel?()
                return
            }
            guard !(54...63).contains(Int(event.keyCode)) else { return }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var mods: UInt32 = 0
            if flags.contains(.command) { mods |= HotkeyCodec.command }
            if flags.contains(.control) { mods |= HotkeyCodec.control }
            if flags.contains(.option) { mods |= HotkeyCodec.option }
            if flags.contains(.shift) { mods |= HotkeyCodec.shift }
            let code = UInt32(event.keyCode)
            // Stay armed on a refusal so the next attempt needs no extra click.
            if let problem = HotkeyCodec.problem(keyCode: code, modifiers: mods) {
                NSSound.beep()
                onReject?(problem)
                return
            }
            isArmed = false
            HotkeyCenter.shared.isRecordingShortcut = false
            onCapture?(code, mods)
        }
    }
}
