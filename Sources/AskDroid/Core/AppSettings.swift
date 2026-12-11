import Foundation

enum AutonomySetting: String, CaseIterable, Identifiable, Sendable {
    case droidDefault = ""
    case off = "off"
    case low = "low"
    case medium = "medium"
    case high = "high"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .droidDefault: "Droid default"
        case .off: "Read-only"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }

    var protocolValue: String? {
        switch self {
        case .droidDefault: nil
        case .off: "off"
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        }
    }
}

enum ReasoningSetting: String, CaseIterable, Identifiable, Sendable {
    case defaultLevel = ""
    case off = "off"
    case minimal = "minimal"
    case low = "low"
    case medium = "medium"
    case high = "high"
    case xhigh = "xhigh"
    case max = "max"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .defaultLevel: "Default"
        case .off: "Off"
        case .minimal: "Minimal"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "X-High"
        case .max: "Max"
        }
    }

    // Backwards compatibility for existing code referring to .droidDefault
    static var droidDefault: ReasoningSetting { .defaultLevel }

    var droidProtocolValue: String? {
        switch self {
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        default: nil
        }
    }

    var piProtocolValue: String? {
        switch self {
        case .defaultLevel: nil
        case .off: "off"
        case .minimal: "minimal"
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        case .xhigh: "xhigh"
        case .max: "max"
        }
    }

    var protocolValue: String? {
        droidProtocolValue
    }

    static func cases(for engine: Engine) -> [ReasoningSetting] {
        switch engine {
        case .pi:
            allCases
        case .droid:
            [.defaultLevel, .low, .medium, .high]
        }
    }
}

struct AppSettings: Equatable, Sendable {
    var engine: Engine
    var hotkeyKeyCode: UInt32
    var hotkeyModifiers: UInt32
    var modelOverride: String
    var reasoning: ReasoningSetting
    var autonomy: AutonomySetting
    var workingDirectory: String
    var answersDirectory: String
    var droidPath: String
    var piPath: String
    var launchAtLogin: Bool

    static let defaultHotkeyKeyCode: UInt32 = 2 // D
    static let defaultHotkeyModifiers: UInt32 = (1 << 8) | (1 << 12) // control + command

    static var defaultWorkingDirectory: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AskDroid/workspace", isDirectory: true)
            .path
            ?? (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Application Support/AskDroid/workspace")
    }

    static var defaultAnswersDirectory: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AskDroid/answers", isDirectory: true)
            .path
            ?? (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Application Support/AskDroid/answers")
    }

    static var `default`: AppSettings {
        AppSettings(
            engine: .pi,
            hotkeyKeyCode: defaultHotkeyKeyCode,
            hotkeyModifiers: defaultHotkeyModifiers,
            modelOverride: "",
            reasoning: .defaultLevel,
            autonomy: .high,
            workingDirectory: defaultWorkingDirectory,
            answersDirectory: defaultAnswersDirectory,
            droidPath: "",
            piPath: "",
            launchAtLogin: false
        )
    }

