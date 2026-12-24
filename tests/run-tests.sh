#!/bin/bash
# Unit tests for the watcher scripts. Runs on the Mac, offline, without Chrome,
# FortiClient or the menu bar app: each test extracts the function it checks
# from the real script, so nothing here drives other apps or touches the log.
#
#   ./tests/run-tests.sh        exit 0 = all passed
set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
bad()  { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; [[ -n "${2:-}" ]] && printf '        %s\n' "$2"; }
eq()   { [[ "$2" == "$3" ]] && ok "$1" || bad "$1" "want [$3] got [$2]"; }
fn()   { sed -n "/^$1() {/,/^}/p" "$2"; }   # a function's source from a script

echo "config file (vpn-auto-login.sh)"
mkdir -p "$T/home"
cat > "$T/home/.vpn-auto-login.conf" <<EOF
GMAIL_ACCOUNT="\$(touch $T/pwn1)\`touch $T/pwn2\`a@b.co"
VPN_IP_PREFIX=10.0;touch $T/pwn3
PATH=/evil
EOF
sed -n '/^GMAIL_ACCOUNT=""/,/^GMAIL_DOMAIN=/p' "$DIR/vpn-auto-login.sh" > "$T/parse.sh"
echo 'printf "%s\n%s\n%s\n" "$GMAIL_ACCOUNT" "$VPN_IP_PREFIX" "$PATH"' >> "$T/parse.sh"
out="$(HOME="$T/home" PATH=/usr/bin:/bin /bin/bash "$T/parse.sh" 2>/dev/null)"
[[ ! -e "$T/pwn1" && ! -e "$T/pwn2" && ! -e "$T/pwn3" ]] && ok "hostile values are never run" || bad "hostile values are never run"
eq "invalid VPN_IP_PREFIX is dropped" "$(sed -n 2p <<< "$out")" ""
eq "unknown keys (PATH) are ignored" "$(sed -n 3p <<< "$out")" "/usr/bin:/bin"
printf 'GMAIL_ACCOUNT="first.last@example.com"\nVPN_IP_PREFIX="10.212."\n' > "$T/home/.vpn-auto-login.conf"
out="$(HOME="$T/home" /bin/bash "$T/parse.sh" 2>/dev/null)"
eq "quoted values are read" "$(head -2 <<< "$out" | tr '\n' ' ')" "first.last@example.com 10.212. "

echo "email check"
eval "$(sed -n '/^valid_email()/p' "$DIR/vpn-auto-login.sh")"
for e in first.last@example.com a+b@x.co.uk; do valid_email "$e" && ok "accepts $e" || bad "accepts $e"; done
for e in "a'b@x.co" 'a\b@x.co' 'a"b@x.co' 'a$(id)@x.co' 'a b@x.co' 'nobody' 'a@x' $'a@x.co\nb'; do
    valid_email "$e" && bad "rejects $(printf %q "$e")" || ok "rejects $(printf %q "$e")"
done

echo "with_timeout"
eval "$(fn with_timeout "$DIR/vpn-auto-login.sh")"
out="$(with_timeout 1 sleep 5)"; rc=$?
eq "kills a hung command after its limit" "$rc:$out" "124:[timed out after 1s]"
eq "passes the output of a quick command" "$(with_timeout 5 echo hi)" "hi"
eq "keeps the exit status" "$(with_timeout 5 bash -c 'exit 3'; echo $?)" "3"
eq "env set before it reaches the command" "$(FOO=bar with_timeout 5 bash -c 'echo $FOO')" "bar"

echo "notify text stays data"
eval "$(sed -n '/^notify()/p' "$DIR/vpn-auto-login.sh")"
grep -q "item 1 of argv" <<< "$(declare -f notify)" && ok "notify passes the text as an argument" || bad "notify passes the text as an argument"

echo "Gmail feed parsing (lib/gmail-parse.js)"
if command -v node >/dev/null; then
    feed='<feed><title>Gmail - Inbox for a@b.co</title>
