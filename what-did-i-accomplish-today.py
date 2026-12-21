#!/usr/bin/env python3
"""Review today's git commits from GitHub and Gitea and write a markdown summary."""

import json
import os
import re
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
# Ambient GitHub settings that would let gh use something other than the brokered
# hosts.yml. Stripped on Linux only: macOS keeps its previous behaviour, where gh
# inherits the environment unchanged (KSA-358 F3).
_GH_AMBIENT_VARS = ("GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN",
                    "GH_HOST")
# Parzival's exec runtime directories (KTA-129): $XDG_RUNTIME_DIR/parzival/run-<hex>, or
# /dev/shm/parzival-<uid>/run-<hex> when XDG_RUNTIME_DIR is unset (a system unit).
_RUN_DIR_RE = re.compile(r"run-[0-9a-f]{8,}")
GH_TIMEOUT = int(os.environ.get("WHATDIDI_GH_TIMEOUT", "60"))
EVENTS_MAX_PAGES = 10      # GitHub serves at most 300 events (3 pages of 100); 10 is a guard
COMMITS_MAX_PAGES = 10     # up to 1,000 commits per branch tip per day before "truncated"
# KTA-131: repositories are discovered from the authenticated repository listing and read through
# their own activity log; the Events API is only a supplement. These bound the work one run does.
REPOS_MAX_PAGES = 30       # 3,000 repositories before the listing is reported truncated
ACTIVITY_MAX_PAGES = 10    # 1,000 activity entries per repository before "truncated"
MAX_TIPS_PER_REPO = 40     # branch tips scanned per repository before "truncated"
GH_MAX_REQUESTS = int(os.environ.get("WHATDIDI_GH_MAX_REQUESTS", "600"))
GH_DEADLINE = int(os.environ.get("WHATDIDI_GH_DEADLINE", "900"))   # seconds for all GitHub calls
# Activity types whose ref update can carry new commits. branch_deletion and force_push also
# leave a tip behind (their "before"), which is scanned so the day's commits on a deleted or
# rewritten branch are not lost.
ACTIVITY_COMMIT_TYPES = {"push", "force_push", "pr_merge", "merge_queue_merge", "branch_creation"}
ACTIVITY_OLD_TIP_TYPES = {"force_push", "branch_deletion"}
# GitHub's time_period values for /repos/{owner}/{repo}/activity, with conservative lengths.
ACTIVITY_PERIODS = (("day", 1), ("week", 7), ("month", 28), ("quarter", 89), ("year", 364))
ZERO_SHA = "0" * 40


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
    real = os.path.realpath(cfg)
    if not parzival_runtime_dir(real):
        return (f"GH_CONFIG_DIR ({cfg}) is not a Parzival exec runtime directory; "
                "only the what-did-i-github profile's rendered directory is accepted")
    hosts = os.path.join(real, "hosts.yml")
    if not os.path.isfile(hosts):
        return "the brokered GH_CONFIG_DIR holds no hosts.yml"
    try:
        with open(hosts) as fh:
            top = [ln.split(":", 1)[0] for ln in fh if ln.strip() and not ln[0].isspace()
                   and not ln.lstrip().startswith("#")]
    except OSError:
        return "the brokered hosts.yml is unreadable"
    if top != ["github.com"]:
        return "the brokered hosts.yml must configure github.com and nothing else"
    return None


def parzival_runtime_dir(real):
    """True when `real` is a Parzival exec runtime directory owned by this user."""
    parent, leaf = os.path.split(real)
    if not _RUN_DIR_RE.fullmatch(leaf):
        return False
    roots = [f"/dev/shm/parzival-{os.getuid()}"]
    xdg = os.environ.get("XDG_RUNTIME_DIR", "")
    if xdg:
        roots.append(os.path.join(os.path.realpath(xdg), "parzival"))
    if parent not in roots:
        return False
    try:
        st = os.stat(real)
    except OSError:
        return False
    return st.st_uid == os.getuid() and (st.st_mode & 0o077) == 0


