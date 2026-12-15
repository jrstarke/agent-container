#!/usr/bin/env bash
set -euo pipefail
# Behavioural check of init-firewall.sh's SIDECAR_EGRESS_UID guard (the real
# validate_sidecar_egress_uid function, with `id` stubbed) plus static checks
# that the exemption is validated up front and its rule precedes the final REJECT.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
fw=init-firewall.sh
fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

fn=$(mktemp); trap 'rm -f "$fn"' EXIT
sed -n '/^validate_sidecar_egress_uid() {/,/^}/p' "$fw" > "$fn"
[ -s "$fn" ] && ok "found validate_sidecar_egress_uid" || { bad "found validate_sidecar_egress_uid"; exit 1; }

# Runs the function with appuser's uid stubbed to 1000; prints exit status.
guard() {
  SIDECAR_EGRESS_UID="$1" bash -c 'id() { echo 1000; }; source "$1"; validate_sidecar_egress_uid' _ "$fn" >/dev/null 2>&1 && echo accept || echo reject
}
for good in 65532 1001 2000; do
  [ "$(guard "$good")" = accept ] && ok "accepts uid $good" || bad "accepts uid $good"
done
[ "$(SIDECAR_EGRESS_UID="" bash -c 'id() { echo 1000; }; source "$1"; validate_sidecar_egress_uid && echo accept || echo reject' _ "$fn")" = accept ] \
  && ok "unset/empty is a no-op" || bad "unset/empty is a no-op"
# Leading zeros: iptables parses --uid-owner with base 0, so 01750 is octal = 1000 (appuser)
# while bash compares it as decimal 1750. Reject any leading zero, and hex.
for evil in 0 00 1000 01000 01750 010 065532 0x3e8 abc -1 '12 34' 99999999999 4294967295 '1;0' ' 65532'; do
  [ "$(guard "$evil")" = reject ] && ok "rejects '$evil'" || bad "rejects '$evil'"
done

# Static: validated before any firewall state changes; rule precedes final REJECT.
call=$(grep -nF 'validate_sidecar_egress_uid || exit 1' "$fw" | head -1 | cut -d: -f1)
flush=$(grep -nF 'iptables -F' "$fw" | head -1 | cut -d: -f1)
[ -n "$call" ] && [ -n "$flush" ] && [ "$call" -lt "$flush" ] \
  && ok "uid is validated before the firewall is flushed" || bad "uid is validated before the firewall is flushed"
grep -qF -- '-p tcp --dport 443 -m owner --uid-owner "$SIDECAR_EGRESS_UID" -j ACCEPT' "$fw" \
  && ok "exempts only tcp/443 for that uid" || bad "exempts only tcp/443 for that uid"
rule=$(grep -nF -- '--uid-owner "$SIDECAR_EGRESS_UID"' "$fw" | head -1 | cut -d: -f1)
reject=$(grep -nF 'iptables -A OUTPUT -j REJECT' "$fw" | head -1 | cut -d: -f1)
[ -n "$rule" ] && [ -n "$reject" ] && [ "$rule" -lt "$reject" ] \
  && ok "exemption comes before the final REJECT" || bad "exemption comes before the final REJECT"
exit $fail
