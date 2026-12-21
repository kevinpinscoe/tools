#!/usr/bin/env bash
# what-did-i-acceptance.sh -- KTA-131 live acceptance: the installed what-did-i finds GitHub activity
# without depending on the Events API.
#
# Why Kevin runs it, not an AI: the what-did-i Parzival rule (rule 56) carries deny_agents, so it
# is refused in an AI session by design, and starting the system units needs sudo. Run it in your
# own terminal pane, NOT with "! bash". It reports; Kevin decides acceptance.
#
# What it does (read-only on GitHub: no write probe, no test commit):
#   P  preconditions: ~/tools carries the KTA-131 consumer, the AppRole files and the policy rule.
#   A  fixture: runs the installed `~/tools/what-did-i 2026-12-20` in this terminal and checks the
#      private commit kevinpinscoe/git.kevininscoe.com @ 5b997eb is in the GitHub section, found
#      through the repository listing, with coverage complete. GitHub never published that push's
#      PushEvent; A5 shows whether the events feed holds it now (information only).
#   B  the real job: `sudo -A systemctl start what-did-i.service` (yesterday's note, no TTY) must be
#      a new, successful execution whose marker and journal are its own, with GitHub and Gitea
#      complete. Its journal is cross-checked against an independent read with the same workload
#      credential (its own parzival exec, its own jq): every commit that read finds must be in the
#      journal. Private-repository activity in the journal is PASS when yesterday had some, and
#      PENDING otherwise (no artificial push is made).
#   C  audit: every Parzival and OpenBao read of the PAT in the window is by identity/AppRole
#      what-did-i; nothing is denied.
#   D  disclosure and cleanup: no token pattern in the journal, notes, marker or evidence;
#      ~/.config/gh unchanged; no Parzival runtime directory left behind.
#   E  monitoring: check-what-did-i, check-github-token-expiry and check-openbao-audit pass.
#   F  the hermetic suites pass.
# Notes it regenerates (the fixture day's and yesterday's) and the run marker are backed up into
# the evidence directory first. No 1Password, no bao-breakglass, no change to any unit or policy.
#
# Usage: bash ~/tools/tests/what-did-i-acceptance.sh
# Exit: 0 ACCEPTED, 1 FAILED, 3 PENDING (everything else passed; private activity not yet seen).
set -uo pipefail

FIX_REPO=kevinpinscoe/git.kevininscoe.com
FIX_SHA=5b997eb433666e4d5e6704fd6cb4f534e70a1bb8
FIX_DAY=2026-12-20
OWNER=kevinpinscoe
TOKEN_RE='(github_pat_[A-Za-z0-9_]{20,}|gh[pousr]_[A-Za-z0-9]{30,})'

