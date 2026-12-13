#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE_DIR="${WORKSPACE_DIR:-$(pwd)}"

MOUNT_DOCKER_SOCKET=false
ARGS=()
for arg in "$@"; do
  if [ "$arg" = "--mount-docker-socket" ]; then
    MOUNT_DOCKER_SOCKET=true
  else
    ARGS+=("$arg")
  fi
done
set -- "${ARGS[@]}"

GIT_USER_NAME=$(git config --global user.name 2>/dev/null || echo "")
GIT_USER_EMAIL=$(git config --global user.email 2>/dev/null || echo "")

# The container would otherwise run on UTC, so the status line's rate-limit
# reset time (and every other timestamp) would be off from the host clock.
# Pass the host's zone name: $TZ if set, else read it from the /etc/localtime
# symlink (…/zoneinfo/America/Edmonton on both macOS and Linux).
HOST_TZ="${TZ:-$(readlink /etc/localtime 2>/dev/null | sed -n 's|.*/zoneinfo/||p')}"

# Tokens for gh/glab and git-over-HTTPS inside the container. A token already
# in the host env wins; otherwise, on macOS, it's read from a dedicated
# Keychain item. To store them:
#   security add-generic-password -U -s agent-container-github-token -a "$USER" -w
#   security add-generic-password -U -s agent-container-gitlab-token -a "$USER" -w
# Agents in the container run without permission prompts and can read them,
# so scope each to what you're happy for them to do: for GitHub, a
# fine-grained, repo-scoped token (deliberately not gh's own login, which is a
# broad OAuth token); for GitLab, a project or group access token, or a PAT
# limited to read/write_repository (plus api only if glab should open MRs).
# For a self-hosted GitLab, also set GITLAB_HOST on the host (it's passed
# through below) and allowlist that host in the firewall. The one GitLab
# Keychain item goes to whichever host that is, so keep it matching.

