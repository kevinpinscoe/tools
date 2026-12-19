#!/usr/bin/env bash
# what-did-i-github.test.sh -- the GitHub half of what-did-i fails closed (KSA-358).
#
# Hermetic: HOME, JOURNAL_PATH and the run marker are in a temporary directory, gh is a stub that
# answers from fixtures and records its environment, and parzival is a stub that records its
# arguments. No network, no OpenBao, no real credential. Gitea is never reached because the empty
# HOME has no token. Linux only: the fail-closed rules apply to Linux, and macOS is unchanged.
# Usage: bash tests/what-did-i-github.test.sh
set -uo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$ROOT/what-did-i-accomplish-today.py"
[ "$(uname -s)" = Linux ] || { echo "skip: Linux only"; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1: got '$2', wanted '$3'"; fi; }
has()   { if grep -q -- "$2" "$3" 2>/dev/null; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1: '$2' not in $3"; fi; }
lacks() { if grep -q -- "$2" "$3" 2>/dev/null; then FAIL=$((FAIL+1)); echo "  FAIL $1: '$2' found in $3"; else PASS=$((PASS+1)); echo "  ok   $1"; fi; }

DAY=2026-12-18
# Stub gh: `api -i /user` answers per $STUB_USER (ok|401); events and commits per fixtures.
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
env > "$STUB_DIR/gh-env.$$"
echo "$*" >> "$STUB_DIR/gh-calls"
case "$*" in
  "api -i /user")
    if [ "$STUB_USER" = ok ]; then
      printf 'HTTP/2.0 200 OK\r\ngithub-authentication-token-expiration: 2027-12-19 09:00:00 -0500\r\n\r\n{"login":"kevinpinscoe"}'
      exit 0
    fi
    printf 'HTTP/2.0 401 Unauthorized\r\n\r\n{"message":"Bad credentials"}'; exit 1 ;;
  "api /users/kevinpinscoe/events?per_page=100&page=1")
    [ "$STUB_EVENTS" = fail ] && exit 1
    printf '[{"type":"PushEvent","created_at":"%sT15:00:00Z","repo":{"name":"kevinpinscoe/private-x"}}]' "$STUB_DAY"; exit 0 ;;
  "api /users/kevinpinscoe/events"*) printf '[]'; exit 0 ;;
  "api /repos/kevinpinscoe/private-x/commits"*)
    [ "$STUB_COMMITS" = fail ] && exit 1
    printf '[{"sha":"abc1234","message":"secret work","date":"%sT15:00:00Z","author":"k@example.invalid"}]' "$STUB_DAY"; exit 0 ;;
esac
exit 1
STUB
chmod +x "$T/bin/gh"

run_py() {  # run_py <case> [VAR=value ...] -- runs the .py; leaves $T/<case>/{out,err,rc}
  local c="$1"; shift
  local d="$T/$c"; mkdir -p "$d/home" "$d/journal"
  env -i PATH=/usr/bin:/bin HOME="$d/home" JOURNAL_PATH="$d/journal" GH_BIN="$T/bin/gh" \
      STUB_DIR="$d" STUB_DAY="$DAY" STUB_USER=ok STUB_EVENTS=ok STUB_COMMITS=ok \
      BAO_READY_TIMEOUT=1 "$@" \
      python3 -I "$PY" "$DAY" >"$d/out" 2>"$d/err"
  echo $? > "$d/rc"
  NOTE="$d/journal/ACCOMPLISHMENTS/${DAY:0:7}/git-work-for-$DAY.md"
  MARK="$d/home/.local/state/what-did-i-last-run.json"
}
brokered_dir() { mkdir -p "$T/broker-$1"; echo "github.com: {}" > "$T/broker-$1/hosts.yml"; echo "$T/broker-$1"; }
mk() { python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get(sys.argv[2]))' "$MARK" "$1"; }

echo "1. no brokered credential: fail closed, gh never run"
run_py nocred GH_TOKEN=should-not-be-used
check "exit status is non-zero" "$(cat "$T/nocred/rc")" 1
has   "note says GitHub UNAVAILABLE" "GitHub UNAVAILABLE" "$NOTE"
lacks "note does not claim a quiet day for GitHub" "no commits $DAY)\*$" <(sed -n '/### GitHub/,/### Gitea/p' "$NOTE")
check "marker github_ok" "$(mk github_ok)" False
check "marker github_complete" "$(mk github_complete)" False
check "gh was never run" "$([ -e "$T/nocred/gh-calls" ] && echo ran || echo not-run)" not-run

echo "2. brokered credential: commits read, expiry recorded, no token variables reach gh"
run_py good GH_CONFIG_DIR="$(brokered_dir good)" GH_TOKEN=leak GITHUB_TOKEN=leak
check "exit status is 0" "$(cat "$T/good/rc")" 0
has   "private commit is in the note" "abc1234" "$NOTE"
check "marker github_ok" "$(mk github_ok)" True
check "marker github_complete" "$(mk github_complete)" True
check "marker records the PAT expiry" "$(mk github_token_expires)" "2027-12-19 09:00:00 -0500"
lacks "GH_TOKEN never reaches gh" "^GH_TOKEN=" <(cat "$T"/good/gh-env.*)
lacks "GITHUB_TOKEN never reaches gh" "^GITHUB_TOKEN=" <(cat "$T"/good/gh-env.*)
has   "gh runs with prompts disabled" "^GH_PROMPT_DISABLED=1" <(cat "$T"/good/gh-env.*)

