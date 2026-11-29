#!/usr/bin/env bash
# Read-only parity check between the local recipe and the CI workflow.
#
# The CI repo (ROTHKO_Twrp) must NOT be modified, so this script makes recipe
# drift VISIBLE instead of sharing one file. It never fails the build.
#
# By default it compares against the checked-in snapshot. Set CI_WORKFLOW to a
# real workflow path (read-only) to compare against the live CI repo instead.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
CORE="$REPO/scripts/build-core.sh"
TARGET="${CI_WORKFLOW:-$REPO/reference/Recovery Build.yml.snapshot}"

[[ -f "$CORE" ]]   || { echo "missing $CORE" >&2; exit 1; }
[[ -f "$TARGET" ]] || { echo "missing CI workflow: $TARGET" >&2; exit 1; }

echo "local recipe : $CORE"
echo "CI reference : $TARGET"
echo

python3 -I - "$CORE" "$TARGET" <<'PY'
import re, sys

core, ci = (open(p, encoding='utf-8', errors='replace').read() for p in sys.argv[1:3])

# (label, regex for local value, regex for CI value, expected-difference note)
CHECKS = [
    ('BASE',          r'--base (0x[0-9a-fA-F]+)',        r'--base (0x[0-9a-fA-F]+)', ''),
    ('RAMDISK_OFFSET',r'--ramdisk_offset (0x[0-9a-fA-F]+)', r'--ramdisk_offset (0x[0-9a-fA-F]+)', ''),
    ('PART_SIZE',     r'PART_SIZE=(\d+)',                 r'part_size=(\d+)', ''),
    ('AVB_SALT',      r'AVB_SALT=([0-9a-f]+)',            r'avb_salt=([0-9a-f]+)', ''),
    ('GOMEMLIMIT',    r'GOMEMLIMIT=(\S+)',                r"GOMEMLIMIT: '(\S+)'", ''),
    ('GOGC',          r'GOGC=(\S+)',                      r"GOGC: '(\S+)'", ''),
    ('CCACHE_MAXSIZE',r'CCACHE_MAXSIZE:-([0-9]+[A-Za-z]?)\}', r"CCACHE_MAXSIZE: '(\S+)'", 'expected: local cache is larger'),
]

def first(pattern, text):
    m = re.search(pattern, text)
    return m.group(1) if m else None

diffs = 0
for label, lp, cp, note in CHECKS:
    a, b = first(lp, core), first(cp, ci)
    if a is None or b is None:
        print(f'  ?  {label:<16} not found (local={a}, ci={b})')
    elif a == b:
        print(f'  OK {label:<16} {a}')
    else:
        diffs += 1
        print(f'  !! {label:<16} local={a}  ci={b}' + (f'   [{note}]' if note else ''))

print()
print(f'{diffs} difference(s). Differences are informational:')
print('  - CI defaults DEVICE_TREE_URL / DEVICE_PATH / MAKEFILE_NAME / DEVICE_NAME')
print('    are stale (empty repo URL, lowercase paths, twrp_pd2415-ap2a).')
print('  - Local uses device/VIVO/PD2415, twrp_PD2415-ap2a-eng, PD2415, vendorbootimage.')
print('  - If you fix something here that CI also needs, port it to ROTHKO_Twrp')
print('    separately, with explicit approval. This repository never writes there.')
PY
