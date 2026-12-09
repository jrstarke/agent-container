#!/usr/bin/env bash
set -euo pipefail
# The container's agent instructions tell agents to run code-review at high
# effort before opening a PR (and to re-run it after substantial fixes).
cd "$(dirname "${BASH_SOURCE[0]}")/.."
fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }
section=$(sed -n '/^## Before Opening a Pull Request/,/^A memory file/p' AGENTS.md.container)
[ -n "$section" ] && ok "has the pre-PR review section" || bad "has the pre-PR review section"
case "$section" in *'`code-review` skill at **high** effort'*) ok "asks for code-review at high effort";; *) bad "asks for code-review at high effort";; esac
case "$section" in *'before you open a PR'*) ok "review comes before opening the PR";; *) bad "review comes before opening the PR";; esac
case "$section" in *'re-run the review'*) ok "asks to re-run after substantial fixes";; *) bad "asks to re-run after substantial fixes";; esac
case "$section" in *'If you are running in Claude Code'*) ok "scoped to Claude Code";; *) bad "scoped to Claude Code";; esac
exit $fail