echo "3. GitHub refuses the token: UNAVAILABLE, non-zero"
run_py revoked GH_CONFIG_DIR="$(brokered_dir revoked)" STUB_USER=401
check "exit status is non-zero" "$(cat "$T/revoked/rc")" 1
has   "note names the authentication failure" "authentication failed" "$NOTE"
check "marker github_ok" "$(mk github_ok)" False

echo "4. GH_CONFIG_DIR pointing at ~/.config/gh is refused"
mkdir -p "$T/home4/.config/gh"; echo "github.com: {}" > "$T/home4/.config/gh/hosts.yml"
d="$T/homecfg"; mkdir -p "$d/journal"
env -i PATH=/usr/bin:/bin HOME="$T/home4" JOURNAL_PATH="$d/journal" GH_BIN="$T/bin/gh" STUB_DIR="$d" \
    STUB_DAY="$DAY" STUB_USER=ok BAO_READY_TIMEOUT=1 GH_CONFIG_DIR="$T/home4/.config/gh" \
    python3 -I "$PY" "$DAY" >/dev/null 2>"$d/err"; rc=$?
check "exit status is non-zero" "$rc" 1
has   "reason names ~/.config" "only a Parzival-rendered directory" "$d/err"
check "gh was never run" "$([ -e "$d/gh-calls" ] && echo ran || echo not-run)" not-run

echo "5. events feed unreadable: UNAVAILABLE"
run_py events GH_CONFIG_DIR="$(brokered_dir events)" STUB_EVENTS=fail
check "exit status is non-zero" "$(cat "$T/events/rc")" 1
has   "note names the events feed" "events feed" "$NOTE"

echo "6. one repository unreadable: INCOMPLETE, non-zero"
run_py commits GH_CONFIG_DIR="$(brokered_dir commits)" STUB_COMMITS=fail
check "exit status is non-zero" "$(cat "$T/commits/rc")" 1
has   "note names the unreadable repository" "kevinpinscoe/private-x" "$NOTE"
check "marker github_ok (reachable)" "$(mk github_ok)" True
check "marker github_complete" "$(mk github_complete)" False

echo "7. wrapper: dedicated AppRole on the GitHub exec only"
W="$T/w"; mkdir -p "$W/bin" "$W/home/.config/parzival"
printf '#!/bin/sh\necho Linux\n' > "$W/bin/uname"
cat > "$W/bin/parzival" <<'STUB'
#!/bin/sh
{ printf 'CALL'; printf ' %s' "$@"; printf '\n'; env | grep '^PARZIVAL_OPENBAO_AUTH=' || echo 'no-approle-env'; env | grep -c '^GH_TOKEN=' ; } >> "$STUB_LOG"
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do shift; done; shift; exec "$@"
STUB
printf '#!/bin/sh\nenv | grep "^WHATDIDI_GITHUB_UNAVAILABLE=" > "$STUB_LOG.py" ; exit 0\n' > "$W/bin/python3"
chmod +x "$W/bin/"*
env -i PATH="$W/bin:/usr/bin:/bin" HOME="$W/home" STUB_LOG="$W/log" GH_TOKEN=leak bash "$ROOT/what-did-i" yesterday >/dev/null 2>&1
has   "missing AppRole: GitHub reported unavailable" "not provisioned" "$W/log.py"
check "missing AppRole: one exec (Gitea only)" "$(grep -c '^CALL' "$W/log")" 1
check "GH_TOKEN removed before parzival" "$(sed -n 3p "$W/log")" 0
: > "$W/log"; : > "$W/log.py"
echo role > "$W/home/.config/parzival/what-did-i.role-id"; echo cred > "$W/home/.config/parzival/what-did-i.cred"
env -i PATH="$W/bin:/usr/bin:/bin" HOME="$W/home" STUB_LOG="$W/log" bash "$ROOT/what-did-i" yesterday >/dev/null 2>&1
check "provisioned: Gitea exec first" "$(sed -n 1p "$W/log" | cut -d' ' -f1-5)" "CALL exec --as what-did-i what-did-i-gitea"
check "provisioned: Gitea exec uses the default AppRole" "$(sed -n 2p "$W/log")" no-approle-env
check "provisioned: GitHub exec second" "$(sed -n 4p "$W/log" | cut -d' ' -f1-5)" "CALL exec --as what-did-i what-did-i-github"
check "provisioned: GitHub exec uses the dedicated AppRole" "$(sed -n 5p "$W/log")" PARZIVAL_OPENBAO_AUTH=approle
check "provisioned: no unavailable flag" "$(cat "$W/log.py")" ""

echo "passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ]
