#!/usr/bin/env bash
# Checks run.sh's GitHub token pass-through: GH_TOKEN from the host env wins;
# otherwise on macOS it's read from the Keychain item
# agent-container-github-token; otherwise nothing. Also checks the token
# reaches docker without its value on the command line. entrypoint.sh's git
# wiring for the token is covered by test/gh_token_git_test.sh.
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "FAIL: $*"; exit 1; }

fn=$(sed -n '/^resolve_gh_token()/,/^}/p' run.sh)
[ -n "$fn" ] || fail "resolve_gh_token not defined in run.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/uname" <<EOF
#!/bin/sh
cat "$tmp/os"
EOF
cat > "$tmp/bin/security" <<EOF
#!/bin/sh
echo "\$*" >> "$tmp/security.log"
[ -f "$tmp/keychain" ] || exit 44
case "\$*" in
  *"-s agent-container-github-token"*"-w"*) cat "$tmp/keychain" ;;
  *) exit 44 ;;
esac
EOF
chmod +x "$tmp/bin/uname" "$tmp/bin/security"

resolve() {  # runs resolve_gh_token in a clean env with stubbed uname/security
  env -i PATH="$tmp/bin:/usr/bin:/bin" "$@" bash -c "$fn"'
resolve_gh_token'
}

echo Darwin > "$tmp/os"; echo keychain-token > "$tmp/keychain"; : > "$tmp/security.log"
[ "$(resolve GH_TOKEN=env-token)" = env-token ] || fail "host GH_TOKEN not preferred"
[ ! -s "$tmp/security.log" ] || fail "Keychain consulted even though GH_TOKEN was set"

[ "$(resolve)" = keychain-token ] || fail "Keychain token not used on macOS"

rm "$tmp/keychain"
out=$(resolve) || fail "missing Keychain item made resolve_gh_token fail"
[ -z "$out" ] || fail "expected no token when Keychain item is missing, got: $out"

echo Linux > "$tmp/os"; echo keychain-token > "$tmp/keychain"; : > "$tmp/security.log"
out=$(resolve)
[ -z "$out" ] || fail "Keychain read on non-macOS"
[ ! -s "$tmp/security.log" ] || fail "security called on non-macOS"

# run.sh: value-less `-e GH_TOKEN` (docker reads it from run.sh's exported env)
# so the token never appears in the docker command line / ps output.
grep -q 'GH_TOKEN_ARGS=(-e GH_TOKEN)' run.sh || fail "GH_TOKEN not passed as value-less -e"
grep -q '"${GH_TOKEN_ARGS\[@\]}"' run.sh || fail "GH_TOKEN_ARGS not used in docker run"
grep -q -- '-e GH_TOKEN=' run.sh && fail "GH_TOKEN value put on the docker command line"
grep -E 'echo .*\$\{?GH_TOKEN\b' run.sh && fail "run.sh echoes the token"

echo "PASS: gh token"
