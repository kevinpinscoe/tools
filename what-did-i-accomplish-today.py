#!/usr/bin/env python3
"""Review today's git commits from GitHub and Gitea and write a markdown summary."""

import json
import os
import shutil
import subprocess
import time
import sys
import urllib.error
import urllib.request
import urllib.parse
from datetime import date, timedelta, datetime, timezone

GITHUB_USER = os.environ.get("GITHUB_USER", "kevinpinscoe")
GITEA_HOST = "https://git.kevininscoe.com"
GITEA_USER = "kinscoe"
GITEA_AUTHOR_EMAIL = "kevin.inscoe@gmail.com"
# The Gitea token comes from OpenBao (mount=app, path=gitea) and nowhere else —
# see ~/.secrets/CREDENTIAL-MAP.md and ~/ai/directives/gitea.md. There is no
# on-disk fallback: ~/.config/gitea/api was shredded 2026-07-12. Do not reintroduce
# one — a file that shadowed OpenBao would let a stale token win silently.
# Preferred delivery is parzival (identity what-did-i, profile what-did-i-gitea,
# exec mode -- KSA-23, 2026-09-07); VAULT_TOKEN_FILE below is the fallback for a
# host where that AppRole isn't provisioned, or a direct invocation of this .py.
#
# WMI-24: BAO_ADDR and VAULT_TOKEN_FILE used to be hardcoded to the home
# instance unconditionally, so this fallback reached across the LAN even when
# run on work-macbook/mac-container, which each have their own mac-local
# OpenBao with app/gitea already present. BAO_ADDR is now resolved via
# vanco-skills' bao-endpoint.sh -- the one existing resolver for those two
# hosts (WMI-16) -- rather than a new hostname branch; every other host keeps
# the unchanged home-instance default, matching that resolver's own scope.
BAO_ADDR_HOME_DEFAULT = "https://openbao.kevininscoe.com"
_BAO_ENDPOINT_RESOLVER = os.path.expanduser(
    "~/Projects/private/vanco-skills/lib/bao-endpoint.sh"
)


def _resolve_bao_addr():
    if not os.path.exists(_BAO_ENDPOINT_RESOLVER):
        return BAO_ADDR_HOME_DEFAULT
    try:
        result = subprocess.run(
            ["bash", "-c", f'. "{_BAO_ENDPOINT_RESOLVER}" && bao_endpoint_resolve && printf %s "$BAO_ADDR"'],
            capture_output=True, text=True, timeout=5,
        )
    except OSError:
        return BAO_ADDR_HOME_DEFAULT
    addr = result.stdout.strip()
    return addr if result.returncode == 0 and addr else BAO_ADDR_HOME_DEFAULT


BAO_ADDR = _resolve_bao_addr()
# Same host split as BAO_ADDR, keyed off the SAME resolved address rather than
# a second, independent platform check -- work-macbook and mac-container both
# land on ~/.vault-token (same path in both; mac-container reaches it because
# /mac-home bind-mounts the Mac's home directory), not ~/.environment/.vault-token,
# which exists only on the other, non-Mac hosts this script also runs on.
_MAC_LOCAL_ADDRS = ("http://127.0.0.1:8200", "http://host.docker.internal:8200")
VAULT_TOKEN_FILE = (
    os.path.expanduser("~/.vault-token")
    if BAO_ADDR in _MAC_LOCAL_ADDRS
    else os.path.expanduser("~/.environment/.vault-token")
)
# systemd's minimal PATH excludes ~/.local/bin, where bao is installed, so a bare
# "bao" resolves interactively but not under the timer. Resolve it explicitly.
BAO_BIN = (
    os.environ.get("BAO_BIN")
    or shutil.which("bao")
    or os.path.expanduser("~/.local/bin/bao")
)
# AI-85: on work-macbook the OpenBao fallback never uses a token file or the bare
# `bao` CLI. The CLI's own token there (its ~/.bao token helper) is the
# administrator's (POE-43), and so is any token file kept for it. app/gitea is
# read instead through work-ai-bao, with the restricted Work-AI token and nothing
# else; if that is unavailable the report is GitHub-only. VAULT_TOKEN_FILE above
# is therefore never read on the Mac. mac-container and the home hosts are
# unchanged.
ON_WORK_MACBOOK = sys.platform == "darwin"
WORK_AI_BAO = os.path.expanduser(
    "~/Projects/private/secrets-management/scripts/work-ai-bao"
)
# GitHub (KSA-358). On Linux the credential is a dedicated, read-only workload PAT
# (app/what-did-i-github) that the `what-did-i` wrapper delivers through
# `parzival exec --as what-did-i what-did-i-github`: a gh hosts.yml in a RAM-backed
# GH_CONFIG_DIR. The real gh is run by its full path, never through ~/private-tools/gh,
# whose routing is for humans and agents, and never with ~/.config/gh, GH_TOKEN or
# GITHUB_TOKEN. With no brokered GH_CONFIG_DIR, GitHub is reported UNAVAILABLE and
# gh is not run at all (fail closed). macOS keeps its previous behaviour: gh from PATH.
ON_LINUX = sys.platform.startswith("linux")
GH_BIN = os.environ.get("GH_BIN") or (
    "/usr/bin/gh" if ON_LINUX else (shutil.which("gh") or "/usr/bin/gh")
)
_GH_TOKEN_VARS = ("GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN")


