#!/usr/bin/env bash
# what-did-i-github.test.sh -- the GitHub half of what-did-i: fail-closed credential handling
# (KSA-358) and repository discovery that does not depend on the Events API (KTA-131).
#
# Hermetic: HOME, XDG_RUNTIME_DIR, JOURNAL_PATH and the run marker are in a temporary directory,
# gh is a stub that answers `gh api -i` from scenarios and records its environment, and parzival
# is a stub that records its arguments. No network, no OpenBao, no real credential. Gitea is never
# reached because the empty HOME has no token.
#
# KSA-358 findings: F2 (every listing/activity/commits page is checked; failures, rate limits,
# timeouts and truncation are reported as INCOMPLETE, and what was read is kept), F3 (macOS keeps
# its inherited gh environment), F5 (only a Parzival runtime GH_CONFIG_DIR holding a github.com-only
# hosts.yml is accepted; /user must be kevinpinscoe; the marker carries the systemd invocation id).
# KTA-131: repositories come from /user/repos and their own /activity log; the events feed is a
# supplement whose failures are warnings; non-default branches, PR merges, force pushes, deleted
# branches, duplicates, author vs actor, pagination, rate limits and the request budget.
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

DAY=$(date -d yesterday +%F)
NEXT=$(date -d today +%F)
ANCIENT=$(date -d '400 days ago' +%F)   # beyond the repository activity log's one-year reach

# Stub gh, in Python: answers `gh api -i <path>` like gh does (status line, headers, blank line,
# body; non-zero exit on a non-2xx status). The default world is driven by STUB_* variables; a
# JSON world file (STUB_WORLD) describes the KTA-131 scenarios.
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env python3
import json, os, sys, time, urllib.parse
d = os.environ["STUB_DIR"]; day = os.environ["STUB_DAY"]
with open(f"{d}/gh-env.{os.getpid()}", "w") as fh:
    fh.write("".join(f"{k}={v}\n" for k, v in os.environ.items()))
with open(f"{d}/gh-calls", "a") as fh:
    fh.write(" ".join(sys.argv[1:]) + "\n")
def out(status, body, headers=()):
    reason = {200: "OK", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 422: "Unprocessable Entity",
              429: "Too Many Requests", 500: "Internal Server Error"}.get(status, "X")
    sys.stdout.write(f"HTTP/2.0 {status} {reason}\r\n" + "".join(f"{h}\r\n" for h in headers)
                     + "\r\n" + (body if isinstance(body, str) else json.dumps(body)))
    sys.exit(0 if status < 300 else 1)
def fail(kind):
    if kind == "500": out(500, {"message": "boom"})
    if kind == "rate": out(403, {"message": "API rate limit exceeded"}, ["x-ratelimit-remaining: 0"])
    if kind == "secondary": out(403, {"message": "You have exceeded a secondary rate limit."}, ["retry-after: 60"])
    if kind == "429": out(429, {"message": "slow down"})
    if kind == "timeout": time.sleep(5); out(200, [])
    if kind == "garbage": out(200, "not json")
    if kind == "422": out(422, {"message": "No commit found for SHA"})
    if kind == "409": out(409, {"message": "Git Repository is empty."})
    sys.exit(3)
if sys.argv[1:3] != ["api", "-i"]:
    sys.exit(2)
path = sys.argv[3]
u = urllib.parse.urlsplit(path); q = dict(urllib.parse.parse_qsl(u.query)); route = u.path
page = int(q.get("page", "1")); cursor = int(q.get("cursor", "0"))
world = json.load(open(os.environ["STUB_WORLD"])) if os.environ.get("STUB_WORLD") else None
def paged(pages, base):  # Link-header pagination, as GitHub does it, with a ?cursor=N marker
    kind = ((world or {}).get("fail") or {}).get(f"{route}#{cursor}")
    if kind: fail(kind)
    if os.environ.get("STUB_ENDLESS_REPOS") and route == "/user/repos":
        out(200, [], [f'link: <https://api.github.com{base}&cursor={cursor + 1}>; rel="next"'])
    hdr = []
    if cursor + 1 < len(pages):
        hdr = [f'link: <https://api.github.com{base}&cursor={cursor + 1}>; rel="next"']
    out(200, pages[cursor] if cursor < len(pages) else [], hdr)
