#!/usr/bin/env bash
# clip-md.test.sh -- clip-md naming, refusal and collision behaviour (KTA-104).
#
# A stub wl-paste (or pbpaste) first on PATH returns the contents of $STUB_CLIP, so the real
# clipboard is never read, and HOME is a throwaway directory, so ~/tmp is never touched.
# Usage: bash tests/clip-md.test.sh
# On failure the failing cases' output is kept under ~/evidence/clip-md-test/<UTC timestamp>/.
set -uo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="$ROOT/clip-md"
REAL_HOME="$HOME"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/wayland" "$T/mac" "$T/none"
# Like wl-paste, exit non-zero on an empty clipboard.
# shellcheck disable=SC2016  # expanded by the stub, not here
STUB='#!/bin/sh
[ -s "$STUB_CLIP" ] || { echo "Nothing is copied" >&2; exit 1; }
cat "$STUB_CLIP"'
printf '%s\n' "$STUB" > "$T/wayland/wl-paste"
printf '%s\n' "$STUB" > "$T/mac/pbpaste"
chmod +x "$T/wayland/wl-paste" "$T/mac/pbpaste"

# The base PATH must not hold a real clipboard tool, or the "none" case would find one.
BASE="$T/base"; mkdir -p "$BASE"
for c in bash sh awk sed tr grep head cat cp mkdir mktemp rm date env printf; do
  p="$(command -v "$c")" && ln -s "$p" "$BASE/$c"
done

PASS=0; FAIL=0; FAILED_CASES=()
check() { # name got wanted
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "  ok   $1"
  else FAIL=$((FAIL+1)); FAILED_CASES+=("$CASE"); echo "  FAIL $1: got '$2', wanted '$3'"; fi
}
has() { grep -qF -- "$2" "$1" && echo yes || echo no; }
same() { cmp -s "$1" "$2" && echo identical || echo different; }

# run CASE BINDIR [ARG...] -- clip from $H/clip; leaves $H, $RC, $OUT, $ERR, $DIR (~/tmp).
run() {
  CASE="$1"; local bindir="$2"; shift 2
  H="$T/case-$CASE"; mkdir -p "$H/home"; [ -e "$H/clip" ] || : > "$H/clip"
  OUT="$H/stdout"; ERR="$H/stderr"; DIR="$H/home/tmp"
  env -i PATH="$bindir:$BASE" HOME="$H/home" STUB_CLIP="$H/clip" WAYLAND_DISPLAY="${WL-wayland-0}" \
    bash "$TOOL" "$@" >"$OUT" 2>"$ERR" </dev/null
  RC=$?
  echo "$CASE"
}
clip() { mkdir -p "$T/case-$1"; cat > "$T/case-$1/clip"; }
count() { find "$DIR" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l; }

# 1. Frontmatter title names the file; the content is saved byte for byte.
clip frontmatter <<'EOF'
---
title: "Foo: Bar | Baz"
source: "https://www.youtube.com/watch?v=abc"
---
# A different heading

Body text, with a trailing space
EOF
run frontmatter "$T/wayland:$BASE"
check "exit 0" "$RC" 0
check "Saved: line" "$(has "$OUT" "Saved: $DIR/foo-bar-baz.md")" yes
check "content identical" "$(same "$H/clip" "$DIR/foo-bar-baz.md")" identical

# 2. Unquoted frontmatter title.
printf -- '---\ntitle: Plain Title\n---\nbody\n' | clip unquoted
run unquoted "$T/wayland:$BASE"
check "unquoted title names file" "$([ -f "$DIR/plain-title.md" ] && echo yes || echo no)" yes

# 3. No frontmatter: the first "# " heading names the file.
printf 'intro line\n## Not this\n# Pragmatism vs. Prudence\n# Later heading\n' | clip heading
run heading "$T/wayland:$BASE"
check "exit 0" "$RC" 0
check "heading names file" "$([ -f "$DIR/pragmatism-vs.-prudence.md" ] && echo yes || echo no)" yes
check "content identical" "$(same "$H/clip" "$DIR/pragmatism-vs.-prudence.md")" identical

