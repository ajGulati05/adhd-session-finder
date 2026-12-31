import Foundation
import Testing

@testable import SessionFinder

private let minute: Double = 60_000
private let now: Double = 1_000_000_000

private func session(
    _ id: String, name: String = "Work", cwd: String = "/code/app", status: String = "idle",
    activeAgo: Double = 4 * minute
) -> Session {
    Session(
        pid: 1, sessionId: id, name: name, cwd: cwd, status: status,
        startedAt: now - 3 * 24 * 60 * minute, activeAt: now - activeAgo,
        repo: (cwd as NSString).lastPathComponent)
}

/// A fresh folder that is removed when the test ends.
private final class TempDir {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("session-finder-tests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    @discardableResult
    func write(_ path: String, _ text: String) throws -> URL {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    func read(_ path: String) -> String? {
        (try? Data(contentsOf: url.appendingPathComponent(path)))
            .map { String(decoding: $0, as: UTF8.self) }
    }
}

private func registry(_ pid: Int, _ id: String, _ cwd: String, _ name: String) -> String {
    """
    {"pid":\(pid),"sessionId":"\(id)","cwd":"\(cwd)","name":"\(name)","status":"idle",\
    "startedAt":\(now),"statusUpdatedAt":\(now)}
    """
}

// MARK: Sessions and rows

@Test func parsesARegistryFileAndRejectsBrokenOnes() throws {
    let parsed = try #require(parseSession(Data(registry(42, "abc", "/code/api", "Fix it").utf8)))
    #expect(parsed.pid == 42)
    #expect(parsed.name == "Fix it")
    #expect(parsed.repo == "api")
    #expect(parsed.activeAt == now)
    #expect(parseSession(Data(#"{"pid":1,"cwd":"/x"}"#.utf8)) == nil)
    #expect(parseSession(Data("{ half".utf8)) == nil)
}

@Test func needsYouUntilTheWaitIsSeen() {
    var waiting = session("a")
    #expect(!waiting.needsYou)
    waiting.waiting = .done
    waiting.waitingAt = now - minute
    #expect(waiting.needsYou)
    #expect(waiting.mark(at: now) == "◆")
    waiting.seenAt = waiting.waitingAt
    #expect(!waiting.needsYou)
    #expect(waiting.mark(at: now) == "○")
    waiting.waitingAt = now
    #expect(waiting.needsYou, "a newer wait needs you again")
}

@Test func marksBusyIdleAndStale() {
    #expect(session("a", status: "busy", activeAgo: 3 * 24 * 60 * minute).mark(at: now) == "●")
    #expect(session("a", activeAgo: 25 * 60 * minute).mark(at: now) == "◌")
    #expect(session("a", activeAgo: 23 * 60 * minute).mark(at: now) == "○")
}

@Test func detailsLeadWithAPendingPermission() {
    var asking = session("a", activeAgo: minute)
    asking.branch = "main"
    asking.waiting = .permission
    asking.waitingAt = now
    asking.waitingText = "Claude needs your permission to use Bash"
    #expect(details(asking, prompt: "ship it", now: now)
        == "needs permission: Claude needs your permission to use Bash · ⎇ main · active 1m · "
        + "started 3d · “ship it”")
    asking.seenAt = now
    #expect(details(asking, prompt: "", now: now) == "⎇ main · active 1m · started 3d")
}

@Test func groupSummaryCountsRepeatedNames() {
    let list = [session("a", name: "Bug"), session("b", name: "Bug"), session("c", name: "Fix")]
    #expect(groupSummary(list) == "Bug ×2, Fix")
}

@Test func cleanTitleDropsStatusMarks() {
    #expect(cleanTitle("✳ Add dir command") == "Add dir command")
    #expect(cleanTitle("◐ Plugin lookup") == "Plugin lookup")
    #expect(cleanTitle("⠋ Thinking work") == "Thinking work")
    #expect(cleanTitle("~/code/shop") == "~/code/shop")
    #expect(cleanTitle("…/tools/deploy") == "…/tools/deploy")
}

@Test func findLastPromptTakesTheNewestAndSkipsCutLines() {
    let tail = """
        alf of a line"}
        {"type":"last-prompt","lastPrompt":"old"}
        {"type":"last-prompt","lastPrompt":"new  one\\nhere"}
        {"type":"assistant"}
        """
    #expect(findLastPrompt(tail) == "new one here")
    #expect(findLastPrompt("{\"type\":\"user\"}") == "")
}

// MARK: Files

@Test func gitReaderFindsBranchesWorktreesAndDetachedHeads() throws {
    let dir = try TempDir()
    try dir.write("main/.git/HEAD", "ref: refs/heads/trunk\n")
    try dir.write("main/.git/worktrees/wt/HEAD", "ref: refs/heads/fix\n")
    try dir.write("wt/.git", "gitdir: \(dir.url.path)/main/.git/worktrees/wt\n")
    try dir.write("old/.git/HEAD", "3f2a9c1d0b7e6a5f\n")
    try FileManager.default.createDirectory(
        at: dir.url.appendingPathComponent("main/src/deep"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        at: dir.url.appendingPathComponent("plain"), withIntermediateDirectories: true)
    let git = GitReader()
    let deep = git.info(for: "\(dir.url.path)/main/src/deep")
    #expect(deep == GitInfo(repo: "main", branch: "trunk"))
    #expect(git.info(for: "\(dir.url.path)/wt") == GitInfo(repo: "main", branch: "fix"))
    #expect(git.info(for: "\(dir.url.path)/old") == GitInfo(repo: "old", branch: "3f2a9c1"))
    #expect(git.info(for: "\(dir.url.path)/plain") == nil)
}

@Test func storeReadsWaitsAndKeepsSeenAndTabs() throws {
    let dir = try TempDir()
    let store = Store(Paths(claude: dir.url))
    try dir.write("session-finder/state/a.json",
                  #"{"waiting":"permission","at":999,"message":"Allow Bash?"}"#)
    try dir.write("session-finder/state/b.json", #"{"waiting":null,"at":5}"#)
    try dir.write("session-finder/state/c.json", #"{ half-wri"#)

    var a = session("a")
    store.fill(&a)
    #expect(a.waiting == .permission)
    #expect(a.waitingAt == 999)
    #expect(a.waitingText == "Allow Bash?")
    #expect(a.needsYou)

    try store.markSeen(a)
    try store.setTab("a", "T-9")
    store.fill(&a)
    #expect(a.seenAt == 999)
    #expect(a.tabId == "T-9")
    #expect(!a.needsYou)

    for id in ["b", "c"] {
        var other = session(id)
        store.fill(&other)
        #expect(other.waiting == nil)
        try store.markSeen(other)
        #expect(dir.read("session-finder/seen/\(id)") == nil, "nothing to see, nothing written")
    }
}

@Test func storePrunesOnlyOldFiles() throws {
    let dir = try TempDir()
    let old = try dir.write("session-finder/seen/old", "1")
    try dir.write("session-finder/tabs/new", "T-1")
    let tenDaysAgo = Date().addingTimeInterval(-10 * 86_400)
    try FileManager.default.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: old.path)
    Store(Paths(claude: dir.url)).prune()
    #expect(dir.read("session-finder/seen/old") == nil)
    #expect(dir.read("session-finder/tabs/new") == "T-1")
}

@Test func loadSessionsSkipsDeadAndBrokenAndSortsByRepo() throws {
    let dir = try TempDir()
    try dir.write("sessions/1.json", registry(1, "a", "/code/zeta", "Zed"))
    try dir.write("sessions/2.json", registry(2, "b", "/code/alpha", "Beta"))
    try dir.write("sessions/3.json", registry(3, "c", "/code/alpha", "Alpha"))
    try dir.write("sessions/4.json", registry(4, "dead", "/code/alpha", "Gone"))
    try dir.write("sessions/5.json", "{ half")
    try dir.write("sessions/notes.txt", "ignore me")
    try dir.write("session-finder/state/a.json", #"{"waiting":"done","at":7}"#)
    let paths = Paths(claude: dir.url)
    let found = loadSessions(paths, git: GitReader(), store: Store(paths)) { $0 != 4 }
    #expect(found.map(\.name) == ["Alpha", "Beta", "Zed"])
    #expect(found.last?.waiting == .done)
}

@Test func promptReaderReadsTheTranscriptOfTheSessionsFolder() throws {
    let dir = try TempDir()
    try dir.write("projects/-code-my-app/abc.jsonl",
                  #"{"type":"last-prompt","lastPrompt":"deploy it"}"# + "\n")
    let reader = PromptReader(Paths(claude: dir.url))
    #expect(reader.lastPrompt(session("abc", cwd: "/code/my_app")) == "deploy it")
    #expect(reader.lastPrompt(session("none", cwd: "/code/my_app")) == "")
}

// MARK: Ghostty

@Test func parsesFocusResults() {
    #expect(Focused("ghostty T-1\n") == .ghostty("T-1"))
    #expect(Focused("ghostty-title T-2") == .ghosttyByTitle("T-2"))
    #expect(Focused("terminal-app") == .terminalApp)
    #expect(Focused("app Visual Studio Code") == .app("Visual Studio Code"))
    #expect(Focused("ghostty") == nil)
    #expect(Focused("") == nil)
}

@Test func parsesTheFrontTab() {
    #expect(FrontTab("T-1\t✳ Fix it\t/code/api\n") == FrontTab("T-1\tFix it\t/code/api"))
    #expect(FrontTab("T-1\tFix it\t/code/api")?.title == "Fix it")
    #expect(FrontTab("") == nil)
    #expect(FrontTab("only\ttwo") == nil)
}

@Test func viewedSessionsPreferTheKnownTab() throws {
    var known = session("a", name: "Bug", cwd: "/code/shop")
    known.tabId = "T-1"
    let twin = session("b", name: "Bug", cwd: "/code/shop")
    let elsewhere = session("c", name: "Bug", cwd: "/code/other")
    let all = [known, twin, elsewhere]

    let byTab = try #require(FrontTab("T-1\tBug\t/code/shop"))
    #expect(viewedSessions(byTab, in: all).map(\.sessionId) == ["a"])

    let unknownTab = try #require(FrontTab("T-2\t✳ Bug\t/code/shop"))
    #expect(viewedSessions(unknownTab, in: all).map(\.sessionId) == ["b"],
            "a session known to live in another tab is not this one")

    let otherFolder = try #require(FrontTab("T-3\tBug\t/code/other"))
    #expect(viewedSessions(otherFolder, in: all).map(\.sessionId) == ["c"])

    let shell = try #require(FrontTab("T-4\t~/code\t/code"))
    #expect(viewedSessions(shell, in: all).isEmpty)
}

@Test func otherTerminalsSkipClaudeTabsByIdAndTitle() {
    let output = """
        T-1\t✳ Fix it\t/code/api
        T-2\t~/code/api\t/code/api
        T-3\t◐ Renamed by hand\t/code/web
        T-4\tnpm run dev\t/code/web
        broken line
        """
    let found = parseTerminals(output, claudeNames: ["Fix it"], claudeTabs: ["T-3"])
    #expect(found.map(\.id) == ["T-2", "T-4"])
    #expect(found.first?.repo == "api")
    #expect(found.last?.title == "npm run dev")
}