def repo(rid, name, pushed, **kw):
    r = {"id": rid, "full_name": name, "private": True, "archived": False, "fork": False,
         "default_branch": "main", "pushed_at": pushed, "owner": {"login": name.split("/")[0]}}
    r.update(kw); return r
def commit(sha, login, date, msg):
    return {"sha": sha, "author": {"login": login},
            "commit": {"message": f"{msg}\nbody", "committer": {"date": date}, "author": {"email": "k@example.invalid"}}}
def push(repo_, t): return {"type": "PushEvent", "created_at": t, "repo": {"name": repo_}}
def filler(t, n): return [{"type": "WatchEvent", "created_at": t, "repo": {"name": "x/y"}}] * n
base = path.split("&cursor=")[0]

if path == "/user":
    u_ = os.environ.get("STUB_USER", "ok")
    if u_ == "401": out(401, {"message": "Bad credentials"})
    out(200, {"login": "someone-else" if u_ == "other" else "kevinpinscoe"},
        ["github-authentication-token-expiration: 2027-12-19 09:00:00 -0500"])

if world is not None:
    if route == "/user/repos": paged(world.get("repos", [[]]), base)
    if route.startswith("/users/kevinpinscoe/events"):
        kind = (world.get("fail") or {}).get("events")
        if kind: fail(kind)
        out(200, world.get("events", []) if page == 1 else [])
    parts = route.split("/")
    if len(parts) == 5 and parts[1] == "repos" and parts[4] == "activity":
        paged((world.get("activity") or {}).get(f"{parts[2]}/{parts[3]}", [[]]), base)
    if len(parts) == 5 and parts[1] == "repos" and parts[4] == "commits":
        name = f"{parts[2]}/{parts[3]}"; tip = q.get("sha", "")
        kind = (world.get("fail") or {}).get(f"commits:{name}:{tip}")
        if kind: fail(kind)
        rows = ((world.get("commits") or {}).get(name) or {}).get(tip, [])
        rows = [r for r in rows if r[1] == q.get("author", r[1])]
        out(200, [commit(*r) for r in rows] if page == 1 else [])
    if len(parts) == 4 and parts[1] == "repos":
        meta = (world.get("meta") or {}).get(f"{parts[2]}/{parts[3]}")
        if meta: out(200, meta)
    out(404, {"message": "Not Found"})

# ---- default world: kevinpinscoe/private-x pushed on the day, kevinpinscoe/stale untouched since 2020
privx = repo(1, "kevinpinscoe/private-x", f"{day}T15:00:00Z")
stale = repo(2, "kevinpinscoe/stale", "2020-01-01T00:00:00Z", private=False)
if route == "/user/repos":
    sc = os.environ.get("STUB_REPOS", "ok")
    if sc.startswith("fail1-") and cursor == 0: fail(sc[6:])
    if sc.startswith("fail2-") and cursor == 1: fail(sc[6:])
    if sc.startswith("fail2empty-") and cursor == 1: fail(sc[11:])
    if os.environ.get("STUB_ENDLESS_REPOS"): paged([], base)
    pages = [[privx, stale]]
    if sc.startswith("fail2-"): pages = [[privx, stale], []]
    if sc.startswith("fail2empty-"): pages = [[stale], []]
    paged(pages, base)
if path.startswith("/users/kevinpinscoe/events"):
    sc = os.environ.get("STUB_EVENTS", "short")
    if sc.startswith("fail1-"): fail(sc[6:])
    if sc.startswith("fail2-"):
        if page == 1: out(200, [push("kevinpinscoe/private-x", f"{day}T15:00:00Z")] + filler(f"{day}T20:00:00Z", 99))
        fail(sc[6:])
    if sc == "short": out(200, [push("kevinpinscoe/private-x", f"{day}T15:00:00Z")] if page == 1 else [])
    if sc == "none": out(200, [])
    if sc == "exact100":   # a full page, then an empty one: the normal end
        out(200, ([push("kevinpinscoe/private-x", f"{day}T15:00:00Z")] + filler(f"{day}T01:00:00Z", 99)) if page == 1 else [])
    if sc == "cap":        # 300 events, then GitHub's HTTP 422 past its cap
        if page > 3: out(422, {"message": "In order to keep the API fast for everyone, pagination is limited for this resource."})
        out(200, filler(f"{day}T23:00:00Z", 100))
