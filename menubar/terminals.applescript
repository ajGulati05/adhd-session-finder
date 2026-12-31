-- Ghostty helpers for the Session Finder app.
--   (no arguments)           print id<TAB>title<TAB>working directory for every terminal
--   focus <id>               bring that terminal's tab to the front
--   viewing                  print id<TAB>title<TAB>working directory of the terminal in front,
--                            or nothing when Ghostty is not in front
--   fork <folder> <session>  open a new tab in <folder> that runs
--                            claude --resume <session> --fork-session
on run argv
	set sep to character id 9
	set command to ""
	if (count of argv) > 0 then set command to item 1 of argv

	if command is "viewing" then
		tell application "Ghostty"
			if not frontmost or (count of windows) is 0 then return ""
			set t to focused terminal of selected tab of front window
			return (id of t) & sep & (name of t) & sep & (working directory of t)
		end tell
	end if

	if command is "focus" then
		set wanted to item 2 of argv
		tell application "Ghostty"
			set matches to every terminal whose id is wanted
			if matches is {} then error "That Ghostty tab is closed."
			focus (item 1 of matches)
			activate
		end tell
		return "focused"
	end if

	if command is "fork" then
		set folder to item 2 of argv
		set sessionId to item 3 of argv
		tell application "Ghostty"
			set config to new surface configuration
			set initial working directory of config to folder
			set initial input of config to "claude --resume " & quoted form of sessionId & ¬
				" --fork-session" & linefeed
			if (count of windows) is 0 then
				new window with configuration config
			else
				new tab in front window with configuration config
			end if
			activate
		end tell
		return "forked"
	end if

	set out to ""
	tell application "Ghostty"
		repeat with t in every terminal
			set out to out & (id of t) & sep & (name of t) & sep & (working directory of t) & linefeed
		end repeat
	end tell
	return out
end run
