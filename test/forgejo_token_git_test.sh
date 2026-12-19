#!/usr/bin/env bash
set -euo pipefail
# With FORGEJO_TOKEN and FORGEJO_URL set, entrypoint.sh should make git
# authenticate to that server only, over its own scheme and port. Verifies:
# (1) credential lookup returns the token for the configured URL, (2) other
# hosts and other ports get nothing, (3) the token is not written to disk,
# (4) without both variables, or with an invalid URL, nothing is configured.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source test/lib_arch.sh
H=forgejo.forgejo.svc.cluster.local
docker build -t agent-container-test --build-arg TARGETARCH="$TARGETARCH" . > /dev/null

run() { docker run -d --rm --cap-add=NET_ADMIN --cap-add=NET_RAW "$@" agent-container-test idle; }
cid=$(run -e FORGEJO_TOKEN=fj-test-123 -e FORGEJO_URL=http://$H:3000/)
tokonly=$(run -e FORGEJO_TOKEN=fj-test-123)
urlonly=$(run -e FORGEJO_URL=http://$H:3000)
bad=$(run -e FORGEJO_TOKEN=fj-test-123 -e 'FORGEJO_URL=http://x;y')
cleanup() { docker stop "$cid" "$tokonly" "$urlonly" "$bad" > /dev/null 2>&1 || true; }
trap cleanup EXIT
# Entrypoint runs the firewall init before the git setup and only then parks in
# `sleep infinity` (not just any `sleep`: the dnsmasq watchdog started during
# the firewall init has one too); wait for that rather than a fixed delay.
for c in "$cid" "$tokonly" "$urlonly" "$bad"; do
  for _ in $(seq 60); do docker exec "$c" pgrep -fx 'sleep infinity' >/dev/null 2>&1 && break; sleep 1; done
  docker exec "$c" pgrep -fx 'sleep infinity' >/dev/null 2>&1 || { echo "FAIL: $c never became ready"; exit 1; }
done

fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (got '$2', want '$3')"; fail=1; fi; }
# $2 = protocol, $3 = host[:port]. Prefers no terminal prompt if nothing matches.
cred() { docker exec -e GIT_TERMINAL_PROMPT=0 "$1" gosu appuser sh -c "printf 'protocol=$2\nhost=$3\n\n' | git credential fill 2>/dev/null" | grep -x 'password=.*' || true; }
user() { docker exec -e GIT_TERMINAL_PROMPT=0 "$1" gosu appuser sh -c "printf 'protocol=$2\nhost=$3\n\n' | git credential fill 2>/dev/null" | grep -x 'username=.*' || true; }

check "credential for the configured server returns FORGEJO_TOKEN" "$(cred "$cid" http $H:3000)" "password=fj-test-123"
check "credential username is agent" "$(user "$cid" http $H:3000)" "username=agent"
check "other port on the same host gets nothing" "$(cred "$cid" http $H:3001)" ""
check "other host gets nothing" "$(cred "$cid" http example.com:3000)" ""
check "other scheme gets nothing" "$(cred "$cid" https $H:3000)" ""
check "token is not stored in gitconfig" "$(docker exec "$cid" gosu appuser sh -c 'grep -c fj-test-123 ~/.gitconfig || true')" "0"
check "token without URL configures nothing" "$(cred "$tokonly" http $H:3000)" ""
check "URL without token configures nothing" "$(cred "$urlonly" http $H:3000)" ""
check "invalid URL configures nothing" "$(docker exec "$bad" gosu appuser sh -c 'git config --global --get-regexp "^credential\." | wc -l')" "0"
exit $fail
