#!/usr/bin/env bash
set -euo pipefail
# Static check that init-firewall.sh can exempt a same-Pod sidecar's tcp/443
# egress by uid (SIDECAR_EGRESS_UID), guards against exempting root/appuser,
# and installs the rule before the final REJECT.
cd "$(dirname "${BASH_SOURCE[0]}")"
fw=init-firewall.sh
fail=0
check() {
  if grep -qF -- "$2" "$1"; then echo "PASS: $3"; else echo "FAIL: $3"; fail=1; fi
}
check "$fw" 'SIDECAR_EGRESS_UID' "reads SIDECAR_EGRESS_UID"
check "$fw" '=~ ^[0-9]+$' "requires a numeric uid"
check "$fw" '-eq 0 ]' "refuses uid 0"
check "$fw" '-eq "$APPUSER_UID"' "refuses appuser's uid"
check "$fw" '-p tcp --dport 443 -m owner --uid-owner "$SIDECAR_EGRESS_UID" -j ACCEPT' "exempts only tcp/443 for that uid"

rule=$(grep -nF -- '--uid-owner "$SIDECAR_EGRESS_UID"' "$fw" | head -1 | cut -d: -f1)
reject=$(grep -nF -- 'iptables -A OUTPUT -j REJECT' "$fw" | head -1 | cut -d: -f1)
if [ -n "$rule" ] && [ -n "$reject" ] && [ "$rule" -lt "$reject" ]; then
  echo "PASS: exemption comes before the final REJECT"
else
  echo "FAIL: exemption comes before the final REJECT"; fail=1
fi
exit $fail
