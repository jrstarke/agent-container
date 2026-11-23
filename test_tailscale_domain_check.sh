#!/usr/bin/env bash
set -euo pipefail
# Static check that init-firewall.sh allowlists tailscale.com in DEFAULT_DOMAINS
# and still writes per-domain dnsmasq ipset entries (which cover subdomains such
# as controlplane.tailscale.com and derpN.tailscale.com).
cd "$(dirname "${BASH_SOURCE[0]}")"
fw=init-firewall.sh
fail=0
check() {
  if grep -qF -- "$2" "$1"; then echo "PASS: $3"; else echo "FAIL: $3"; fail=1; fi
}
defaults=$(mktemp)
trap 'rm -f "$defaults"' EXIT
sed -n '/^DEFAULT_DOMAINS="/,/^"/p' "$fw" > "$defaults"
if grep -qx "tailscale.com" "$defaults"; then
  echo "PASS: tailscale.com is in DEFAULT_DOMAINS"
else
  echo "FAIL: tailscale.com is in DEFAULT_DOMAINS"; fail=1
fi
check "$fw" 'ipset=/$domain/allowed-domains' "dnsmasq ipset entries are written per domain"
exit $fail