if route == "/repos/kevinpinscoe/private-x/activity":
    sc = os.environ.get("STUB_ACTIVITY", "ok")
    if sc.startswith("fail1-"): fail(sc[6:])
    out(200, [{"activity_type": "push", "ref": "refs/heads/main", "before": "1" * 40, "after": "abc1234fff" + "0" * 30,
               "timestamp": f"{day}T15:00:00Z", "actor": {"login": "kevinpinscoe"}}])
if route == "/repos/kevinpinscoe/private-x/commits":
    sc = os.environ.get("STUB_COMMITS", "ok")
    def one(i): return {"sha": f"abc{i:04d}fff", "commit": {"message": f"work {i}\nbody", "committer": {"date": f"{day}T15:00:00Z"}, "author": {"email": "k@example.invalid"}}}
    if sc == "ok": out(200, [one(1234)] if page == 1 else [])
    if sc == "fail1": out(500, {"message": "boom"})
    if sc == "fail2": out(200, [one(i) for i in range(100)]) if page == 1 else out(500, {"message": "boom"})
    if sc == "many": out(200, [one(i + 100 * (page - 1)) for i in range(100)])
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

world() {  # world <case>: write the JSON on stdin as <case>'s STUB_WORLD; prints its path
  mkdir -p "$T/$1"; cat > "$T/$1/world.json"; echo "$T/$1/world.json"
}
calls() { cat "$T/$1/gh-calls" 2>/dev/null; }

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

echo "5. the events feed is only a supplement: its failure is a warning, coverage stays complete"
for k in 500 timeout garbage; do
  run_py ev1-$k GH_CONFIG_DIR="$(brokered_dir ev1-$k)" STUB_EVENTS=fail1-$k
  check "events page 1 $k: exit 0" "$(rc ev1-$k)" 0
  check "events page 1 $k: complete" "$(mk github_complete)" True
  has   "events page 1 $k: commit found through the listing" "abc1234" "$NOTE"
  has   "events page 1 $k: the note carries the warning" "Note: events feed page 1 could not be read" "$NOTE"
  lacks "events page 1 $k: not called INCOMPLETE" "GitHub INCOMPLETE" "$NOTE"
done
run_py ev2 GH_CONFIG_DIR="$(brokered_dir ev2)" STUB_EVENTS=fail2-500
check "events page 2 fails: exit 0, complete" "$(rc ev2) $(mk github_complete)" "0 True"
has   "events page 2 fails: warning names page 2" "events feed page 2 could not be read" "$NOTE"
run_py evnone GH_CONFIG_DIR="$(brokered_dir evnone)" STUB_EVENTS=none
check "no PushEvent at all: exit 0, complete" "$(rc evnone) $(mk github_complete)" "0 True"
has   "no PushEvent at all: the private commit is still found" "abc1234" "$NOTE"
run_py evrate GH_CONFIG_DIR="$(brokered_dir evrate)" STUB_EVENTS=fail1-rate
check "a rate limit on the events feed stops the run: non-zero" "$(rc evrate)" 1
check "a rate limit on the events feed: not complete" "$(mk github_complete)" False
has   "the later requests are named as not attempted" "not attempted: GitHub rate limited the run" "$NOTE"

echo "6. normal pagination completion: complete, exit 0"
run_py exact100 GH_CONFIG_DIR="$(brokered_dir exact100)" STUB_EVENTS=exact100
check "events: full page then empty page: exit 0, complete" "$(rc exact100) $(mk github_complete)" "0 True"
run_py cap GH_CONFIG_DIR="$(brokered_dir cap)" STUB_EVENTS=cap
check "events: the 300-event cap's HTTP 422 is a normal end: exit 0, complete" "$(rc cap) $(mk github_complete)" "0 True"
check "events: the cap's HTTP 422 ended paging at page 4" "$(grep -c 'events?' "$T/cap/gh-calls")" 4

echo "7. repository listing failures and truncation"
for k in 500 rate timeout garbage; do
  run_py rl1-$k GH_CONFIG_DIR="$(brokered_dir rl1-$k)" STUB_REPOS=fail1-$k
  check "listing page 1 $k: non-zero" "$(rc rl1-$k)" 1
  has   "listing page 1 $k: UNAVAILABLE, naming the listing" "could not list the repositories" "$NOTE"
  check "listing page 1 $k: marker github_ok" "$(mk github_ok)" False
