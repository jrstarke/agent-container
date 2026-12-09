#!/usr/bin/env bash
set -euo pipefail
# The container's agent instructions tell agents to run code-review at high
# effort before opening a PR.
cd "$(dirname "${BASH_SOURCE[0]}")"
fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }
grep -q '^## Before Opening a Pull Request' AGENTS.md.container && ok "has the pre-PR review section" || bad "has the pre-PR review section"
sed -n '/^## Before Opening a Pull Request/,/^## /p' AGENTS.md.container | grep -q 'code-review.*high' \
  && ok "asks for code-review at high effort" || bad "asks for code-review at high effort"
exit $fail
