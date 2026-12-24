# VPN Auto Login (macOS)

Logs in to FortiClient and Check Point VPN for you, from a shield icon in the menu
bar. (Until 1.0.6 it was called Forti Auto Login.)

**Check Point Endpoint Security:** fills the password you saved into the login dialog
and presses Connect; you approve on your phone as usual. See
[Check Point](#check-point).

**FortiClient:** fills the FortiClient "Token Code" dialog with the code from the `AuthCode: NNNNNN`
mail in Gmail, clicks OK, and closes the FortiClient window once the VPN is up.
Connect from the menu bar app (its menu lists FortiClient's connections) and the
token dialog is kept off-screen while it is filled in; connecting from FortiClient
itself works as before, with the dialog visible. A password that FortiClient does
not save is still typed by you.

## Demo

![VPN Auto Login demo](docs/demo.gif)

The token dialog appears, fills itself, and the FortiClient window closes once the
VPN is up. Full-quality recording:
[demo.mov](https://github.com/nachum-shmilovitz-66/vpn-auto-login/releases/download/v1.0.0/demo.mov)

## How it works

0. Connect from the menu bar app (optional): the menu lists the connections in
   FortiClient's `/Library/Application Support/Fortinet/FortiClient/conf/vpn.plist`
   and shows the state of FortiClient's VPN service (`scutil --nc list`).
   FortiClient has no command line for SSL VPN, so Connect and Disconnect click
   the same items in FortiClient's own menu bar menu (`lib/fortitray.applescript`),
   which opens for a moment. The app then watches FortiClient's windows every
   0.1 s and moves the token dialog to a display corner as it appears (macOS keeps
   about a pixel of it on screen). If the watcher cannot fill it in (no mail, code
   rejected, watcher stopped, 150 s), the dialog is put back for you to type the code.
1. The menu bar app looks every 2 seconds, without starting a program, for a window of
   any `Forti*` process that contains the text "Token Code" and a text field, and tells
   the script when there is one. Run from Terminal, the script looks by itself with
   `lib/token-dialog.applescript`.
2. `lib/gmail-code.applescript` walks every Gmail tab in every Chrome window (each
   Chrome profile has its own cookies) and, from inside the tab, fetches Gmail's
   unread-inbox Atom feed for account indexes `/u/0` to `/u/5`. It keeps the feed whose
   title says `Inbox for <GMAIL_ACCOUNT>`, so extra Google logins, profiles, and
   tabs do not matter. Tabs whose page title names that account are tried first, so it normally
   takes a few seconds regardless of window order or whether the tab shows Chat. Discarded (Memory Saver) tabs are reloaded once. If no tab is signed
   in as that account, `lib/open-gmail.sh` opens Gmail in the Chrome profile whose
   sign-in matches `GMAIL_ACCOUNT` (found in Chrome's `Local State`) and the scan
   runs again. No window needs
   focus. It returns the newest `AuthCode` mail issued after the dialog appeared.
3. The code is typed into the dialog and OK is clicked; the app you were working in
   gets the focus back.
4. `vpn-auto-login.sh` waits until macOS reports FortiClient's own VPN service as
   connected (any FortiClient connection; another VPN that connects
   meanwhile does not count), then
   `lib/close-main-window.applescript` closes the FortiClient window. The app keeps
   running in the menu bar. Set `VPN_IP_PREFIX` (e.g. `10.0.`) to require a specific
   subnet instead.

Nothing leaves the machine; no Google API keys. The only password stored is the Check
Point one, in your macOS Keychain and only if you save it. The only
request out is the menu bar app's update check, which asks GitHub for the latest
release and sends no data about you (it can be turned off in Settings).

## Check Point

When Check Point's login dialog opens and no password is saved, the app offers to save
it: **Save & Connect**, **Not Now** or **Don't Ask Again** (Not Now twice counts as Don't
Ask Again). **Password…** in Settings saves, changes or removes it at any time. The menu connects
and disconnects Check Point. All of this shows only when Check Point is installed.

- With a password saved, the app fills it in and presses Connect. The approval on your
  phone stays yours. The user name must already be in the dialog (Check Point remembers it).
- **One try per dialog.** If the login does not go through (the dialog comes back within
  5 minutes, or is still waiting after 90 seconds), automatic login is paused, so a changed
  password cannot lock your account. The app then asks, now and
  each time the dialog opens: enter the password again, or try the saved one again.
  Picking Connect in the menu tries it again too, except after Check Point refused the
  password. **Show password** in the save window helps against typos.
- A login you cancel does not count as one that failed (up to twice in a row). Check
  Point's own log tells the two apart.
- **Reconnect when the VPN drops** in Settings: when the connection goes down and you did
  not disconnect it, the app connects again after 10 seconds. One try per drop, because
  you approve every login on your phone; not at the office, not while the screen is locked.
- **Not at the office:** on a Mac that belongs to a company domain, the app notices by itself that
  it is at the office, because the network's DNS servers know the company's login servers
  there. Check Point is then left alone. If a network does not answer, the app asks once
  and remembers the answer for that network. **This network is the office** in Settings
  shows the result and changes it; on other Macs, tick it once at the office. Connect in
  the menu logs in anywhere.
- **Log in automatically** in Settings turns all of this off; Connect in the menu still
  fills in the password.
- If you start typing a password yourself, that dialog is left alone. Nothing is filled
  in while the screen is locked.
- The password is an item in your login Keychain ("VPN Auto Login - Check Point") that only
  this app can read without macOS asking you. It is never written to a file or the log,
  and it goes only to a process with Check Point's own code signature.
- Check that your company allows a saved VPN password before you use this.

## Two VPNs side by side

FortiClient and Check Point are handled independently. A question about one is an ordinary
window: the menu and the other VPN go on meanwhile. The checkboxes in the General tab of Settings choose
which of the two the app looks after; one that is off is left alone and not in the menu. While FortiClient is connecting, the
menu has **Cancel Connecting**; a login you cancel is not tried again by itself.

## Setup

One setting is required: the email address that receives the AuthCode mail. Enter
it in the menu bar app under Settings… (opens automatically on first run), or for
the plain script edit the CONFIG block at the top of `vpn-auto-login.sh`:

```bash
GMAIL_ACCOUNT=""            # e.g. first.last@example.com
VPN_IP_PREFIX=""            # leave empty; any FortiClient connection
```

Chrome must be signed in to that Google account in some profile. A wrong or
misspelled address fails every dialog with `ERR:no login for ...`. A Gmail tab is
opened at most once per dialog, and never when a signed-in tab exists.

## Usage

```bash
./vpn-auto-login.sh --watch     # keep running, handles every token dialog
./vpn-auto-login.sh             # one shot: handle the next dialog, then exit
./vpn-auto-login.sh --test-gmail   # prints newest AuthCode from the last 24h
./vpn-auto-login.sh --dump      # prints FortiClient's accessibility tree (debug)
./vpn-auto-login.sh --report    # problem report zip for support (see below)
```

Log: `~/Library/Logs/vpn-auto-login.log`. `FC_DEBUG=1 ./vpn-auto-login.sh --test-gmail`
traces every Chrome tab tried. Timing tunables via env:
`MAIL_TIMEOUT` (120 s), `CONNECT_TIMEOUT` (90 s), `CLOSE_DELAY` (3 s), `DIALOG_POLL` (1.5 s, only from Terminal).

## First run (permissions)

Run `./vpn-auto-login.sh --test-gmail` once from Terminal. macOS will ask:

- Terminal -> control "System Events" (Automation) — Allow
- Terminal -> control "Google Chrome" (Automation) — Allow
- Terminal in System Settings > Privacy & Security > Accessibility — must be on

Chrome must have View > Developer > "Allow JavaScript from Apple Events" enabled in
the profile signed in as `GMAIL_ACCOUNT`. Tabs of other
profiles where it is off are skipped, and minimized windows are fine. No Gmail tab needs to be open; the script opens one in
the right profile if needed.

## Menu bar app (optional)

```bash
./make-app.sh
```

Compiles `app/VPNAutoLogin.swift` (needs Xcode command line tools) into
`app/build/Release.noindex/VPN Auto Login.app`: a shield icon in the menu bar that runs the
watcher as a child process. The script and `lib/` are copied inside the bundle, so
the app is self-contained; rerun `make-app.sh` after editing the scripts. The build
stays inside the project (the `.noindex` folder keeps it out of Spotlight), so the
only copy on the Mac is the one `make-pkg.sh`'s installer puts in /Applications; to
test a build without installing it, quit the installed app and open the build. Filled shield = handling a dialog right now. Its menu
shows a short status (hover it for the last log line), FortiClient's connections
(`Connect to <name>` for each, or `Disconnect <name>` while connected), the same for
Check Point, and offers Settings…, Restart Code Filling (starts again the part that fills in the FortiClient code), Report a Problem…, Check for Updates…, About (version and GitHub link), Quit.

**Reconnect when the VPN drops** in Settings (off by default, saved as `AUTO_RECONNECT="1"` in the config file)
connects the last connection again when it drops, including after the Mac slept,
through the same hidden-dialog flow. It does not reconnect after a disconnect from
this menu or from FortiClient (FortiClient logs "VPN stopped by user" in
`~/Library/Application Support/Fortinet/FortiClient/Logs/fortitray.log`), and only
runs while the user is logged in with the screen unlocked and the network is up;
a drop while locked is reconnected after unlocking. Connections whose password
FortiClient does not save are skipped. It waits 10 s, then tries up to 3 times (30 s
and 2 min apart) and then gives up with a notification. Its log lines start with
`auto-reconnect:`.

Updates: once a day (first a minute after launch) the app asks GitHub for the
latest release of this repository. When it is newer, a notification appears once
(clicking it opens the update offer; macOS asks once whether the app may send
notifications) and the menu item turns into **Install Update X.Y.Z…**, which shows
the release notes with Install, Later, Skip This Version and View on GitHub (opens
the release's page in this repository). Install downloads the release's
.pkg, checks it against GitHub's SHA-256 and that it is signed by a Developer ID
Installer certificate of the same team as the running app, and opens it in
Installer; the package quits the app and starts the new version. A copy that is not
Developer ID signed opens the releases page instead. Turn the daily check off in
Settings; Check for Updates… still works. Log lines start with `update:`. To try it
without installing: `defaults write com.nshmilovitz.fortiautologin FALUpdateTestAs 1.0.0`
makes the app act as 1.0.0 and stop before opening Installer (`defaults delete` the
key afterwards).

Settings… has three tabs. **General**: which VPN apps to look after, open at login, the
daily update check and Open Log. **FortiClient**: email address (validated), VPN prefix and
reconnecting. **Check Point** (only when it is installed): automatic login, the password,
reconnecting and the office. Changes take effect at once, a text when you leave its field;
one that is not valid is not saved. The app writes `~/.vpn-auto-login.conf`, which the script
reads (never sources) after its CONFIG block, and restarts the script when the address or
prefix changed, after a login that is under way. Non-technical colleagues never touch the script. The Finder
icon is FortiClient's own. Grant the same permissions on first launch. The first
launch also registers the app to open at login (`SMAppService`, macOS 13 and later),
once; Open at login in Settings switches it off and on again, and the app never
re-registers itself after it was turned off. On macOS 12, add the app to System
Settings > General > Login Items by hand. Start by hand:

```bash
open -a "VPN Auto Login"
```

Quit from the menu bar icon; that also stops the watcher. Do not run the Terminal
watcher at the same time.

## Reporting a problem

When a login is not filled in, the user picks **Report a Problem…** in the menu bar
icon, optionally types what happened, and clicks Create Report. After up to a minute
the zip (`vpn-auto-login-report-<date>-<time>.zip`) is in the **Downloads** folder,
ready to attach to a mail or chat. macOS asks once to let the app use Downloads; if
that is refused, the zip goes to `~/Library/Logs/VPN Auto Login Reports/` instead
and the app says so. Start with `summary.txt` in it: the key facts and a **Likely causes** list
(missing permissions, no email set, Chrome profile or JavaScript switch, Gmail
errors, extra app copies, the outcome of the last attempt).

It runs `lib/collect-report.sh` as a child of the app, so the permission checks see
the app's own grants. When the app itself does not start, run it from Terminal
(the checks then use Terminal's permissions):

```bash
"/Applications/VPN Auto Login.app/Contents/Resources/vpn-auto-login.sh" --report
```

No codes, passwords, cookies or mail content are collected; email addresses are
masked to first and last letter plus the domain, and VPN user names, the host name,
full IP addresses and Gmail tab titles are left out. The file layout and summary keys
are in [docs/problem-reports.md](docs/problem-reports.md), which a Windows port must
follow.

## Installer for colleagues

```bash
./make-pkg.sh              # dist/VPN Auto Login <version>.pkg (version from VERSION)
./make-pkg.sh --notarize   # also notarize + staple (see script header for setup)
```

Colleagues get that one .pkg file; there is no DMG. Double-clicking it opens the
standard macOS setup wizard (Introduction, Read Me, Install, Summary; pages and
scripts in `installer/macos/`). It quits a running copy, installs
the app into /Applications and starts it for the logged-in user, so the Settings
window and the permission prompts appear right away. Colleagues then enter their
email, grant Accessibility plus the two Automation prompts, enable Chrome's "Allow
JavaScript from Apple Events" in their Gmail profile, and add the app to Login
Items. The installer is signed with the Developer ID Installer certificate and the
app with Developer ID Application, so permission grants survive updates. It runs on
Apple Silicon only, because the app is built for arm64. From 1.0.5 on the installer
is notarized and stapled (`./make-pkg.sh --notarize`, keychain profile in
`NOTARY_PROFILE`, default `rdpilot-notary`), so macOS opens it without the "could not
be verified" block. The app is signed with the hardened runtime and the Apple Events
entitlement (`app/VPNAutoLogin.entitlements`).

## Tests

```bash
./tests/run-tests.sh
./tests/snapshots.sh /tmp/shots   # draws the windows to PNG files and prints the menu
```

Offline unit tests of the scripts (config parsing, email check, time limits, Gmail
feed parsing, JavaScript escaping, report masks, every script compiles). They do not
drive Chrome, FortiClient or the app. Run them before every release.

## Releases

Download the latest installer (.pkg) from
https://github.com/nachum-shmilovitz-66/vpn-auto-login/releases.

| Version | Date       | Notes |
|---------|------------|-------|
| 1.0.0   | 2026-09-03 | First release: menu bar app, Settings window with validated email, token dialog auto-fill from Gmail, window auto-close, styled DMG. |
| 1.0.1   | 2026-09-27 | Setup wizard installer that starts the app when done; Report a Problem (diagnostics zip with likely causes); shorter menu (short status, About, Quit, © in About); clearer watcher log on failures. |
| 1.0.2   | 2026-09-27 | Fix: a Gmail tab that does not answer no longer blocks reading the code (10 s limit per tab, so the dialog is filled before it closes); problem reports saved to Downloads; no false "extra app copy" in reports. Installer (.pkg) instead of a DMG. |
| 1.0.3   | 2026-09-28 | Connect FortiClient's connections from the menu, with the token dialog kept off-screen while it is filled in (FortiClient's own menu works as before); Auto-Reconnect switch (not after a disconnect by the user, only while logged in with the screen unlocked); Check for Updates, also daily, verifies the download's SHA-256 and Developer ID signature before opening Installer; the app you were in gets the focus back after the fill; fix: token dialogs with an unreadable element were missed; problem reports add the VPN connections and state, FortiClient's log, a stuck-session finding and the update status. |
| 1.0.4   | 2026-10-21 | Opens at login by itself (macOS 13+), so it works again after a restart; Open at Login switch in the menu, and the app never re-adds itself after it was turned off; problem reports check Open at Login instead of System Events' login items. |
| 1.0.5   | 2026-12-20 | Notarized installer. Gmail reading: tabs held by id (a tab closed during the scan no longer fails it), the real cause first ("no Gmail tab signed in as …"), Gmail reopened every 30 s while no tab for the account exists, the working tab and account remembered, each repeated error logged once. Reliability: every script call has a time limit; a crashed watcher restarts by itself; Restart and Quit stop the whole watcher, including a fill in progress; a dialog left off-screen comes back on quit and after a crash; the status reads only the end of the log, which rotates at 1 MB. Security: scripts get a fixed minimal environment; hardened runtime; the code goes only to a Fortinet process and is typed only while FortiClient is in front; updates are checked again right before they open; problem reports leave out VPN user names, host name, full IP addresses and Gmail tab titles; no code digits in the log. Unit tests in `tests/`. |
| 1.0.6   | 2026-12-24 | The update offer has a View on GitHub button that opens the release's page. Notifications from the app are its own: clicking "Version X is available" opens the update offer instead of Script Editor (macOS asks once whether the app may send notifications). Only one update offer opens at a time. Unit tests for the release page link. |
| 1.1.0   | 2026-12-24 | New name: VPN Auto Login (was Forti Auto Login); settings, permissions and log move over, and the old app is replaced. Check Point: the password saved in the Keychain is filled into the login dialog and Connect is pressed, with an offer to save it when the dialog opens (with Show password); one try per dialog, then it pauses and asks, so a wrong password cannot lock the account. Automatic Check Point login can be turned off per network, for the office. The menu and Settings have a section for each VPN app. Cmd+V works in the app's text fields. |
| 1.1.1   | 2026-12-24 | The app detects the office by itself (it asks the network's DNS servers for the company's login servers) and asks the user only when the network does not tell, once per network. Connect and Disconnect for Check Point in the menu, with its state; the menu keeps the actions, and all options are in Settings. Fix: a Check Point login that went through is recognized, so the next one no longer looks like a failed try. |
| 1.1.5   | 2026-12-24 | The two VPNs no longer hold each other up: a question about one leaves the menu and the other VPN working, and a Check Point connection is not mistaken for FortiClient's. FortiClient: the last connection is first in the menu, Cancel Connecting, the menu follows FortiClient at once when a login is cancelled or fails, and the token dialog of the next try is filled in. Check Point: reconnects when the VPN drops (one try, not after you disconnect, not at the office), a cancelled login no longer counts as a failed one, and Connect replaces Resume Automatic Login. Settings chooses which VPN apps to look after. Settings has tabs and no Save button, with Open Log in General. Restart Watcher is now called Restart Code Filling. **Update from any older version:** they started a small program about every 2 seconds, which left connections open in macOS's WindowServer, and after days or weeks of running that could log you out of the Mac. The app now looks for the token dialog itself. |

To cut a new release: bump the patch number in `VERSION`, then

```bash
./make-pkg.sh && gh release create v$(cat VERSION) "dist/VPN Auto Login $(cat VERSION).pkg" --title "VPN Auto Login $(cat VERSION)" --notes "..."
```

Add a row to the table above. The app's update check relies on this: the tag is
`vX.Y.Z`, the release is not a draft or pre-release, and it has exactly one `.pkg`
asset signed with the same Developer ID team as the app.

## Status / caveats

- The dialog detection and the fill/OK step were verified against a mock secure-text
  dialog with the same wording. The real FortiClient dialog has not been exercised
  from this repo yet; if it is not picked up, run `--dump` while the dialog is open
  and compare the tree with the finder in `lib/token-dialog.applescript`.
- Gmail's Trusted Types policy blocks `DOMParser` inside the page, so the feed is
  parsed with regex (`lib/gmail-parse.js`).
- `--test-gmail` prints `none` when no **unread** AuthCode mail exists in the last 24 h;
  it prints `ERR:no login for ...` if no Chrome profile is signed in to that mailbox.
- Any FortiClient connection works as long as its mail subject is `AuthCode: NNNNNN`
  (sender is not checked). A different subject format needs the regex in
  `lib/gmail-parse.js` adjusted.
- A code is used once: the issued time of the last used mail is kept in
  `~/.vpn-auto-login.last`, so a second dialog never gets the previous code.
- The Gmail feed only lists **unread** inbox mail. Do not open the AuthCode mails
  before the script reads them (you no longer need to).
- If FortiClient refuses every connect with "Previous VPN session is not ended"
  (seen after the Mac locked while a token dialog was open), restart its menu bar
  icon: `launchctl kickstart -k gui/$(id -u)/com.fortinet.forticlient.fortitray`.
  The problem report flags this.
## Security notes

- This makes the email second factor as strong as the unlocked Mac plus its
  signed-in Chrome session. Anyone at the unlocked machine could connect the VPN.
- Chrome's "Allow JavaScript from Apple Events" lets every app the user has approved
  for Chrome automation run JavaScript in Chrome pages. Enable it only in the Gmail
  profile.
- Nothing leaves the machine except the update check (an anonymous request for this
  repository's latest release). No passwords are stored. The config file holds only
  the email address, VPN prefix and two switches and is parsed, never executed; log,
  state, and config files are created mode 600, and one-time codes are masked in the log.
- An update is opened only after its SHA-256 matches GitHub's and its signature is a
  Developer ID Installer certificate of the running app's own team, so a changed or
  foreign package is refused. It is downloaded into a folder only the user can open
  (0700) and checked again right before it is opened. Installer still asks for an
  admin password if needed.
- The scripts run with the app's Accessibility and Automation grants, so they get a
  fixed minimal environment, never the app's own: a `BASH_ENV`, exported bash
  function or `PATH` set by another program (e.g. `launchctl setenv`) is not passed on.
  The app has the hardened runtime, so no library can be injected into it.
- The code is typed only into a window of a process with a Fortinet bundle id
  (`com.fortinet.*`), and keystrokes are sent only while FortiClient is in front.
- Any unread inbox mail whose subject is `AuthCode: nnnnnn` is accepted, sender not
  checked; a spoofed mail can make a login fail, not succeed.
- Release only notarized installers (`./make-pkg.sh --notarize`), so users are not
  trained to click "Open Anyway".