done
for k in 500 429 timeout garbage; do
  run_py rl2-$k GH_CONFIG_DIR="$(brokered_dir rl2-$k)" STUB_REPOS=fail2-$k
  check "listing page 2 $k: non-zero" "$(rc rl2-$k)" 1
  has   "listing page 2 $k: INCOMPLETE, naming page 2" "repository listing page 2 failed" "$NOTE"
  check "listing page 2 $k: marker github_complete" "$(mk github_complete)" False
done
has   "listing page 2 500: page 1's commit kept" "abc1234" "$T/rl2-500/out"
has   "a rate limit is named as such" "rate limited" "$T/rl2-429/err"
has   "a timeout is named as such" "timed out" "$T/rl2-timeout/err"
run_py endless GH_CONFIG_DIR="$(brokered_dir endless)" STUB_ENDLESS_REPOS=1
check "listing that never ends: non-zero" "$(rc endless)" 1
has   "listing that never ends: reported truncated" "repository listing truncated after 30 pages" "$NOTE"
check "listing that never ends: bounded at 30 listing requests" "$(grep -c '/user/repos' "$T/endless/gh-calls")" 30

echo "8. activity and commit truncation, the one-year activity reach, and never 'no commits' when incomplete"
for k in 500 timeout garbage; do
  run_py act1-$k GH_CONFIG_DIR="$(brokered_dir act1-$k)" STUB_ACTIVITY=fail1-$k
  check "activity page 1 $k: non-zero" "$(rc act1-$k)" 1
  has   "activity page 1 $k: INCOMPLETE, naming the repository" "kevinpinscoe/private-x: activity page 1 failed" "$NOTE"
  has   "activity page 1 $k: default branch still read, commit kept" "abc1234" "$NOTE"
done
run_py many GH_CONFIG_DIR="$(brokered_dir many)" STUB_COMMITS=many
check "more commits than the page cap: non-zero" "$(rc many)" 1
has   "note says the commit list was truncated" "list truncated" "$NOTE"
check "commits read before the cap are kept" "$(mk github_commits)" 1000
RUN_DAY=$ANCIENT run_py ancient GH_CONFIG_DIR="$(brokered_dir ancient)"
check "a day beyond the activity log's year: non-zero" "$(rc ancient)" 1
has   "note names the one-year reach" "activity covers only the past year" "$NOTE"
run_py np GH_CONFIG_DIR="$(brokered_dir np)" STUB_REPOS=fail2empty-500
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
    STUB_DAY="$DAY" BAO_READY_TIMEOUT=1 GH_TOKEN=mac-login-token GH_HOST=github.com STUB_COMMITS=fail1 \
    python3 -I -c "import sys,runpy,urllib.request;sys.platform='darwin';sys.argv=sys.argv[1:];runpy.run_path(sys.argv[0],run_name='__main__')" \
    "$PY" "$DAY" >"$d/out" 2>"$d/err"; echo $? > "$d/rc"
has   "macOS: GH_TOKEN still reaches gh" "^GH_TOKEN=mac-login-token" <(cat "$d"/gh-env.*)
has   "macOS: GH_HOST still reaches gh" "^GH_HOST=github.com" <(cat "$d"/gh-env.*)
lacks "macOS: no Linux-only GH_PROMPT_DISABLED" "^GH_PROMPT_DISABLED=" <(cat "$d"/gh-env.*)
check "macOS: no brokered GH_CONFIG_DIR needed, gh was run" "$([ -e "$d/gh-calls" ] && echo ran || echo not-run)" ran
has   "macOS: the repository listing is used there too" "/user/repos" "$d/gh-calls"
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

# ------------------------------------------------------------------------------------------------
# KTA-131 scenarios. A JSON world gives the listing (pages), activity (pages per repository),
# commits per repository and tip as [sha, author login, committer date, message], repository
# metadata for /repos/<name>, events, and failures keyed "<route>#<page index>" or
# "commits:<repo>:<tip>".
D="${DAY}T15:00:00Z"; P="${DAY}T16:00:00Z"

