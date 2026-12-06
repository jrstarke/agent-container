#!/usr/bin/env bash
set -euo pipefail
# Runs the EXTRA_ALLOWED_DOMAINS block of init-firewall.sh in isolation and
# checks parsing, validation, and that it runs before DOMAINS is computed.
cd "$(dirname "${BASH_SOURCE[0]}")"
fw=init-firewall.sh
fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

block=$(mktemp); trap 'rm -f "$block"' EXIT
sed -n '/^if \[ -n "\${EXTRA_ALLOWED_DOMAINS:-}" \]/,/^fi$/p' "$fw" > "$block"
[ -s "$block" ] && ok "found the EXTRA_ALLOWED_DOMAINS block" || { bad "found the EXTRA_ALLOWED_DOMAINS block"; exit 1; }

# Prints the resulting ALL_DOMAINS (or exits non-zero on invalid input).
run() {
  EXTRA_ALLOWED_DOMAINS="$1" bash -c '
    set -euo pipefail; IFS=$'"'"'\n\t'"'"'
    collect_domains() { grep -v "^[[:space:]]*$" | grep -v "^[[:space:]]*#" | sed "s/^[[:space:]]*//;s/[[:space:]]*$//" | grep -v "^$"; }
    ALL_DOMAINS="base.example"
    source "$1" >/dev/null
    echo "$ALL_DOMAINS"' _ "$block"
}

out=$(run "a.example, b.example  c.example" 2>/dev/null) || out=FAILED
[ "$out" = $'base.example\na.example\nb.example\nc.example' ] && ok "comma/space separated list is merged" || bad "comma/space separated list is merged ($out)"
out=$(run "" 2>/dev/null) && [ "$out" = "base.example" ] && ok "empty value changes nothing" || bad "empty value changes nothing"
for evil in 'x.example/foo' 'a..b' '-x.example' 'x.example;rm' $'x.example\nserver=1.2.3.4' 'ex ample$'; do
  if run "$evil" >/dev/null 2>&1; then bad "rejects invalid '$evil'"; else ok "rejects invalid '$evil'"; fi
done

merge=$(grep -nF 'EXTRA_ALLOWED_DOMAINS:-' "$fw" | head -1 | cut -d: -f1)
compute=$(grep -nF 'DOMAINS=$(echo "$ALL_DOMAINS" | sort -u)' "$fw" | head -1 | cut -d: -f1)
[ "$merge" -lt "$compute" ] && ok "merged before DOMAINS is computed" || bad "merged before DOMAINS is computed"
exit $fail