# ---- inner part: the independent read, inside its own Parzival exec ----------------------------
# Prints "repo<TAB>private<TAB>sha" for every commit by OWNER in [since, until) on the default
# branch or the newest tip of any ref the repository's activity log shows updated since `since`.
if [ "${1:-}" = --independent ]; then
  since="$2"; until="$3"
  unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_HOST
  export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 NO_COLOR=1
  case "$(realpath "${GH_CONFIG_DIR:-/nonexistent}" 2>/dev/null)" in
    "/run/user/$(id -u)/parzival/run-"*|"/dev/shm/parzival-$(id -u)/run-"*) ;;
    *) echo "ERROR GH_CONFIG_DIR is not a Parzival runtime directory"; exit 1 ;;
  esac
  gh=/usr/bin/gh
  repos=$($gh api --paginate --slurp "/user/repos?per_page=100&visibility=all&affiliation=owner,collaborator,organization_member") \
    || { echo "ERROR repository listing"; exit 1; }
  jq -r --arg s "$since" 'add | .[] | select((.pushed_at // "") >= $s) | "\(.full_name)\t\(.private)\t\(.default_branch)"' <<<"$repos" |
  while IFS=$'\t' read -r repo priv branch; do
    tips=("$branch")
    if act=$($gh api --paginate --slurp "/repos/$repo/activity?time_period=month&per_page=100" 2>/dev/null); then
      while IFS= read -r t; do tips+=("$t"); done < <(jq -r --arg s "$since" --arg b "refs/heads/$branch" '
        add | map(select(.timestamp >= $s and .after != "0000000000000000000000000000000000000000" and .ref != $b))
        | group_by(.ref) | map(max_by(.timestamp).after) | .[]' <<<"$act")
    else
      echo "ERROR $repo activity"
    fi
    for tip in "${tips[@]}"; do
      $gh api --paginate "/repos/$repo/commits?sha=$tip&since=$since&until=$until&author=$OWNER&per_page=100" \
        --jq ".[] | \"$repo\t$priv\t\(.sha)\"" 2>/dev/null || echo "ERROR $repo commits $tip"
    done
  done | sort -u
  exit 0
fi

# ---- outer part ----------------------------------------------------------------------------------
[ "$(id -un)" = kinscoe ] || { echo "run as kinscoe" >&2; exit 2; }
if [ -n "${CLAUDECODE:-}${CLAUDE_CODE_SESSION_ID:-}" ]; then
  echo "This is an AI session (deny_agents would refuse it). Run it in your own terminal pane." >&2; exit 2
fi
for c in jq parzival sudo systemctl journalctl /usr/bin/gh; do
  command -v "$c" >/dev/null || { echo "missing: $c" >&2; exit 2; }
done

CFG="${PARZIVAL_CONFIG_HOME:-$HOME/.config/parzival}"
AUDIT="$HOME/.local/state/parzival/audit.log"
MARKER="$HOME/.local/state/what-did-i-last-run.json"
NOTES="$HOME/Journal/personal-journal/personal-journal/ACCOMPLISHMENTS"
BAO_AUDIT=/home/containers/openbao/logs/audit.log
UIDN=$(id -u); RUNDIRS=("/run/user/$UIDN/parzival" "/dev/shm/parzival-$UIDN")
YESTERDAY=$(date -d yesterday +%F)
EVID="$HOME/evidence/KTA-131/$(date -u +%Y%m%dT%H%M%SZ)-acceptance"
mkdir -p "$EVID"; chmod 700 "$EVID"
note_for() { echo "$NOTES/${1:0:7}/git-work-for-$1.md"; }
gh_section() { awk '/^### GitHub/{f=1; next} f && /^### /{exit} f' "$1"; }

PASS=0; FAIL=0; PEND=0
rec()  { echo "$1 $2"; echo "$1 $2" >> "$EVID/results.txt"; }
pass() { PASS=$((PASS+1)); rec PASS "$*"; }
fail() { FAIL=$((FAIL+1)); rec FAIL "$*"; }
pend() { PEND=$((PEND+1)); rec PENDING "$*"; }
info() { rec INFO "$*"; }
finish() {
  echo
  echo "passed: $PASS   failed: $FAIL   pending: $PEND   evidence: ${EVID/#$HOME/\~}"
  if [ "$FAIL" -gt 0 ]; then echo "VERDICT: FAILED"; exit 1; fi
  if [ "$PEND" -gt 0 ]; then echo "VERDICT: PENDING -- acceptance is not complete"; exit 3; fi
  echo "VERDICT: ACCEPTED"; exit 0
}
independent() {  # independent <since> <until> <outfile>: the second read, its own exec
  env -u BAO_TOKEN -u GH_TOKEN -u GITHUB_TOKEN -u GH_CONFIG_DIR \
    PARZIVAL_OPENBAO_AUTH=approle \
    PARZIVAL_OPENBAO_ROLE_ID="$(cat "$CFG/what-did-i.role-id")" \
    PARZIVAL_OPENBAO_SECRET_ID_PROVIDER=systemd-creds-user \
    PARZIVAL_OPENBAO_SECRET_ID_FILE="$CFG/what-did-i.cred" \
    PARZIVAL_OPENBAO_SECRET_ID_NAME=what-did-i \
    parzival exec --as what-did-i what-did-i-github -- bash "$0" --independent "$1" "$2" > "$3" 2>> "$EVID/independent.stderr.txt"
}

echo "KTA-131 acceptance: what-did-i GitHub discovery without the Events API. Evidence: ${EVID/#$HOME/\~}"
echo "Runs what-did-i $FIX_DAY here, then starts what-did-i.service and the monitoring units with sudo -A."

# ---- P. preconditions ---------------------------------------------------------------------------
pre=1
grep -q 'github_repos_checked' "$HOME/tools/what-did-i-accomplish-today.py" \
  && pass "P  ~/tools has the KTA-131 consumer ($(git -C "$HOME/tools" rev-parse --short HEAD))" \
  || { fail "P  ~/tools is not at the KTA-131 consumer (merge, then git -C ~/tools pull --ff-only)"; pre=0; }
for f in "$CFG/what-did-i.role-id" "$CFG/what-did-i.cred" "$CFG/profiles/what-did-i-github.json"; do
  [ -f "$f" ] && pass "P  present: ${f/#$HOME/\~}" || { fail "P  missing: ${f/#$HOME/\~}"; pre=0; }
done
jq -e '.rules[] | select(.identities == ["what-did-i"] and .secrets == ["bao:app/what-did-i-github#token"]
       and .modes == ["exec"] and .deny_agents == true and .allow == true)' "$CFG/policy.json" >/dev/null \
  && pass "P  deployed policy has the KSA-358 rule, unchanged" || { fail "P  deployed policy lacks the KSA-358 rule"; pre=0; }