echo "12. the KSA-358 fixture: a private repository found with no PushEvent at all"
W=$(world fixture <<EOF
{"repos": [[{"id": 5, "full_name": "kevinpinscoe/git.kevininscoe.com", "private": true, "default_branch": "main",
             "pushed_at": "$P", "owner": {"login": "kevinpinscoe"}}]],
 "events": [],
 "activity": {"kevinpinscoe/git.kevininscoe.com": [[{"activity_type": "push", "ref": "refs/heads/main",
              "before": "4c4385f0000000000000000000000000000000000", "after": "5b997eb433666e4d5e6704fd6cb4f534e70a1bb8",
              "timestamp": "$P", "actor": {"login": "kevinpinscoe"}}]]},
 "commits": {"kevinpinscoe/git.kevininscoe.com": {"main": [["5b997eb433666e4d5e6704fd6cb4f534e70a1bb8", "kevinpinscoe", "$D", "private fixture"]]}}}
EOF
)
run_py fixture GH_CONFIG_DIR="$(brokered_dir fixture)" STUB_WORLD="$W"
check "fixture: exit 0, complete" "$(rc fixture) $(mk github_complete)" "0 True"
if gh_section | grep -q -x -F '#### kevinpinscoe/git.kevininscoe.com'; then ok "fixture: repository heading in the GitHub section"; else bad "fixture: no repository heading in the GitHub section"; fi
if gh_section | grep -q '`5b997eb` private fixture'; then ok "fixture: 5b997eb listed under it"; else bad "fixture: 5b997eb not listed"; fi
has   "fixture: discovered through the listing (stderr)" "GitHub: kevinpinscoe/git.kevininscoe.com (listing" "$T/fixture/err"
has   "fixture: discovery summary on stderr" "GitHub discovery: 1 repositories listed; 1 pushed since" "$T/fixture/err"
check "fixture: marker records the source" "$(mk github_repos_checked)" "['kevinpinscoe/git.kevininscoe.com (listing)']"
check "fixture: marker records the discovery method" "$(mk github_discovery)" repository-listing+activity