<entry><title>AuthCode: 111111</title><issued>2026-12-20T07:00:00Z</issued></entry>
<entry><title>AuthCode: 222222</title><issued>2026-12-20T07:05:00Z</issued></entry>
<entry><title>Lunch at 12</title><issued>2026-12-20T07:06:00Z</issued></entry>
<entry><title>authcode:333333</title><issued>2026-12-20T06:00:00Z</issued></entry></feed>'
    parse() { node -e '
        global.window = { __fcFeed: process.argv[1], __fcSince: process.argv[2], __fcAfter: process.argv[3] };
        console.log(eval(require("fs").readFileSync(process.argv[4], "utf8")));' "$1" "$2" "$3" "$DIR/lib/gmail-parse.js"; }
    eq "newest code since the dialog" "$(parse "$feed" 2026-12-20T06:30:00Z "")" "222222|2026-12-20T07:05:00Z"
    eq "never the code used last, nor older ones" "$(parse "$feed" 2026-12-20T06:30:00Z 2026-12-20T07:05:00Z)" "none"
    eq "a newer code after the one used" "$(parse "$feed" 2026-12-20T06:30:00Z 2026-12-20T07:00:00Z)" "222222|2026-12-20T07:05:00Z"
    eq "nothing new = none" "$(parse "$feed" 2026-12-20T08:00:00Z "")" "none"
    low='<feed><entry><title>authcode:333333</title><issued>2026-12-20T06:00:00Z</issued></entry></feed>'
    eq "case-insensitive subject" "$(parse "$low" 2026-12-20T05:00:00Z "")" "333333|2026-12-20T06:00:00Z"
    eq "feed still loading" "$(parse pending "" "")" "pending"
    eq "errors pass through" "$(parse 'ERR:no login' "" "")" "ERR:no login"
    node -e "new Function(require('fs').readFileSync('$DIR/lib/gmail-start.js','utf8'))" 2>/dev/null \
        && ok "gmail-start.js parses" || bad "gmail-start.js parses"
else
    echo "  skip  node not installed"
fi

echo "JavaScript string escaping (jsStr in lib/gmail-code.applescript)"
{ sed -n '/^on jsStr(t)/,/^end jsStr/p' "$DIR/lib/gmail-code.applescript"
  printf 'on run argv\n\treturn jsStr(item 1 of argv)\nend run\n'; } > "$T/js.applescript"
for s in "x'+alert(1)+'" "x\\';alert(1)//" "a\\\\'b" "x</script>"; do
    lit="$(osascript "$T/js.applescript" "$s")"
    if command -v node >/dev/null; then
        got="$(node -e 'try{process.stdout.write(eval(process.argv[1]))}catch(e){process.stdout.write("SYNTAX ERROR")}' "$lit")"
        eq "literal of $(printf %q "$s") stays one string" "$got" "$s"
    fi
done

echo "problem report masks (lib/collect-report.sh)"
eval "$(fn mask "$DIR/lib/collect-report.sh")"
eval "$(fn mask_net "$DIR/lib/collect-report.sh")"
eq "email local part" "$(mask <<< 'from first.last@example.com')" "from f***t@example.com"
eq "one-letter email" "$(mask <<< 'to a@example.com')" "to *@example.com"
eq "logged code" "$(mask <<< 'got code 12****')" "got code ******"
eq "AuthCode with space" "$(mask <<< 'AuthCode : 123456')" "AuthCode : ******"
eq "VPN user name" "$(mask <<< 'Username: jdoe, Server: x')" "Username: <masked>, Server: x"
eq "IPv4 keeps two parts" "$(mask_net <<< 'inet 10.212.134.7 gw 192.168.1.1')" "inet 10.212.x.x gw 192.168.x.x"
eq "host name dropped" "$(mask_net <<< "host $(hostname -s)")" "host <host>"

echo "release page link (releasePage in app/VPNAutoLogin.swift)"
if command -v swiftc >/dev/null; then
    { echo 'import Foundation'
      sed -n '/private static func releasePage(/,/^    }$/p' "$DIR/app/VPNAutoLogin.swift" | sed 's/private static func/func/'
      echo 'let list = URL(string: "https://github.com/o/r/releases")!'
      echo 'let old = URL(string: "https://github.com/o/old/releases")!'
      echo 'for a in CommandLine.arguments.dropFirst() { print(releasePage(a, list: list, old: old).absoluteString) }'
    } > "$T/main.swift"
    list="https://github.com/o/r/releases"
    if swiftc -swift-version 5 -o "$T/page" "$T/main.swift" 2>"$T/page.err"; then
        eq "own release page is kept" "$("$T/page" "$list/tag/v1.2.3")" "$list/tag/v1.2.3"
        eq "the repository's old name too" "$("$T/page" "https://github.com/o/old/releases/tag/v1")" "https://github.com/o/old/releases/tag/v1"
        for u in "http://github.com/o/r/releases/tag/v1" "https://evil.example/o/r/releases/tag/v1" \
                 "https://github.com.evil.example/o/r/releases/tag/v1" "https://github.com@evil.example/o/r/releases/tag/v1" \
                 "https://github.com/x/y/releases/tag/v1" "$list/tag/../../../../x/y" "file:///o/r/releases/tag/v1" ""; do
            eq "falls back to the list: ${u:-(empty)}" "$("$T/page" "$u")" "$list"
        done
    else
        bad "releasePage compiles" "$(head -3 "$T/page.err")"
    fi
else
    echo "  skip  swiftc not installed"
fi

echo "Check Point rules (app/CheckPointPolicy.swift)"
if command -v swiftc >/dev/null; then
    mkdir -p "$T/cp"; cp "$DIR/app/CheckPointPolicy.swift" "$DIR/app/OfficeNetwork.swift" "$T/cp/"
    cat > "$T/cp/main.swift" <<'SWIFT'
import Foundation
let t0 = Date(timeIntervalSince1970: 1_800_000_000)
var p = CheckPointPolicy()
func go(_ s: CheckPointPolicy.Seen, _ t: Double, pw: Bool = true, offer: Bool = true, here: Bool = true) -> CheckPointPolicy.Action {
    p.step(s, now: t0.addingTimeInterval(t), hasPassword: pw, mayOffer: offer, userPresent: here)
}
func stepOff(_ t: Double) -> CheckPointPolicy.Action {
    p.step(.ready, now: t0.addingTimeInterval(t), hasPassword: true, mayOffer: true, userPresent: true, place: .office)
}
func check(_ name: String, _ got: [CheckPointPolicy.Action], _ want: [CheckPointPolicy.Action]) {
    print((got == want ? "ok" : "bad") + "|" + name)
}
check("fills once per dialog", [go(.none, 0), go(.ready, 2), go(.ready, 4), go(.busy, 6), go(.ready, 8)], [.nothing, .fill, .nothing, .nothing, .nothing])
check("same dialog still open after 90 s pauses, once", [go(.ready, 95), go(.ready, 97)], [.pause, .nothing])
check("paused: a new dialog is not filled, but asks once", [go(.none, 100), go(.ready, 9000), go(.ready, 9002)], [.nothing, .askPaused, .nothing])
p.paused = true
check("paused and declined: silent", [go(.none, 9004), go(.ready, 9006, offer: false)], [.nothing, .nothing])
p.reset()
check("resume fills the open dialog", [go(.ready, 9008)], [.fill])
check("dialog back soon after a try pauses", [go(.none, 9010), go(.ready, 9040), go(.ready, 9042)], [.nothing, .pause, .nothing])
p = CheckPointPolicy()
check("a login hours later is filled", [go(.ready, 0), go(.none, 10), go(.ready, 7200)], [.fill, .nothing, .fill])
p = CheckPointPolicy(paused: false, lastTry: t0)
check("a restart is not one more try", [go(.ready, 30)], [.pause])
p = CheckPointPolicy(paused: false, lastTry: t0)
check("a clock set back is not one more try", [go(.ready, -30)], [.pause])
p = CheckPointPolicy()
check("no answer from Check Point does not reset the dialog", [go(.ready, 0), go(.unknown, 2), go(.ready, 4)], [.fill, .nothing, .nothing])
p = CheckPointPolicy()
check("user typing: hands off until the next dialog", [go(.typing, 0), go(.ready, 2), go(.none, 4), go(.ready, 6)], [.nothing, .nothing, .nothing, .fill])
p = CheckPointPolicy()
check("user typing: no offer either", [go(.typing, 0, pw: false), go(.ready, 2, pw: false)], [.nothing, .nothing])
p = CheckPointPolicy()
check("locked screen: waits", [go(.ready, 0, here: false), go(.ready, 2)], [.nothing, .fill])
p = CheckPointPolicy()
check("offers to save once per dialog", [go(.ready, 0, pw: false), go(.ready, 2, pw: false), go(.none, 4, pw: false), go(.ready, 6, pw: false)], [.offerSave, .nothing, .nothing, .offerSave])
p = CheckPointPolicy()
check("declined: no offer", [go(.ready, 0, pw: false, offer: false)], [.nothing])
p = CheckPointPolicy()
check("at the office: says so once, never fills", [stepOff(0), stepOff(2), stepOff(200)], [.sayOff, .nothing, .nothing])
check("office mark removed with the dialog open: fills", [go(.ready, 202)], [.fill])
p = CheckPointPolicy(paused: true)
check("at the office: a paused login does not ask", [stepOff(0), stepOff(2)], [.sayOff, .nothing])
p = CheckPointPolicy()
_ = go(.ready, 0); p.notSent()
check("not sent: same dialog not tried twice, next one is", [go(.ready, 200), go(.none, 202), go(.ready, 204)], [.nothing, .nothing, .fill])
func same(_ name: String, _ got: String?, _ want: String?) { print((got == want ? "ok" : "bad") + "|" + name) }
same("office: company domain", OfficeNetwork.id(interface: "en0", domain: "Corp.Example.com.", routerMAC: "AA:BB:CC:00:11:22"), "domain:corp.example.com")
same("office: no domain, the router", OfficeNetwork.id(interface: "en7", domain: nil, routerMAC: "AA:BB:CC:00:11:22"), "router:aa:bb:cc:00:11:22")
same("office: a home router's domain identifies nothing", OfficeNetwork.id(interface: "en0", domain: "home", routerMAC: "aa:bb:cc:00:11:22"), "router:aa:bb:cc:00:11:22")
same("office: VPN tunnels are ignored", OfficeNetwork.id(interface: "utun4", domain: "corp.example.com", routerMAC: nil), nil)
same("office: nothing to recognize", OfficeNetwork.id(interface: "en0", domain: "", routerMAC: "00:00:00:00:00:00"), nil)
func place(_ name: String, _ got: Place, _ want: Place) { same("office: " + name, got.rawValue, want.rawValue) }
place("the company's servers are known here", OfficeNetwork.decide(["router:a"], off: [], on: [], company: true, answers: [.yes]), .office)
place("office cable, guest Wi-Fi", OfficeNetwork.decide(["router:a", "router:b"], off: [], on: [], company: true, answers: [.no, .yes]), .office)
place("home", OfficeNetwork.decide(["router:a"], off: [], on: [], company: true, answers: [.no]), .outside)
place("home, one connection silent", OfficeNetwork.decide(["router:a", "router:b"], off: [], on: [], company: true, answers: [.silent, .no]), .outside)
place("no answer at all", OfficeNetwork.decide(["router:a"], off: [], on: [], company: true, answers: [.silent]), .unsure)
place("the user said office", OfficeNetwork.decide(["router:a"], off: ["router:a"], on: [], company: true, answers: [.no]), .office)
place("the user said not the office", OfficeNetwork.decide(["router:a"], off: [], on: ["router:a"], company: true, answers: [.yes]), .outside)
place("a choice for another network", OfficeNetwork.decide(["router:a"], off: ["router:b"], on: [], company: true, answers: [.no]), .outside)
place("a Mac without a company domain never asks", OfficeNetwork.decide(["router:a"], off: [], on: [], company: false, answers: [.silent]), .outside)
func srv(_ host: String) -> [UInt8] { [0, 0, 0, 100, 1, 133] + host.split(separator: ".").flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } + [0] }
same("office: a company server", "\(OfficeNetwork.isCompanyServer(srv("DC01.corp.example.com"), domain: "corp.example.com"))", "true")
same("office: a provider's catch-all server", "\(OfficeNetwork.isCompanyServer(srv("search.provider.net"), domain: "corp.example.com"))", "false")
same("office: a cut-off record", "\(OfficeNetwork.isCompanyServer([0, 0, 0, 1, 1, 133, 40, 65], domain: "corp.example.com"))", "false")
p = CheckPointPolicy()
func unsure(_ t: Double) -> CheckPointPolicy.Action { p.step(.ready, now: t0.addingTimeInterval(t), hasPassword: true, mayOffer: true, userPresent: true, place: .unsure) }
check("unsure: asks once, fills nothing", [unsure(0), unsure(2), unsure(200)], [.askPlace, .nothing, .nothing])
p.placeAnswered()
check("unsure, then not the office: fills", [go(.ready, 202)], [.fill])
p.wentThrough()
check("a new dialog soon after a good login: fills", [go(.none, 210), go(.ready, 220)], [.nothing, .fill])
p = CheckPointPolicy(); _ = go(.none, 0); p.leaveAlone()
check("dialog right after Disconnect: left alone, the next one is not", [go(.ready, 1), go(.ready, 200), go(.none, 201), go(.ready, 202)], [.nothing, .nothing, .nothing, .fill])
let info = "\nTrac connections:\n\nConn Old VPN: \n\tgw: 192.0.2.1\n\tstatus: Idle\n\tactive site: false\nConn Work VPN: \n\tgw: 192.0.2.2\n\tstatus: Connected\n\tactive site: true\n\tgateway list: \n\t*(Connected)\tGW-1\n\t (Idle)\tGW-2\n"
let sites = CheckPointSite.parse(info)
same("trac info: names", sites.map { $0.name }.joined(separator: ","), "Old VPN,Work VPN")
same("trac info: the connected one", CheckPointSite.main(sites).map { "\($0.name) \($0.connected)" }, "Work VPN true")
same("trac info: idle, the active one", CheckPointSite.main(CheckPointSite.parse(info.replacingOccurrences(of: "status: Connected", with: "status: Idle"))).map { "\($0.name) \($0.connected)" }, "Work VPN false")
same("trac info: nothing usable", CheckPointSite.main(CheckPointSite.parse("Service is not running"))?.name, nil)
SWIFT
    if swiftc -swift-version 5 -o "$T/cp/run" "$T/cp/"*.swift 2>"$T/cp/err"; then
        while IFS='|' read -r r name; do [[ "$r" == ok ]] && ok "$name" || bad "$name"; done < <("$T/cp/run")
    else
        bad "CheckPointPolicy compiles" "$(head -3 "$T/cp/err")"
    fi
else
    echo "  skip  swiftc not installed"
fi
# the password must never reach a command line, a file, the log or a notification
eq "Check Point code starts no program and writes no file" \
    "$(grep -cE 'Process\(\)|osascript|write\(to|FileHandle|NSPasteboard' "$DIR/app/CheckPoint.swift")" "0"
eq "the part that runs Check Point's tool never touches the password" \
    "$(grep -cE 'Keychain\.|SecItem|password: ' "$DIR/app/CheckPointTool.swift")" "0"

echo "scripts compile"
for f in "$DIR"/lib/*.applescript; do
    osacompile -o "$T/c.scpt" "$f" 2>/dev/null && ok "$(basename "$f")" || bad "$(basename "$f")"
done
for f in "$DIR/vpn-auto-login.sh" "$DIR"/lib/*.sh "$DIR"/make-*.sh "$DIR"/installer/macos/preinstall "$DIR"/installer/macos/postinstall; do
    bash -n "$f" && ok "$(basename "$f")" || bad "$(basename "$f")"
done

echo
echo "passed: $pass  failed: $fail"
(( fail == 0 ))
