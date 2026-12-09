#!/usr/bin/env bash
set -euo pipefail
# GitLab support: glab is installed, gitlab.com is a default allowed domain
# (git over SSH uses tcp/22, already open; HTTPS/API use 443), and the launch
# contract documents GITLAB_TOKEN / GITLAB_HOST.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }
grep -qE '^[^#]*\bglab\b' Dockerfile && ok "Dockerfile installs glab" || bad "Dockerfile installs glab"
domains=$(sed -n '/^DEFAULT_DOMAINS="/,/^"/p' init-firewall.sh)
grep -qx 'gitlab.com' <<<"$domains" && ok "gitlab.com is in DEFAULT_DOMAINS" || bad "gitlab.com is in DEFAULT_DOMAINS"
for v in GITLAB_TOKEN GITLAB_HOST; do
  jq -e --arg v "$v" '.env.optional[] | select(.name == $v)' container-contract.json >/dev/null \
    && ok "contract documents $v" || bad "contract documents $v"
done
grep -q 'gitlab.com' AGENTS.md.container && ok "agent docs mention GitLab" || bad "agent docs mention GitLab"
exit $fail