# security -w prints the secret as hex when it has a non-printable byte (e.g.
# a pasted trailing newline). A real token can be all-hex too (GitLab OAuth
# tokens are), so only call it encoded if every byte it decodes to is
# printable text or whitespace, which random hex essentially never is.
looks_hex_encoded() {
  local s=$1 i b
  [[ "$s" =~ ^([0-9a-f]{2})+$ ]] || return 1
  for ((i = 0; i < ${#s}; i += 2)); do
    b=$((16#${s:i:2}))
    [ "$b" -eq 9 ] || [ "$b" -eq 10 ] || [ "$b" -eq 13 ] ||
      { [ "$b" -ge 32 ] && [ "$b" -le 126 ]; } || return 1
  done
}

resolve_token() {  # resolve_token VAR KEYCHAIN_ITEM LABEL: sets VAR and VAR_SOURCE
  local var=$1 item=$2 label=$3
  printf -v "${var}_SOURCE" none
  if [ -n "${!var:-}" ]; then
    printf -v "${var}_SOURCE" "host %s" "$var"
    return 0
  fi
  printf -v "$var" ""
  [ "$(uname)" = Darwin ] || return 0
  local token rc=0
  token="$(security find-generic-password -s "$item" -w 2>/dev/null)" || rc=$?
  if [ "$rc" = 44 ]; then  # errSecItemNotFound: no item stored
    return 0
  elif [ "$rc" != 0 ]; then
    echo "Couldn't read Keychain item $item (security exit $rc: keychain locked or access denied?); starting without a $label token" >&2
    return 0
  fi
  if looks_hex_encoded "$token"; then
    echo "Keychain item $item came back hex-encoded (stored with a newline or other control character?); re-store it with the security add-generic-password command in run.sh. Starting without a $label token" >&2
    return 0
  fi
  printf -v "$var" %s "$token"
  printf -v "${var}_SOURCE" "macOS Keychain (%s)" "$item"
}
resolve_token GH_TOKEN agent-container-github-token GitHub
resolve_token GITLAB_TOKEN agent-container-gitlab-token GitLab
# Value-less -e: docker copies each from this (exported) env, so the tokens
# stay out of the docker command line and `ps`. They are still in the
# container's env, so `docker inspect` shows them to anyone with daemon access.
TOKEN_ARGS=()
for var in GH_TOKEN GITLAB_TOKEN; do
  if [ -n "${!var}" ]; then
    export "$var"
    TOKEN_ARGS+=(-e "$var")
  fi
done

echo "=== Building agent container ==="
docker build -t agent-container "$SCRIPT_DIR"

# The image and its volumes used to be named opencode-sandbox*. Docker can't
# rename a volume, so on the first run after the rename, copy each old volume
# into its new name; otherwise the Claude login and shell history would be
# silently lost. Runs only while the new volume doesn't exist yet. The old
# volume is left in place — remove it by hand once the new one is confirmed
# working. If the copy fails, the half-filled new volume is removed so the
# next run retries instead of skipping.
migrate_volume() {
  local old="$1" new="$2"
  docker volume inspect "$new" >/dev/null 2>&1 && return 0
  docker volume inspect "$old" >/dev/null 2>&1 || return 0
  echo "Migrating Docker volume $old -> $new"
  docker volume create "$new" >/dev/null
  if ! docker run --rm --user root --entrypoint cp \
      -v "$old":/from:ro -v "$new":/to \
      agent-container -a /from/. /to/; then
    docker volume rm "$new" >/dev/null 2>&1 || true
    echo "Failed to migrate $old -> $new; leaving $old untouched" >&2
    exit 1
  fi
}
migrate_volume opencode-sandbox-history agent-container-history
migrate_volume opencode-sandbox-claude-config agent-container-claude-config

echo "=== Running agent container ==="
echo "Workspace: $WORKSPACE_DIR"
echo "GitHub token: $GH_TOKEN_SOURCE"
gitlab_for=""
if [ -n "$GITLAB_TOKEN" ] && [ -n "${GITLAB_HOST:-}" ]; then
  gitlab_for=" (for GITLAB_HOST $GITLAB_HOST)"
fi
echo "GitLab token: $GITLAB_TOKEN_SOURCE$gitlab_for"
# agent-container-claude-config holds the whole ~/.claude dir, but only the
# OAuth credentials in it are actually meant to survive across runs.
# entrypoint.sh re-seeds CLAUDE.md/settings.json/plugins from the image and
# wipes projects/ (memory + session history, which would otherwise bleed
# across different host projects since they all mount to /workspace) on
# every start.
# Persist Google auth token
antigravity_auth_dir="${HOME}/.gemini/antigravity-cli"
mkdir -p "$antigravity_auth_dir"

# One port per run for whatever an agent wants to serve (dev server, preview,
# OAuth callback). Picked at random from the IANA ephemeral range so concurrent
# sandboxes don't collide, skipping anything already listening on the host
# (bash's /dev/tcp, so no lsof/ss dependency across macOS and Linux). Mapped to
# the same number inside the container so the URL an agent prints also works
# from the host. Set PUBLISH_PORT on the host to pin it instead.
pick_publish_port() {
  local port
  for _ in $(seq 50); do
    port=$((49152 + RANDOM % 16384))
    (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null || { echo "$port"; return 0; }
  done
  echo "Could not find a free port in 49152-65535" >&2
  return 1
}
PUBLISH_PORT="${PUBLISH_PORT:-$(pick_publish_port)}"
echo "Published port: http://localhost:$PUBLISH_PORT (PUBLISH_PORT in the container)"

DOCKER_SOCKET_ARGS=()
if [ "$MOUNT_DOCKER_SOCKET" = "true" ]; then
  echo "Mounting host Docker socket into the sandbox (--mount-docker-socket)"
  DOCKER_SOCKET_ARGS=(--group-add docker -v /var/run/docker.sock:/var/run/docker.sock)
fi

docker run -it --rm \
  --cap-add=NET_ADMIN \
  --cap-add=NET_RAW \
  --add-host=host.docker.internal:host-gateway \
  -p "127.0.0.1:$PUBLISH_PORT:$PUBLISH_PORT" \
  -v "$WORKSPACE_DIR":/workspace \
  -v agent-container-history:/commandhistory \
  -v agent-container-claude-config:/home/appuser/.claude \
  "${DOCKER_SOCKET_ARGS[@]}" \
  -v "$antigravity_auth_dir":/home/appuser/.gemini/antigravity-cli \
  -e NODE_OPTIONS="--max-old-space-size=4096" \
  -e HOME=/home/appuser \
  -e HOST_WORKSPACE="$WORKSPACE_DIR" \
  -e GIT_USER_NAME="$GIT_USER_NAME" \
  -e GIT_USER_EMAIL="$GIT_USER_EMAIL" \
  -e TENSORZERO_BASE_URL="${TENSORZERO_BASE_URL:-}" \
  -e PUBLISH_PORT="$PUBLISH_PORT" \
  ${HOST_TZ:+-e TZ="$HOST_TZ"} \
  "${TOKEN_ARGS[@]}" \
  ${GITLAB_HOST:+-e GITLAB_HOST="$GITLAB_HOST"} \
  -w /workspace \
  agent-container \
  "$@"
