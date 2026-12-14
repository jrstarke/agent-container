#!/usr/bin/env bash
set -euo pipefail
# Runs init-firewall.sh's real collect_domains / parse_extra_domains (extracted
# from the script, not re-implemented) against valid and hostile input, for
# every domain source: files (stdin) and EXTRA_ALLOWED_DOMAINS.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
fw=init-firewall.sh
fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

fn=$(mktemp); trap 'rm -f "$fn"' EXIT
sed -n '/^collect_domains() {/,/^}/p;/^parse_extra_domains() {/,/^}/p' "$fw" > "$fn"
grep -q '^collect_domains()' "$fn" && grep -q '^parse_extra_domains()' "$fn" \
  && ok "found collect_domains and parse_extra_domains" || { bad "found the functions"; exit 1; }

# Same shell options and IFS as init-firewall.sh.
run() { # stdin-mode "<function and args>"; prints output, exit code in $?
  bash -c 'set -euo pipefail; IFS=$'"'"'\n\t'"'"'; source "$1"; shift; "$@"' _ "$fn" "$@"
}

# --- EXTRA_ALLOWED_DOMAINS parsing -------------------------------------------
out=$(run parse_extra_domains "a.example, b.example  c.example"$'\t'"d.example"$'\n'"e.example" 2>&1) || out=FAILED
[ "$out" = $'a.example\nb.example\nc.example\nd.example\ne.example' ] \
  && ok "comma, space, tab and newline separated list" || bad "separators ($out)"
out=$(run parse_extra_domains "" 2>&1) && [ -z "$out" ] && ok "empty value yields nothing" || bad "empty value ($out)"

# --- file sources (stdin), incl. comments and CRLF ---------------------------
out=$(printf '# c\n\n  x.example  \r\n\t#y\nz.example\n' | run collect_domains 2>&1) || out=FAILED
[ "$out" = $'x.example\nz.example' ] && ok "files: trims, skips blanks/comments, tolerates CRLF" || bad "files ($out)"
out=$(printf '' | run collect_domains 2>&1) && [ -z "$out" ] && ok "files: empty input is fine" || bad "empty file ($out)"
out=$(printf 'last.example' | run collect_domains 2>&1) && [ "$out" = last.example ] && ok "files: no trailing newline" || bad "no trailing newline ($out)"

# --- hostile input is rejected from every source -----------------------------
hostile=( 'x.example/foo' 'a..b' '-x.example' 'x.example;rm' $'x.example\nserver=1.2.3.4'
          'ex ample$' 'address=/x/1.2.3.4' 'x.example/allowed-domains' '1.2.3.4' 'x.example.' )
for evil in "${hostile[@]}"; do
  if printf '%s\n' "$evil" | run collect_domains >/dev/null 2>&1; then bad "file source rejects '$evil'"; else ok "file source rejects '$evil'"; fi
  if run parse_extra_domains "$evil" >/dev/null 2>&1; then bad "env source rejects '$evil'"; else ok "env source rejects '$evil'"; fi
done

# --- wiring -------------------------------------------------------------------
merge=$(grep -nF 'parse_extra_domains "$EXTRA_ALLOWED_DOMAINS"' "$fw" | head -1 | cut -d: -f1)
compute=$(grep -nF 'DOMAINS=$(echo "$ALL_DOMAINS" | sort -u)' "$fw" | head -1 | cut -d: -f1)
[ -n "$merge" ] && [ -n "$compute" ] && [ "$merge" -lt "$compute" ] && ok "env domains merged before DOMAINS is computed" || bad "merge order"
for src in 'cat /workspace/allowed-domains | collect_domains' 'cat /workspace/allowed-domains.local | collect_domains'; do
  grep -qF -- "$src" "$fw" && ok "validated source: $src" || bad "validated source: $src"
done
grep -qF "parse_extra_domains()" "$fw" && sed -n '/^parse_extra_domains() {/,/^}/p' "$fw" | grep -qF "| collect_domains" \
  && ok "EXTRA_ALLOWED_DOMAINS passes through collect_domains" || bad "EXTRA_ALLOWED_DOMAINS passes through collect_domains"
for f in allowed-domains allowed-domains.local; do
  grep -qF "ERROR: invalid entry in /workspace/$f\"" "$fw" && ok "invalid $f names the file" || bad "invalid $f names the file"
done
exit $fail