[ "$pre" = 1 ] || { echo "Preconditions failed; nothing was run."; finish; }

# ---- snapshot and backups ------------------------------------------------------------------------
snap_runs() { local d; for d in "${RUNDIRS[@]}"; do [ -d "$d" ] && find "$d" -mindepth 1 -maxdepth 1 -name 'run-*' -printf '%p\n'; done | sort; }
snap_gh() { if [ -d "$HOME/.config/gh" ]; then find "$HOME/.config/gh" -type f -printf '%P %s %T@\n' | sort; else echo absent; fi; }
snap_gh > "$EVID/config-gh-before.txt"
snap_runs > "$EVID/runtime-dirs-before.txt"
audit_before=$(wc -l < "$AUDIT")
# t0 has no trailing "Z": OpenBao's times carry fractional seconds ("...:10.693Z"), and "." sorts
# before "Z", so a "Z"-terminated t0 would drop a read made in the run's first second. Without it,
# t0 is a prefix of every time in that second and sorts before them (KTA-131).
t0=$(date -u +%Y-%m-%dT%H:%M:%S); t0s=$(date +%s)
for d in "$FIX_DAY" "$YESTERDAY"; do n=$(note_for "$d"); [ -f "$n" ] && cp -p "$n" "$EVID/note-$d.before.md"; done
[ -f "$MARKER" ] && cp -p "$MARKER" "$EVID/marker.before.json"

# ---- A. the fixture, through the installed command ------------------------------------------------
"$HOME/tools/what-did-i" "$FIX_DAY" > "$EVID/fixture.stdout.md" 2> "$EVID/fixture.stderr.txt"; arc=$?
cp "$MARKER" "$EVID/fixture.marker.json"
fm() { jq -r "$1" "$EVID/fixture.marker.json"; }
[ "$arc" = 0 ] && pass "A1 what-did-i $FIX_DAY exited 0" || fail "A1 what-did-i $FIX_DAY exited $arc"
[ "$(fm .date)" = "$FIX_DAY" ] && [ "$(fm .github_ok)" = true ] && [ "$(fm .github_complete)" = true ] \
  && pass "A2 GitHub reachable and complete for $FIX_DAY" || fail "A2 github_ok=$(fm .github_ok) github_complete=$(fm .github_complete): $(fm '.github_error // ""')"
[ "$(fm .gitea_ok)" = true ] && pass "A2 Gitea read" || fail "A2 gitea_ok=$(fm .gitea_ok)"
sect=$(gh_section "$(note_for "$FIX_DAY")")
if grep -q -x -F "#### $FIX_REPO" <<<"$sect" && awk -v h="#### $FIX_REPO" '$0==h{f=1;next} /^#### /{f=0} f' <<<"$sect" | grep -q "\`${FIX_SHA:0:7}\`"; then
  pass "A3 $FIX_REPO and ${FIX_SHA:0:7} are in the GitHub section of the $FIX_DAY note"
else fail "A3 $FIX_REPO / ${FIX_SHA:0:7} not in the GitHub section of the $FIX_DAY note"; fi
grep -q "GitHub: $FIX_REPO (listing" "$EVID/fixture.stderr.txt" \
  && pass "A4 the fixture repository was found through the repository listing, not the events feed" \
  || fail "A4 the run did not report finding $FIX_REPO through the listing"
