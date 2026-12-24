#!/bin/bash
# FortiClient VPN token helper for macOS.
#
#   ./vpn-auto-login.sh          one shot: wait for the token dialog, fill it, close window
#   ./vpn-auto-login.sh --watch  keep running; handle every token dialog that appears
#   ./vpn-auto-login.sh --report problem report zip for support (lib/collect-report.sh)
#
# Flow: FortiClient shows "An email message containing a Token Code will be sent..."
#   -> read newest unread "AuthCode: NNNNNN" mail via the Gmail tab in Chrome
#   -> type it into the dialog, click OK
#   -> wait until the VPN interface is up, then close the FortiClient window.
set -u

# ============================ CONFIG ========================================
GMAIL_ACCOUNT=""            # the mailbox that receives the AuthCode mail,
                            # e.g. first.last@example.com. Usually set from the
                            # menu bar app's Settings window instead of here.
VPN_IP_PREFIX=""            # optional: tunnel address prefix, e.g. 10.0.
                            # empty = any new utun address after the dialog
# ============================================================================
# Per-user settings written by the menu bar app's Settings window. Parsed, not
# sourced: only the two known keys, quotes stripped, nothing executed.
CONF="$HOME/.vpn-auto-login.conf"
if [[ -f "$CONF" ]]; then
    while IFS='=' read -r k v; do
        v="${v%\"}"; v="${v#\"}"
        case "$k" in
            GMAIL_ACCOUNT) GMAIL_ACCOUNT="$v" ;;
            VPN_IP_PREFIX) VPN_IP_PREFIX="$v" ;;
        esac
    done < "$CONF"
fi
[[ "$VPN_IP_PREFIX" =~ ^[0-9.]*$ ]] || { echo "invalid VPN_IP_PREFIX '$VPN_IP_PREFIX' (digits and dots only)" >&2; VPN_IP_PREFIX=""; }
GMAIL_DOMAIN="${GMAIL_ACCOUNT#*@}"      # used to pick the Chrome profile
umask 077                               # log and state files are private

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$DIR/lib"
DIALOG_POLL="${DIALOG_POLL:-1.5}"           # seconds between dialog checks
MAIL_TIMEOUT="${MAIL_TIMEOUT:-120}"         # seconds to wait for the AuthCode mail
CONNECT_TIMEOUT="${CONNECT_TIMEOUT:-90}"    # seconds to wait for the tunnel
CLOSE_DELAY="${CLOSE_DELAY:-3}"             # seconds after connect before closing window
LOG="${LOG:-$HOME/Library/Logs/vpn-auto-login.log}"

# Runs "$@" but kills it after $1 seconds (prints "[timed out after Ns]", returns
# 124). No `timeout` binary on macOS. A hung System Events or Chrome call
# otherwise stops the watcher for good, without a log line.
with_timeout() {
    local secs=$1 pid n=0; shift
    "$@" & pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if (( n >= secs * 10 )); then
            kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
            echo "[timed out after ${secs}s]"; return 124
        fi
        sleep 0.1; n=$((n + 1))
    done
    wait "$pid"
}

