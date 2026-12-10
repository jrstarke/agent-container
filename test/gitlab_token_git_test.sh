#!/usr/bin/env bash
set -euo pipefail
# With GITLAB_TOKEN set, entrypoint.sh should make git authenticate to
# gitlab.com (or $GITLAB_HOST) over HTTPS with it and rewrite SSH-style
# remotes to HTTPS. Verifies: (1) credential lookup returns the token,
# (2) git@ and ssh:// URLs resolve to https://, (3) other hosts are left
# alone, (4) GITLAB_HOST switches the host, (5) the token is not written to
# disk, (6) without GITLAB_TOKEN none of this is configured.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source test/lib_arch.sh
docker build -t agent-container-test --build-arg TARGETARCH="$TARGETARCH" . > /dev/null

run() { docker run -d --rm --cap-add=NET_ADMIN --cap-add=NET_RAW "$@" agent-container-test idle; }
cid=$(run -e GITLAB_TOKEN=glpat-test-123)
host=$(run -e GITLAB_TOKEN=glpat-test-123 -e GITLAB_HOST=git.example.com)
plain=$(run)
sch=$(run -e GITLAB_TOKEN=glpat-test-123 -e GITLAB_HOST=https://git.example.com:8443/)
cleanup() { docker stop "$cid" "$host" "$plain" "$sch" > /dev/null 2>&1 || true; }
trap cleanup EXIT
# Entrypoint runs the firewall init (network fetches) before the git setup and
# only then parks in `sleep infinity`; wait for that rather than a fixed delay.
for c in "$cid" "$host" "$plain" "$sch"; do
  for _ in $(seq 60); do docker exec "$c" pgrep -x sleep >/dev/null 2>&1 && break; sleep 1; done
  docker exec "$c" pgrep -x sleep >/dev/null 2>&1 || { echo "FAIL: $c never became ready"; exit 1; }
done

fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (got '$2', want '$3')"; fail=1; fi; }
cred() { docker exec "$1" gosu appuser sh -c "printf 'protocol=https\nhost=$2\n\n' | git credential fill" | grep -x 'password=.*' || true; }
url()  { docker exec "$1" gosu appuser git ls-remote --get-url "$2"; }

check "credential for gitlab.com returns GITLAB_TOKEN" "$(cred "$cid" gitlab.com)" "password=glpat-test-123"
check "git@gitlab.com: resolves to HTTPS" "$(url "$cid" git@gitlab.com:o/r.git)" "https://gitlab.com/o/r.git"
check "ssh://git@gitlab.com/ resolves to HTTPS" "$(url "$cid" ssh://git@gitlab.com/o/r.git)" "https://gitlab.com/o/r.git"
check "github.com remotes are left alone" "$(url "$cid" git@github.com:o/r.git)" "git@github.com:o/r.git"
check "token is not stored in gitconfig" "$(docker exec "$cid" gosu appuser sh -c 'grep -c glpat-test-123 ~/.gitconfig || true')" "0"

check "GITLAB_HOST: credential for that host" "$(cred "$host" git.example.com)" "password=glpat-test-123"
check "GITLAB_HOST: git@ remote rewritten" "$(url "$host" git@git.example.com:o/r.git)" "https://git.example.com/o/r.git"
check "GITLAB_HOST: gitlab.com is not rewritten" "$(url "$host" git@gitlab.com:o/r.git)" "git@gitlab.com:o/r.git"

check "GITLAB_HOST with scheme and port: credential for host:port" "$(cred "$sch" git.example.com:8443)" "password=glpat-test-123"
check "GITLAB_HOST with scheme and port: git@ remote rewritten" "$(url "$sch" git@git.example.com:o/r.git)" "https://git.example.com:8443/o/r.git"
check "without GITLAB_TOKEN, remotes are not rewritten" "$(url "$plain" git@gitlab.com:o/r.git)" "git@gitlab.com:o/r.git"
exit $fail
