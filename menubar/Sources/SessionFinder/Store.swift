import Foundation

/// The files Session Finder shares between the app and every session's mod, one file per
/// session so that no two writers share a file:
///
/// - `state/<session>.json`: written only by that session's mod: what it waits for, and when.
/// - `seen/<session>`: the `at` of the wait you last saw. The app and the pane write it.
/// - `tabs/<session>`: the Ghostty terminal id that runs the session.
final class Store {
    private let root: URL

    init(_ paths: Paths) {
        root = paths.shared
    }

    func fill(_ session: inout Session) {
        let id = session.sessionId
        if let data = try? Data(contentsOf: file("state", "\(id).json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let kind = (json["waiting"] as? String).flatMap(Waiting.init(rawValue:)) {
            session.waiting = kind
            session.waitingAt = json["at"] as? Double ?? 0
            session.waitingText = json["message"] as? String ?? ""
        }
        session.seenAt = Double(text("seen", id)) ?? 0
        session.tabId = text("tabs", id)
    }

    func markSeen(_ session: Session) throws {
        guard session.waiting != nil else { return }
        try write("seen", session.sessionId, String(format: "%.0f", session.waitingAt))
    }

    func setTab(_ sessionId: String, _ terminalId: String) throws {
        try write("tabs", sessionId, terminalId)
    }

    /// Removes shared files that nobody has touched for a week: their sessions are gone.
    func prune(olderThan days: Double = 7, now: Date = Date()) {
        for folder in ["state", "seen", "tabs"] {
            let dir = root.appendingPathComponent(folder)
            let files = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files {
                let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate
                guard let modified, now.timeIntervalSince(modified) > days * 86_400 else {
                    continue
                }
                do {
                    try FileManager.default.removeItem(at: file)
                } catch {
                    NSLog("Session Finder: could not prune \(file.path): \(error)")
                }
            }
        }
    }

    private func file(_ folder: String, _ name: String) -> URL {
        root.appendingPathComponent(folder).appendingPathComponent(name)
    }

    private func text(_ folder: String, _ name: String) -> String {
        let data = (try? Data(contentsOf: file(folder, name))) ?? Data()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func write(_ folder: String, _ name: String, _ value: String) throws {
        let url = file(folder, name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url, options: .atomic)
    }
}

/// Reads the last prompt from a session's transcript tail, cached by the file's change time.
final class PromptReader {
    private let projects: URL
    private var cache: [String: (modified: Date, prompt: String)] = [:]
    private let tailSizes: [UInt64] = [256 * 1024, 1024 * 1024]

    init(_ paths: Paths) {
        projects = paths.projects
    }

    func lastPrompt(_ session: Session) -> String {
        let slug = String(session.cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let url = projects.appendingPathComponent(slug)
            .appendingPathComponent("\(session.sessionId).jsonl")
        guard
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attrs[.size] as? UInt64,
            let modified = attrs[.modificationDate] as? Date
        else { return "" }
        if let hit = cache[session.sessionId], hit.modified == modified { return hit.prompt }
        var prompt = ""
        for bytes in tailSizes {
            let offset = size > bytes ? size - bytes : 0
            prompt = findLastPrompt(readTail(url, from: offset))
            if !prompt.isEmpty || offset == 0 { break }
        }
        cache[session.sessionId] = (modified, prompt)
        return prompt
    }

    private func readTail(_ url: URL, from offset: UInt64) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.readToEnd()
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