info "A5 $(grep -m1 '^GitHub discovery:' "$EVID/fixture.stderr.txt" || echo 'no discovery line')"

# ---- B. the real job, no terminal -----------------------------------------------------------------
show() { systemctl show what-did-i.service -p "$1" --value; }
prev=$(show InvocationID)
sudo -A systemctl start what-did-i.service; src=$?
inv=$(show InvocationID); res=$(show Result); code=$(show ExecMainStatus)
echo "previous ${prev:-none}  this ${inv:-none}  start exit $src  Result $res  status $code" > "$EVID/invocation.txt"
if [ -n "$inv" ] && [ "$inv" != "$prev" ] && [ "$src" = 0 ] && [ "$res" = success ] && [ "$code" = 0 ]; then
  pass "B1 what-did-i.service: new execution $inv, Result=success, status 0"
else
  fail "B1 what-did-i.service: no new successful execution ($(cat "$EVID/invocation.txt"))"; finish
fi
journalctl _SYSTEMD_INVOCATION_ID="$inv" --no-pager -o cat > "$EVID/what-did-i.journal.txt" 2>&1
cp "$MARKER" "$EVID/marker.json"
m() { jq -r "$1" "$MARKER"; }
[ "$(m '.invocation_id // ""')" = "$inv" ] && pass "B2 the marker is this execution's" || fail "B2 marker invocation_id $(m .invocation_id) is not $inv"
[ "$(m .date)" = "$YESTERDAY" ] && [ "$(m .github_ok)" = true ] && [ "$(m .github_complete)" = true ] && [ "$(m .github_discovery)" = repository-listing+activity ] \
  && pass "B3 GitHub complete for $YESTERDAY by repository listing and activity ($(m .github_repos_listed) listed, $(m .github_requests) requests)" \
  || fail "B3 github_ok=$(m .github_ok) complete=$(m .github_complete) discovery=$(m .github_discovery): $(m '.github_error // ""')"
[ "$(m .gitea_ok)" = true ] && pass "B3 Gitea read" || fail "B3 gitea_ok=$(m .gitea_ok)"
grep -q '^GitHub discovery:' "$EVID/what-did-i.journal.txt" && pass "B4 the journal carries the discovery summary" || fail "B4 no discovery summary in the journal"
info "B4 $(grep -m1 '^GitHub discovery:' "$EVID/what-did-i.journal.txt")"

# Independent read for yesterday, then every commit it finds must be in the journal.
since="${YESTERDAY}T00:00:00Z"; until="$(date +%F)T00:00:00Z"
independent "$since" "$until" "$EVID/independent-$YESTERDAY.tsv"
if grep -q '^ERROR' "$EVID/independent-$YESTERDAY.tsv"; then
  fail "B5 the independent read failed: $(grep -m1 '^ERROR' "$EVID/independent-$YESTERDAY.tsv")"
else
  missing=0; total=0; private=0
  while IFS=$'\t' read -r repo priv sha; do
    total=$((total+1)); [ "$priv" = true ] && private=$((private+1))
    awk -v h="#### $repo" '$0==h{f=1;next} /^#### /{f=0} f' "$EVID/what-did-i.journal.txt" | grep -q "\`${sha:0:7}\`" \
      || { missing=$((missing+1)); echo "missing: $repo ${sha:0:7}" >> "$EVID/cross-check.txt"; }
  done < "$EVID/independent-$YESTERDAY.tsv"
  [ "$missing" = 0 ] && pass "B5 all $total commit(s) the independent read found for $YESTERDAY are in the journal" \
    || fail "B5 $missing of $total independently found commit(s) missing from the journal (cross-check.txt)"
  if [ "$private" -gt 0 ]; then pass "B6 private-repository activity for $YESTERDAY is in the journal ($private commit(s))"
  else pend "B6 no private-repository push on $YESTERDAY: rerun this the day after one (no artificial push is made; A3 covers the fixture)"; fi
fi

