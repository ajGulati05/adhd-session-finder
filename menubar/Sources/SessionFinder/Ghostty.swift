import Foundation

/// A Ghostty tab that is not a Claude session.
struct Terminal: Equatable {
    let id: String
    let title: String
    let cwd: String
    var repo: String
    var branch = ""
}

/// The terminal in front, as `terminals.applescript viewing` prints it.
struct FrontTab: Equatable {
    let id: String
    let title: String
    let cwd: String

    init?(_ output: String) {
        let parts = output.trimmingCharacters(in: .newlines)
            .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !parts[0].isEmpty else { return nil }
        id = parts[0]
        title = cleanTitle(parts[1])
        cwd = parts[2]
    }
}

/// How `focus.applescript` brought a session forward.
enum Focused: Equatable {
    case ghostty(String)
    case ghosttyByTitle(String)
    case terminalApp
    case app(String)

    init?(_ output: String) {
        let words = output.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 1).map(String.init)
        switch (words.first, words.count > 1 ? words[1] : "") {
        case ("ghostty", let id) where !id.isEmpty: self = .ghostty(id)
        case ("ghostty-title", let id) where !id.isEmpty: self = .ghosttyByTitle(id)
        case ("terminal-app", _): self = .terminalApp
        case ("app", let name) where !name.isEmpty: self = .app(name)
        default: return nil
        }
    }
}

/// The sessions on show in the front tab. Its terminal id decides when the tab is known;
/// otherwise its title, and its folder when titles repeat. Sessions that share a name and a
/// folder cannot be told apart by title, so all of them count.
func viewedSessions(_ front: FrontTab, in sessions: [Session]) -> [Session] {
    let byTab = sessions.filter { $0.tabId == front.id }
    if !byTab.isEmpty { return byTab }
    let named = sessions.filter { $0.name == front.title && $0.tabId.isEmpty }
    let sameFolder = named.filter { $0.cwd == front.cwd }
    return sameFolder.isEmpty ? named : sameFolder
}

/// Parses `terminals.applescript` output: id<TAB>title<TAB>folder per line. Skips the tabs of
/// Claude sessions, known by their terminal id or their title.
func parseTerminals(_ output: String, claudeNames: Set<String>, claudeTabs: Set<String>)
    -> [Terminal]
{
    var terminals: [Terminal] = []
    for line in output.split(separator: "\n") {
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !claudeTabs.contains(parts[0]) else { continue }
        let title = cleanTitle(parts[1])
        guard !claudeNames.contains(title) else { continue }
        terminals.append(Terminal(
            id: parts[0], title: title, cwd: parts[2],
            repo: (parts[2] as NSString).lastPathComponent))
    }
    return terminals
}

struct Ran {
    let status: Int32
    let stdout: String
    let stderr: String
}

struct ScriptError: LocalizedError {
    let errorDescription: String?
}

func runOsascript(_ arguments: [String]) throws -> Ran {
    let process = Process()
    let out = Pipe()
    let err = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = arguments
    process.standardOutput = out
    process.standardError = err
    try process.run()
    let stdout = out.fileHandleForReading.readDataToEndOfFile()
    let stderr = err.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return Ran(
        status: process.terminationStatus,
        stdout: String(decoding: stdout, as: UTF8.self),
        stderr: String(decoding: stderr, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines))
}

/// Runs osascript and returns its output, or throws its error text.
func osascript(_ arguments: [String]) throws -> String {
    let ran = try runOsascript(arguments)
    guard ran.status == 0 else {
        throw ScriptError(errorDescription: ran.stderr.isEmpty
            ? "osascript exit \(ran.status)" : ran.stderr)
    }
    return ran.stdout
}