echo "13. a newly created repository, a non-default branch, a PR merge, duplicates, author vs actor"
W=$(world branches <<EOF
{"repos": [[{"id": 20, "full_name": "kevinpinscoe/brand-new", "private": false, "default_branch": "main", "created_at": "$D",
             "pushed_at": "$P", "owner": {"login": "kevinpinscoe"}},
            {"id": 21, "full_name": "kevinpinscoe/busy", "private": true, "default_branch": "main",
             "pushed_at": "$P", "owner": {"login": "kevinpinscoe"}}]],
 "activity": {
   "kevinpinscoe/brand-new": [[{"activity_type": "branch_creation", "ref": "refs/heads/main", "before": "0000000000000000000000000000000000000000",
                               "after": "aaaa111000000000000000000000000000000000", "timestamp": "$D", "actor": {"login": "kevinpinscoe"}}]],
   "kevinpinscoe/busy": [[
     {"activity_type": "pr_merge", "ref": "refs/heads/main", "before": "1111111000000000000000000000000000000000", "after": "eeee555000000000000000000000000000000000", "timestamp": "$P", "actor": {"login": "kevinpinscoe"}},
     {"activity_type": "push", "ref": "refs/heads/claude/agent-task", "before": "2222222000000000000000000000000000000000", "after": "bbbb222000000000000000000000000000000000", "timestamp": "$D", "actor": {"login": "claude[bot]"}},
     {"activity_type": "push", "ref": "refs/heads/claude/agent-task", "before": "3333333000000000000000000000000000000000", "after": "cccc333000000000000000000000000000000000", "timestamp": "${DAY}T14:00:00Z", "actor": {"login": "kevinpinscoe"}},
     {"activity_type": "push", "ref": "refs/heads/feature", "before": "4444444000000000000000000000000000000000", "after": "dddd444000000000000000000000000000000000", "timestamp": "${DAY}T13:00:00Z", "actor": {"login": "kevinpinscoe"}}]]},
 "commits": {
   "kevinpinscoe/brand-new": {"main": [["aaaa111000000000000000000000000000000000", "kevinpinscoe", "$D", "first commit"]]},
   "kevinpinscoe/busy": {
     "main": [["eeee555000000000000000000000000000000000", "kevinpinscoe", "$P", "Merge pull request 7"],
              ["dup0000000000000000000000000000000000000", "kevinpinscoe", "${DAY}T12:00:00Z", "shared commit"],
              ["0ther00000000000000000000000000000000000", "someone-else", "${DAY}T11:00:00Z", "not mine"]],
     "bbbb222000000000000000000000000000000000": [["bbbb222000000000000000000000000000000000", "kevinpinscoe", "$D", "agent branch work"],
                                                  ["dup0000000000000000000000000000000000000", "kevinpinscoe", "${DAY}T12:00:00Z", "shared commit"]],
     "dddd444000000000000000000000000000000000": [["dup0000000000000000000000000000000000000", "kevinpinscoe", "${DAY}T12:00:00Z", "shared commit"]]}}}
EOF
)
run_py branches GH_CONFIG_DIR="$(brokered_dir branches)" STUB_WORLD="$W"
check "branches: exit 0, complete" "$(rc branches) $(mk github_complete)" "0 True"
has   "new repository: its first commit is reported" "`aaaa111` first commit" "$NOTE"
has   "non-default branch: the agent branch's commit is reported" "`bbbb222` agent branch work" "$NOTE"
has   "PR merge: the merge commit is reported" "`eeee555` Merge pull request 7" "$NOTE"
check "duplicate across three branches: reported once" "$(grep -c '`dup0000` shared commit' "$NOTE")" 1
lacks "another author's commit is not reported" "not mine" "$NOTE"
check "pushed by an agent, authored by Kevin: counted (4 distinct commits in 2 repositories)" "$(mk github_commits)" 4
has   "commits are asked for by author kevinpinscoe" "author=kevinpinscoe" "$T/branches/gh-calls"
lacks "the superseded agent-branch tip is not read twice" "sha=cccc333" "$T/branches/gh-calls"
has   "the newest agent-branch tip is read" "sha=bbbb222" "$T/branches/gh-calls"
check "the default branch is read by name once per repository" "$(grep -c 'busy/commits?sha=main' "$T/branches/gh-calls")" 1
has   "UTC day bounds are passed to the commits API" "since=${DAY}T00:00:00Z&until=${NEXT}T00:00:00Z" "$T/branches/gh-calls"

echo "14. force push and deleted branch: the tips they left behind are read; a vanished tip is a warning"
W=$(world rewrite <<EOF
{"repos": [[{"id": 30, "full_name": "kevinpinscoe/rewrite", "private": true, "default_branch": "main",
             "pushed_at": "$P", "owner": {"login": "kevinpinscoe"}}]],
 "activity": {"kevinpinscoe/rewrite": [[
   {"activity_type": "force_push", "ref": "refs/heads/topic", "before": "f01d000000000000000000000000000000000000", "after": "f2e3000000000000000000000000000000000000", "timestamp": "$P", "actor": {"login": "kevinpinscoe"}},
   {"activity_type": "branch_deletion", "ref": "refs/heads/gone", "before": "9de1000000000000000000000000000000000000", "after": "0000000000000000000000000000000000000000", "timestamp": "$D", "actor": {"login": "kevinpinscoe"}},
   {"activity_type": "force_push", "ref": "refs/heads/lost", "before": "dead000000000000000000000000000000000000", "after": "beef000000000000000000000000000000000000", "timestamp": "$D", "actor": {"login": "kevinpinscoe"}}]]},
 "commits": {"kevinpinscoe/rewrite": {
   "f01d000000000000000000000000000000000000": [["f01d000000000000000000000000000000000000", "kevinpinscoe", "$D", "before the force push"]],
   "f2e3000000000000000000000000000000000000": [["f2e3000000000000000000000000000000000000", "kevinpinscoe", "$P", "after the force push"]],
   "9de1000000000000000000000000000000000000": [["9de1000000000000000000000000000000000000", "kevinpinscoe", "$D", "on a deleted branch"]]}},
 "fail": {"commits:kevinpinscoe/rewrite:dead000000000000000000000000000000000000": "422"}}
EOF
)
run_py rewrite GH_CONFIG_DIR="$(brokered_dir rewrite)" STUB_WORLD="$W"
check "rewrite: exit 0, complete (a vanished tip is not a coverage gap)" "$(rc rewrite) $(mk github_complete)" "0 True"
has   "force push: the commit before it is reported" "`f01d000` before the force push" "$NOTE"
has   "force push: the commit after it is reported" "`f2e3000` after the force push" "$NOTE"
has   "deleted branch: its commit is reported" "`9de1000` on a deleted branch" "$NOTE"
has   "vanished tip: a warning in the note" "is no longer on GitHub" "$NOTE"