# ---- C. audit attribution ---------------------------------------------------------------------------
tail -n +"$((audit_before + 1))" "$AUDIT" > "$EVID/parzival-audit-window.txt"
n56=$(grep -c -P '\tALLOW\tidentity=what-did-i\tmode=exec\tref=bao:app/what-did-i-github#token\t' "$EVID/parzival-audit-window.txt")
other=$(grep 'what-did-i-github' "$EVID/parzival-audit-window.txt" | grep -v -c -P '\tALLOW\tidentity=what-did-i\tmode=exec\t')
[ "$n56" -ge 3 ] && [ "$other" = 0 ] && pass "C1 Parzival: $n56 PAT deliveries, all ALLOW identity=what-did-i exec" \
  || fail "C1 Parzival: $n56 what-did-i deliveries, $other other record(s) for the PAT"
grep -q -P '\tidentity=what-did-i\t.*ref=bao:app/gitea#token' "$EVID/parzival-audit-window.txt" && pass "C1 Parzival: Gitea delivered to what-did-i" || fail "C1 no Gitea delivery to what-did-i"
grep -P 'identity=what-did-i' "$EVID/parzival-audit-window.txt" | grep -q -v -P '\tALLOW\t' && fail "C1 a what-did-i request was denied" || pass "C1 no what-did-i request denied"
if sudo -A tail -n 20000 "$BAO_AUDIT" | jq -r --arg t "$t0" 'select(.type=="response" and .time >= $t and (.request.path // "" | test("what-did-i-github")))
     | "\(.time) \(.request.operation) \(.auth.metadata.role_name // .auth.display_name)"' > "$EVID/openbao-pat-access.txt" 2>/dev/null; then
  reads=$(grep -c ' read ' "$EVID/openbao-pat-access.txt"); bad=$(grep -v -c ' read what-did-i$' "$EVID/openbao-pat-access.txt")
  [ "$reads" -ge 3 ] && [ "$bad" = 0 ] && pass "C2 OpenBao: $reads PAT read(s), every one by AppRole what-did-i" || fail "C2 OpenBao: $reads read(s), $bad by anything else (openbao-pat-access.txt)"
else fail "C2 could not read the OpenBao audit log"; fi

# ---- D. disclosure and cleanup ------------------------------------------------------------------------
n=$(journalctl --since "@$t0s" --no-pager 2>/dev/null | grep -c -E "$TOKEN_RE")
[ "$n" = 0 ] && pass "D1 no token pattern in the journal since the run" || fail "D1 $n token-pattern line(s) in the journal (count only)"
grep -q -E "$TOKEN_RE" "$MARKER" "$(note_for "$FIX_DAY")" "$(note_for "$YESTERDAY")" "$EVID"/* 2>/dev/null \
  && fail "D1 token pattern in a note, the marker or the evidence" || pass "D1 no token pattern in the notes, marker or evidence"
snap_gh > "$EVID/config-gh-after.txt"
cmp -s "$EVID/config-gh-before.txt" "$EVID/config-gh-after.txt" && pass "D2 ~/.config/gh unchanged" || fail "D2 ~/.config/gh changed"
[ ! -e "$HOME/.config/gh/hosts.yml" ] && pass "D2 no persistent gh hosts.yml" || fail "D2 ~/.config/gh/hosts.yml exists"
sleep 2; snap_runs > "$EVID/runtime-dirs-after.txt"
left=$(comm -13 "$EVID/runtime-dirs-before.txt" "$EVID/runtime-dirs-after.txt")
[ -z "$left" ] && pass "D3 no Parzival runtime directory left behind" || fail "D3 left behind (or another job's, still running): $left"

# ---- E. monitoring --------------------------------------------------------------------------------------
for u in check-what-did-i check-github-token-expiry check-openbao-audit; do
  sudo -A systemctl start "$u.service"; r=$(systemctl show "$u.service" -p Result --value)
  [ "$r" = success ] && pass "E  $u.service passes" || fail "E  $u.service Result=$r (it has alerted; see its journal)"
done

# ---- F. hermetic suites ---------------------------------------------------------------------------------
for t in what-did-i-github what-did-i-python; do
  if bash "$HOME/tools/tests/$t.test.sh" > "$EVID/$t-suite.txt" 2>&1; then pass "F  $t suite: $(tail -1 "$EVID/$t-suite.txt")"
  else fail "F  $t suite: $(tail -1 "$EVID/$t-suite.txt")"; fi
done

finish
