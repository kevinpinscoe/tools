#!/usr/bin/env bash
#
# pull-no-prompt.test.sh -- every fetch `pull` runs must be non-interactive, so a
# credential, passphrase or host-key prompt fails the fetch (reported, non-zero
# exit) instead of hanging the sweep (KTA-136).
#
# Run:  bash ~/tools/tests/pull-no-prompt.test.sh     (exit 0 = pass)
#       PULL=/path/to/other/pull bash ...             (test another copy)
#
# Offline: no network, no credentials. HOME is a temporary directory. Two stubs:
#   - a `git` shim first on PATH records, for every `fetch`, GIT_TERMINAL_PROMPT,
#     GIT_SSH_COMMAND and whether stdin is /dev/null, then runs the real git;
#   - a fake ssh, set as one fixture's core.sshCommand, records its arguments and
#     exits 255 when given BatchMode=yes -- and otherwise sleeps, standing in for
#     a prompt nobody will answer. A pull that is still running after the time
#     limit is killed and counted as a hang.

set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
PULL=${PULL:-$(cd -- "$HERE/.." && pwd -P)/pull}
LIMIT=${PULL_TEST_LIMIT:-20}   # seconds before a pull run counts as hung
# pull runs under the bash running this test, not whatever bash the stripped
# PATH finds: under macOS's /bin/bash 3.2, with no ignore file in HOME, pull
# stops on an empty-array expansion under `set -u` before it fetches anything
# (a separate, pre-existing issue, not what this test is about).

pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n     expected: %s\n     observed: %s\n' "$1" "$2" "$3"; }

REAL_GIT=$(command -v git) || { echo "git not found" >&2; exit 2; }
TMP=$(mktemp -d); TMP=$(cd -P -- "$TMP" && pwd -P)
# Stop every process this test left behind: anything whose command line names
# $TMP (pull's orphaned git fetches, the fake ssh). Repeated, because an orphaned
# git fetch can start ssh just after a sweep.
reap() {
  local n=0
  while pgrep -f "$TMP/" >/dev/null 2>&1 && ((n < 50)); do
    pkill -f "$TMP/" 2>/dev/null; sleep 0.1; n=$((n + 1))
  done
}
trap 'reap; rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home" "$TMP/bin" "$TMP/roots" "$TMP/remotes" "$TMP/log"

# --- stubs -------------------------------------------------------------------
cat >"$TMP/bin/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = fetch ]; then
    if [ /dev/stdin -ef /dev/null ]; then sin=devnull; else sin=other; fi
    printf 'prompt=%s|ssh=%s|stdin=%s\n' "\${GIT_TERMINAL_PROMPT-unset}" "\${GIT_SSH_COMMAND-unset}" "\$sin" >>"$TMP/log/fetch.log"
    break
  fi
done
exec "$REAL_GIT" "\$@"
EOF
cat >"$TMP/bin/fake-ssh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$TMP/log/ssh-args.log"
for a in "\$@"; do
  case "\$a" in BatchMode=yes) echo "fake-ssh: batch mode, refusing to prompt" >&2; exit 255 ;; esac
done
sleep 60   # an interactive prompt nobody answers
exit 255
EOF
chmod +x "$TMP/bin/git" "$TMP/bin/fake-ssh"

# --- fixtures ----------------------------------------------------------------
G() { "$REAL_GIT" -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main "$@"; }
G init -q --bare "$TMP/remotes/origin.git"
G clone -q "$TMP/remotes/origin.git" "$TMP/seed" 2>/dev/null
G -C "$TMP/seed" commit -q --allow-empty -m one
G -C "$TMP/seed" push -q origin HEAD:main
# behind: a clone that the remote then moves ahead of
G clone -q "$TMP/remotes/origin.git" "$TMP/roots/behind"
G -C "$TMP/seed" commit -q --allow-empty -m two
G -C "$TMP/seed" push -q origin HEAD:main
want_sha=$(G -C "$TMP/seed" rev-parse HEAD)
# sshfix: an ssh remote whose ssh command is the fake, with an option of its own
G init -q "$TMP/roots/sshfix"
G -C "$TMP/roots/sshfix" commit -q --allow-empty -m init
G -C "$TMP/roots/sshfix" remote add origin "ssh://fake.invalid/x.git"
G -C "$TMP/roots/sshfix" config core.sshCommand "$TMP/bin/fake-ssh -o Foo=bar"