def gh_env():
    """The environment gh runs with: sanitised on Linux, inherited unchanged on macOS."""
    if not ON_LINUX:
        return None   # subprocess inherits os.environ, as before KSA-358
    env = {k: v for k, v in os.environ.items() if k not in _GH_AMBIENT_VARS}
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


class GhResult:
    """One `gh api -i` call: HTTP status, headers, parsed body, and a failure reason."""

    def __init__(self, status=0, headers=None, data=None, error=""):
        self.status, self.headers, self.data, self.error = status, headers or {}, data, error

    @property
    def ok(self):
        return not self.error


class _GhBudget:
    """Bounds one run's GitHub work: a request count, a deadline, and a stop after a rate limit."""

    def __init__(self):
        self.reset()

    def reset(self):
        self.requests, self.started, self.stopped = 0, time.monotonic(), ""

    def refuse(self):
        """The reason the next request must not be made, or ""."""
        if self.stopped:
            return f"not attempted: {self.stopped}"
        if self.requests >= GH_MAX_REQUESTS:
            self.stopped = f"the run's GitHub request budget ({GH_MAX_REQUESTS}) was used up"
            return f"not attempted: {self.stopped}"
        if time.monotonic() - self.started > GH_DEADLINE:
            self.stopped = f"the run's GitHub time limit ({GH_DEADLINE}s) was reached"
            return f"not attempted: {self.stopped}"
        return ""


GH_BUDGET = _GhBudget()


def _rate_limited(status, headers, data):
    """Primary (remaining 0) or secondary (retry-after, or GitHub's message) rate limit."""
    msg = data.get("message", "") if isinstance(data, dict) else ""
    return (status == 429
            or (status == 403 and (headers.get("x-ratelimit-remaining") == "0"
                                   or "retry-after" in headers
                                   or "rate limit" in msg.lower())))


def run_gh(path):
    """Run `gh api -i <path>` and classify the answer (KSA-358 F2).

    Never raises. A non-2xx status, a rate limit, a timeout, an unreadable body or a
    gh that cannot run each come back with .error set, so a caller can tell a normal
    end of pagination from a failure on any page. Requests are counted against
    GH_BUDGET (KTA-131): once the budget, the deadline or a rate limit stops the run,
    every later call returns .error without running gh.
    """
    refused = GH_BUDGET.refuse()
    if refused:
        return GhResult(error=refused)
    GH_BUDGET.requests += 1
    try:
        result = subprocess.run([GH_BIN, "api", "-i", path], capture_output=True, text=True,
                                env=gh_env(), timeout=GH_TIMEOUT)
    except subprocess.TimeoutExpired:
        return GhResult(error=f"timed out after {GH_TIMEOUT}s")
    except OSError as exc:
        return GhResult(error=f"could not run {GH_BIN}: {exc.__class__.__name__}")
    head, _, body = result.stdout.replace("\r\n", "\n").partition("\n\n")
    lines = head.split("\n")
    try:
        status = int(lines[0].split()[1])
    except (IndexError, ValueError):
        return GhResult(error="no HTTP response from gh")
    headers = {}
    for line in lines[1:]:
        name, _, value = line.partition(":")
        headers[name.strip().lower()] = value.strip()
    try:
        data = json.loads(body) if body.strip() else None
    except json.JSONDecodeError:
        data = None
    if _rate_limited(status, headers, data):
        GH_BUDGET.stopped = f"GitHub rate limited the run (HTTP {status})"
        return GhResult(status, headers, data, f"rate limited (HTTP {status})")
    if not 200 <= status < 300:
        return GhResult(status, headers, data, f"HTTP {status}")
    if result.returncode != 0:
        return GhResult(status, headers, data, f"gh exited {result.returncode}")
    if data is None:
        return GhResult(status, headers, data, "unreadable response body")
    return GhResult(status, headers, data)


def _events_pagination_limit(res):
    """True for GitHub's documented end of the events feed: HTTP 422 past its 300-event cap."""
    msg = res.data.get("message", "") if isinstance(res.data, dict) else ""
    return res.status == 422 and "pagination is limited" in msg.lower()