log()    { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG" >&2; }
# the text goes in as an argument, never into the AppleScript source
notify() { osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "VPN Auto Login" subtitle "FortiClient"' -e 'end run' "$1" >/dev/null 2>&1; }

AX_WARNED=0
dialog_present() {
    local out
    out="$(with_timeout 20 osascript "$LIB/token-dialog.applescript" find 2>&1)"
    if [[ "$out" == "[timed out"* ]]; then log "dialog check: System Events did not answer in 20 s"; return 1; fi
    if [[ "$out" == *"assistive access"* || "$out" == *"not allowed"* || "$out" == *"(-1719)"* || "$out" == *"(-1743)"* ]]; then
        if (( AX_WARNED == 0 )); then
            log "cannot inspect windows: $out"
            log "grant Accessibility (and Automation for System Events) to the app running this script, then restart"
            notify "Needs Accessibility permission"
            AX_WARNED=1
        fi
        return 1
    fi
    [[ "$out" == found:* ]]
}
utun_addrs()     { ifconfig | awk '/^[^ \t]/{i=($1 ~ /^utun/)?$1:""} /inet /{if(i!="")print i,$2}'; }
BASELINE=""
vpn_up() {
    if [[ -n "$VPN_IP_PREFIX" ]]; then ifconfig | grep -qF "inet ${VPN_IP_PREFIX}"; return; fi
    # FortiClient's own service, so another VPN that connects meanwhile does not count
    local svc; svc="$(scutil --nc list 2>/dev/null | grep -F 'com.fortinet.forticlient')"
    if [[ -n "$svc" ]]; then grep -qF '(Connected)' <<< "$svc"; return; fi
    # connected = a utun address exists now that was not there when the dialog appeared
    comm -13 <(printf '%s\n' "$BASELINE" | sort) <(utun_addrs | sort) | grep -q .
}

STATE="$HOME/.vpn-auto-login.last"        # issued time of the last code used
export FC_TAB_STATE="$HOME/.vpn-auto-login.tab"   # id of the Chrome tab that worked last
NO_TAB="ERR:no Gmail tab signed in as"
OPEN_EVERY=30                               # seconds between attempts to open a Gmail tab
fetch_code() {   # $1 = since (ISO-8601 UTC); prints the code, or returns 1 (no mail) / 2 (dialog gone)
    local since="$1" deadline=$(( $(date +%s) + MAIL_TIMEOUT )) res="" after tries=0
    after="$(cat "$STATE" 2>/dev/null || true)"
    # open a Gmail tab only while none is signed in as the account, and at most
    # every OPEN_EVERY seconds (Chrome may still be starting from the last try)
    local may_open=1 last_open=0 prev="" now
    while (( $(date +%s) < deadline )); do
        now=$(date +%s)
        res="$(FC_MAY_OPEN=$may_open with_timeout 100 osascript "$LIB/gmail-code.applescript" "$since" "$GMAIL_ACCOUNT" "$GMAIL_DOMAIN" "$after" 2>&1)"
        (( may_open )) && [[ "$res" == "$NO_TAB"* ]] && last_open=$now
        tries=$((tries + 1))
        case "$res" in
            [0-9]*\|*) printf '%s' "${res#*|}" > "$STATE"; echo "${res%%|*}"; return 0 ;;
            none)      ;;
            *)         [[ "$res" == "$prev" ]] || log "gmail: $res" ;;   # log each new error once
        esac
        prev="$res"
        may_open=0
        [[ "$res" == "$NO_TAB"* ]] && (( $(date +%s) - last_open >= OPEN_EVERY )) && may_open=1
        # "none" = Gmail was read, but no unread AuthCode mail newer than since/after
        dialog_present || { log "dialog gone while waiting for mail (Gmail tries: $tries, last result: $res, last used code issued: ${after:-none})"; return 2; }
        sleep 3
    done
    log "Gmail tries: $tries, last result: $res, last used code issued: ${after:-none}"
    return 1
}

