#!/usr/bin/env bash
# youtube-md.test.sh -- youtube-md output and its yt-dlp fallback (KTA-102).
#
# Stub yt-dlp and defuddle first on PATH stand in for the network, and HOME is a throwaway
# directory, so ~/tmp is never touched. The stubs reproduce what was seen on 2026-11-29: YouTube
# served a bot wall, defuddle returned only "![](<url>)" and printed "Failed to parse URL"
# stack traces, while yt-dlp still returned the metadata.
#
# Usage: bash tests/youtube-md.test.sh
#        YOUTUBE_MD_LIVE=1 bash tests/youtube-md.test.sh   # also run once against real YouTube
# On failure the captured output is kept under ~/evidence/youtube-md-test/<UTC timestamp>/.
set -uo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="$ROOT/youtube-md"
REAL_HOME="$HOME"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/nodefuddle"
URL="https://www.youtube.com/watch?v=abc123XYZ_0"
TRACE="Failed to parse URL: TypeError: Invalid URL
    at new URL (node:internal/url:819:25) {
  code: 'ERR_INVALID_URL',
  input: 'undefined'
}"

# yt-dlp stub: --dump-single-json prints $STUB_JSON; a subtitle request writes $STUB_VTT
# beside the -o template. Every call is logged to $STUB_LOG.
cat > "$T/bin/yt-dlp" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
out=""; subs=0; json=0
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift ;;
    --write-subs) subs=1 ;;
    --dump-single-json) json=1 ;;
  esac
  shift
done
if [ "$json" = 1 ]; then printf '%s' "${STUB_JSON:-}"; [ -n "${STUB_JSON:-}" ] || { echo "ERROR: stub: no video" >&2; exit 1; }; fi
if [ "$subs" = 1 ] && [ -n "${STUB_VTT:-}" ]; then printf '%s' "$STUB_VTT" > "$(dirname "$out")/v.en.vtt"; fi
exit 0
EOF
# defuddle stub: prints $STUB_DEFUDDLE_OUT and $STUB_DEFUDDLE_ERR.
cat > "$T/bin/defuddle" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
[ -n "${STUB_DEFUDDLE_ERR:-}" ] && printf '%s\n' "$STUB_DEFUDDLE_ERR" >&2
printf '%s\n' "${STUB_DEFUDDLE_OUT:-}"
exit "${STUB_DEFUDDLE_RC:-0}"
EOF
chmod +x "$T/bin/yt-dlp" "$T/bin/defuddle"
cp "$T/bin/yt-dlp" "$T/nodefuddle/yt-dlp"

INFO='{"title":"Test Video: Part 1","webpage_url":"'"$URL"'","channel":"Test Channel","channel_url":"https://www.youtube.com/@test","upload_date":"20260209","duration_string":"12:34","description":"A description line."}'
VTT='WEBVTT
Kind: captions
Language: en

00:00:00.000 --> 00:00:02.000
hello <c>there</c>

00:00:02.000 --> 00:00:04.000
hello there

00:00:04.000 --> 00:00:06.000
general kenobi
'
SLUG="test-video-part-1"

PASS=0; FAIL=0; FAILED_CASES=()
check() { # name got wanted
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "  ok   $1"
  else FAIL=$((FAIL+1)); FAILED_CASES+=("$CASE"); echo "  FAIL $1: got '$2', wanted '$3'"; fi
}
has() { grep -qF -- "$2" "$1" && echo yes || echo no; }

# run CASE BINDIR [ARG...] -- runs youtube-md with a fresh HOME; leaves $H, $RC, $OUT, $ERR.
run() {
  CASE="$1"; local bindir="$2"; shift 2
  H="$T/case-$CASE"; mkdir -p "$H/home"; : > "$H/stub.log"
  OUT="$H/stdout"; ERR="$H/stderr"
  env -i PATH="$bindir:/usr/bin:/bin" HOME="$H/home" STUB_LOG="$H/stub.log" \
    STUB_JSON="${STUB_JSON-}" STUB_VTT="${STUB_VTT-}" STUB_DEFUDDLE_OUT="${STUB_DEFUDDLE_OUT-}" \
    STUB_DEFUDDLE_ERR="${STUB_DEFUDDLE_ERR-}" STUB_DEFUDDLE_RC="${STUB_DEFUDDLE_RC-}" \
    bash "$TOOL" "$@" >"$OUT" 2>"$ERR" </dev/null
  RC=$?
  echo "$CASE"
}
MD() { echo "$H/home/tmp/$SLUG.md"; }

# 1. defuddle extracts real content: it is used, and its stack traces stay off the terminal.
STUB_JSON="$INFO" STUB_VTT="" STUB_DEFUDDLE_OUT="# From defuddle
Body text." STUB_DEFUDDLE_ERR="$TRACE" run defuddle-ok "$T/bin" "$URL"
check "exit 0" "$RC" 0
check "file is defuddle's output" "$(head -1 "$(MD)" 2>/dev/null)" "# From defuddle"
check "no stack trace on the terminal" "$(cat "$OUT" "$ERR" | grep -c 'Failed to parse URL')" 0
check "prints Saved:" "$(has "$OUT" "Saved: $H/home/tmp/$SLUG.md")" yes
check "no fallback note" "$(has "$ERR" 'building Markdown from yt-dlp')" no