# Run pull with a clean environment and a time limit. stdin is a regular file,
# so "stdin is /dev/null" can only be true if pull itself redirects it.
run_pull() {
  : >"$TMP/log/fetch.log"; : >"$TMP/log/ssh-args.log"
  : >"$TMP/stdin-file"
  env -i PATH="$TMP/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$TMP/home" TERM=dumb "$@" \
    "$BASH" "$PULL" -q "$TMP/roots" <"$TMP/stdin-file" >"$TMP/log/out" 2>&1 &
  local pid=$! t=0
  while kill -0 "$pid" 2>/dev/null && ((t < LIMIT * 10)); do sleep 0.1; t=$((t + 1)); done
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null; reap; wait "$pid" 2>/dev/null
    rc=hung
  else
    wait "$pid"; rc=$?
  fi
}

# --- case 1: default environment ---------------------------------------------
run_pull
if [ "$rc" = hung ]; then
  bad "no hang" "pull finishes within ${LIMIT}s" "still running after ${LIMIT}s (a prompt blocked it)"
else
  ok "no hang (pull finished, exit $rc)"
fi

n=$(grep -c . "$TMP/log/fetch.log")
if [ "$n" -eq 2 ]; then ok "both fixtures were fetched"; else bad "both fixtures were fetched" "2 fetch calls" "$n"; fi

if [ "$n" -gt 0 ] && ! grep -qv '^prompt=0|' "$TMP/log/fetch.log"; then ok "every fetch has GIT_TERMINAL_PROMPT=0"
else bad "every fetch has GIT_TERMINAL_PROMPT=0" "prompt=0 on every line" "$(tr '\n' ' ' <"$TMP/log/fetch.log")"; fi

if [ "$n" -gt 0 ] && ! grep -q -v 'BatchMode=yes' "$TMP/log/fetch.log"; then ok "every fetch's ssh command has BatchMode=yes"
else bad "every fetch's ssh command has BatchMode=yes" "BatchMode=yes on every line" "$(tr '\n' ' ' <"$TMP/log/fetch.log")"; fi

if [ "$n" -gt 0 ] && ! grep -qv 'stdin=devnull$' "$TMP/log/fetch.log"; then ok "every fetch's stdin is /dev/null"
else bad "every fetch's stdin is /dev/null" "stdin=devnull on every line" "$(tr '\n' ' ' <"$TMP/log/fetch.log")"; fi

args=$(head -n 1 "$TMP/log/ssh-args.log")
case "$args" in
  *Foo=bar*BatchMode=yes*) ok "core.sshCommand kept, BatchMode appended" ;;
  *) bad "core.sshCommand kept, BatchMode appended" "fake ssh args contain -o Foo=bar then -o BatchMode=yes" "${args:-<fake ssh never ran>}" ;;
esac

if [ "$rc" != hung ] && [ "$rc" -ne 0 ] && grep -q 'sshfix — FETCH FAILED' "$TMP/log/out"; then ok "the refused fetch is reported and the exit is non-zero"
else bad "the refused fetch is reported and the exit is non-zero" "'sshfix — FETCH FAILED' and exit != 0" "exit $rc; $(grep -i fail "$TMP/log/out" | head -n 2 | tr '\n' ' ')"; fi

got_sha=$(G -C "$TMP/roots/behind" rev-parse HEAD)
if [ "$got_sha" = "$want_sha" ]; then ok "a branch behind its upstream is still fast-forwarded"
else bad "a branch behind its upstream is still fast-forwarded" "$want_sha" "$got_sha"; fi

# --- case 2: a caller-supplied GIT_SSH_COMMAND wins, BatchMode still appended ---
run_pull GIT_SSH_COMMAND="$TMP/bin/fake-ssh -o FromEnv=1"
args=$(head -n 1 "$TMP/log/ssh-args.log")
case "$rc:$args" in
  hung:*) bad "GIT_SSH_COMMAND kept, BatchMode appended" "pull finishes" "hung" ;;
  *FromEnv=1*BatchMode=yes*) ok "GIT_SSH_COMMAND kept, BatchMode appended" ;;
  *) bad "GIT_SSH_COMMAND kept, BatchMode appended" "args contain -o FromEnv=1 then -o BatchMode=yes" "${args:-<fake ssh never ran>}" ;;
esac

total=$((pass + fail))
echo "$pass/$total checks passed"
[ "$fail" -eq 0 ]
