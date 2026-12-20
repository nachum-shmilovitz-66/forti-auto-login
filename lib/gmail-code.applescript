-- Usage: osascript gmail-code.applescript <sinceISO> <email> <domain> <afterISO>
-- Prints "<code>|<issued>" for the newest unread "AuthCode: NNNNNN" mail in
-- the wanted inbox issued at or after <since> and after <afterISO> (the mail
-- whose code was used last), "none" if there is none yet, or "ERR:..." on failure.
-- Wanted inbox: <email> if given, else any mailbox on <domain>.
-- Scans every Gmail tab in every Chrome window (each profile has its own
-- cookies) and every account index /u/0..5. Tabs whose page title names the
-- wanted account are tried first, and the tab that worked last time before
-- them, so the usual case takes a couple of seconds.
-- If no tab is signed in as wanted (or Chrome is not running), opens Gmail in
-- the right Chrome profile (lib/open-gmail.sh), waits for the tab and scans
-- again. Nothing needs to be focused.
-- Tabs are held by id, not by position: a tab closed during the scan is skipped
-- instead of failing the whole scan with "Invalid index".
-- FC_DEBUG=1 in the environment traces every tab tried on stderr.
-- FC_MAY_OPEN=1 allows opening a Gmail tab when no signed-in tab exists.
-- FC_TAB_STATE: file that keeps the id of the tab that worked last time.

property noTabPrefix : "ERR:no Gmail tab signed in as "

on readFile(p)
	set f to open for access (POSIX file p)
	set t to read f as «class utf8»
	close access f
	return t
end readFile

on writeFile(p, t)
	try
		set f to open for access (POSIX file p) with write permission
		set eof f to 0
		write t to f as «class utf8»
		close access f
	on error
		try
			close access (POSIX file p)
		end try
	end try
end writeFile

on dbg(msg)
	if (system attribute "FC_DEBUG") is "1" then log (do shell script "date +%H:%M:%S") & " " & msg
end dbg

on chromeRunning()
	return application "Google Chrome" is running
end chromeRunning

-- Gmail tabs as {wid, tid, hit} records: the tab that worked last time first,
-- then the ones whose title names the wanted account, then the rest.
on gmailTabs(email, domain, lastTid)
	set first_ to {}
	set preferred to {}
	set others to {}
	if not my chromeRunning() then return {}
	tell application "Google Chrome"
		set wids to {}
		try
			with timeout of 10 seconds
				set wids to id of every window
			end timeout
		end try
		repeat with wRef in wids
			set wid to contents of wRef
			set tids to {}
			try
				with timeout of 10 seconds
					set tids to id of every tab of window id wid
				end timeout
			end try
			repeat with tRef in tids
				set tid to contents of tRef
				try
					-- the tab's URL and title properties, not JavaScript: a tab that
					-- does not answer JavaScript would block here for 2 minutes
					with timeout of 10 seconds
						set u to URL of tab id tid of window id wid
						set ti to title of tab id tid of window id wid
					end timeout
					if ti is missing value then set ti to ""
					if u starts with "https://mail.google.com/" then
						if email is not "" then
							set hit to (ti contains email)
						else
							set hit to (ti contains ("@" & domain))
						end if
						set rec to {wid:wid, tid:tid, hit:hit}
						if (tid as text) is lastTid then
							set end of first_ to rec
						else if hit then
							set end of preferred to rec
						else
							set end of others to rec
						end if
					end if
				end try -- closed while we looked: skip it
			end repeat
		end repeat
	end tell
	return first_ & preferred & others
end gmailTabs

-- run start+parse JS in one tab; returns result text or "ERR:..."
-- Every call to Chrome is capped at 10 s (error -1712 when it expires): a tab
-- that does not answer JavaScript otherwise blocks for AppleScript's default
-- 2 minutes, longer than the token dialog stays open.
on fetchFromTab(wid, tid, startJS, parseJS)
	tell application "Google Chrome"
		repeat with attempt from 1 to 2
			set r to missing value
			try
				with timeout of 10 seconds
					set r to execute (tab id tid of window id wid) javascript startJS
				end timeout
			on error m number n
				if n is -1719 or n is -1728 then return "ERR:tab was closed"
				-- e.g. "Executing JavaScript through AppleScript is turned off" in this profile
				if n is not -1712 then return "ERR:" & m
			end try
			if r is missing value then
				-- no answer, or a discarded (Memory Saver) / sleeping tab: reload it once
				if attempt is 2 then return "ERR:tab did not answer JavaScript"
				try
					with timeout of 10 seconds
						reload (tab id tid of window id wid)
					end timeout
				end try
				delay 5
			else
				repeat 20 times
					delay 0.5
					try
						with timeout of 10 seconds
							set res to execute (tab id tid of window id wid) javascript parseJS
						end timeout
					on error m number n
						if n is -1712 then return "ERR:tab did not answer JavaScript"
						if n is -1719 or n is -1728 then return "ERR:tab was closed"
						return "ERR:" & m
					end try
					if res is missing value then return "ERR:parse failed"
					if res is not "pending" then return res
				end repeat
				return "ERR:timeout waiting for feed"
			end if
		end repeat
	end tell
