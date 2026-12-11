import Foundation

struct ArchivedAnswer: Equatable, Sendable {
    var markdownURL: URL
    var imageURLs: [URL]
    /// The resolved file base name. Pass it back into `write` so the same
    /// conversation keeps rewriting one file instead of colliding with its
    /// own previous output.
    var baseName: String
}

/// One turn of raw conversation content. Images are still unfiled data;
/// `write` assigns their names.
struct ArchivedTurn: Equatable, Sendable {
    var question: String
    var answer: String
    var images: [AttachedImage]
    var durationText: String?
}

/// One turn with image files resolved, ready to render.
struct ArchiveTurnContent: Equatable, Sendable {
    var question: String
    var answer: String
    var imageNames: [String]
    var durationText: String?
}

enum AnswerArchiveError: LocalizedError {
    case invalidBaseName(String)
    case destinationEscapesDirectory

    var errorDescription: String? {
        switch self {
        case .invalidBaseName(let base): "Invalid archive name: \(base)"
        case .destinationEscapesDirectory: "Archive destination escapes its directory."
        }
    }
}

enum AnswerArchive {
    static func uniqueBaseName(
        date: Date,
        existingNames: [String],
        prefix: String = "droid",
        calendar: Calendar = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        return uniqueBaseName(root: "\(prefix)-\(formatter.string(from: date))", existingNames: existingNames)
    }