# 2. defuddle returns only the bare embed (the bot-wall case): the yt-dlp fallback is used.
STUB_JSON="$INFO" STUB_VTT="" STUB_DEFUDDLE_OUT="![]($URL)" STUB_DEFUDDLE_ERR="$TRACE" run bot-wall "$T/bin" "$URL"
check "exit 0" "$RC" 0
check "fallback note on stderr" "$(has "$ERR" 'defuddle extracted no content; building Markdown from yt-dlp metadata')" yes
check "title heading" "$(head -1 "$(MD)" 2>/dev/null)" "# Test Video: Part 1"
check "channel line" "$(has "$(MD)" '- **Channel:** [Test Channel](https://www.youtube.com/@test)')" yes
check "published date" "$(has "$(MD)" '- **Published:** 2026-02-09')" yes
check "duration" "$(has "$(MD)" '- **Duration:** 12:34')" yes
check "source URL" "$(has "$(MD)" "- **Source:** $URL")" yes
check "description" "$(has "$(MD)" 'A description line.')" yes
check "no transcript section without subtitles" "$(has "$(MD)" '## Transcript')" no
check "no stack trace on the terminal" "$(cat "$OUT" "$ERR" | grep -c 'Failed to parse URL')" 0

# 3. Fallback with a subtitle track: transcript added, tags stripped, rolling repeats removed.
STUB_JSON="$INFO" STUB_VTT="$VTT" STUB_DEFUDDLE_OUT="" STUB_DEFUDDLE_ERR="" run transcript "$T/bin" "$URL"
check "exit 0" "$RC" 0
check "transcript section" "$(has "$(MD)" '## Transcript')" yes
check "transcript text" "$(tail -1 "$(MD)" 2>/dev/null)" "hello there general kenobi"

# 4. defuddle failing outright (non-zero exit) also falls back.
STUB_JSON="$INFO" STUB_VTT="" STUB_DEFUDDLE_OUT="" STUB_DEFUDDLE_ERR="Error: No content could be extracted" STUB_DEFUDDLE_RC=1 run defuddle-error "$T/bin" "$URL"
check "exit 0" "$RC" 0
check "title heading" "$(head -1 "$(MD)" 2>/dev/null)" "# Test Video: Part 1"
STUB_DEFUDDLE_RC=""

# 5. defuddle not installed: no error, straight to the fallback.
STUB_JSON="$INFO" STUB_VTT="" run no-defuddle "$T/nodefuddle" "$URL"
check "exit 0" "$RC" 0
check "title heading" "$(head -1 "$(MD)" 2>/dev/null)" "# Test Video: Part 1"
check "no 'required' error" "$(has "$ERR" 'defuddle is required')" no

# 6. yt-dlp cannot get a title: exit 1, nothing saved, no file written.
STUB_JSON="" run no-title "$T/bin" "$URL"
check "exit 1" "$RC" 1
check "error line" "$(has "$ERR" "error: could not fetch video title from $URL")" yes
check "no Saved:" "$(has "$OUT" 'Saved:')" no
check "no file written" "$(ls "$H/home/tmp" 2>/dev/null | wc -l)" 0

# 7. KTA-98: a non-YouTube URL is rejected before yt-dlp runs.
run not-youtube "$T/bin" "https://example.com/watch?v=abc"
check "exit 1" "$RC" 1
check "error line" "$(has "$ERR" "error: not a YouTube URL: 'https://example.com/watch?v=abc'")" yes
check "yt-dlp never ran" "$(wc -l < "$H/stub.log")" 0

# 8. An existing file is replaced with a warning.
mkdir -p "$T/case-overwrite/home/tmp"; echo old > "$T/case-overwrite/home/tmp/$SLUG.md"
STUB_JSON="$INFO" STUB_DEFUDDLE_OUT="# New" STUB_DEFUDDLE_ERR="" run overwrite "$T/bin" "$URL"
check "exit 0" "$RC" 0
check "overwrite warning" "$(has "$ERR" 'already exists — overwriting')" yes
check "file replaced" "$(head -1 "$(MD)")" "# New"

# 9. Optional live check against real YouTube (needs network, yt-dlp, and the real defuddle).
if [ "${YOUTUBE_MD_LIVE:-}" = 1 ]; then
  CASE=live; H="$T/case-live"; mkdir -p "$H/home"; OUT="$H/stdout"; ERR="$H/stderr"
  HOME="$H/home" bash "$TOOL" "https://www.youtube.com/watch?v=vs-528RsIow" >"$OUT" 2>"$ERR" </dev/null
  RC=$?
  f="$H/home/tmp/pragmatism-vs.-prudence-in-the-church-a-study-story-with-taylor-diroberto.md"
  check "live: exit 0" "$RC" 0
  check "live: no stack trace" "$(cat "$OUT" "$ERR" | grep -c -e 'Failed to parse URL' -e 'TypeError')" 0
  check "live: title in file" "$(has "$f" 'Pragmatism vs. Prudence in the Church')" yes
  check "live: more than the bare embed" "$([ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 100 ] && echo yes || echo no)" yes
fi

echo "passed: $PASS   failed: $FAIL"
if [ "$FAIL" -gt 0 ]; then
  ev="$REAL_HOME/evidence/youtube-md-test/$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$ev"
  for c in $(printf '%s\n' "${FAILED_CASES[@]}" | sort -u); do cp -r "$T/case-$c" "$ev/"; done
  echo "evidence: $ev"
  exit 1
fi
