#!/usr/bin/env bash
# what-did-i-python.test.sh -- which python3 what-did-i starts (CT-4).
#
# A stub uname decides the OS and a stub python3 first on PATH records being run. On Darwin the stub
# must never run: reaching it is a silent fallback to PATH's Python. No credential is touched: HOME
# is empty, and an unknown argument makes the script exit before any network call.
# Usage: bash tests/what-did-i-python.test.sh
set -uo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
printf '#!/bin/sh\necho "$STUB_UNAME"\n' > "$T/bin/uname"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "$STUB_RAN"\nexit 42\n' > "$T/bin/python3"
# A stub parzival that runs whatever follows "--", so the test never reaches the real broker (KSA-358).
printf '#!/bin/sh\nwhile [ "$#" -gt 0 ] && [ "$1" != -- ]; do shift; done\nshift\nexec "$@"\n' > "$T/bin/parzival"
chmod +x "$T/bin/uname" "$T/bin/python3" "$T/bin/parzival"
PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1: got '$2', wanted '$3'"; fi; }

R="$T/ran"
env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" STUB_UNAME=Linux STUB_RAN="$R" \
  bash "$ROOT/what-did-i" --bogus >/dev/null 2>&1
check "Linux keeps python3 from PATH and its exit status" "$?" 42
check "Linux passes the script and arguments" "$(cat "$R" 2>/dev/null)" "$(printf '%s\n%s' "$ROOT/what-did-i-accomplish-today.py" --bogus)"

if [ "$(/usr/bin/uname -s)" = Darwin ]; then
  rm -f "$R"
  env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" STUB_UNAME=Darwin STUB_RAN="$R" \
    bash "$ROOT/what-did-i" --bogus >/dev/null 2>&1
  check "Darwin never runs python3 from PATH" "$([ -e "$R" ] && echo ran || echo not-run)" not-run
fi

echo "passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ]
