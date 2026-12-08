#!/usr/bin/env bash
set -euo pipefail
# GitLab support: glab is installed in the image and gitlab.com is a default
# allowed domain (git over SSH uses tcp/22, already open; HTTPS/API use 443).
cd "$(dirname "${BASH_SOURCE[0]}")"
fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }
grep -qE '^[^#]*\bglab\b' Dockerfile && ok "Dockerfile installs glab" || bad "Dockerfile installs glab"
sed -n '/^DEFAULT_DOMAINS="/,/^"/p' init-firewall.sh | grep -qx 'gitlab.com' \
  && ok "gitlab.com is in DEFAULT_DOMAINS" || bad "gitlab.com is in DEFAULT_DOMAINS"
grep -q 'gitlab.com' AGENTS.md.container && ok "agent docs mention GitLab" || bad "agent docs mention GitLab"
exit $fail