    var resolvedWorkingDirectory: String {
        let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = trimmed.isEmpty ? Self.defaultWorkingDirectory : (trimmed as NSString).expandingTildeInPath
        // A relative path would resolve against the app's cwd ("/" from
        // Finder); treat it as unset rather than writing into a surprise dir.
        guard path.hasPrefix("/") else { return Self.defaultWorkingDirectory }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    var resolvedAnswersDirectory: String {
        let trimmed = answersDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = trimmed.isEmpty ? Self.defaultAnswersDirectory : (trimmed as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return Self.defaultAnswersDirectory }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func isLegacyHomeWorkingDirectory(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "~" { return true }
        return SessionHistory.normalizedPath(trimmed) == SessionHistory.normalizedPath(home)
    }

    static func isLegacyHomeAnswersDirectory(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "Droid-Answers" { return true }
        let legacy = (home as NSString).appendingPathComponent("Droid-Answers")
        return SessionHistory.normalizedPath(trimmed) == SessionHistory.normalizedPath(legacy)
    }

    var hotkeyDisplay: String {
        HotkeyCodec.display(keyCode: hotkeyKeyCode, modifiers: hotkeyModifiers)
    }

    var hasDefaultHotkey: Bool {
        hotkeyKeyCode == Self.defaultHotkeyKeyCode && hotkeyModifiers == Self.defaultHotkeyModifiers
    }
}

enum SettingsStore {
    static func load(from suite: UserDefaults = .standard) -> AppSettings {
        var settings = AppSettings.default
        if let raw = suite.string(forKey: "engine"),
           let value = Engine(rawValue: raw)
        {
            settings.engine = value
        }
        if suite.object(forKey: "hotkeyKeyCode") != nil {
            settings.hotkeyKeyCode = UInt32(suite.integer(forKey: "hotkeyKeyCode"))
        }
        if suite.object(forKey: "hotkeyModifiers") != nil {
            settings.hotkeyModifiers = UInt32(suite.integer(forKey: "hotkeyModifiers"))
        }
        settings.modelOverride = suite.string(forKey: "modelOverride") ?? ""
        if let raw = suite.string(forKey: "reasoning"),
           let value = ReasoningSetting(rawValue: raw)
        {
            settings.reasoning = value
        }
        if let raw = suite.string(forKey: "autonomy"),
           let value = AutonomySetting(rawValue: raw)
        {
            settings.autonomy = value
        }
        // Product default moved from Droid's read-only default to high.
        // Migrate the old implicit default exactly once: without a sentinel,
        // an explicit "Droid default" choice (stored as "") would be flipped
        // to .high on every launch, silently escalating autonomy.
        if settings.autonomy == .droidDefault, !suite.bool(forKey: "autonomyMigrationV1Done") {
            settings.autonomy = .high
            suite.set(settings.autonomy.rawValue, forKey: "autonomy")
            suite.set(true, forKey: "autonomyMigrationV1Done")
        }
        if let cwd = suite.string(forKey: "workingDirectory"), !cwd.isEmpty {
            settings.workingDirectory = cwd
        }
        if let answers = suite.string(forKey: "answersDirectory"), !answers.isEmpty {
            settings.answersDirectory = answers
        }
        // One-shot legacy migration: normalized comparison catches bypass
        // variants ("~/", "<home>/", trailing slashes), and the sentinel
        // (set unconditionally on first post-upgrade load) stops deliberate
        // later choices of "~" / "~/Droid-Answers" being rewritten forever.
        if !suite.bool(forKey: "legacyDirectoryMigrationV1Done") {
            if AppSettings.isLegacyHomeWorkingDirectory(settings.workingDirectory) {
                settings.workingDirectory = AppSettings.defaultWorkingDirectory
                suite.set(settings.workingDirectory, forKey: "workingDirectory")
            }
            if AppSettings.isLegacyHomeAnswersDirectory(settings.answersDirectory) {
                settings.answersDirectory = AppSettings.defaultAnswersDirectory
                suite.set(settings.answersDirectory, forKey: "answersDirectory")
            }
            suite.set(true, forKey: "legacyDirectoryMigrationV1Done")
        }
        settings.droidPath = suite.string(forKey: "droidPath") ?? ""
        settings.piPath = suite.string(forKey: "piPath") ?? ""
        settings.launchAtLogin = suite.bool(forKey: "launchAtLogin")
        return settings
    }

    static func save(_ settings: AppSettings, to suite: UserDefaults = .standard) {
        suite.set(settings.engine.rawValue, forKey: "engine")
        suite.set(Int(settings.hotkeyKeyCode), forKey: "hotkeyKeyCode")
        suite.set(Int(settings.hotkeyModifiers), forKey: "hotkeyModifiers")
        suite.set(settings.modelOverride, forKey: "modelOverride")
        suite.set(settings.reasoning.rawValue, forKey: "reasoning")
        suite.set(settings.autonomy.rawValue, forKey: "autonomy")
        suite.set(settings.workingDirectory, forKey: "workingDirectory")
        suite.set(settings.answersDirectory, forKey: "answersDirectory")
        suite.set(settings.droidPath, forKey: "droidPath")
        suite.set(settings.piPath, forKey: "piPath")
        suite.set(settings.launchAtLogin, forKey: "launchAtLogin")
    }
}

enum HotkeyCodec {
    static let command: UInt32 = 1 << 8
    static let shift: UInt32 = 1 << 9
    static let option: UInt32 = 1 << 11
    static let control: UInt32 = 1 << 12

    static func display(keyCode: UInt32, modifiers: UInt32) -> String {
        var parts: [String] = []
        if modifiers & control != 0 { parts.append("⌃") }
        if modifiers & option != 0 { parts.append("⌥") }
        if modifiers & shift != 0 { parts.append("⇧") }
        if modifiers & command != 0 { parts.append("⌘") }
        parts.append(keyName(for: keyCode))
        return parts.joined()
    }

    static func keyName(for keyCode: UInt32) -> String {
        switch keyCode {
        case 0: "A"
        case 1: "S"
        case 2: "D"
        case 3: "F"
        case 4: "H"
        case 5: "G"
        case 6: "Z"
        case 7: "X"
        case 8: "C"
        case 9: "V"
        case 11: "B"
        case 12: "Q"
        case 13: "W"
        case 14: "E"
        case 15: "R"
        case 16: "Y"
        case 17: "T"
        case 31: "O"
        case 32: "U"
        case 34: "I"
        case 35: "P"
        case 37: "L"
        case 38: "J"
        case 40: "K"
        case 45: "N"
        case 46: "M"
        case 18: "1"
        case 19: "2"
        case 20: "3"
        case 21: "4"
        case 23: "5"
        case 22: "6"
        case 26: "7"
        case 28: "8"
        case 25: "9"
        case 29: "0"
        case 49: "Space"
        case 36: "Return"
        case 48: "Tab"
        case 50: "`"
        case 43: ","
        case 53: "Esc"
        default: "Key \(keyCode)"
        }
    }

    /// Chords a global hotkey would steal from macOS or from every app's
    /// standard menus (quit, close, clipboard, Spotlight, input source,
    /// screenshots, lock screen).
    private static let reserved: Set<[UInt32]> = [
        [12, command], [13, command], [48, command], [49, command],
        [8, command], [9, command], [7, command], [6, command],
        [0, command], [4, command], [46, command], [50, command], [43, command],
        [49, command | option], [49, control], [49, control | option],
        [12, command | control], [12, command | shift], [53, command | option],
        [20, command | shift], [21, command | shift], [23, command | shift],
    ]

    /// Why a recorded chord can't be the global hotkey, or nil when usable.
    /// Shift alone doesn't count: it only changes the character being typed.
    static func problem(keyCode: UInt32, modifiers: UInt32) -> String? {
        guard modifiers & (command | control | option) != 0 else {
            return "Add ⌘, ⌃, or ⌥ — a bare key would fire while you type."
        }
        let relevant = modifiers & (command | control | option | shift)
        if reserved.contains([keyCode, relevant]) {
            return "\(display(keyCode: keyCode, modifiers: modifiers)) belongs to macOS or standard app menus. Choose another."
        }
        return nil
    }
}