def github_probe():
    """Authenticate to GitHub with `gh api -i /user`.

    Returns (login, token_expiry); token_expiry is the PAT's
    github-authentication-token-expiration header, or "" when GitHub sends none.
    Raises GitHubUnavailable when there is no usable credential or GitHub refuses it.
    """
    problem = github_credential_problem()
    if problem:
        raise GitHubUnavailable(problem)
    res = run_gh("/user")
    if not res.ok:
        raise GitHubUnavailable(f"GitHub authentication failed ({res.error})")
    login = res.data.get("login", "") if isinstance(res.data, dict) else ""
    if not login:
        raise GitHubUnavailable("GitHub /user returned no login")
    # The workload PAT belongs to GITHUB_USER; any other account is the wrong credential.
    if ON_LINUX and login != GITHUB_USER:
        raise GitHubUnavailable(f"GitHub /user is {login!r}, expected {GITHUB_USER!r}")
    return login, res.headers.get("github-authentication-token-expiration", "")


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


def _next_link(res):
    """The API path of the Link header's rel="next" page, or None.

    The header is matched as <url>; rel="..." pairs, never split on commas: the URLs
    themselves contain commas (affiliation=owner,collaborator,...).
    """
    for url, rel in re.findall(r'<([^>]*)>\s*;\s*rel="([^"]*)"', res.headers.get("link", "")):
        if rel == "next":
            m = re.fullmatch(r"https://api\.github\.com(/.*)", url)
            return m[1] if m else None
    return None


def gh_pages(path, max_pages):
    """Read a Link-paginated list endpoint.

    Returns (items, error, pages_read). error is "" when the list ended normally, a
    failure reason (naming the page) when a page could not be read, or "truncated" when
    max_pages were read and GitHub still offered a next page. Items read before a failure
    are kept.
    """
    items, page = [], 0
    while path:
        if page == max_pages:
            return items, "truncated", page
        res = run_gh(path)
        page += 1
        if not res.ok or not isinstance(res.data, list):
            return items, f"page {page} failed ({res.error or 'unexpected response shape'})", page - 1
        items.extend(res.data)
        path = _next_link(res)
    return items, "", page


def _activity_period(since):
    """The shortest /activity time_period reaching back past `since`, or None beyond a year."""
    start = datetime.fromisoformat(since.replace("Z", "+00:00"))
    age = datetime.now(timezone.utc) - start + timedelta(hours=1)   # an hour of margin
    for name, days in ACTIVITY_PERIODS:
        if age <= timedelta(days=days):
            return name
    return None


class GitHubScan:
    """What one run learned about GitHub, for the note, stderr and the run marker."""

    def __init__(self):
        self.commits_by_repo = {}   # full_name -> [commit dicts], newest first
        self.problems = []          # coverage gaps: github_complete is False when any exist
        self.warnings = []          # supplementary-source trouble that leaves coverage intact
        self.repos_listed = 0
        self.candidates = []        # (full_name, source)
        self.requests = 0


def list_repositories(scan):
    """Every repository the credential can read, from GET /user/repos (all affiliations).

    Returns {repo id: repository dict}. Raises GitHubUnavailable when the first page
    cannot be read, since then nothing is known; a later page's failure, or more than
    REPOS_MAX_PAGES pages, is a coverage problem and what was read is kept.
    """
    items, err, pages = gh_pages("/user/repos?per_page=100&visibility=all"
                                 "&affiliation=owner,collaborator,organization_member"
                                 "&sort=pushed&direction=desc", REPOS_MAX_PAGES)
    if err and pages == 0:
        raise GitHubUnavailable(f"could not list the repositories the credential can read ({err})")
    if err == "truncated":
        scan.problems.append(f"repository listing truncated after {pages} pages "
                             f"({len(items)} repositories); later repositories were not checked")
    elif err:
        scan.problems.append(f"repository listing {err}; repositories on later pages were not checked")
    repos = {}
    for r in items:
        if isinstance(r, dict) and r.get("full_name"):
            repos[r.get("id") or r["full_name"].lower()] = r
    scan.repos_listed = len(repos)
    return repos