class GitHubUnavailable(Exception):
    """GitHub could not be read, so the GitHub section of the note is incomplete."""


def github_credential_problem():
    """Return why no brokered GitHub credential is usable (Linux), or None."""
    if not ON_LINUX:
        return None
    reason = os.environ.get("WHATDIDI_GITHUB_UNAVAILABLE")
    if reason:
        return reason
    cfg = os.environ.get("GH_CONFIG_DIR", "")
    if not cfg:
        return "no brokered GitHub credential (GH_CONFIG_DIR is not set; run through the what-did-i wrapper)"
    home_cfg = os.path.realpath(os.path.expanduser("~/.config"))
    real = os.path.realpath(cfg)
    if real == home_cfg or real.startswith(home_cfg + os.sep):
        return f"GH_CONFIG_DIR points into ~/.config ({cfg}); only a Parzival-rendered directory is accepted"
    if not os.path.isfile(os.path.join(cfg, "hosts.yml")):
        return "the brokered GH_CONFIG_DIR holds no hosts.yml"
    return None


def gh_env():
    env = {k: v for k, v in os.environ.items() if k not in _GH_TOKEN_VARS}
    env.update({"GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"})
    return env

# How long to wait for OpenBao to actually serve before giving up on Gitea.
# openbao.service is Type=oneshot and returns as soon as `docker compose up -d`
# does, so "started" does not mean "serving" — see the 2026-07-27 reader/wikijs
# entry in ~/ai/fedora/CHANGELOG.md. On a cold boot this job's timer catch-up can
# beat OpenBao by about a minute.
BAO_READY_TIMEOUT = int(os.environ.get("BAO_READY_TIMEOUT", "120"))
BAO_READY_INTERVAL = 3
_journal_env = os.environ.get("JOURNAL_PATH", "")
if not _journal_env:
    raise SystemExit("what-did-i: JOURNAL_PATH env var not set — invoke via the 'what-did-i' wrapper")
JOURNAL_ROOT = os.path.expanduser(_journal_env)
OUTPUT_SUBDIR = "ACCOMPLISHMENTS"
# Run marker consumed by ~/admin/check-what-did-i/. Records whether each forge was
# actually reachable, so a degraded GitHub-only run is distinguishable from a
# genuinely quiet day — a commit count of zero cannot tell those apart.
RUN_MARKER = os.path.expanduser("~/.local/state/what-did-i-last-run.json")


def date_bounds(target: date):
    since = f"{target.isoformat()}T00:00:00Z"
    until = f"{(target + timedelta(days=1)).isoformat()}T00:00:00Z"
    return since, until