# 4. Neither: a timestamp name.
printf 'just some text\nno heading\n' | clip neither
run neither "$T/wayland:$BASE"
check "exit 0" "$RC" 0
check "timestamp name" "$(find "$DIR" -maxdepth 1 -regextype posix-extended -regex '.*/clip-[0-9]{8}-[0-9]{6}\.md' 2>/dev/null | wc -l)" 1

# 5. --name overrides frontmatter and heading.
cp "$T/case-frontmatter/clip" "$(mkdir -p "$T/case-name" && echo "$T/case-name/clip")"
run name "$T/wayland:$BASE" --name "My Own Name!"
check "exit 0" "$RC" 0
check "--name names file" "$([ -f "$DIR/my-own-name.md" ] && echo yes || echo no)" yes
check "only one file" "$(count)" 1

# 6. Empty clipboard: exit 1, no Saved:, nothing written.
run empty "$T/wayland:$BASE"
check "exit 1" "$RC" 1
check "error line" "$(has "$ERR" 'error: clipboard is empty; nothing saved')" yes
check "no Saved:" "$(has "$OUT" 'Saved:')" no
check "no file written" "$(count)" 0

# 7. Whitespace-only clipboard is treated as empty.
printf '  \n\t\n\n' | clip whitespace
run whitespace "$T/wayland:$BASE"
check "exit 1" "$RC" 1
check "no file written" "$(count)" 0

# 8. Collision: the existing file is kept and the clip goes to -2, then -3.
printf '# Same\nnew\n' | clip collide
mkdir -p "$T/case-collide/home/tmp"; echo old > "$T/case-collide/home/tmp/same.md"
run collide "$T/wayland:$BASE"
check "exit 0" "$RC" 0
check "original kept" "$(cat "$DIR/same.md")" old
check "saved as -2" "$(has "$OUT" "Saved: $DIR/same-2.md")" yes
check "warning" "$(has "$ERR" 'already exists — saving as same-2.md')" yes
run collide "$T/wayland:$BASE"
check "next is -3" "$(has "$OUT" "Saved: $DIR/same-3.md")" yes

# 9. --force replaces the existing file.
printf '# Same\nforced\n' | clip force
mkdir -p "$T/case-force/home/tmp"; echo old > "$T/case-force/home/tmp/same.md"
run force "$T/wayland:$BASE" --force
check "exit 0" "$RC" 0
check "replaced" "$(same "$H/clip" "$DIR/same.md")" identical
check "no -2 file" "$(count)" 1

# 10. macOS: no Wayland, pbpaste is used.
printf '# From Mac\n' | clip mac
WL="" run mac "$T/mac:$BASE"
check "exit 0" "$RC" 0
check "pbpaste used" "$([ -f "$DIR/from-mac.md" ] && echo yes || echo no)" yes

# 11. No clipboard tool at all.
printf '# x\n' | clip none
WL="" run none "$T/none:$BASE"
check "exit 1" "$RC" 1
check "error line" "$(has "$ERR" 'error: no clipboard tool found')" yes
check "no file written" "$(count)" 0

# 12. Bad arguments and --help.
run badarg "$T/wayland:$BASE" --bogus
check "unknown argument exits 1" "$RC" 1
run help "$T/wayland:$BASE" --help
check "--help exits 0" "$RC" 0
check "--help prints usage" "$(has "$OUT" 'usage: clip-md')" yes

echo "passed: $PASS   failed: $FAIL"
if [ "$FAIL" -gt 0 ]; then
  ev="$REAL_HOME/evidence/clip-md-test/$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$ev"
  for c in $(printf '%s\n' "${FAILED_CASES[@]}" | sort -u); do cp -r "$T/case-$c" "$ev/"; done
  echo "evidence: $ev"
  exit 1
fi