    /// Uniquifies a root name against the directory listing with `-2`,
    /// `-3`, … suffixes.
    static func uniqueBaseName(root: String, existingNames: [String]) -> String {
        let stems = Set(existingNames.map { ($0 as NSString).deletingPathExtension })
        // A stem ending in -<digits> may be image N of the stem-minus-suffix base.
        let imageBases: Set<String> = Set(stems.compactMap { stem -> String? in
            guard let r = stem.range(of: #"-[0-9]+$"#, options: .regularExpression) else { return nil }
            return String(stem[..<r.lowerBound])
        })
        func taken(_ base: String) -> Bool { stems.contains(base) || imageBases.contains(base) }
        if !taken(root) { return root }
        var suffix = 2
        while taken("\(root)-\(suffix)") { suffix += 1 }
        return "\(root)-\(suffix)"
    }

    /// ASCII filename-safe base names only (letters, digits, -, _). Applied
    /// to explicit base parameters and, defensively, to generated ones:
    /// a traversal-shaped base must never reach appendingPathComponent.
    static func isValidBaseName(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy {
            ($0 >= "A" && $0 <= "Z") || ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "-" || $0 == "_"
        }
    }

    /// Lexical containment: the standardized destination must stay inside
    /// the standardized directory. Symlinks are deliberately not resolved
    /// (a symlinked answers directory is legitimate user configuration).
    static func containedURL(directory: URL, name: String) throws -> URL {
        let dir = directory.standardizedFileURL.path
        let url = directory.appendingPathComponent(name).standardizedFileURL
        let prefix = dir == "/" ? "/" : dir + "/"
        guard url.path.hasPrefix(prefix) else { throw AnswerArchiveError.destinationEscapesDirectory }
        return url
    }

    /// Flattens newline-family scalars to spaces so engine-supplied header
    /// fields (model/engine/title/duration) cannot forge markdown lines.
    private static func singleLine(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            out += CharacterSet.newlines.contains(scalar) ? " " : String(Character(scalar))
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// Reduces a session title to a filename-safe fragment. Empty output
    /// means "no usable title".
    static func sanitizeTitle(_ title: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        var cleaned = String(title.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        while let range = cleaned.range(of: #"[-_]{2,}"#, options: .regularExpression) {
            cleaned.replaceSubrange(range, with: "-")
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        if cleaned.count > 40 {
            cleaned = String(cleaned.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        }
        return cleaned
    }

    static func markdown(
        date: Date = Date(),
        turns: [ArchiveTurnContent],
        model: String?,
        engine: String? = nil,
        title: String? = nil
    ) -> String {
        var lines: [String] = [
            "# AskDroid",
            "",
            "- Asked: \(ISO8601DateFormatter().string(from: date))",
        ]
        if let engine {
            let cleaned = singleLine(engine)
            if !cleaned.isEmpty {
                lines.append("- Engine: \(cleaned.capitalized)")
            }
        }
        if let model {
            let cleaned = singleLine(model)
            if !cleaned.isEmpty {
                lines.append("- Model: \(cleaned)")
            }
        }
        if let title {
            let cleaned = singleLine(title)
            if !cleaned.isEmpty {
                lines.append("- Title: \(cleaned)")
            }
        }
        // Turn bodies are rendered verbatim (intended Markdown; the archive
        // is never parsed back by the app, so no fencing is applied).
        for (index, turn) in turns.enumerated() {
            lines.append("")
            lines.append("## Turn \(index + 1)")
            if let rawDuration = turn.durationText {
                let duration = singleLine(rawDuration)
                if !duration.isEmpty {
                    lines.append("")
                    lines.append("- Duration: \(duration)")
                }
            }
            lines.append("")
            lines.append("### Question")
            lines.append("")
            lines.append(turn.question.trimmingCharacters(in: .whitespacesAndNewlines))
            if !turn.imageNames.isEmpty {
                lines.append("")
                lines.append("### Images")
                lines.append("")
                for name in turn.imageNames {
                    lines.append("![](\(name))")
                }
            }
            lines.append("")
            lines.append("### Answer")
            lines.append("")
            lines.append(turn.answer.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// Writes (or rewrites) the conversation archive. Called after every
    /// completed turn with the whole transcript so a crash mid-conversation
    /// still leaves the turns so far on disk. Image files are rewritten
    /// atomically under stable names: `\(base)-N.ext`, numbered across the
    /// conversation in turn order.
    static func write(
        directory: URL,
        date: Date = Date(),
        turns: [ArchivedTurn],
        model: String?,
        engine: String? = nil,
        title: String? = nil,
        base: String? = nil,
        fileManager: FileManager = .default
    ) throws -> ArchivedAnswer {
        if let base, !isValidBaseName(base) {
            throw AnswerArchiveError.invalidBaseName(base)
        }
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let existing = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        let prefix = engine?.lowercased() ?? "droid"
        let resolvedBase: String
        if let base {
            // A rewrite of a conversation already on disk keeps its name.
            resolvedBase = base
        } else if let title, !sanitizeTitle(title).isEmpty {
            resolvedBase = uniqueBaseName(
                root: "\(prefix)-\(sanitizeTitle(title))",
                existingNames: existing
            )
        } else {
            resolvedBase = uniqueBaseName(date: date, existingNames: existing, prefix: prefix)
        }
        guard isValidBaseName(resolvedBase) else {
            throw AnswerArchiveError.invalidBaseName(resolvedBase)
        }

        var imageURLs: [URL] = []
        var contents: [ArchiveTurnContent] = []
        var nextImageNumber = 1
        for turn in turns {
            var imageNames: [String] = []
            for image in turn.images {
                let name = "\(resolvedBase)-\(nextImageNumber).\(image.fileExtension)"
                nextImageNumber += 1
                let url = try containedURL(directory: directory, name: name)
                try image.data.write(to: url, options: .atomic)
                try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                imageURLs.append(url)
                imageNames.append(name)
            }
            contents.append(ArchiveTurnContent(
                question: turn.question,
                answer: turn.answer,
                imageNames: imageNames,
                durationText: turn.durationText
            ))
        }

        let markdownURL = try containedURL(directory: directory, name: "\(resolvedBase).md")
        let body = markdown(
            date: date,
            turns: contents,
            model: model,
            engine: engine,
            title: title
        )
        try Data(body.utf8).write(to: markdownURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: markdownURL.path)
        sweepOrphanImages(directory: directory, resolvedBase: resolvedBase, imageURLs: imageURLs, fileManager: fileManager)
        return ArchivedAnswer(markdownURL: markdownURL, imageURLs: imageURLs, baseName: resolvedBase)
    }

    /// Deletes leftover images from earlier rewrites of this conversation
    /// (higher-numbered or same-number/different-extension files). Runs
    /// only after a successful write; failures are cosmetic and swallowed.
    private static func sweepOrphanImages(
        directory: URL,
        resolvedBase: String,
        imageURLs: [URL],
        fileManager: FileManager
    ) {
        let expected = Set(imageURLs.map(\.lastPathComponent))
        let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]
        for name in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [] where !expected.contains(name) {
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension.lowercased()
            guard imageExts.contains(ext), stem.hasPrefix(resolvedBase + "-") else { continue }
            let digits = stem.dropFirst(resolvedBase.count + 1)
            guard !digits.isEmpty, digits.allSatisfy({ ("0"..."9").contains($0) }) else { continue }
            let url = directory.appendingPathComponent(name)
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    static func formatDuration(_ duration: TimeInterval) -> String {
        if duration < 60 {
            return String(format: "%.1fs", duration)
        }
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return "\(minutes)m \(seconds)s"
    }
}
