#!/usr/bin/env bash
# Minimal assertion helpers for the preflight regression test.
set -euo pipefail
PASS=0; FAIL=0
ok()   { printf 'ok   - %s\n' "$1"; PASS=$((PASS+1)); }
bad()  { printf 'FAIL - %s\n' "$1"; FAIL=$((FAIL+1)); }
assert_eq() { [[ "$1" == "$2" ]] && ok "$3" || bad "$3 (got '$1', want '$2')"; }
assert_status() {
  local want="$1" ; shift
  set +e; "$@" >/dev/null 2>&1; local got=$?; set -e
  [[ "$got" -eq "$want" ]] && ok "exit $want: $*" || bad "exit $got, want $want: $*"
}
summary() { printf '\n%s: %d passed, %d failed\n' "$0" "$PASS" "$FAIL"; [[ "$FAIL" -eq 0 ]]; }
