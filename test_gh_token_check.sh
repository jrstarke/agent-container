#!/usr/bin/env bash
# Checks run.sh's GitHub token pass-through: GH_TOKEN from the host env wins;
# otherwise on macOS it's read from the Keychain item
# agent-container-github-token; otherwise nothing. Runs run.sh's token
# section against stub uname/security, checking the token, its reported
# source, that it's exported for docker's value-less -e, and that Keychain
# failures warn instead of passing a bad token. entrypoint.sh's git wiring
# for the token is covered by test/gh_token_git_test.sh.
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "FAIL: $*"; exit 1; }

# From resolve_gh_token() through the end of the GH_TOKEN_ARGS block.
section=$(sed -n '/^resolve_gh_token()/,/^fi$/p' run.sh)
[ -n "$section" ] || fail "resolve_gh_token not defined in run.sh"
grep -q 'GH_TOKEN_ARGS=(-e GH_TOKEN)' <<<"$section" || fail "token section doesn't build GH_TOKEN_ARGS"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/uname" <<EOF
#!/bin/sh
cat "$tmp/os"
EOF
# Prints $tmp/keychain and exits with $tmp/rc (default 0); no keychain file
# means errSecItemNotFound (44).
cat > "$tmp/bin/security" <<EOF
#!/bin/sh
echo "\$*" >> "$tmp/security.log"
[ -f "$tmp/keychain" ] || exit 44
case "\$*" in
  *"-s agent-container-github-token"*"-w"*) cat "$tmp/keychain"; exit "\$(cat "$tmp/rc" 2>/dev/null || echo 0)" ;;
  *) exit 44 ;;
esac
EOF
chmod +x "$tmp/bin/uname" "$tmp/bin/security"

# Runs the section in a clean env; prints source|docker args|token as seen by
# a child process (so only an exported GH_TOKEN shows up). Stderr goes to
# $tmp/err.
run() {
  env -i PATH="$tmp/bin:/usr/bin:/bin" "$@" bash -c 'set -e
'"$section"'
printf "%s|%s|%s" "$GH_TOKEN_SOURCE" "${GH_TOKEN_ARGS[*]}" "$(bash -c '\''printf %s "${GH_TOKEN:-}"'\'')"' 2>"$tmp/err"
}
expect() {  # expect <want> <what> [env...]
  local want=$1 what=$2; shift 2
  local got; got=$(run "$@") || fail "$what: token section failed: $(cat "$tmp/err")"
  [ "$got" = "$want" ] || fail "$what: expected '$want', got '$got'"
}
keychain="macOS Keychain (agent-container-github-token)"

echo Darwin > "$tmp/os"; printf keychain-token > "$tmp/keychain"; : > "$tmp/security.log"
expect "host GH_TOKEN|-e GH_TOKEN|env-token" "host GH_TOKEN" GH_TOKEN=env-token
[ ! -s "$tmp/security.log" ] || fail "Keychain consulted even though GH_TOKEN was set"

expect "$keychain|-e GH_TOKEN|keychain-token" "Keychain on macOS"
[ ! -s "$tmp/err" ] || fail "unexpected warning: $(cat "$tmp/err")"

rm "$tmp/keychain"
expect "none||" "missing Keychain item"
[ ! -s "$tmp/err" ] || fail "missing Keychain item should be silent, warned: $(cat "$tmp/err")"

# Locked keychain / denied access: no token, but say so.
printf keychain-token > "$tmp/keychain"; echo 51 > "$tmp/rc"
expect "none||" "Keychain read error"
grep -q 'exit 51' "$tmp/err" || fail "Keychain read error not reported"
rm "$tmp/rc"

# security -w prints hex when the secret has a non-printable byte.
printf '6768705f6b65790a' > "$tmp/keychain"
expect "none||" "hex-encoded Keychain item"
grep -q 'hex-encoded' "$tmp/err" || fail "hex-encoded Keychain item not reported"

echo Linux > "$tmp/os"; printf keychain-token > "$tmp/keychain"; : > "$tmp/security.log"
expect "none||" "non-macOS"
[ ! -s "$tmp/security.log" ] || fail "security called on non-macOS"

# The token reaches docker only via the value-less -e, and is never printed.
grep -q '"${GH_TOKEN_ARGS\[@\]}"' run.sh || fail "GH_TOKEN_ARGS not used in docker run"
grep -q -- '-e GH_TOKEN=' run.sh && fail "GH_TOKEN value put on the docker command line"
grep -nE '(echo|printf).*\$\{?GH_TOKEN([^_A-Za-z0-9]|$)' run.sh && fail "run.sh prints the token"
grep -nE '^[[:space:]]*set[[:space:]]+(-[a-z]*x|-o[[:space:]]+xtrace)' run.sh && fail "run.sh enables xtrace, which would print the token"

echo "PASS: gh token"
