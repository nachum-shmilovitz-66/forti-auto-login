# Problem report format

"Report a Problem…" in the menu bar app writes one zip that should be enough to find
out why an auto-login failed, without access to the user's computer. On macOS it is
built by `lib/collect-report.sh`. This file is the contract: a Windows port must
produce the same file names and summary keys, so one reader (a person, or Claude)
handles reports from both platforms. Change the format only together with
`report_format`.

## Zip

`vpn-auto-login-report-YYYYMMDD-HHMMSS.zip`, containing one folder of the same name.

| File | Contents | macOS source |
| --- | --- | --- |
| `summary.txt` | key facts, **Likely causes**, last attempt, user description | computed |
| `log.txt` | last 3000 lines of the watcher log | `~/Library/Logs/vpn-auto-login.log` |
| `settings.txt` | config file (masked), last used code's issued time, env overrides | `~/.vpn-auto-login.conf`, `~/.vpn-auto-login.last` |
| `permissions.txt` | Accessibility state, live token-dialog probe | `AXIsProcessTrusted`, `token-dialog.applescript find` |
| `browser.txt` | Chrome profiles (which one is the configured account, JavaScript-from-Apple-Events switch), Gmail tabs (count, and whether each title names the account; titles are not copied, because an open mail puts its subject there), live Gmail probe | Chrome `Local State` and `Preferences`, `gmail-code.applescript` |
| `vpn-client.txt` | FortiClient's VPN service state, the last 300 lines of its menu bar log (`fortitray.log`), its processes and the UI tree of each Forti* process (text fields masked; VPN user names masked, IPv4 addresses cut to their first two parts, host name removed) | `scutil --nc list`, `tail`, `ps`, `dump-ui.applescript` |
| `network.txt` | VPN interface addresses, interfaces, default route (IPv4 addresses cut to their first two parts, host name removed) | `ifconfig`, `route`, `scutil --nwi` |
| `app.txt` | bundle path, signature, Gatekeeper, every copy of the app, processes, login items, crash reports | `codesign`, `spctl`, `mdfind` |
| `system.txt` | OS version, hardware, uptime, time zone, locale (no host name) | `sw_vers`, `sysctl` |
| `description.txt` | what the user typed (only when they typed something) | report dialog |
| `crashes/` | up to 3 newest crash reports of the app (only when present) | `~/Library/Logs/DiagnosticReports` |

## summary.txt

A title line, then one `key: value` per line in this order, then three sections:
`Likely causes` (one `- ` line per detected problem, most specific first), `Last
attempt (from the log)` (log lines from the last token dialog on), `User description`.

| Key | Values |
| --- | --- |
| `report_format` | `1` |
| `created` | ISO-8601 local time with offset |
| `platform` | `macos` / `windows` |
| `os_version`, `arch`, `app_version`, `user` | free text |
| `checkpoint_version` | only when Check Point is installed, like the seven below |
| `forticlient_not_used`, `checkpoint_not_used` | `1` / `0`: that VPN app is turned off in Settings |
| `checkpoint_paused`, `checkpoint_dont_offer` | `1` / `0`: automatic login is paused; the user does not want to be asked (log lines start with `checkpoint:`) |
| `checkpoint_auto_off` | `1` / `0`: Log in automatically is turned off in Settings |
| `checkpoint_reconnect_off` | `1` / `0`: Reconnect when the VPN drops is turned off for Check Point |
| `checkpoint_wanted` | `1` / `0`: the user last connected (`1`) or disconnected Check Point |
| `checkpoint_off_networks` | how many networks are the user marked as the office |
| `run_from` | `app` (probes use the app's permissions) / `terminal` |
| `watcher_processes` | count; anything but 1 is a problem |
| `watcher_running` | `yes` / `no` (app only) |
| `login_item` | `yes` / `no` / `unknown`: starts at login |
| `app_quarantined`, `app_path`, `app_signature`, `app_copies` | signature: signer name, `ad-hoc`, `unsigned` |
| `email_configured` | `valid` / `invalid` / `missing`, plus the masked address |
| `vpn_ip_prefix` | the prefix, or `(any new utun address)`: any FortiClient connection |
| `auto_reconnect` | `on` / `off`: Reconnect when the VPN drops, in Settings (log lines start with `auto-reconnect:`) |
| `update_check` | `on` / `off`: the daily check for a newer release on GitHub (Settings) |
| `latest_version` | newest release found by the app's last update check, with its time, or `unknown` (log lines start with `update:`) |
| `accessibility` | `granted` / `missing` / `unknown` |
| `ui_automation_probe` | `ok` / `denied` / `timeout` |
| `token_dialog_open_now` | `yes (<process>)` / `no` |
| `browser` | name, version, running |
| `browser_profile_for_email` | profile folder signed in as the configured account, or `none` |
| `browser_js_from_apple_events` | `on` / `off` |
| `browser_automation` | `ok` / `denied` / `timeout` / `skipped (...)` |
| `gmail_tabs` | count of open Gmail tabs |
| `gmail_probe` | `code found (issued ...)` / `none (...)` / `ERR:...` / `[timed out ...]` / `skipped` |
| `vpn_client`, `vpn_client_processes` | FortiClient version, its processes |
| `vpn_profiles` | FortiClient's connection names, comma separated (the app's Connect items) |
| `vpn_last_profile` | the connection FortiClient used last (the connected one while connected) |
| `vpn_state` | FortiClient's VPN service: `Connected` / `Connecting` / `Disconnected` / `Disconnecting`, empty if none |
| `vpn_addresses_now` | `utunN: a.b.c.d` pairs, or `none` |
| `log_lines`, `attempts_in_log` | size and last change; connected vs failed count |
| `last_attempt` | timestamp and outcome of the last token dialog |

Keys that do not apply on a platform are still written, with `not_applicable`.

## Privacy

Never collected: one-time codes (masked to `******`, including old log lines),
passwords, cookies, mail content. Email local parts are masked to first and last
letter (`n***z@example.com`, a one-letter local part becomes `*`); compare
addresses before masking (as the `MATCH` column in `browser.txt` does). Text field
values in UI dumps are masked. Also kept out: VPN user names (`Username: <masked>`),
the Mac's host name (`<host>`), full IPv4 addresses (`10.212.x.x`), Gmail tab
titles, Chrome profile display names, and all but the first letter of the macOS
user name.

## Windows mapping (for the port)

| macOS | Windows equivalent to report under the same key |
| --- | --- |
| `~/Library/Logs/vpn-auto-login.log` | `%LOCALAPPDATA%\VPNAutoLogin\vpn-auto-login.log` |
| `~/Library/Logs/VPN Auto Login Reports/` | `%LOCALAPPDATA%\VPNAutoLogin\Reports\` |
| `accessibility` (TCC grant) | `not_applicable`: UI Automation needs no grant |
| `ui_automation_probe` | find the token dialog through UI Automation |
| `login_item` | Startup folder shortcut or `HKCU\...\Run` entry |
| `app_signature`, `app_quarantined` | Authenticode signer; Mark-of-the-Web on the exe |
| `browser_js_from_apple_events` | whatever the port uses to read Gmail, or `not_applicable` |
| `vpn_addresses_now` | IPv4 of the Fortinet virtual adapter |
| `vpn_profiles`, `vpn_state` | FortiClient's connection list and state as the Windows client exposes them |
| `latest_version` (app defaults `latestVersion`) | wherever the port keeps its last update check (registry or a file next to the log) |
| `system.txt` | `systeminfo`-style OS build, uptime, time zone, locale |
| zip | `Compress-Archive` (same layout) |