def events_push_repos(since, scan):
    """Supplementary discovery: repositories named by PushEvents at or after `since`.

    The Events API is not authoritative (on 2026-12-20 it published no PushEvent for about
    45 hours, KTA-131), so any failure here is a warning, never a coverage problem.
    Returns {repo id or lower-case name: name}.
    """
    found = {}
    for page in range(1, EVENTS_MAX_PAGES + 1):
        res = run_gh(f"/users/{GITHUB_USER}/events?per_page=100&page={page}")
        if page > 1 and _events_pagination_limit(res):
            break
        if not res.ok or not isinstance(res.data, list):
            scan.warnings.append(f"events feed page {page} could not be read "
                                 f"({res.error or 'unexpected response shape'}); it is only a supplement "
                                 "to the repository listing")
            break
        for ev in res.data:
            if ev.get("type") == "PushEvent" and ev.get("created_at", "") >= since:
                repo = ev.get("repo") or {}
                if repo.get("name"):
                    found[repo.get("id") or repo["name"].lower()] = repo["name"]
        if len(res.data) < 100:
            break
    return found


def activity_tips(repo, default_branch, since, scan):
    """Branch tips to scan in `repo`: (sha or branch name, label) pairs, newest first.

    Read from the repository's own activity log, every entry at or after `since`: the
    newest pushed SHA of each ref updated, plus the tip a force push or branch deletion
    left behind. The default branch is always scanned by name. Returns (tips, ok), where
    ok is False when the activity could not be read completely.
    """
    tips = [(default_branch, default_branch)] if default_branch else []
    period = _activity_period(since)
    if period is None:
        scan.problems.append(f"{repo}: repository activity covers only the past year; only the "
                             f"default branch was checked")
        return tips, False
    items, err, _ = gh_pages(f"/repos/{repo}/activity?time_period={period}&per_page=100",
                             ACTIVITY_MAX_PAGES)
    ok = True
    if err:
        what = (f"more than {ACTIVITY_MAX_PAGES * 100} activity entries" if err == "truncated"
                else f"activity {err}")
        scan.problems.append(f"{repo}: {what}; only the default branch and the activity read "
                             "were checked")
        ok = False
    newest = {}      # ref -> (timestamp, sha)
    extra = []       # (timestamp, sha, label) left behind by force pushes and deletions
    for a in items:
        if not isinstance(a, dict) or a.get("timestamp", "") < since:
            continue
        ref, kind, t = a.get("ref", ""), a.get("activity_type", ""), a.get("timestamp", "")
        short = ref.removeprefix("refs/heads/")
        after, before = a.get("after") or ZERO_SHA, a.get("before") or ZERO_SHA
        if kind in ACTIVITY_COMMIT_TYPES and after != ZERO_SHA and t > newest.get(ref, ("", ""))[0]:
            newest[ref] = (t, after)
        if kind in ACTIVITY_OLD_TIP_TYPES and before != ZERO_SHA:
            extra.append((t, before, f"{short} before {kind.replace('_', ' ')}"))
    seen = {default_branch}
    for ref, (t, sha) in sorted(newest.items(), key=lambda kv: kv[1][0], reverse=True):
        if ref == f"refs/heads/{default_branch}":
            continue                     # the default branch is scanned by name already
        if sha not in seen:
            seen.add(sha)
            tips.append((sha, ref.removeprefix("refs/heads/")))
    for t, sha, label in sorted(extra, reverse=True):
        if sha not in seen:
            seen.add(sha)
            tips.append((sha, label))
    if len(tips) > MAX_TIPS_PER_REPO:
        scan.problems.append(f"{repo}: {len(tips)} branch tips changed; only the newest "
                             f"{MAX_TIPS_PER_REPO} were checked")
        tips = tips[:MAX_TIPS_PER_REPO]
    return tips, ok