echo "15. pagination: the repository listing and the activity log, through Link headers"
W=$(world paging <<EOF
{"repos": [[{"id": 40, "full_name": "kevinpinscoe/page-one", "private": false, "default_branch": "main", "pushed_at": "2020-01-01T00:00:00Z", "owner": {"login": "kevinpinscoe"}}],
           [{"id": 41, "full_name": "kevinpinscoe/page-two", "private": true, "default_branch": "main", "pushed_at": "$P", "owner": {"login": "kevinpinscoe"}}]],
 "activity": {"kevinpinscoe/page-two": [
   [{"activity_type": "branch_creation", "ref": "refs/heads/other", "before": "0000000000000000000000000000000000000000", "after": "0001000000000000000000000000000000000000", "timestamp": "$P", "actor": {"login": "kevinpinscoe"}}],
   [{"activity_type": "push", "ref": "refs/heads/late", "before": "0002000000000000000000000000000000000000", "after": "1a7e000000000000000000000000000000000000", "timestamp": "$D", "actor": {"login": "kevinpinscoe"}}]]},
 "commits": {"kevinpinscoe/page-two": {"1a7e000000000000000000000000000000000000": [["1a7e000000000000000000000000000000000000", "kevinpinscoe", "$D", "found on activity page two"]]}}}
EOF
)
run_py paging GH_CONFIG_DIR="$(brokered_dir paging)" STUB_WORLD="$W"
check "paging: exit 0, complete" "$(rc paging) $(mk github_complete)" "0 True"
has   "a repository on listing page 2 is found" "#### kevinpinscoe/page-two" "$NOTE"
has   "a push on activity page 2 is found" "`1a7e000` found on activity page two" "$NOTE"
check "listing read in 2 requests" "$(grep -c '/user/repos' "$T/paging/gh-calls")" 2
check "activity read in 2 requests" "$(grep -c 'page-two/activity' "$T/paging/gh-calls")" 2
cp "$W" "$T/paging/w2.json"; python3 - "$T/paging/w2.json" <<'PY'
import json, sys; w = json.load(open(sys.argv[1])); w["fail"] = {"/repos/kevinpinscoe/page-two/activity#1": "500"}; json.dump(w, open(sys.argv[1], "w"))
PY
run_py paging-fail GH_CONFIG_DIR="$(brokered_dir paging-fail)" STUB_WORLD="$T/paging/w2.json"
check "activity page 2 fails: non-zero, not complete" "$(rc paging-fail) $(mk github_complete)" "1 False"
has   "activity page 2 fails: named" "kevinpinscoe/page-two: activity page 2 failed" "$NOTE"

echo "16. rate limits and the request budget stop the run and say so"
W=$(world secondary <<EOF
{"repos": [[{"id": 50, "full_name": "kevinpinscoe/a-first", "private": true, "default_branch": "main", "pushed_at": "$P", "owner": {"login": "kevinpinscoe"}},
            {"id": 51, "full_name": "kevinpinscoe/b-second", "private": true, "default_branch": "main", "pushed_at": "$P", "owner": {"login": "kevinpinscoe"}}]],
 "fail": {"/repos/kevinpinscoe/a-first/activity#0": "secondary"}}
EOF
)
run_py secondary GH_CONFIG_DIR="$(brokered_dir secondary)" STUB_WORLD="$W"
check "secondary rate limit: non-zero, not complete" "$(rc secondary) $(mk github_complete)" "1 False"
has   "secondary rate limit: named" "rate limited (HTTP 403)" "$NOTE"
lacks "after the rate limit, no further request is made" "b-second" "$T/secondary/gh-calls"
has   "the repository not read is named" "kevinpinscoe/b-second" "$NOTE"
run_py budget GH_CONFIG_DIR="$(brokered_dir budget)" WHATDIDI_GH_MAX_REQUESTS=3
check "request budget used up: non-zero, not complete" "$(rc budget) $(mk github_complete)" "1 False"
has   "request budget used up: named" "request budget (3) was used up" "$NOTE"
check "request budget: exactly 3 requests made" "$(wc -l < "$T/budget/gh-calls")" 3

