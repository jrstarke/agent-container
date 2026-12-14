#!/usr/bin/env bash
set -euo pipefail
# Static check that AGENTS.md.container tells agents how to ask for a domain
# under both Docker and Kubernetes (session Pods have no Docker).
cd "$(dirname "${BASH_SOURCE[0]}")/.."
doc=AGENTS.md.container
fail=0
check() {
  if grep -qF -- "$2" "$1"; then echo "PASS: $3"; else echo "FAIL: $3"; fail=1; fi
}
check "$doc" 'docker exec --user root <container-id> allow-domain' "docker command is kept"
check "$doc" 'kubectl -n <namespace> exec <pod-name> -c app -- allow-domain' "kubectl command names the app container"
check "$doc" '$KUBERNETES_SERVICE_HOST' "agents pick the form from \$KUBERNETES_SERVICE_HOST"
check "$doc" '$POD_NAMESPACE' "namespace comes from \$POD_NAMESPACE"
check "$doc" 'EXTRA_ALLOWED_DOMAINS' "persistent route mentions EXTRA_ALLOWED_DOMAINS"
exit $fail