valid_email() { [[ "$1" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; }

# after OK: 0 = connected, 1 = the dialog is still open, 2 = it closed and a new one
# opened (the next login), 3 = no tunnel in time
await_tunnel() {
    local deadline=$(( $(date +%s) + CONNECT_TIMEOUT )) closed=0
    while (( $(date +%s) < deadline )); do
        vpn_up && return 0
        if dialog_present; then (( closed )) && return 2; return 1; fi
        closed=1
        sleep 1
    done
    return 3
}

handle_dialog() {   # returns 2 when a new dialog is waiting
    if ! valid_email "$GMAIL_ACCOUNT"; then
        log "no valid email configured (GMAIL_ACCOUNT='$GMAIL_ACCOUNT'); set it in Settings"
        notify "Set your email address in Settings"
        return 1
    fi
    # mail is sent when the dialog appears; accept anything from 60 s before that
    local since code rc
    since="$(date -u -v-60S '+%Y-%m-%dT%H:%M:%SZ')"
    BASELINE="$(utun_addrs)"
    log "token dialog detected, waiting for AuthCode mail (since $since)"
    notify "Token dialog detected, reading Gmail..."
    code="$(fetch_code "$since")"; rc=$?
    if (( rc == 2 )); then log "gave up: dialog closed before the code was found"; return 1; fi
    if (( rc != 0 )); then
        log "no AuthCode mail within ${MAIL_TIMEOUT}s"; notify "No AuthCode mail found"; return 1
    fi
    log "got code (issued $(cat "$STATE")), filling dialog"
    if ! with_timeout 30 osascript "$LIB/token-dialog.applescript" fill "$code" >/dev/null 2>>"$LOG"; then
        log "failed to fill dialog"; notify "Failed to fill token dialog"; return 1
    fi
    await_tunnel
    case $? in
        1) log "dialog still open (code rejected?)"; notify "Token rejected"; return 1 ;;
        2) log "that login ended and a new token dialog opened"; return 2 ;;
    esac
    if ! vpn_up; then
        log "tunnel not up after ${CONNECT_TIMEOUT}s (VPN_IP_PREFIX='$VPN_IP_PREFIX'; utun before: $(tr '\n' ' ' <<< "$BASELINE"); now: $(utun_addrs | tr '\n' ' '))"
        notify "VPN did not connect"; return 1
    fi
    sleep "$CLOSE_DELAY"
    log "VPN up, closing window: $(with_timeout 15 osascript "$LIB/close-main-window.applescript" 2>&1)"
    #notify "VPN connected"
}

wait_for_dialog() {
    while ! dialog_present; do sleep "$DIALOG_POLL"; done
}

# Started by the menu bar app, the script does not look for the dialog itself: the app
# writes "dialog <number>" to it every 2 s while one is open, a new number for each new
# dialog. Until then this waits without starting a single program.
HANDLED=0
next_dialog() {   # returns 1 when the app is gone
    local word id
    while read -r word id <&3; do
        [[ "$word" == dialog && "$id" =~ ^[0-9]{1,9}$ ]] && (( 10#$id > HANDLED )) || continue
        dialog_present || continue   # closed meanwhile
        HANDLED=$((10#$id))
        return 0
    done
    return 1
}

mkdir -p "$(dirname "$LOG")"
# keep the log small: the menu bar app and the problem report read it
if [[ -f "$LOG" ]] && (( $(stat -f %z "$LOG") > 1048576 )); then mv -f "$LOG" "$LOG.1"; fi
case "${1:-}" in
    --watch)
        log "watching for FortiClient token dialog (app ${FAL_APP_VERSION:-none}, macOS $(sw_vers -productVersion))"
        if [[ "${FAL_DIALOGS:-}" == stdin ]]; then
            exec 3<&0 </dev/null
            while next_dialog; do handle_dialog; done
            exit 0
        fi
        while :; do
            wait_for_dialog
            handle_dialog; rc=$?
            (( rc == 2 )) && continue
            (( rc == 0 )) || sleep 1
            # do not re-handle the same dialog in a tight loop
            while dialog_present; do sleep 2; done
        done ;;
    --dump)   osascript "$LIB/dump-ui.applescript" "${2:-FortiClient}" ;;
    --report) exec "$LIB/collect-report.sh" ${2:+"$2"} ;;
    --test-gmail)
        valid_email "$GMAIL_ACCOUNT" || { echo "no valid email configured (GMAIL_ACCOUNT='$GMAIL_ACCOUNT')"; exit 1; }
        osascript "$LIB/gmail-code.applescript" "$(date -u -v-1d '+%Y-%m-%dT%H:%M:%SZ')" "$GMAIL_ACCOUNT" "$GMAIL_DOMAIN" ;;
    --help|-h) sed -n '2,11p' "$0" ;;
    *)
        log "waiting for token dialog (one shot)"
        wait_for_dialog
        handle_dialog ;;
esac
