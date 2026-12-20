#!/usr/bin/env bash
# what-did-i-github.test.sh -- the GitHub half of what-did-i fails closed (KSA-358).
#
# Hermetic: HOME, XDG_RUNTIME_DIR, JOURNAL_PATH and the run marker are in a temporary directory,
# gh is a stub that answers `gh api -i` from scenarios and records its environment, and parzival
# is a stub that records its arguments. No network, no OpenBao, no real credential. Gitea is never
# reached because the empty HOME has no token.
#
# Covers the review findings: F2 (every events/commits page is checked; failures, rate limits,
# timeouts and truncation are reported as INCOMPLETE, and what was read is kept), F3 (macOS keeps
# its inherited gh environment), F5 (only a Parzival runtime GH_CONFIG_DIR holding a github.com-only
# hosts.yml is accepted; /user must be kevinpinscoe; the marker carries the systemd invocation id).
# Usage: bash tests/what-did-i-github.test.sh
set -uo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$ROOT/what-did-i-accomplish-today.py"
[ "$(uname -s)" = Linux ] || { echo "skip: Linux only"; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1: got '$2', wanted '$3'"; fi; }
has()   { if grep -q -- "$2" "$3" 2>/dev/null; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1: '$2' not in $3"; fi; }
ok()    { PASS=$((PASS+1)); echo "  ok   $1"; }
bad()   { FAIL=$((FAIL+1)); echo "  FAIL $1"; }
lacks() { if grep -q -- "$2" "$3" 2>/dev/null; then FAIL=$((FAIL+1)); echo "  FAIL $1: '$2' found in $3"; else PASS=$((PASS+1)); echo "  ok   $1"; fi; }

DAY=$(date -d yesterday +%F)          # inside GitHub's 90-day events window
OLD=$(date -d '120 days ago' +%F)     # outside it

# Stub gh, in Python: answers `gh api -i <path>` like gh does (status line, headers, blank line,
# body; non-zero exit on a non-2xx status). Scenarios come from STUB_* variables.
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env python3
import json, os, re, sys, time
d = os.environ["STUB_DIR"]; day = os.environ["STUB_DAY"]
with open(f"{d}/gh-env.{os.getpid()}", "w") as fh:
    fh.write("".join(f"{k}={v}\n" for k, v in os.environ.items()))
with open(f"{d}/gh-calls", "a") as fh:
    fh.write(" ".join(sys.argv[1:]) + "\n")
def out(status, body, headers=()):
    reason = {200: "OK", 401: "Unauthorized", 403: "Forbidden", 422: "Unprocessable Entity",
              429: "Too Many Requests", 500: "Internal Server Error"}.get(status, "X")
    sys.stdout.write(f"HTTP/2.0 {status} {reason}\r\n" + "".join(f"{h}\r\n" for h in headers)
                     + "\r\n" + (body if isinstance(body, str) else json.dumps(body)))
    sys.exit(0 if status < 300 else 1)
def fail(kind):
    if kind == "500": out(500, {"message": "boom"})
    if kind == "rate": out(403, {"message": "API rate limit exceeded"}, ["x-ratelimit-remaining: 0"])
    if kind == "429": out(429, {"message": "slow down"})
    if kind == "timeout": time.sleep(5); out(200, [])
    if kind == "garbage": out(200, "not json")
    sys.exit(3)
if sys.argv[1:3] != ["api", "-i"]:
    sys.exit(2)
path = sys.argv[3]
m = re.search(r"[?&]page=(\d+)", path); page = int(m[1]) if m else 1
def push(repo, t): return {"type": "PushEvent", "created_at": t, "repo": {"name": repo}}
def filler(t, n): return [{"type": "WatchEvent", "created_at": t, "repo": {"name": "x/y"}}] * n
if path == "/user":
    u = os.environ.get("STUB_USER", "ok")
    if u == "401": out(401, {"message": "Bad credentials"})
    out(200, {"login": "someone-else" if u == "other" else "kevinpinscoe"},
        ["github-authentication-token-expiration: 2027-12-19 09:00:00 -0500"])
if path.startswith("/users/kevinpinscoe/events"):
    sc = os.environ.get("STUB_EVENTS", "short")
    if sc.startswith("fail1-"): fail(sc[6:])
    if sc.startswith("fail2-"):
        if page == 1: out(200, [push("kevinpinscoe/private-x", f"{day}T15:00:00Z")] + filler(f"{day}T20:00:00Z", 99))
        fail(sc[6:])
    if sc == "short": out(200, [push("kevinpinscoe/private-x", f"{day}T15:00:00Z")] if page == 1 else [])
    if sc == "exact100":   # a full page, then an empty one: the normal end
        out(200, ([push("kevinpinscoe/private-x", f"{day}T15:00:00Z")] + filler(f"{day}T01:00:00Z", 99)) if page == 1 else [])
    if sc in ("cap-truncated", "cap-covered"):
        if page > 3: out(422, {"message": "In order to keep the API fast for everyone, pagination is limited for this resource."})
        t = "2000-01-01T00:00:00Z" if sc == "cap-covered" and page == 3 else f"{day}T23:00:00Z"
        out(200, ([push("kevinpinscoe/private-x", f"{day}T22:00:00Z")] if page == 1 else []) + filler(t, 100 - (page == 1)))
    # R2-2: the 300-event cap reached without a 422 -- three full pages, then an EMPTY page 4
    if sc in ("cap-empty4", "cap-empty4-covered"):
        if page > 3: out(200, [])
        t = "2000-01-01T00:00:00Z" if sc == "cap-empty4-covered" and page == 3 else f"{day}T23:00:00Z"
        out(200, ([push("kevinpinscoe/private-x", f"{day}T22:00:00Z")] if page == 1 else []) + filler(t, 100 - (page == 1)))
    # R2-2: capped feed whose only old event is an isolated, out-of-order one (mid-feed or last)
    if sc in ("cap-stray-mid", "cap-stray-end"):
        if page > 3: out(422, {"message": "In order to keep the API fast for everyone, pagination is limited for this resource."})
        evs = ([push("kevinpinscoe/private-x", f"{day}T22:00:00Z")] if page == 1 else []) + filler(f"{day}T23:00:00Z", 100 - (page == 1))
        stray = {"type": "WatchEvent", "created_at": "2000-01-01T00:00:00Z", "repo": {"name": "x/y"}}
        if sc == "cap-stray-mid" and page == 1: evs[50] = stray
        if sc == "cap-stray-end" and page == 3: evs[-1] = stray
        out(200, evs)
    # R2-2: incomplete AND no push found: page 1 has no PushEvent, page 2 fails
    if sc == "nopush-fail2":
        if page == 1: out(200, filler(f"{day}T20:00:00Z", 100))
        fail("500")
if path.startswith("/repos/kevinpinscoe/private-x/commits"):
    sc = os.environ.get("STUB_COMMITS", "ok")
    def one(i): return {"sha": f"abc{i:04d}fff", "commit": {"message": f"work {i}\nbody", "committer": {"date": f"{day}T15:00:00Z"}, "author": {"email": "k@example.invalid"}}}
    if sc == "ok": out(200, [one(1234)] if page == 1 else [])
    if sc == "fail1": out(500, {"message": "boom"})
    if sc == "fail2": out(200, [one(i) for i in range(100)]) if page == 1 else out(500, {"message": "boom"})
    if sc == "many": out(200, [one(i) for i in range(100)])
    if sc == "forbidden": out(403, {"message": "Resource not accessible by personal access token"})
out(404, {"message": "Not Found"})
STUB
chmod +x "$T/bin/gh"

brokered_dir() {  # brokered_dir <case> [hosts.yml content]: a Parzival-shaped runtime directory
  local x="$T/$1/xdg"; local r="$x/parzival/run-0123456789abcdef"
  mkdir -p "$r"; chmod 700 "$x" "$x/parzival" "$r"
  printf '%s\n' "${2:-$(printf 'github.com:\n    user: kevinpinscoe\n    git_protocol: https')}" > "$r/hosts.yml"
  echo "$r"
}
run_py() {  # run_py <case> [VAR=value ...]: runs the .py; leaves $T/<case>/{out,err,rc}
  local c="$1"; shift
  local d="$T/$c" day="${RUN_DAY:-$DAY}"; mkdir -p "$d/home" "$d/journal"
  env -i PATH=/usr/bin:/bin HOME="$d/home" XDG_RUNTIME_DIR="$d/xdg" JOURNAL_PATH="$d/journal" \
      GH_BIN="$T/bin/gh" STUB_DIR="$d" STUB_DAY="$day" BAO_READY_TIMEOUT=1 WHATDIDI_GH_TIMEOUT=2 "$@" \
      python3 -I "$PY" "$day" >"$d/out" 2>"$d/err"
  echo $? > "$d/rc"
  NOTE="$d/journal/ACCOMPLISHMENTS/${day:0:7}/git-work-for-$day.md"
  MARK="$d/home/.local/state/what-did-i-last-run.json"
}
mk() { python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get(sys.argv[2]))' "$MARK" "$1"; }
rc() { cat "$T/$1/rc"; }
gh_section() { sed -n '/### GitHub/,/### Gitea/p' "$NOTE"; }

echo "1. no brokered credential: fail closed, gh never run"
run_py nocred GH_TOKEN=should-not-be-used
check "exit status is non-zero" "$(rc nocred)" 1
has   "note says GitHub UNAVAILABLE" "GitHub UNAVAILABLE" "$NOTE"
lacks "note does not claim a quiet day for GitHub" "no commits" <(gh_section)
check "marker github_ok" "$(mk github_ok)" False
check "marker github_complete" "$(mk github_complete)" False
check "gh was never run" "$([ -e "$T/nocred/gh-calls" ] && echo ran || echo not-run)" not-run

echo "2. brokered credential: commits read, expiry and login recorded, no ambient settings reach gh"
run_py good GH_CONFIG_DIR="$(brokered_dir good)" GH_TOKEN=leak GITHUB_TOKEN=leak GH_HOST=evil.example INVOCATION_ID=abc123
check "exit status is 0" "$(rc good)" 0
has   "private commit is in the note" "abc1234" "$NOTE"
check "marker github_ok" "$(mk github_ok)" True
check "marker github_complete" "$(mk github_complete)" True
check "marker records the PAT expiry" "$(mk github_token_expires)" "2027-12-19 09:00:00 -0500"
check "marker records the GitHub login" "$(mk github_login)" kevinpinscoe
check "marker records the systemd invocation id" "$(mk invocation_id)" abc123
lacks "GH_TOKEN never reaches gh" "^GH_TOKEN=" <(cat "$T"/good/gh-env.*)
lacks "GITHUB_TOKEN never reaches gh" "^GITHUB_TOKEN=" <(cat "$T"/good/gh-env.*)
lacks "GH_HOST never reaches gh" "^GH_HOST=" <(cat "$T"/good/gh-env.*)
has   "gh runs with prompts disabled" "^GH_PROMPT_DISABLED=1" <(cat "$T"/good/gh-env.*)

echo "3. GitHub refuses the token: UNAVAILABLE, non-zero"
run_py revoked GH_CONFIG_DIR="$(brokered_dir revoked)" STUB_USER=401
check "exit status is non-zero" "$(rc revoked)" 1
has   "note names the authentication failure" "authentication failed" "$NOTE"
check "marker github_ok" "$(mk github_ok)" False

echo "4. only Parzival's brokered configuration is accepted (F5)"
mkdir -p "$T/home4/.config/gh"; chmod 700 "$T/home4/.config/gh"; echo "github.com: {}" > "$T/home4/.config/gh/hosts.yml"
run_py homecfg GH_CONFIG_DIR="$T/home4/.config/gh"
check "~/.config/gh refused" "$(rc homecfg)" 1
has   "reason: not a Parzival runtime directory" "not a Parzival exec runtime directory" "$T/homecfg/err"
check "~/.config/gh: gh never run" "$([ -e "$T/homecfg/gh-calls" ] && echo ran || echo not-run)" not-run
r=$(brokered_dir loose); chmod 755 "$r"
run_py loose GH_CONFIG_DIR="$r"
check "group/world-readable runtime directory refused" "$(rc loose)" 1
mkdir -p "$T/badname/xdg/parzival/notrun"; chmod 700 "$T/badname/xdg/parzival/notrun"
echo "github.com: {}" > "$T/badname/xdg/parzival/notrun/hosts.yml"
run_py badname GH_CONFIG_DIR="$T/badname/xdg/parzival/notrun"
check "directory not named run-<hex> refused" "$(rc badname)" 1
run_py twohosts GH_CONFIG_DIR="$(brokered_dir twohosts "$(printf 'github.com:\n    user: kevinpinscoe\nghe.example.com:\n    user: x')")"
check "hosts.yml with another host refused" "$(rc twohosts)" 1
has   "reason: github.com and nothing else" "github.com and nothing else" "$T/twohosts/err"
run_py otheruser GH_CONFIG_DIR="$(brokered_dir otheruser)" STUB_USER=other
check "/user is not kevinpinscoe: non-zero" "$(rc otheruser)" 1
has   "reason names the expected account" "expected 'kevinpinscoe'" "$NOTE"

echo "5. events feed page 1 fails: UNAVAILABLE"
for k in 500 rate timeout garbage; do
  run_py ev1-$k GH_CONFIG_DIR="$(brokered_dir ev1-$k)" STUB_EVENTS=fail1-$k
  check "page 1 $k: non-zero" "$(rc ev1-$k)" 1
  has   "page 1 $k: note names the events feed" "could not read the GitHub events feed" "$NOTE"
done

echo "6. events feed page 2 fails: INCOMPLETE, non-zero, page 1 kept (the reproduced defect)"
for k in 500 rate 429 timeout garbage; do
  run_py ev2-$k GH_CONFIG_DIR="$(brokered_dir ev2-$k)" STUB_EVENTS=fail2-$k
  check "page 2 $k: non-zero" "$(rc ev2-$k)" 1
  has   "page 2 $k: note says INCOMPLETE" "GitHub INCOMPLETE" "$NOTE"
  has   "page 2 $k: note names page 2" "events feed page 2 failed" "$NOTE"
  has   "page 2 $k: page 1's commit kept" "abc1234" "$NOTE"
  check "page 2 $k: marker github_complete" "$(mk github_complete)" False
done
has   "a rate limit is named as such" "rate limited" "$T/ev2-rate/err"
has   "a timeout is named as such" "timed out" "$T/ev2-timeout/err"

echo "7. normal pagination completion: complete, exit 0"
run_py exact100 GH_CONFIG_DIR="$(brokered_dir exact100)" STUB_EVENTS=exact100
check "full page then empty page: exit 0" "$(rc exact100)" 0
check "full page then empty page: complete" "$(mk github_complete)" True
run_py capcov GH_CONFIG_DIR="$(brokered_dir capcov)" STUB_EVENTS=cap-covered
check "300-event cap reaching back past the day: exit 0" "$(rc capcov)" 0
check "300-event cap reaching back past the day: complete" "$(mk github_complete)" True
check "the cap's HTTP 422 ended paging at page 4" "$(grep -c 'events?' "$T/capcov/gh-calls")" 4

echo "8. truncated results are never called complete"
run_py captrunc GH_CONFIG_DIR="$(brokered_dir captrunc)" STUB_EVENTS=cap-truncated
check "300-event cap not reaching the day's start: non-zero" "$(rc captrunc)" 1
has   "note says the feed was truncated" "events feed truncated" "$NOTE"
has   "what was read is kept" "abc1234" "$NOTE"
RUN_DAY=$OLD run_py old GH_CONFIG_DIR="$(brokered_dir old)"
check "a day older than 90 days: non-zero" "$(rc old)" 1
has   "note names the 90-day window" "last 90 days" "$NOTE"
run_py many GH_CONFIG_DIR="$(brokered_dir many)" STUB_COMMITS=many
check "more commits than the page cap: non-zero" "$(rc many)" 1
has   "note says the commit list was truncated" "list truncated" "$NOTE"
check "commits read before the cap are kept" "$(mk github_commits)" 1000

echo "8b. R2-2: coverage judged by events retrieved, not by a 422 or one stray event"
run_py e4 GH_CONFIG_DIR="$(brokered_dir e4)" STUB_EVENTS=cap-empty4
check "three full pages then an empty page, day not reached: non-zero" "$(rc e4)" 1
check "three full pages then an empty page: not complete" "$(mk github_complete)" False
has   "note says the feed was truncated at 300 events" "events feed truncated" "$NOTE"
has   "what was read is kept" "abc1234" "$NOTE"
run_py e4c GH_CONFIG_DIR="$(brokered_dir e4c)" STUB_EVENTS=cap-empty4-covered
check "three full pages then an empty page, reaching back past the day: exit 0" "$(rc e4c)" 0
check "three full pages then an empty page, reaching back: complete" "$(mk github_complete)" True
for k in mid end; do
  run_py stray-$k GH_CONFIG_DIR="$(brokered_dir stray-$k)" STUB_EVENTS=cap-stray-$k
  check "capped feed, one isolated old event ($k): non-zero" "$(rc stray-$k)" 1
  check "capped feed, one isolated old event ($k): not complete" "$(mk github_complete)" False
  has   "capped feed, one isolated old event ($k): truncation reported" "events feed truncated" "$NOTE"
done
run_py np GH_CONFIG_DIR="$(brokered_dir np)" STUB_EVENTS=nopush-fail2
check "incomplete with no commits found: non-zero" "$(rc np)" 1
has   "incomplete with no commits found: INCOMPLETE shown" "GitHub INCOMPLETE" "$NOTE"
if gh_section | grep -q 'no commits'; then bad "incomplete GitHub section still says 'no commits'"; else ok "incomplete GitHub section does not say 'no commits'"; fi
run_py np2 GH_CONFIG_DIR="$(brokered_dir np2)" STUB_COMMITS=forbidden
if gh_section | grep -q 'no commits'; then bad "commits denied: GitHub section still says 'no commits'"; else ok "commits denied: GitHub section does not say 'no commits'"; fi

echo "9. commits page 1 or page 2 fails, or permission is denied: INCOMPLETE, non-zero"
run_py c1 GH_CONFIG_DIR="$(brokered_dir c1)" STUB_COMMITS=fail1
check "commits page 1 fails: non-zero" "$(rc c1)" 1
has   "note names the repository and page" "kevinpinscoe/private-x: commits page 1 failed" "$NOTE"
check "marker github_ok (reachable)" "$(mk github_ok)" True
check "marker github_complete" "$(mk github_complete)" False
run_py c2 GH_CONFIG_DIR="$(brokered_dir c2)" STUB_COMMITS=fail2
check "commits page 2 fails: non-zero" "$(rc c2)" 1
has   "note names page 2" "commits page 2 failed" "$NOTE"
check "page 1's 100 commits kept" "$(mk github_commits)" 100
run_py c403 GH_CONFIG_DIR="$(brokered_dir c403)" STUB_COMMITS=forbidden
check "permission denied (HTTP 403, not a rate limit): non-zero" "$(rc c403)" 1
has   "note names the denial" "commits page 1 failed (HTTP 403)" "$NOTE"

echo "9b. brokered path: no ambient Gitea fallback (F5)"
mkdir -p "$T/gfb/home/.environment"; echo "ambient-session-token" > "$T/gfb/home/.environment/.vault-token"
printf '#!/bin/sh\necho "$*" >> "%s/bao-calls"; echo gitea-from-ambient\n' "$T/gfb" > "$T/bin/bao"; chmod +x "$T/bin/bao"
run_py gfb GH_CONFIG_DIR="$(brokered_dir gfb)" WHATDIDI_BROKERED=1 BAO_BIN="$T/bin/bao"
check "ambient OpenBao token never used for Gitea" "$([ -e "$T/gfb/bao-calls" ] && echo used || echo unused)" unused
check "Gitea reported unavailable instead" "$(mk gitea_ok)" False
has   "the refusal is logged" "not falling back to an ambient OpenBao token" "$T/gfb/err"

echo "10. macOS keeps its previous gh environment (F3)"
d="$T/mac"; mkdir -p "$d/home" "$d/journal"
env -i PATH=/usr/bin:/bin HOME="$d/home" JOURNAL_PATH="$d/journal" GH_BIN="$T/bin/gh" STUB_DIR="$d" \
    STUB_DAY="$DAY" BAO_READY_TIMEOUT=1 GH_TOKEN=mac-login-token GH_HOST=github.com STUB_EVENTS=fail2-500 \
    python3 -I -c "import sys,runpy,urllib.request;sys.platform='darwin';sys.argv=sys.argv[1:];runpy.run_path(sys.argv[0],run_name='__main__')" \
    "$PY" "$DAY" >"$d/out" 2>"$d/err"; echo $? > "$d/rc"
has   "macOS: GH_TOKEN still reaches gh" "^GH_TOKEN=mac-login-token" <(cat "$d"/gh-env.*)
has   "macOS: GH_HOST still reaches gh" "^GH_HOST=github.com" <(cat "$d"/gh-env.*)
lacks "macOS: no Linux-only GH_PROMPT_DISABLED" "^GH_PROMPT_DISABLED=" <(cat "$d"/gh-env.*)
check "macOS: no brokered GH_CONFIG_DIR needed, gh was run" "$([ -e "$d/gh-calls" ] && echo ran || echo not-run)" ran
check "macOS: an incomplete section still exits 0" "$(cat "$d/rc")" 0

echo "11. wrapper: dedicated AppRole on the GitHub exec only"
W="$T/w"; mkdir -p "$W/bin" "$W/home/.config/parzival"
printf '#!/bin/sh\necho Linux\n' > "$W/bin/uname"
cat > "$W/bin/parzival" <<'STUB'
#!/bin/sh
{ printf 'CALL'; printf ' %s' "$@"; printf '\n'; env | grep '^PARZIVAL_OPENBAO_AUTH=' || echo 'no-approle-env'; env | grep -c -E '^(GH_TOKEN|GH_HOST|GH_BIN)=' ; } >> "$STUB_LOG"
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do shift; done; shift; exec "$@"
STUB
printf '#!/bin/sh\nenv | grep -E "^(WHATDIDI_GITHUB_UNAVAILABLE|GITHUB_USER|WHATDIDI_BROKERED)=" | sort > "$STUB_LOG.py" ; exit 0\n' > "$W/bin/python3"
chmod +x "$W/bin/"*
env -i PATH="$W/bin:/usr/bin:/bin" HOME="$W/home" STUB_LOG="$W/log" GH_TOKEN=leak GH_HOST=x GH_BIN=/tmp/evil bash "$ROOT/what-did-i" yesterday >/dev/null 2>&1
has   "missing AppRole: GitHub reported unavailable" "not provisioned" "$W/log.py"
check "missing AppRole: one exec (Gitea only)" "$(grep -c '^CALL' "$W/log")" 1
check "GH_TOKEN, GH_HOST and GH_BIN removed before parzival" "$(sed -n 3p "$W/log")" 0
: > "$W/log"; : > "$W/log.py"
echo role > "$W/home/.config/parzival/what-did-i.role-id"; echo cred > "$W/home/.config/parzival/what-did-i.cred"
env -i PATH="$W/bin:/usr/bin:/bin" HOME="$W/home" STUB_LOG="$W/log" GITHUB_USER=attacker bash "$ROOT/what-did-i" yesterday >/dev/null 2>&1
check "provisioned: Gitea exec first" "$(sed -n 1p "$W/log" | cut -d' ' -f1-5)" "CALL exec --as what-did-i what-did-i-gitea"
check "provisioned: Gitea exec uses the default AppRole" "$(sed -n 2p "$W/log")" no-approle-env
check "provisioned: GitHub exec second" "$(sed -n 4p "$W/log" | cut -d' ' -f1-5)" "CALL exec --as what-did-i what-did-i-github"
check "provisioned: GitHub exec uses the dedicated AppRole" "$(sed -n 5p "$W/log")" PARZIVAL_OPENBAO_AUTH=approle
check "provisioned: no unavailable flag; GITHUB_USER forced; brokered" "$(cat "$W/log.py" | tr '\n' ' ')" "GITHUB_USER=kevinpinscoe WHATDIDI_BROKERED=1 "

echo "passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ]
