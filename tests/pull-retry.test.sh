#!/usr/bin/env bash
#
# pull-retry.test.sh -- a fetch that fails on a connection error is retried; any
# other failure is not, and only the final outcome is reported.
#
# Run:  bash ~/tools/tests/pull-retry.test.sh        (exit 0 = pass)
#       PULL=/path/to/other/pull bash ...            (test another copy)
#
# Offline: HOME is a temporary directory, and a `git` shim first on PATH fails the
# first $FAILS fetches of the "flaky" fixture with $MESSAGE, then runs real git.

set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
PULL=${PULL:-$(cd -- "$HERE/.." && pwd -P)/pull}
REAL_GIT=$(command -v git) || { echo "git not found" >&2; exit 2; }
TMP=$(mktemp -d) || exit 2
TMP=$(cd -P -- "$TMP" && pwd -P) || exit 2
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home" "$TMP/bin" "$TMP/roots"

pass=0; fail=0
check() { # NAME EXPECTED OBSERVED
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); printf 'PASS %s\n' "$1"
  else fail=$((fail + 1)); printf 'FAIL %s\n     expected: %s\n     observed: %s\n' "$1" "$2" "$3"; fi
}

cat >"$TMP/bin/git" <<EOF
#!/usr/bin/env bash
case " \$* " in
  *"/roots/flaky "*" fetch "*)
    echo x >>"$TMP/flaky.log"
    if [ "\$(grep -c . "$TMP/flaky.log")" -le "\$FAILS" ]; then
      printf '%s\r\n' "\$MESSAGE" >&2
      exit 128
    fi ;;
  *"/roots/steady "*" fetch "*) echo x >>"$TMP/steady.log" ;;
esac
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$TMP/bin/git"

G() { "$REAL_GIT" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main "$@"; }
G init -q --bare "$TMP/origin.git"
G clone -q "$TMP/origin.git" "$TMP/seed" 2>/dev/null
G -C "$TMP/seed" commit -q --allow-empty -m one
G -C "$TMP/seed" push -q origin HEAD:main
G clone -q "$TMP/origin.git" "$TMP/roots/flaky"
G clone -q "$TMP/origin.git" "$TMP/roots/steady"
G -C "$TMP/seed" commit -q --allow-empty -m two
G -C "$TMP/seed" push -q origin HEAD:main

run() { # FAILS MESSAGE DELAYS
  : >"$TMP/flaky.log"; : >"$TMP/steady.log"
  env -i PATH="$TMP/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$TMP/home" TERM=dumb \
    FAILS="$1" MESSAGE="$2" PULL_RETRY_DELAYS="$3" \
    "$BASH" "$PULL" "$TMP/roots" >"$TMP/out" 2>&1
  rc=$?
  flaky=$(grep -c . "$TMP/flaky.log"); steady=$(grep -c . "$TMP/steady.log")
  failed=$(grep -c 'FETCH FAILED' "$TMP/out")
}
refused='ssh: connect to host forge.invalid port 22: Connection refused'

run 99 "$refused" "0 0"
check "still refused: three attempts, one report, exit 1" "3 1 1" "$flaky $failed $rc"
check "a repo that fetched is not fetched again" 1 "$steady"
check "no carriage return reaches the output" 0 "$(grep -c $'\r' "$TMP/out")"
check "failed fetches are not described as fetched" 0 "$(grep -c 'are fetched but not merged' "$TMP/out")"

run 99 "git@forge.invalid: Permission denied (publickey)." "0 0"
check "refused credentials are not retried" "1 1 1" "$flaky $failed $rc"

run 99 "fatal: unable to access 'https://forge.invalid/': Failed to connect to forge.invalid port 443 after 130000 ms: Connection timed out" "0 0"
check "timeouts are not retried" "1 1 1" "$flaky $failed $rc"

run 99 "$refused" ""
check "an empty PULL_RETRY_DELAYS disables retries" "1 1 1" "$flaky $failed $rc"

run 2 "$refused" "0 0"
check "recovers on the last retry: no failure, exit 0" "3 0 0" "$flaky $failed $rc"
check "the recovered repo is fast-forwarded" "$(G -C "$TMP/seed" rev-parse HEAD)" "$(G -C "$TMP/roots/flaky" rev-parse HEAD)"

run 0 "" "5 x"
check "a bad delay is refused before any fetch" "0 2" "$flaky $rc"

echo "$pass/$((pass + fail)) checks passed"
[ "$fail" -eq 0 ]
