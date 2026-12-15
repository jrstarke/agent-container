#!/usr/bin/env bash
set -euo pipefail
# Static check that AGENTS.md.container tells agents to share $PUBLISH_URL when
# it is set, while keeping the Docker localhost path and the 0.0.0.0 bind.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
doc=AGENTS.md.container
fail=0
check() {
  if grep -qF -- "$2" "$1"; then echo "PASS: $3"; else echo "FAIL: $3"; fail=1; fi
}
check "$doc" '$PUBLISH_URL' "agents are told about \$PUBLISH_URL"
check "$doc" 'http://localhost:$PUBLISH_PORT' "localhost URL fallback is kept"
check "$doc" '0.0.0.0:$PUBLISH_PORT' "bind on 0.0.0.0:\$PUBLISH_PORT is kept"
exit $fail
