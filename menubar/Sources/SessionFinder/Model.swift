import Foundation

let staleMs: Double = 24 * 60 * 60 * 1000

/// Where Claude Code and Session Finder keep their files.
struct Paths {
    let claude: URL

    static let standard = Paths(
        claude: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude"))

    var sessions: URL { claude.appendingPathComponent("sessions") }
    var projects: URL { claude.appendingPathComponent("projects") }
    var shared: URL { claude.appendingPathComponent("session-finder") }
}

enum Waiting: String {
    case permission
    case done
}

struct Session {
    let pid: Int32
    let sessionId: String
    let name: String
    let cwd: String
    let status: String
    let startedAt: Double
    let activeAt: Double
    var repo: String
    var branch = ""
    var waiting: Waiting?
    var waitingAt: Double = 0
    var waitingText = ""
    var seenAt: Double = 0
    var tabId = ""

    var isBusy: Bool { status == "busy" }

    /// The session waits for a permission or has finished a turn, and you have not seen it since.
    var needsYou: Bool { waiting != nil && seenAt < waitingAt }

    func isStale(at now: Double) -> Bool { !isBusy && now - activeAt > staleMs }

    func mark(at now: Double) -> String {
        if needsYou { return "◆" }
        if isBusy { return "●" }
        return isStale(at: now) ? "◌" : "○"
    }
}

func isAlive(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
}

func parseSession(_ data: Data) -> Session? {
    guard
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let pid = json["pid"] as? Int,
        let sessionId = json["sessionId"] as? String,
        let cwd = json["cwd"] as? String
    else { return nil }
    let startedAt = json["startedAt"] as? Double ?? 0
    return Session(
        pid: Int32(pid), sessionId: sessionId,
        name: json["name"] as? String ?? "(unnamed)", cwd: cwd,
        status: json["status"] as? String ?? "unknown", startedAt: startedAt,
        activeAt: json["statusUpdatedAt"] as? Double ?? json["updatedAt"] as? Double ?? startedAt,
        repo: (cwd as NSString).lastPathComponent)
}

func age(_ ms: Double) -> String {
    let minutes = Int(max(0, ms) / 60_000)
    if minutes < 1 { return "now" }
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours)h" }
    return "\(hours / 24)d"
}

func shortText(_ text: String, _ max: Int) -> String {
    text.count <= max ? text : String(text.prefix(max - 1)) + "…"
}

/// "Checkout bug ×2, Hotfix": the names in a repo group, with a count on repeats.
func groupSummary(_ members: [Session]) -> String {
    var counts: [(name: String, count: Int)] = []
    for session in members {
        if let at = counts.firstIndex(where: { $0.name == session.name }) {
            counts[at].count += 1
        } else {
            counts.append((session.name, 1))
        }
    }
    let names = counts.map { $0.count > 1 ? "\($0.name) ×\($0.count)" : $0.name }
    return shortText(names.joined(separator: ", "), 70)
}

/// The second line of a session row.
func details(_ session: Session, prompt: String, now: Double) -> String {
    var parts: [String] = []
    if session.needsYou, session.waiting == .permission {
        let text = session.waitingText.isEmpty ? "" : ": \(shortText(session.waitingText, 50))"
        parts.append("needs permission\(text)")
    }
    if !session.branch.isEmpty { parts.append("⎇ \(session.branch)") }
    parts.append("active \(age(now - session.activeAt))")
    parts.append("started \(age(now - session.startedAt))")
    if !prompt.isEmpty { parts.append("“\(shortText(prompt, 70))”") }
    return parts.joined(separator: " · ")
}

/// Drops the status mark Claude Code and shells put before a tab title ("✳ ", "◐ ", "⠋ ").
func cleanTitle(_ title: String) -> String {
    let start = title.firstIndex { $0.isLetter || $0.isNumber || "~/…(".contains($0) }
    return start.map { String(title[$0...]).trimmingCharacters(in: .whitespaces) } ?? title
}

func findLastPrompt(_ tail: String) -> String {
    let marker = "\"type\":\"last-prompt\""
    for line in tail.split(separator: "\n").reversed() where line.contains(marker) {
        // The first line of a tail read is usually cut in half; skip any line that does not parse.
        guard
            let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            let prompt = json["lastPrompt"] as? String
        else { continue }
        return prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    return ""
}

/// Live sessions, with git, shared state and tab ids filled in, sorted by repo then name.
func loadSessions(
    _ paths: Paths, git: GitReader, store: Store, alive: (Int32) -> Bool = isAlive
) -> [Session] {
    guard let files = try? FileManager.default.contentsOfDirectory(
        at: paths.sessions, includingPropertiesForKeys: nil)
    else { return [] }
    var sessions: [Session] = []
    for file in files where file.pathExtension == "json" {
        // A session file can vanish or be half-written between list and read.
        guard let data = try? Data(contentsOf: file), var session = parseSession(data),
              alive(session.pid)
        else { continue }
        if let info = git.info(for: session.cwd) {
            session.repo = info.repo
            session.branch = info.branch
        }
        store.fill(&session)
        sessions.append(session)
    }
    return sessions.sorted { ($0.repo, $0.name) < ($1.repo, $1.name) }
}
