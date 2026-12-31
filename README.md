# Session Finder

Find and jump to your live Claude Code sessions.

There are two parts. You can install one or both.

| Part | What it is | Where you see it |
|---|---|---|
| `mod/` | A Claude Code mod | The `/sessions` pane inside any Claude Code session |
| `menubar/` | A macOS menu bar app | A terminal icon with a count in the menu bar |

Both read `~/.claude/sessions/*.json`, the files Claude Code keeps for each running session. They
work with any model. A click brings the session's terminal tab to the front.

The mod also records, for its own session, when Claude waits for a permission or finishes a
turn. The app and the pane use that record to show which sessions need you, so install the mod
even if you only use the app.

## Requirements

- macOS 15 or later. On macOS 14 the menu does not show the second line of each row.
- A terminal. See [Terminals](#terminals) for what each one supports. Ghostty 1.3 or later
  supports everything.
- Claude Code with mod support. The mod uses the plugin hooks API.
- For the app: the Xcode Command Line Tools, for Swift 6 (`xcode-select --install`).

## Install

### 1. Get the code

```sh
git clone https://github.com/ajGulati05/adhd-session-finder.git ~/code/session-finder
```

The steps below use `~/code/session-finder`. If you use a different folder, change the paths.

### 2. Install the mod (the `/sessions` pane)

Add the `mod` folder to `CLAUDE_CODE_PLUGIN_DIRS` in `~/.claude/settings.json`. Separate folders
with a colon (`:`):

```json
{
  "env": {
    "CLAUDE_CODE_PLUGIN_DIRS": "/Users/<you>/code/session-finder/mod"
  }
}
```

Use the full path. Then start a new Claude Code session and type
`/sessions`. Sessions that were already running do not load the mod until they restart.

### 3. Install the menu bar app

```sh
~/code/session-finder/menubar/build.sh
open ~/Applications/SessionFinder.app
```

`build.sh` builds `~/Applications/SessionFinder.app`. To build it somewhere else, pass the path:
`build.sh /Applications/SessionFinder.app`.

The first time you click a session, macOS asks whether Session Finder can control Ghostty. Click
**Allow**.

To start the app when you log in, add it in **System Settings → General → Login Items**. You can
also run this command:

```sh
osascript -e 'tell application "System Events" to make login item at end with properties {path:"'"$HOME"'/Applications/SessionFinder.app", hidden:true}'
```

## Use

### Rows

| Mark | Meaning |
|---|---|
| `◆` | Needs you: Claude waits for your permission, or it finished a turn, and you have not seen it since |
| `●` | Busy: Claude is working |
| `○` | Idle |
| `◌` | Stale: idle for more than a day |

Each row shows the repo, the session name, the git branch, the time of the last activity, the
start time and your last prompt. A session that waits for a permission also shows what it asks.

A session stops needing you when you click it in the app or the pane, or when you look at its
Ghostty tab while the app runs. It needs you again when it next waits. A turn that you stop
yourself (Esc) does not count. Only sessions that run the mod can need you.

- If a repo has two or more sessions, it shows as one collapsed row. Click it to open it. In the
  app, it is a submenu.
- Sessions in a git worktree show under the main repo, with their own branch.
- Sessions that need you are at the top.

### Menu bar app only

- **Count:** the icon shows the number of live sessions. An orange `◆N` shows how many need you.
- **Sound:** "Ping" plays when a session waits for a permission, and "Glass" when one finishes a
  turn. No sound plays for a session that you are looking at in Ghostty.
- **Hotkey:** ⌃⌥⌘S opens the menu from anywhere.
- **More actions:** hold a key while the menu is open, then click a session:

  | Key | Action |
  |---|---|
  | ⌥ | Fork: open a new Ghostty tab that runs `claude --resume <id> --fork-session`. The new session starts with this session's history, and the old one does not change. |
  | ⌘ | Copy the session id |
  | ⌃ | Close the session. The app asks first, then stops Claude in that tab. You can resume it later with `claude --resume <id>`. |

- **Other terminals:** a submenu that lists Ghostty tabs that are not Claude sessions, such as
  shells, dev servers and other agent tools. Click one to focus it.

## Terminals

A click finds the app that runs the session and focuses it as well as that app allows.

| Terminal | Click | Other terminals list | Fork |
|---|---|---|---|
| Ghostty | Exact tab | Yes | Yes |
| Terminal.app | Exact tab | No | No |
| Cursor, VS Code, other apps | The app comes to the front, not the exact terminal | No | No |
| tmux, SSH | Not supported: the session has no app of its own | No | No |

## Shared files

The app and the mods in each session share state through small files in
`~/.claude/session-finder/`. Each file has one session id as its name, so two writers never share a
file.

| Folder | Written by | Holds |
|---|---|---|
| `state/<session>.json` | That session's mod | What it waits for (`permission` or `done`), when, and the message |
| `seen/<session>` | The app and the pane | The time of the wait you last saw |
| `tabs/<session>` | The app and the pane | The Ghostty terminal id that runs the session |

A session removes its `state` file when it ends. The app removes files that are more than 7 days
old when it starts.

## Update

- **Mod:** pull the changes. New sessions load the new code. Running sessions load it when they
  restart.
- **App:** pull the changes, then rebuild and restart it:

  ```sh
  ~/code/session-finder/menubar/build.sh
  pkill -x SessionFinder; open ~/Applications/SessionFinder.app
  ```

## Uninstall

1. Remove the `mod` path from `CLAUDE_CODE_PLUGIN_DIRS` in `~/.claude/settings.json`.
2. Quit the app (menu → **Quit Session Finder**) and move `~/Applications/SessionFinder.app` to
   the Trash.
3. If you added it, remove the login item.

## Troubleshooting

| Problem | Fix |
|---|---|
| The menu bar icon is not there | A full menu bar can hide icons behind the notch. Hold ⌘ and drag the icon to a new place. macOS keeps the new place. |
| A click does nothing, or you see "Not authorized" | Open **System Settings → Privacy & Security → Automation** and allow Session Finder (or your terminal, for the mod) to control Ghostty. |
| The wrong tab comes to the front | The first click on a session finds its tab through its terminal device, and later clicks use the saved terminal id. If both fail, it matches by title, and sessions with the same name and folder can then be mixed up. Use `/rename` to give each session its own name. |
| No session ever shows `◆` | Only sessions that run the mod record their waits. Restart sessions that started before you installed the mod. |
| The menu says ⌃⌥⌘S is taken | Another app uses that shortcut. Change `kVK_ANSI_S` and the modifier keys in `menubar/Sources/SessionFinder/App.swift`, then rebuild. |
| `/sessions` is not a command | The session started before you added the mod. Start a new session, and check that the path in `CLAUDE_CODE_PLUGIN_DIRS` is the full path. |

## Settings

These values are constants in the code. To change one, edit the file and rebuild.

| Setting | Default | Where |
|---|---|---|
| Stale after | 1 day | `STALE_MS` in `mod/hooks/register.tsx`, `staleMs` in `menubar/Sources/SessionFinder/Model.swift` |
| Pane refresh | 3 seconds | `REFRESH_MS` in `mod/hooks/register.tsx` |
| App refresh | 5 seconds | `withTimeInterval: 5` in `menubar/Sources/SessionFinder/App.swift` |
| Sounds | Ping, Glass | `NSSound(named:)` in `menubar/Sources/SessionFinder/App.swift` |
| Hotkey | ⌃⌥⌘S | `registerHotKey()` in `menubar/Sources/SessionFinder/App.swift` |

## Develop

```sh
cd ~/code/session-finder/mod
claude plugin validate .
claude plugin test .
npx -p typescript@5.9.3 tsc -p .   # needs .claude-plugin/types, which Claude Code writes on load

cd ../menubar
swift test
shellcheck build.sh && shfmt -d -i 2 build.sh
./build.sh
```

## Files

```
mod/
  .claude-plugin/plugin.json   mod manifest
  hooks/hooks.json             loads register.tsx
  hooks/register.tsx           the /sessions pane, and the hooks that record waits
  hooks/register.test.tsx      tests
  types/index.d.ts             the pane's state contract
  scripts/focus.applescript    finds a session's terminal app and focuses its tab (the app uses it too)
menubar/
  Package.swift                Swift package: the app and its tests
  Sources/SessionFinder/
    main.swift                 starts the app
    App.swift                  menu, icon count, sounds, hotkey, actions
    Model.swift                sessions, rows and the needs-you rule
    Git.swift                  repo and branch, worktrees included
    Store.swift                shared files and last prompts
    Ghostty.swift              tab list, front tab, focus results, osascript
  Tests/SessionFinderTests/    tests (swift test)
  terminals.applescript        lists Ghostty tabs, focuses one, reports the front tab, forks
  build.sh                     builds SessionFinder.app
```

## License

MIT. See [LICENSE](LICENSE).
