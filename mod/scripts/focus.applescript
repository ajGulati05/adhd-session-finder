-- Focus the terminal tab of one Claude Code session.
-- argv: pid, session name, working directory, and optionally the Ghostty terminal id
-- that focused this session last time.
--
-- Prints one line that says how it focused:
--   ghostty <id>        the exact Ghostty terminal (cached id or terminal device)
--   ghostty-title <id>  a Ghostty terminal matched by title and folder (may be a twin)
--   terminal-app        the exact Terminal.app tab
--   app <name>          the host app only; it has no way to focus one terminal

on hostApp(pidText)
	-- Walk up the parent processes to the first one inside an .app bundle.
	set walk to "p=" & quoted form of pidText & "; while [ \"${p:-1}\" -gt 1 ]; do " & ¬
		"c=$(ps -o comm= -p \"$p\"); case \"$c\" in *.app/*) " & ¬
		"printf '%s' \"$c\" | sed -E 's|\\.app/.*|.app|'; exit;; esac; " & ¬
		"p=$(ps -o ppid= -p \"$p\" | tr -d ' '); done"
	return do shell script walk
end hostApp

on ttyOf(pidText)
	set ttyName to do shell script "ps -o tty= -p " & quoted form of pidText & " | tr -d ' '"
	if ttyName is "" or ttyName starts with "?" then return ""
	return ttyName
end ttyOf

on writeTitle(ttyName, title)
	do shell script "printf '\\033]2;%s\\007' " & quoted form of title & " > /dev/" & ttyName
end writeTitle

on focusGhosttyId(wantedId)
	if wantedId is "" then return false
	tell application "Ghostty"
		set hits to every terminal whose id is wantedId
		if hits is {} then return false
		focus (item 1 of hits)
		activate
	end tell
	return true
end focusGhosttyId

-- Marks the session's own terminal device with a unique title, so the right tab is found
-- even when sessions share a name and folder. Returns the terminal id, or "".
on focusGhosttyByTty(pidText)
	set ttyName to my ttyOf(pidText)
	if ttyName is "" then return ""
	set marker to "session-finder-" & pidText & "-" & (random number from 100000 to 999999)
	tell application "Ghostty" to set {termIds, termTitles} to {id, name} of every terminal
	my writeTitle(ttyName, marker)
	set found to missing value
	repeat 20 times
		delay 0.05
		tell application "Ghostty" to set hits to every terminal whose name is marker
		if (count of hits) > 0 then
			set found to item 1 of hits
			exit repeat
		end if
	end repeat
	if found is missing value then return ""
	tell application "Ghostty" to set foundId to id of found
	set oldTitle to ""
	repeat with i from 1 to count of termIds
		if item i of termIds is foundId then set oldTitle to item i of termTitles
	end repeat
	tell application "Ghostty"
		focus found
		activate
	end tell
	my writeTitle(ttyName, oldTitle)
	return foundId
end focusGhosttyByTty

on focusGhosttyByTitle(wantedName, wantedDir)
	set suffix to " " & wantedName
	tell application "Ghostty"
		set found to missing value
		repeat with t in (every terminal)
			set title to name of t
			if title is wantedName or title ends with suffix then
				if found is missing value then set found to t
				if working directory of t is wantedDir then
					set found to t
					exit repeat
				end if
			end if
		end repeat
		if found is missing value then error "No Ghostty tab has the title " & wantedName
		focus found
		activate
		return id of found
	end tell
end focusGhosttyByTitle

on focusGhostty(pidText, wantedName, wantedDir, cachedId)
	if my focusGhosttyId(cachedId) then return "ghostty " & cachedId
	try
		set foundId to my focusGhosttyByTty(pidText)
		if foundId is not "" then return "ghostty " & foundId
	on error message
		-- The title match below still works without terminal device access; say why it ran.
		log "Terminal device match failed: " & message
	end try
	return "ghostty-title " & my focusGhosttyByTitle(wantedName, wantedDir)
end focusGhostty

on focusTerminalApp(pidText)
	set ttyName to my ttyOf(pidText)
	if ttyName is "" then error "Session " & pidText & " has no terminal device."
	tell application "Terminal"
		repeat with w in windows
			repeat with t in tabs of w
				if tty of t is ("/dev/" & ttyName) then
					set selected of t to true
					set index of w to 1
					activate
					return "terminal-app"
				end if
			end repeat
		end repeat
	end tell
	error "No Terminal.app tab uses /dev/" & ttyName
end focusTerminalApp

on run argv
	set pidText to item 1 of argv
	set wantedName to item 2 of argv
	set wantedDir to item 3 of argv
	set cachedId to ""
	if (count of argv) > 3 then set cachedId to item 4 of argv
	set appPath to my hostApp(pidText)
	if appPath is "" then error "Could not find the app that runs session " & pidText & ¬
		". It may run in tmux, over SSH, or it has exited."
	if appPath ends with "/Ghostty.app" then
		return my focusGhostty(pidText, wantedName, wantedDir, cachedId)
	end if
	if appPath ends with "/Terminal.app" then return my focusTerminalApp(pidText)
	tell application appPath to activate
	set appName to do shell script "basename " & quoted form of appPath & " .app"
	return "app " & appName
end run
