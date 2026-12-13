#!/usr/bin/env bash
# Checks run.sh's token pass-through for GH_TOKEN and GITLAB_TOKEN: a token
# in the host env wins; otherwise on macOS it's read from the Keychain item
# agent-container-github-token / agent-container-gitlab-token; otherwise
# nothing. Runs run.sh's token section against stub uname/security, checking
# each token, its reported source, that it's exported for docker's value-less
# -e, that Keychain failures warn instead of passing a bad token, and that the
# tokens don't leak into each other. Also checks a host GITLAB_HOST is passed
# through. entrypoint.sh's git wiring is covered by test/gh_token_git_test.sh
# and test/gitlab_token_git_test.sh.
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "FAIL: $*"; exit 1; }

# From looks_hex_encoded() through the end of the TOKEN_ARGS loop.
section=$(sed -n '/^looks_hex_encoded()/,/^done$/p' run.sh)
[ -n "$section" ] || fail "token section not found in run.sh"
grep -q 'TOKEN_ARGS+=(-e "$var")' <<<"$section" || fail "token section doesn't build TOKEN_ARGS"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/keychain"
cat > "$tmp/bin/uname" <<EOF
#!/bin/sh
cat "$tmp/os"
EOF
# For -s <item> -w, prints $tmp/keychain/<item> and exits with $tmp/rc
# (default 0); no such file means errSecItemNotFound (44).
cat > "$tmp/bin/security" <<EOF
#!/bin/sh
echo "\$*" >> "$tmp/security.log"
[ "\$1" = find-generic-password ] && [ "\$2" = -s ] && [ "\$4" = -w ] || exit 44
[ -f "$tmp/keychain/\$3" ] || exit 44
cat "$tmp/keychain/\$3"; exit "\$(cat "$tmp/rc" 2>/dev/null || echo 0)"
EOF
chmod +x "$tmp/bin/uname" "$tmp/bin/security"

# Runs the section in a clean env; prints GH source|GitLab source|docker
# args|GH_TOKEN|GITLAB_TOKEN, the tokens as seen by a child process (so only
# exported ones show up). Stderr goes to $tmp/err.
run() {
  env -i PATH="$tmp/bin:/usr/bin:/bin" "$@" bash -c 'set -e
'"$section"'
printf "%s|%s|%s|%s" "$GH_TOKEN_SOURCE" "$GITLAB_TOKEN_SOURCE" "${TOKEN_ARGS[*]}" "$(bash -c '\''printf "%s|%s" "${GH_TOKEN:-}" "${GITLAB_TOKEN:-}"'\'')"' 2>"$tmp/err"
}
expect() {  # expect <want> <what> [env...]
  local want=$1 what=$2; shift 2
  local got; got=$(run "$@") || fail "$what: token section failed: $(cat "$tmp/err")"
  [ "$got" = "$want" ] || fail "$what: expected '$want', got '$got'"
}
gh_kc="macOS Keychain (agent-container-github-token)"
gl_kc="macOS Keychain (agent-container-gitlab-token)"
store() { printf %s "$2" > "$tmp/keychain/$1"; }

echo Darwin > "$tmp/os"
store agent-container-github-token gh-keychain-token
store agent-container-gitlab-token glpat-keychain-token
: > "$tmp/security.log"
expect "host GH_TOKEN|host GITLAB_TOKEN|-e GH_TOKEN -e GITLAB_TOKEN|gh-env|gl-env" \
  "both from host env" GH_TOKEN=gh-env GITLAB_TOKEN=gl-env
[ ! -s "$tmp/security.log" ] || fail "Keychain consulted even though both tokens were set"

expect "$gh_kc|$gl_kc|-e GH_TOKEN -e GITLAB_TOKEN|gh-keychain-token|glpat-keychain-token" "both from Keychain"
[ ! -s "$tmp/err" ] || fail "unexpected warning: $(cat "$tmp/err")"

# Each token is resolved independently.
expect "host GH_TOKEN|$gl_kc|-e GH_TOKEN -e GITLAB_TOKEN|gh-env|glpat-keychain-token" \
  "GitHub from env, GitLab from Keychain" GH_TOKEN=gh-env
rm "$tmp/keychain/agent-container-github-token"
expect "none|$gl_kc|-e GITLAB_TOKEN||glpat-keychain-token" "only GitLab stored"
[ ! -s "$tmp/err" ] || fail "missing Keychain item should be silent, warned: $(cat "$tmp/err")"
rm "$tmp/keychain/agent-container-gitlab-token"
expect "none|none|||" "nothing stored"
[ ! -s "$tmp/err" ] || fail "missing Keychain item should be silent, warned: $(cat "$tmp/err")"

# Locked keychain / denied access: no token, but say so.
store agent-container-gitlab-token glpat-keychain-token; echo 51 > "$tmp/rc"
expect "none|none|||" "Keychain read error"
grep -q 'agent-container-gitlab-token (security exit 51' "$tmp/err" || fail "Keychain read error not reported"
grep -q 'without a GitLab token' "$tmp/err" || fail "Keychain read error doesn't name GitLab"
rm "$tmp/rc"

# security -w prints hex when the secret has a non-printable byte: here
# "ghp_key\n" and "glpat-key\n".
store agent-container-github-token 6768705f6b65790a
store agent-container-gitlab-token 676c7061742d6b65790a
expect "none|none|||" "hex-encoded Keychain items"
grep -q 'agent-container-github-token came back hex-encoded' "$tmp/err" || fail "hex-encoded GitHub item not reported"
grep -q 'agent-container-gitlab-token came back hex-encoded' "$tmp/err" || fail "hex-encoded GitLab item not reported"

# But a real all-hex token (GitLab OAuth access tokens are 64 hex chars) is
# not mistaken for one.
oauth=8f2c1e9a7b3d4c6e0f1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f70
store agent-container-gitlab-token "$oauth"
expect "none|$gl_kc|-e GITLAB_TOKEN||$oauth" "all-hex GitLab OAuth token"
grep -q 'gitlab-token came back hex-encoded' "$tmp/err" && fail "all-hex OAuth token flagged as hex-encoded"

echo Linux > "$tmp/os"
store agent-container-github-token gh-keychain-token
store agent-container-gitlab-token glpat-keychain-token
: > "$tmp/security.log"
expect "none|none|||" "non-macOS"
[ ! -s "$tmp/security.log" ] || fail "security called on non-macOS"

# The tokens reach docker only via the value-less -e, and are never printed.
grep -q '"${TOKEN_ARGS\[@\]}"' run.sh || fail "TOKEN_ARGS not used in docker run"
for var in GH_TOKEN GITLAB_TOKEN; do
  grep -q -- "-e $var=" run.sh && fail "$var value put on the docker command line"
  grep -nE "(echo|printf).*\\\$\\{?$var([^_A-Za-z0-9]|$)" run.sh && fail "run.sh prints $var"
done
grep -nE '^[[:space:]]*set[[:space:]]+(-[a-z]*x|-o[[:space:]]+xtrace)' run.sh && fail "run.sh enables xtrace, which would print the tokens"

# A self-hosted GITLAB_HOST on the host has to reach the entrypoint too, or
# the token would be wired up for gitlab.com instead.
grep -qF '${GITLAB_HOST:+-e GITLAB_HOST="$GITLAB_HOST"}' run.sh || fail "GITLAB_HOST not passed through to docker run"

echo "PASS: tokens"