def tip_commits(repo, tip, label, since, until, scan, is_default):
    """GITHUB_USER's commits reachable from `tip`, committed within [since, until)."""
    found = []
    for page in range(1, COMMITS_MAX_PAGES + 1):
        res = run_gh(f"/repos/{repo}/commits?sha={urllib.parse.quote(tip, safe='')}"
                     f"&since={since}&until={until}&author={GITHUB_USER}&per_page=100&page={page}")
        if not res.ok or not isinstance(res.data, list):
            reason = res.error or "unexpected response shape"
            if res.status == 409:
                break                    # "Git Repository is empty": no commits to report
            if not is_default and res.status in (404, 422):
                # A tip GitHub no longer holds (a rewritten or deleted branch whose commits
                # were collected): nothing left to report there.
                scan.warnings.append(f"{repo}: {label} ({tip[:7]}) is no longer on GitHub ({reason})")
            else:
                scan.problems.append(f"{repo}: commits page {page} failed ({reason}) on {label}")
            break
        found.extend(res.data)
        if len(res.data) < 100:
            break
    else:
        scan.problems.append(f"{repo}: more than {COMMITS_MAX_PAGES * 100} commits on {label}; list truncated")
    return found


def get_github_commits(since, until):
    """Find the day's commits on GitHub (KTA-131).

    Discovery: every repository the credential can read (GET /user/repos, all pages),
    narrowed to those whose pushed_at is at or after the day's start. pushed_at is the
    time of the newest ref update and never moves backwards, so a repository with a
    commit pushed on or after the day cannot fall outside it. PushEvents from the Events
    API are added as a supplement only.

    Retrieval: per candidate, the repository's activity log names every ref updated
    since the day's start (pushes, force pushes, PR and merge-queue merges, new and
    deleted branches); each changed tip and the default branch are read with the commits
    API (author GITHUB_USER, committer date within the UTC day). Commits are de-duplicated
    by full SHA, so one on several branches is reported once.

    Returns a GitHubScan. Raises GitHubUnavailable only when the repository listing's
    first page cannot be read.
    """
    scan = GitHubScan()
    listed = list_repositories(scan)
    by_name = {r["full_name"].lower(): key for key, r in listed.items()}
    candidates = {key: (r, "listing") for key, r in listed.items()
                  if (r.get("pushed_at") or "") >= since}
    for key, name in events_push_repos(since, scan).items():
        if key in candidates or name.lower() in by_name and by_name[name.lower()] in candidates:
            continue
        if key in listed or name.lower() in by_name:
            # Listed but not pushed since the day began: pushed_at says no new commits arrived.
            continue
        res = run_gh(f"/repos/{name}")
        if not res.ok or not isinstance(res.data, dict):
            scan.warnings.append(f"{name}: named by the events feed but not readable ({res.error or 'unexpected response shape'})")
            continue
        candidates[res.data.get("id") or name.lower()] = (res.data, "events feed")

    for _, (r, source) in sorted(candidates.items(), key=lambda kv: kv[1][0]["full_name"].lower()):
        repo, default = r["full_name"], r.get("default_branch") or ""
        scan.candidates.append((repo, source))
        tips, _ = activity_tips(repo, default, since, scan)
        commits = {}
        for tip, label in tips:
            for c in tip_commits(repo, tip, label, since, until, scan, is_default=(tip == default)):
                sha = c.get("sha", "")
                if sha and sha not in commits:
                    commit = c.get("commit", {})
                    commits[sha] = {
                        "sha": sha[:7],
                        "full_sha": sha,
                        "message": (commit.get("message") or "").split("\n")[0],
                        "date": (commit.get("committer") or {}).get("date", ""),
                        "author": (commit.get("author") or {}).get("email", ""),
                    }
        print(f"GitHub: {repo} ({source}, pushed {r.get('pushed_at') or 'unknown'}): "
              f"{len(tips)} branch tip(s) read, {len(commits)} commit(s)", file=sys.stderr)
        if commits:
            scan.commits_by_repo[repo] = sorted(commits.values(), key=lambda c: c["date"], reverse=True)
    scan.requests = GH_BUDGET.requests
    return scan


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
    # KSA-358 F5: on the brokered Linux path (the what-did-i wrapper ran us under
    # Parzival) the only accepted Gitea credential is Parzival's; never fall back to
    # an ambient session token. Gitea is then reported unavailable (gitea_ok=false).
    if ON_LINUX and os.environ.get("WHATDIDI_BROKERED") == "1":
        print("Warning: Parzival delivered no Gitea credential; not falling back to an "
              "ambient OpenBao token", file=sys.stderr)
        return None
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
                   github_problems=(), github_warnings=()):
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
    if github_problems:
        lines.append("> **GitHub INCOMPLETE — some activity may be missing:**")
        for problem in github_problems:
            lines.append(f"> - {problem}")
        lines.append("")
    if github_warnings:
        for warning in github_warnings:
            lines.append(f"> Note: {warning}")
        lines.append("")
    if github_commits:
        for repo, commits in sorted(github_commits.items()):
            lines.append(f"#### {repo}\n")
            for c in commits:
                lines.append(f"- `{c['sha']}` {c['message']} ({format_date(c['date'])})")
            lines.append("")
    elif not github_problem and not github_problems:
        lines.append(no_commits)
    elif github_problems:
        # Coverage is incomplete: never claim a quiet day (R2-2).
        lines.append("*(none found in the part of GitHub's activity that could be read)*\n")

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
                     github_error="", github_token_expires="", github_login="", scan=None):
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
        "github_login": github_login,
        "gitea_ok": gitea_ok,
        "github_commits": sum(len(v) for v in github_commits.values()),
        "gitea_commits": sum(len(v) for v in gitea_commits.values()),
        "written_at": datetime.now(timezone.utc).isoformat(),
        # systemd's id for this execution (empty outside systemd): lets the acceptance
        # harness prove the marker came from the run it started (KSA-358 F5).
        "invocation_id": os.environ.get("INVOCATION_ID", ""),
    }
    if scan is not None:
        # KTA-131: how GitHub was covered. Counts and repository names only, never a credential.
        marker.update({
            "github_discovery": "repository-listing+activity",
            "github_repos_listed": scan.repos_listed,
            "github_repos_checked": [f"{name} ({source})" for name, source in scan.candidates],
            "github_requests": scan.requests,
            "github_warnings": scan.warnings,
        })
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
    github_commits, github_problems, github_warnings, scan = {}, [], [], None
    github_problem, github_expiry, github_ok, github_login = None, "", False, ""
    GH_BUDGET.reset()
    try:
        github_login, github_expiry = github_probe()
        github_ok = True
        scan = get_github_commits(since, until)
        github_commits, github_problems, github_warnings = scan.commits_by_repo, scan.problems, scan.warnings
        print(f"GitHub discovery: {scan.repos_listed} repositories listed; {len(scan.candidates)} "
              f"pushed since {since} ({sum(1 for _, s in scan.candidates if s != 'listing')} "
              f"from the events feed); {scan.requests} API requests", file=sys.stderr)
    except GitHubUnavailable as exc:
        github_problem = str(exc)
        print(f"Error: GitHub UNAVAILABLE: {github_problem}", file=sys.stderr)
    for problem in github_problems:
        print(f"Error: GitHub INCOMPLETE: {problem}", file=sys.stderr)
    for warning in github_warnings:
        print(f"Warning: GitHub: {warning}", file=sys.stderr)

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
                             github_problems, github_warnings)

    out_path = write_output(target, content)

    # Reachability probes, not commit counts: an empty report is ambiguous on its
    # own — a quiet day and a broken credential both produce zero commits.
    github_complete = github_ok and not github_problem and not github_problems
    gitea_ok = bool(token) and gitea_get("/user", token) is not None
    github_error = github_problem or "; ".join(github_problems)
    write_run_marker(target, out_path, github_ok and not github_problem, gitea_ok,
                     github_commits, gitea_commits, github_complete=github_complete,
                     github_error=github_error, github_token_expires=github_expiry,
                     github_login=github_login, scan=scan)

    print(f"\nWritten to: {out_path}\n", file=sys.stderr)
    print(content)

    # KSA-358: an incomplete GitHub section is a failed run on Linux, so systemd and
    # sentinel see it, not only check-what-did-i. macOS keeps exiting 0, as before.
    if ON_LINUX and not github_complete:
        sys.exit(1)


if __name__ == "__main__":
    main()