def run_gh(path, jq_filter=None):
    """Return the parsed JSON of `gh api <path>`, or None on any failure."""
    cmd = [GH_BIN, "api", path]
    if jq_filter:
        cmd += ["--jq", jq_filter]
    try:
        result = subprocess.run(cmd, capture_output=True, text=True, env=gh_env(), timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode != 0:
        return None
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError:
        return None


def github_probe():
    """Authenticate to GitHub with `gh api -i /user`.

    Returns (login, token_expiry); token_expiry is the PAT's
    github-authentication-token-expiration header, or "" when GitHub sends none.
    Raises GitHubUnavailable when there is no usable credential or GitHub refuses it.
    """
    problem = github_credential_problem()
    if problem:
        raise GitHubUnavailable(problem)
    try:
        result = subprocess.run([GH_BIN, "api", "-i", "/user"], capture_output=True,
                                text=True, env=gh_env(), timeout=60)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise GitHubUnavailable(f"could not run {GH_BIN}: {exc.__class__.__name__}")
    head, _, body = result.stdout.replace("\r\n", "\n").partition("\n\n")
    status = head.split("\n", 1)[0].strip()
    if result.returncode != 0:
        raise GitHubUnavailable(f"GitHub authentication failed ({status or 'no response'})")
    expiry = ""
    for line in head.split("\n")[1:]:
        name, _, value = line.partition(":")
        if name.strip().lower() == "github-authentication-token-expiration":
            expiry = value.strip()
    try:
        login = json.loads(body).get("login", "")
    except (json.JSONDecodeError, AttributeError):
        raise GitHubUnavailable("GitHub /user returned an unreadable response")
    if not login:
        raise GitHubUnavailable("GitHub /user returned no login")
    return login, expiry


def gitea_get(path, token, params=None):
    url = f"{GITEA_HOST}/api/v1{path}"
    if params:
        url += "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"Authorization": f"token {token}"})
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            return json.loads(resp.read())
    except (urllib.error.URLError, json.JSONDecodeError):
        return None


def get_github_commits(since, until):
    """Find today's commits on GitHub via the Events API + per-repo commits API."""
    today_prefix = since[:10]
    repos_today = set()

    # Page until the feed is exhausted. GitHub caps this resource at 300 events
    # (it returns HTTP 422 from page 4), so this is at most three calls.
    #
    # Do NOT early-exit on "this page's oldest event predates the target". The
    # feed is not strictly ordered — a single stray old event on page 1 (there is
    # one from 2026-05-05) ended the loop immediately, so any day whose events had
    # scrolled onto page 2+ silently reported zero GitHub commits.
    for page in range(1, 11):
        events = run_gh(f"/users/{GITHUB_USER}/events?per_page=100&page={page}")
        if events is None and page == 1:
            # Later pages end with HTTP 422 by design; the first one never should.
            raise GitHubUnavailable("could not read the GitHub events feed")
        if not events:
            break
        for ev in events:
            created = ev.get("created_at", "")
            if ev.get("type") == "PushEvent" and created.startswith(today_prefix):
                repos_today.add(ev["repo"]["name"])

    jq = '[.[] | {sha: .sha[:7], message: (.commit.message | split("\\n")[0]), date: .commit.committer.date, author: .commit.author.email}]'
    commits_by_repo = {}
    unreadable = []
    for repo in sorted(repos_today):
        path = f"/repos/{repo}/commits?since={since}&until={until}&author={GITHUB_USER}&per_page=100"
        data = run_gh(path, jq_filter=jq)
        if data is None:
            unreadable.append(repo)
        elif data:
            commits_by_repo[repo] = data
    return commits_by_repo, unreadable


def get_gitea_commits(token, since, until):
    """Find today's commits on Gitea by checking repos updated today."""
    today_prefix = since[:10]
    all_repos = []
    page = 1
    while True:
        data = gitea_get("/repos/search", token, {"limit": 50, "page": page})
        if not data:
            break
        batch = data.get("data", [])
        if not batch:
            break
        all_repos.extend(batch)
        if len(batch) < 50:
            break
        page += 1

    repos_today = [
        r["full_name"]
        for r in all_repos
        if r.get("updated_at", "")[:10] >= today_prefix
    ]

    commits_by_repo = {}
    for full_name in sorted(repos_today):
        owner, repo = full_name.split("/", 1)
        data = gitea_get(
            f"/repos/{owner}/{repo}/commits",
            token,
            {"since": since, "until": until, "limit": 50},
        )
        if not isinstance(data, list):
            continue
        matching = []
        for c in data:
            commit_block = c.get("commit", {})
            author = commit_block.get("author", {})
            committer = commit_block.get("committer", {})
            if author.get("email") == GITEA_AUTHOR_EMAIL or committer.get("email") == GITEA_AUTHOR_EMAIL:
                sha = c.get("sha", "")[:7]
                message = commit_block.get("message", "").split("\n")[0]
                commit_date = author.get("date", "")
                matching.append({"sha": sha, "message": message, "date": commit_date})
        if matching:
            commits_by_repo[full_name] = matching


    return commits_by_repo


def wait_for_openbao(timeout=None):
    """Block until OpenBao is actually serving, or the budget runs out.

    Returns True if it answered, False on timeout.

    This exists because of a real, twice-observed boot race. On 2026-07-27 FLDW
    came back at 03:16, the timer's Persistent=true catch-up fired at 03:17, and
    OpenBao did not start until 03:18:05 — so `bao kv get` failed, the Gitea half
    of the report was dropped, and the run still exited 0 with gitea_ok=false.
    reader.service and wikijs.service lost the same race on the same boot and
    latched `failed`; this job degraded silently instead, which is worse.

    Accepts 200 (active), 429 (standby) and 473 (performance standby) — all mean
    the API is answering. Apache fronts OpenBao and returns its own 503 while the
    backend is down, which is the case worth waiting out.
    """
    if timeout is None:
        timeout = BAO_READY_TIMEOUT
    url = f"{BAO_ADDR}/v1/sys/health"
    deadline = datetime.now(timezone.utc).timestamp() + timeout
    announced = False
    while True:
        try:
            with urllib.request.urlopen(url, timeout=5) as resp:
                if resp.status in (200, 429, 473):
                    return True
        except urllib.error.HTTPError as exc:
            if exc.code in (429, 473):
                return True
        except (urllib.error.URLError, OSError):
            pass
        if datetime.now(timezone.utc).timestamp() >= deadline:
            print(
                f"Warning: OpenBao did not become ready within {timeout}s ({url})",
                file=sys.stderr,
            )
            return False
        if not announced:
            print(f"Waiting for OpenBao to become ready ({url})...", file=sys.stderr)
            announced = True
        time.sleep(BAO_READY_INTERVAL)


def credential_from_parzival(env_var: str, field: str = "token"):
    """Return a credential field delivered by `parzival exec`, or None.

    KSA-23 (PARZIVAL-2 fallout): when this script is launched through the
    `what-did-i` wrapper, which routes through `parzival exec --as
    what-did-i what-did-i-gitea`, parzival has already fetched app/gitea
    under a read-only identity and rendered it to a RAM-backed env-file,
    injecting that file's path as <env_var>. Reading it here means the
    retired ~/.environment/.vault-token is never touched.

    Returns None when the variable is absent -- the normal case when the
    script is run directly or on a host where the `what-did-i` AppRole
    isn't provisioned. The caller then falls back to VAULT_TOKEN_FILE as
    before.
    """
    path = os.environ.get(env_var)
    if not path:
        return None
    try:
        with open(path) as fh:
            for line in fh:
                if line.startswith(f"{field}="):
                    return line[len(field) + 1:].strip()
    except OSError:
        return None
    return None


def get_gitea_token():
    """Resolve the Gitea API token, preferring parzival, falling back to
    OpenBao (app/gitea) via the on-disk session token. Returns None if
    unavailable."""
    token = credential_from_parzival("WHATDIDI_GITEA_ENV_FILE")
    if token:
        return token
    if ON_WORK_MACBOOK:
        return gitea_token_restricted()

    vault_token_path = VAULT_TOKEN_FILE
    if not os.path.exists(vault_token_path):
        return None
    vault_token = open(vault_token_path).read().strip()
    if not vault_token:
        return None

    # Do not ask bao for a secret until OpenBao can answer; on a cold boot the
    # timer catch-up otherwise beats it and drops Gitea from the report.
    wait_for_openbao()

    env = {**os.environ, "BAO_ADDR": BAO_ADDR, "BAO_TOKEN": vault_token}
    # Degrade to a GitHub-only report rather than aborting: a missing or broken bao
    # must not cost us the GitHub commits already fetched.
    try:
        result = subprocess.run(
            [BAO_BIN, "kv", "get", "-field=token", "-mount=app", "gitea"],
            capture_output=True, text=True, env=env,
        )
    except OSError as exc:
        print(f"Warning: could not run '{BAO_BIN}': {exc}", file=sys.stderr)
        return None
    if result.returncode != 0:
        return None
    token = result.stdout.strip()
    return token or None


def gitea_token_restricted():
    """work-macbook only (AI-85): app/gitea through work-ai-bao, which reads the
    restricted Work-AI token and refuses any other. No token file, no bare
    `bao`, no other fallback. Returns None, with a reason on stderr, if it is
    unavailable; work-ai-bao's own messages never contain a token."""
    if not os.access(WORK_AI_BAO, os.X_OK):
        print(f"Warning: {WORK_AI_BAO} not found; no other token is used on this Mac",
              file=sys.stderr)
        return None
    try:
        result = subprocess.run(
            [WORK_AI_BAO, "kv", "get", "-mount=app", "-field=token", "gitea"],
            capture_output=True, text=True, timeout=60,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        print(f"Warning: could not run {WORK_AI_BAO}: {exc.__class__.__name__}", file=sys.stderr)
        return None
    if result.returncode != 0:
        why = (result.stderr.strip().splitlines() or ["no reason given"])[0]
        print(f"Warning: {why}", file=sys.stderr)
        return None
    return result.stdout.strip() or None


def format_date(raw):
    """Format an ISO date string to YYYY-MM-DD HH:MM local time."""
    if not raw:
        return ""
    try:
        dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        local = dt.astimezone()
        return local.strftime("%Y-%m-%d %H:%M")
    except ValueError:
        return raw[:16]


def build_markdown(target: date, github_commits, gitea_commits, github_problem=None,
                   github_unreadable=()):
    label = "today" if target == date.today() else target.isoformat()
    lines = [
        "---",
        "tags:",
        "  - accomplishments",
        "action: generated",
        "---",
        "",
        f"# What did I accomplish {label}",
        f"",
        f"Date: {target.isoformat()}",
        f"",
        f"## Commits",
        f"",
    ]

    no_commits = f"*(no commits {label})*\n"

    lines.append("### GitHub\n")
    if github_problem:
        lines.append(f"> **GitHub UNAVAILABLE — this section is incomplete.** {github_problem}\n")
    if github_unreadable:
        lines.append("> **GitHub INCOMPLETE — commits could not be read for:** "
                     + ", ".join(f"`{r}`" for r in github_unreadable) + "\n")
    if github_commits:
        for repo, commits in sorted(github_commits.items()):
            lines.append(f"#### {repo}\n")
            for c in commits:
                lines.append(f"- `{c['sha']}` {c['message']} ({format_date(c['date'])})")
            lines.append("")
    elif not github_problem:
        lines.append(no_commits)

    lines.append(f"### Gitea ({GITEA_HOST.replace('https://', '')})\n")
    if gitea_commits:
        for repo, commits in sorted(gitea_commits.items()):
            lines.append(f"#### {repo}\n")
            for c in commits:
                lines.append(f"- `{c['sha']}` {c['message']} ({format_date(c['date'])})")
            lines.append("")
    else:
        lines.append(no_commits)

    return "\n".join(lines)


def write_output(target: date, content):
    date_str = target.isoformat()
    month_str = target.strftime("%Y-%m")
    out_dir = os.path.join(JOURNAL_ROOT, OUTPUT_SUBDIR, month_str)
    os.makedirs(out_dir, exist_ok=True)
    out_path = os.path.join(out_dir, f"git-work-for-{date_str}.md")
    with open(out_path, "w") as f:
        f.write(content + "\n")
    return out_path


USAGE = "Usage: what-did-i [yesterday | YYYY-MM-DD] [-h|--help]"
KNOWN_ARGS = {"-h", "--help", "yesterday"}


def parse_iso_date(arg):
    """Return the date for a YYYY-MM-DD argument, or None if it isn't one."""
    try:
        return date.fromisoformat(arg)
    except ValueError:
        return None


def write_run_marker(target: date, out_path, github_ok, gitea_ok,
                     github_commits, gitea_commits, github_complete=None,
                     github_error="", github_token_expires=""):
    """Record the outcome of this run for the monitoring check to assert against.

    github_token_expires is the workload PAT's expiry as GitHub reports it; it is read
    by ~/admin/check-github-token-expiry (KSA-358). It is a date, never a credential.
    """
    marker = {
        "date": target.isoformat(),
        "output_file": out_path,
        "output_bytes": os.path.getsize(out_path) if os.path.exists(out_path) else 0,
        "github_ok": github_ok,
        "github_complete": github_ok if github_complete is None else github_complete,
        "github_error": github_error,
        "github_token_expires": github_token_expires,
        "gitea_ok": gitea_ok,
        "github_commits": sum(len(v) for v in github_commits.values()),
        "gitea_commits": sum(len(v) for v in gitea_commits.values()),
        "written_at": datetime.now(timezone.utc).isoformat(),
    }
    os.makedirs(os.path.dirname(RUN_MARKER), exist_ok=True)
    with open(RUN_MARKER, "w") as fh:
        json.dump(marker, fh, indent=2)


def main():
    unknown = [
        a for a in sys.argv[1:]
        if a.lower() not in KNOWN_ARGS and parse_iso_date(a) is None
    ]
    if unknown:
        print(f"what-did-i: unrecognised argument(s): {' '.join(unknown)}", file=sys.stderr)
        print(USAGE, file=sys.stderr)
        sys.exit(1)

    if any(a in {"-h", "--help"} for a in sys.argv[1:]):
        print(USAGE)
        sys.exit(0)

    explicit = next(
        (d for d in (parse_iso_date(a) for a in sys.argv[1:]) if d is not None), None
    )
    use_yesterday = any(a.lower() == "yesterday" for a in sys.argv[1:])
    if explicit is not None:
        target = explicit
    elif use_yesterday:
        target = date.today() - timedelta(days=1)
    else:
        target = date.today()
    since, until = date_bounds(target)

    print(f"Fetching GitHub commits for {target.isoformat()}...", file=sys.stderr)
    github_commits, github_unreadable = {}, []
    github_problem, github_expiry, github_ok = None, "", False
    try:
        _login, github_expiry = github_probe()
        github_ok = True
        github_commits, github_unreadable = get_github_commits(since, until)
    except GitHubUnavailable as exc:
        github_problem = str(exc)
        print(f"Error: GitHub UNAVAILABLE: {github_problem}", file=sys.stderr)
    if github_unreadable:
        print("Error: GitHub commits could not be read for: " + ", ".join(github_unreadable),
              file=sys.stderr)

    token = get_gitea_token()

    gitea_commits = {}
    if token:
        print(f"Fetching Gitea commits for {target.isoformat()}...", file=sys.stderr)
        gitea_commits = get_gitea_commits(token, since, until)
    else:
        print(
            f"Warning: Gitea token not available from OpenBao app/gitea at {BAO_ADDR} "
            + ("(needs the restricted Work-AI token, via work-ai-bao) " if ON_WORK_MACBOOK
               else f"(needs a valid {VAULT_TOKEN_FILE}) ")
            + "— report will be GitHub-only",
            file=sys.stderr,
        )

    content = build_markdown(target, github_commits, gitea_commits, github_problem,
                             github_unreadable)

    out_path = write_output(target, content)

    # Reachability probes, not commit counts: an empty report is ambiguous on its
    # own — a quiet day and a broken credential both produce zero commits.
    github_complete = github_ok and not github_problem and not github_unreadable
    gitea_ok = bool(token) and gitea_get("/user", token) is not None
    github_error = github_problem or (
        "commits unreadable for: " + ", ".join(github_unreadable) if github_unreadable else "")
    write_run_marker(target, out_path, github_ok and not github_problem, gitea_ok,
                     github_commits, gitea_commits, github_complete=github_complete,
                     github_error=github_error, github_token_expires=github_expiry)

    print(f"\nWritten to: {out_path}\n", file=sys.stderr)
    print(content)

    # KSA-358: an incomplete GitHub section is a failed run on Linux, so systemd and
    # sentinel see it, not only check-what-did-i. macOS keeps exiting 0, as before.
    if ON_LINUX and not github_complete:
        sys.exit(1)


if __name__ == "__main__":
    main()