echo "17. renamed, deleted, archived and not-owned repositories"
W=$(world lifecycle <<EOF
{"repos": [[{"id": 60, "full_name": "kevinpinscoe/new-name", "private": false, "default_branch": "main", "pushed_at": "$P", "owner": {"login": "kevinpinscoe"}},
            {"id": 61, "full_name": "kevinpinscoe/archived", "private": false, "archived": true, "default_branch": "main", "pushed_at": "$D", "owner": {"login": "kevinpinscoe"}},
            {"id": 65, "full_name": "kevinpinscoe/empty-new", "private": true, "default_branch": "main", "pushed_at": "$D", "owner": {"login": "kevinpinscoe"}},
            {"id": 62, "full_name": "kevinpinscoe/listed-quiet", "private": false, "default_branch": "main", "pushed_at": "2020-01-01T00:00:00Z", "owner": {"login": "kevinpinscoe"}}]],
 "events": [{"type": "PushEvent", "created_at": "$D", "repo": {"id": 60, "name": "kevinpinscoe/old-name"}},
            {"type": "PushEvent", "created_at": "$D", "repo": {"id": 63, "name": "kevinpinscoe/gone"}},
            {"type": "PushEvent", "created_at": "$D", "repo": {"id": 64, "name": "upstream/project"}},
            {"type": "PushEvent", "created_at": "$D", "repo": {"id": 62, "name": "kevinpinscoe/listed-quiet"}}],
 "fail": {"commits:kevinpinscoe/empty-new:main": "409"},
 "meta": {"upstream/project": {"id": 64, "full_name": "upstream/project", "default_branch": "trunk", "pushed_at": "$D", "owner": {"login": "upstream"}}},
 "commits": {"kevinpinscoe/new-name": {"main": [["4e40000000000000000000000000000000000000", "kevinpinscoe", "$D", "after the rename"]]},
             "kevinpinscoe/archived": {"main": [["a4c0000000000000000000000000000000000000", "kevinpinscoe", "$D", "before archiving"]]},
             "upstream/project": {"trunk": [["0b5e000000000000000000000000000000000000", "kevinpinscoe", "$D", "upstream contribution"]]}}}
EOF
)
run_py lifecycle GH_CONFIG_DIR="$(brokered_dir lifecycle)" STUB_WORLD="$W"
check "lifecycle: exit 0, complete" "$(rc lifecycle) $(mk github_complete)" "0 True"
has   "renamed: reported under its new name" "#### kevinpinscoe/new-name" "$NOTE"
lacks "renamed: never read under its old name" "old-name" "$T/lifecycle/gh-calls"
has   "archived: still read" "`a4c0000` before archiving" "$NOTE"
has   "deleted: a warning, not a gap" "kevinpinscoe/gone: named by the events feed but not readable" "$NOTE"
has   "not owned, reached through the events feed: read" "`0b5e000` upstream contribution" "$NOTE"
has   "not owned: its source is recorded" "upstream/project (events feed" "$T/lifecycle/err"
has   "an empty new repository (HTTP 409) is read without a gap or a warning" "kevinpinscoe/empty-new/commits" "$T/lifecycle/gh-calls"
lacks "an empty new repository: no warning" "empty-new" "$NOTE"
lacks "listed but not pushed since the day began: not read, even when the feed names it" "listed-quiet/activity" "$T/lifecycle/gh-calls"

echo "18. bounded request volume: only repositories pushed since the day began are read"
run_py volume GH_CONFIG_DIR="$(brokered_dir volume)"
check "volume: exit 0, complete" "$(rc volume) $(mk github_complete)" "0 True"
lacks "the untouched repository is never read" "kevinpinscoe/stale/" "$T/volume/gh-calls"
check "five requests: /user, listing, events, activity, commits" "$(wc -l < "$T/volume/gh-calls")" 5
check "the marker records the request count" "$(mk github_requests)" 5

echo "passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ]
