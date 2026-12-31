import AppKit
import Carbon

let hotKeyLabel = "⌃⌥⌘S"
let ghosttyBundle = "com.mitchellh.ghostty"

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let paths = Paths.standard
    private let git = GitReader()
    private lazy var store = Store(paths)
    private lazy var prompts = PromptReader(paths)
    private var sessions: [Session] = []
    private var terminals: [Terminal] = []
    private var lastNeeds: Set<String>?
    private var timer: Timer?
    private var hotKey: EventHotKeyRef?
    private var hotKeyError = ""

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.autosaveName = "SessionFinder"
        item.isVisible = true
        item.button?.image = NSImage(
            systemSymbolName: "terminal", accessibilityDescription: "Claude sessions")
        item.button?.imagePosition = .imageLeading
        menu.delegate = self
        item.menu = menu
        store.prune()
        registerHotKey()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    // MARK: State

    private var now: Double { Date().timeIntervalSince1970 * 1000 }

    private func refresh() {
        sessions = loadSessions(paths, git: git, store: store)
        markViewedAsSeen()
        let waiting = sessions.filter(\.needsYou)
        let keys = Set(waiting.map { "\($0.sessionId)@\($0.waitingAt)" })
        if let last = lastNeeds {
            let fresh = waiting.filter { !last.contains("\($0.sessionId)@\($0.waitingAt)") }
            if fresh.contains(where: { $0.waiting == .permission }) {
                NSSound(named: "Ping")?.play()
            } else if !fresh.isEmpty {
                NSSound(named: "Glass")?.play()
            }
        }
        lastNeeds = keys
        drawBadge(total: sessions.count, waiting: waiting.count)
    }

    /// Looking at a session's Ghostty tab counts as seeing it, the same as clicking it here.
    private func markViewedAsSeen() {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == ghosttyBundle,
              let script = Bundle.main.path(forResource: "terminals", ofType: "applescript")
        else { return }
        let front: FrontTab
        do {
            guard let found = FrontTab(try osascript([script, "viewing"])) else { return }
            front = found
        } catch {
            NSLog("Session Finder: could not ask Ghostty for its front tab: \(error)")
            return
        }
        let viewed = viewedSessions(front, in: sessions)
        for session in viewed {
            do {
                try store.markSeen(session)
                if viewed.count == 1, session.tabId.isEmpty {
                    try store.setTab(session.sessionId, front.id)
                }
            } catch {
                NSLog("Session Finder: could not save what you saw: \(error)")
            }
        }
        if !viewed.isEmpty { sessions = loadSessions(paths, git: git, store: store) }
    }

    private func drawBadge(total: Int, waiting: Int) {
        let font = NSFont.menuBarFont(ofSize: 0)
        let text = NSMutableAttributedString(string: " \(total)", attributes: [.font: font])
        if waiting > 0 {
            text.append(NSAttributedString(
                string: " ◆\(waiting)",
                attributes: [.font: font, .foregroundColor: NSColor.systemOrange]))
        }
        item.button?.attributedTitle = text
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        menu.removeAllItems()
        let waiting = sessions.indices.filter { sessions[$0].needsYou }
            .sorted { sessions[$0].waitingAt > sessions[$1].waitingAt }
        if !waiting.isEmpty {
            menu.addItem(header("Needs you", color: .systemOrange))
            for index in waiting { addSession(index, showRepo: true, to: menu) }
            menu.addItem(.separator())
        }
        if sessions.isEmpty { menu.addItem(header("No live Claude sessions", color: .labelColor)) }
        addGroups(to: menu, indices: sessions.indices.filter { !waiting.contains($0) })
        addTerminals(to: menu)
        menu.addItem(.separator())
        let hint = "Click: focus · ⌥ fork · ⌘ copy id · ⌃ close"
        menu.addItem(header(hint, color: .secondaryLabelColor))
        menu.addItem(header(
            hotKeyError.isEmpty ? "Open this menu: \(hotKeyLabel)" : hotKeyError,
            color: .secondaryLabelColor))
        menu.addItem(withTitle: "Quit Session Finder",
                     action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func addGroups(to menu: NSMenu, indices: [Int]) {
        let groups = Dictionary(grouping: indices) { sessions[$0].repo }
        for repo in groups.keys.sorted() {
            guard let members = groups[repo] else { continue }
            if members.count == 1 {
                addSession(members[0], showRepo: true, to: menu)
                continue
            }
            let list = members.map { sessions[$0] }
            let busy = list.filter(\.isBusy).count
            let group = NSMenuItem(title: repo, action: nil, keyEquivalent: "")
            group.attributedTitle = styled(
                [(repo, bold: true, color: .labelColor),
                 ("  \(list.count) sessions" + (busy > 0 ? " · \(busy) busy" : ""),
                  bold: false, color: .secondaryLabelColor)])
            group.subtitle = groupSummary(list)
            let submenu = NSMenu()
            for index in members { addSession(index, showRepo: false, to: submenu) }
            group.submenu = submenu
            menu.addItem(group)
        }
    }

    /// Adds a session's row, and the rows that replace it while ⌥, ⌘ or ⌃ is held.
    private func addSession(_ index: Int, showRepo: Bool, to menu: NSMenu) {
        let session = sessions[index]
        let stale = session.isStale(at: now)
        let text: NSColor = stale ? .tertiaryLabelColor : .labelColor
        let mark = session.mark(at: now)
        let markColor: NSColor = mark == "◆" ? .systemOrange : .secondaryLabelColor
        let row = action(#selector(focusSession(_:)), index, modifiers: [])
        row.attributedTitle = styled(
            [("\(mark) ", bold: false, color: markColor),
             (showRepo ? "\(session.repo)  " : "", bold: !stale, color: text),
             (session.name, bold: false, color: text)])
        row.subtitle = details(session, prompt: prompts.lastPrompt(session), now: now)
        row.toolTip = session.cwd
        menu.addItem(row)

        let fork = action(#selector(forkSession(_:)), index, modifiers: .option)
        fork.title = "Fork “\(session.name)” into a new tab"
        fork.subtitle = "claude --resume \(session.sessionId.prefix(8))… --fork-session"
        menu.addItem(fork)

        let copy = action(#selector(copySessionId(_:)), index, modifiers: .command)
        copy.title = "Copy session id of “\(session.name)”"
        copy.subtitle = session.sessionId
        menu.addItem(copy)

        let close = action(#selector(closeSession(_:)), index, modifiers: .control)
        close.title = "Close “\(session.name)”…"
        close.subtitle = "Stops Claude in that tab (pid \(session.pid))"
        menu.addItem(close)
    }

    private func action(_ selector: Selector, _ index: Int, modifiers: NSEvent.ModifierFlags)
        -> NSMenuItem
    {
        let row = NSMenuItem(title: "", action: selector, keyEquivalent: "")
        row.target = self
        row.tag = index
        row.keyEquivalentModifierMask = modifiers
        row.isAlternate = !modifiers.isEmpty
        return row
    }

    private func addTerminals(to menu: NSMenu) {
        let ghosttyRunning = NSWorkspace.shared.runningApplications
            .contains { $0.bundleIdentifier == ghosttyBundle }
        guard ghosttyRunning, let script = resource("terminals") else { return }
        do {
            terminals = parseTerminals(
                try osascript([script]), claudeNames: Set(sessions.map(\.name)),
                claudeTabs: Set(sessions.map(\.tabId).filter { !$0.isEmpty }))
        } catch {
            terminals = []
            menu.addItem(.separator())
            menu.addItem(header("Could not list Ghostty tabs: \(error.localizedDescription)",
                                color: .systemRed))
            return
        }
        guard !terminals.isEmpty else { return }
        for index in terminals.indices {
            if let info = git.info(for: terminals[index].cwd) {
                terminals[index].repo = info.repo
                terminals[index].branch = info.branch
            }
        }
        terminals.sort { ($0.repo, $0.title) < ($1.repo, $1.title) }
        menu.addItem(.separator())
        let other = NSMenuItem(
            title: "Other terminals (\(terminals.count))", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for (index, terminal) in terminals.enumerated() {
            let row = action(#selector(focusTerminal(_:)), index, modifiers: [])
            row.attributedTitle = styled(
                [(terminal.repo + "  ", bold: true, color: .labelColor),
                 (terminal.title, bold: false, color: .labelColor)])
            let branch = terminal.branch.isEmpty ? "" : "⎇ \(terminal.branch) · "
            row.subtitle = branch + terminal.cwd
            submenu.addItem(row)
        }
        other.submenu = submenu
        menu.addItem(other)
    }

    private func header(_ text: String, color: NSColor) -> NSMenuItem {
        let row = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        row.attributedTitle = styled([(text, bold: false, color: color)])
        row.isEnabled = false
        return row
    }

    private func styled(_ parts: [(String, bold: Bool, color: NSColor)]) -> NSAttributedString {
        let size = NSFont.systemFontSize
        let text = NSMutableAttributedString()
        for (string, bold, color) in parts {
            let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
            text.append(NSAttributedString(
                string: string, attributes: [.font: font, .foregroundColor: color]))
        }
        return text
    }

    // MARK: Actions

    private func session(_ sender: NSMenuItem) -> Session? {
        sessions.indices.contains(sender.tag) ? sessions[sender.tag] : nil
    }

    @objc private func focusSession(_ sender: NSMenuItem) {
        guard let session = session(sender), let script = resource("focus") else { return }
        do {
            let output = try osascript(
                [script, String(session.pid), session.name, session.cwd, session.tabId])
            if case .ghostty(let id) = Focused(output) { try store.setTab(session.sessionId, id) }
            try store.markSeen(session)
            refresh()
        } catch {
            alert("Could not focus “\(session.name)”: \(error.localizedDescription)")
        }
    }

    @objc private func forkSession(_ sender: NSMenuItem) {
        guard let session = session(sender), let script = resource("terminals") else { return }
        do {
            _ = try osascript([script, "fork", session.cwd, session.sessionId])
        } catch {
            alert("Could not fork “\(session.name)”: \(error.localizedDescription)")
        }
    }

    @objc private func copySessionId(_ sender: NSMenuItem) {
        guard let session = session(sender) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(session.sessionId, forType: .string)
    }

    @objc private func closeSession(_ sender: NSMenuItem) {
        guard let session = session(sender) else { return }
        let ask = NSAlert()
        ask.messageText = "Close “\(session.name)”?"
        ask.informativeText = "This stops Claude in \(session.repo) (pid \(session.pid)). "
            + "You can resume it later with claude --resume \(session.sessionId)."
        ask.addButton(withTitle: "Close Session")
        ask.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        guard kill(session.pid, SIGTERM) == 0 else {
            alert("Could not stop pid \(session.pid): \(String(cString: strerror(errno)))")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if isAlive(session.pid) {
                self?.alert("“\(session.name)” is still running. Close it in its tab.")
            }
            self?.refresh()
        }
    }

    @objc private func focusTerminal(_ sender: NSMenuItem) {
        guard terminals.indices.contains(sender.tag), let script = resource("terminals") else {
            return
        }
        let terminal = terminals[sender.tag]
        do {
            _ = try osascript([script, "focus", terminal.id])
        } catch {
            alert("Could not focus “\(terminal.title)”: \(error.localizedDescription)")
        }
    }

    private func resource(_ name: String) -> String? {
        if let path = Bundle.main.path(forResource: name, ofType: "applescript") { return path }
        alert("\(name).applescript is missing from the app bundle. Rebuild with build.sh.")
        return nil
    }

    private func alert(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Session Finder"
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: Hotkey

    @objc func openMenu() {
        item.button?.performClick(nil)
    }

    private func registerHotKey() {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, data in
            guard let data else { return OSStatus(eventNotHandledErr) }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(data).takeUnretainedValue()
            DispatchQueue.main.async { delegate.openMenu() }
            return noErr
        }, 1, &spec, me, nil)
        let id = EventHotKeyID(signature: OSType(0x5346_4E44), id: 1)
        let registered = RegisterEventHotKey(
            UInt32(kVK_ANSI_S), UInt32(cmdKey | optionKey | controlKey), id,
            GetApplicationEventTarget(), 0, &hotKey)
        if installed != noErr || registered != noErr {
            hotKeyError = "\(hotKeyLabel) is taken by another app (error \(registered))"
        }
    }
}
