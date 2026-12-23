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

echo "config file (forti-auto-login.sh)"
mkdir -p "$T/home"
cat > "$T/home/.forti-auto-login.conf" <<EOF
GMAIL_ACCOUNT="\$(touch $T/pwn1)\`touch $T/pwn2\`a@b.co"
VPN_IP_PREFIX=10.0;touch $T/pwn3
PATH=/evil
EOF
sed -n '/^GMAIL_ACCOUNT=""/,/^GMAIL_DOMAIN=/p' "$DIR/forti-auto-login.sh" > "$T/parse.sh"
echo 'printf "%s\n%s\n%s\n" "$GMAIL_ACCOUNT" "$VPN_IP_PREFIX" "$PATH"' >> "$T/parse.sh"
out="$(HOME="$T/home" PATH=/usr/bin:/bin /bin/bash "$T/parse.sh" 2>/dev/null)"
[[ ! -e "$T/pwn1" && ! -e "$T/pwn2" && ! -e "$T/pwn3" ]] && ok "hostile values are never run" || bad "hostile values are never run"
eq "invalid VPN_IP_PREFIX is dropped" "$(sed -n 2p <<< "$out")" ""
eq "unknown keys (PATH) are ignored" "$(sed -n 3p <<< "$out")" "/usr/bin:/bin"
printf 'GMAIL_ACCOUNT="first.last@example.com"\nVPN_IP_PREFIX="10.212."\n' > "$T/home/.forti-auto-login.conf"
out="$(HOME="$T/home" /bin/bash "$T/parse.sh" 2>/dev/null)"
eq "quoted values are read" "$(head -2 <<< "$out" | tr '\n' ' ')" "first.last@example.com 10.212. "

echo "email check"
eval "$(sed -n '/^valid_email()/p' "$DIR/forti-auto-login.sh")"
for e in first.last@example.com a+b@x.co.uk; do valid_email "$e" && ok "accepts $e" || bad "accepts $e"; done
for e in "a'b@x.co" 'a\b@x.co' 'a"b@x.co' 'a$(id)@x.co' 'a b@x.co' 'nobody' 'a@x' $'a@x.co\nb'; do
    valid_email "$e" && bad "rejects $(printf %q "$e")" || ok "rejects $(printf %q "$e")"
done

echo "with_timeout"
eval "$(fn with_timeout "$DIR/forti-auto-login.sh")"
out="$(with_timeout 1 sleep 5)"; rc=$?
eq "kills a hung command after its limit" "$rc:$out" "124:[timed out after 1s]"
eq "passes the output of a quick command" "$(with_timeout 5 echo hi)" "hi"
eq "keeps the exit status" "$(with_timeout 5 bash -c 'exit 3'; echo $?)" "3"
eq "env set before it reaches the command" "$(FOO=bar with_timeout 5 bash -c 'echo $FOO')" "bar"

echo "notify text stays data"
eval "$(sed -n '/^notify()/p' "$DIR/forti-auto-login.sh")"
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

echo "release page link (releasePage in app/FortiAutoLogin.swift)"
if command -v swiftc >/dev/null; then
    { echo 'import Foundation'
      sed -n '/private static func releasePage(/,/^    }$/p' "$DIR/app/FortiAutoLogin.swift" | sed 's/private static func/func/'
      echo 'let list = URL(string: "https://github.com/o/r/releases")!'
      echo 'for a in CommandLine.arguments.dropFirst() { print(releasePage(a, list: list).absoluteString) }'
    } > "$T/main.swift"
    list="https://github.com/o/r/releases"
    if swiftc -swift-version 5 -o "$T/page" "$T/main.swift" 2>"$T/page.err"; then
        eq "own release page is kept" "$("$T/page" "$list/tag/v1.2.3")" "$list/tag/v1.2.3"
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

echo "scripts compile"
for f in "$DIR"/lib/*.applescript; do
    osacompile -o "$T/c.scpt" "$f" 2>/dev/null && ok "$(basename "$f")" || bad "$(basename "$f")"
done
for f in "$DIR/forti-auto-login.sh" "$DIR"/lib/*.sh "$DIR"/make-*.sh "$DIR"/installer/macos/preinstall "$DIR"/installer/macos/postinstall; do
    bash -n "$f" && ok "$(basename "$f")" || bad "$(basename "$f")"
done

echo
echo "passed: $pass  failed: $fail"
(( fail == 0 ))