end fetchFromTab

-- Tries the tabs in order. The error reported is the one that best explains
-- why the wanted account was not read: an error from a tab that names the
-- account beats "no login" from another tab, which beats anything else. With
-- no tab for the account at all, the result says so (and the shell may open
-- one), instead of showing an unrelated error from another profile's tab.
on tryTabs(tabList, startJS, parseJS, email, domain, statePath)
	set hitErr to ""
	set otherErr to ""
	repeat with t in tabList
		my dbg("tab " & (tid of t) & " (names account: " & (hit of t) & ")")
		set res to my fetchFromTab(wid of t, tid of t, startJS, parseJS)
		my dbg("  -> " & res)
		if res does not start with "ERR:" then
			if statePath is not "" then my writeFile(statePath, (tid of t) as text)
			return res
		end if
		if hit of t then
			if hitErr is "" then set hitErr to res
		else if otherErr does not contain "no login" then
			set otherErr to res
		end if
	end repeat
	if hitErr is not "" then return hitErr
	set who to email
	if who is "" then set who to "@" & domain
	if (count of tabList) is 0 then
		if not my chromeRunning() then return noTabPrefix & who & " (Chrome is not running)"
		return noTabPrefix & who & " (no Gmail tab open)"
	end if
	return noTabPrefix & who & " (other Gmail tabs: " & otherErr & ")"
end tryTabs

-- waits up to <secs> seconds for a Gmail tab whose title names the account
on waitForAccountTab(email, domain, secs)
	repeat (secs div 1) times
		delay 1
		set tl to my gmailTabs(email, domain, "")
		repeat with t in tl
			if hit of t then return true
		end repeat
	end repeat
	return false
end waitForAccountTab

-- JS single-quoted string literal from arbitrary text
on jsStr(t)
	set out to ""
	repeat with c in characters of t
		set c to c as text
		if c is "\\" or c is "'" then set out to out & "\\"
		if c is linefeed or c is return then
			set out to out & " "
		else
			set out to out & c
		end if
	end repeat
	return "'" & out & "'"
end jsStr

on run argv
	set sinceISO to item 1 of argv
	set email to item 2 of argv
	set domain to item 3 of argv
	set afterISO to ""
	if (count of argv) > 3 then set afterISO to item 4 of argv
	set libDir to do shell script "dirname " & quoted form of (POSIX path of (path to me))
	set startJS to "window.__fcEmail=" & jsStr(email) & ";window.__fcDomain=" & jsStr(domain) & ";window.__fcSince=" & jsStr(sinceISO) & ";window.__fcAfter=" & jsStr(afterISO) & ";" & readFile(libDir & "/gmail-start.js")
	set parseJS to readFile(libDir & "/gmail-parse.js")
	set statePath to system attribute "FC_TAB_STATE"
	set lastTid to ""
	if statePath is not "" then
		try
			set lastTid to readFile(statePath)
		end try
	end if

	set res to my tryTabs(my gmailTabs(email, domain, lastTid), startJS, parseJS, email, domain, statePath)
	if res does not start with noTabPrefix then return res

	-- no tab is signed in as wanted: open Gmail in the right Chrome profile,
	-- but only when the caller allows it
	if (system attribute "FC_MAY_OPEN") is not "1" then return res
	my dbg("opening Gmail: " & res)
	do shell script quoted form of (libDir & "/open-gmail.sh") & " " & quoted form of email & " " & quoted form of domain & " >/dev/null 2>&1"
	-- a cold Chrome start with a profile window can take a while
	my waitForAccountTab(email, domain, 20)
	delay 2 -- let the page finish loading its scripts
	return my tryTabs(my gmailTabs(email, domain, lastTid), startJS, parseJS, email, domain, statePath)
end run
