---
title: RUNBOOK
tags: [runbook, operations]
vault_link: runbooks/home-kinscoe-tools.md
source_path: /home/kinscoe/tools/RUNBOOK.md
---

> 📓 Indexed in the PKM knowledge vault at `runbooks/home-kinscoe-tools.md` (symlink → this file).

# RUNBOOK

Operational reference for the scripts in this repo. Each entry covers purpose,
usage, and notable behavior. Keep this in sync when script functionality changes.

## `gitcf`

Python TUI that surfaces every untracked, modified or deleted file in the
current git repo, lets you multi-select which to commit via an urwid checkbox
picker,
commits the selection (one batch commit when a memo is given; one commit per
file otherwise), then pushes `HEAD` to `origin`.

Every commit message it writes is prefixed with `Committed by gitcf tool:`
and a single trailing space, so gitcf-authored commits are identifiable in
`git log`.

The historical bash implementation (single-file argument, no push) has been
replaced.

### Usage

```bash
gitcf                # run from anywhere inside a git repo
gitcf --no-prefix    # commit without the "Committed by gitcf tool: " prefix
gitcf --no-fetch     # skip the pre-commit fetch and the freshness warning
gitcf -h | --help
```

No file arguments — the picker is the only interface. `--no-prefix` and
`--no-fetch` are the only accepted arguments, in any order and in any
combination; anything else exits non-zero with the usage text on stderr.

### Behavior

- Repo root is resolved via `git rev-parse --show-toplevel`. Errors out if
  not inside a git repo.
- **A denylisted repo is refused outright, before anything else runs.** Right after resolving
  the repo root, gitcf checks it (and every parent directory) against
  `~/.config/gitcf/ignore.txt` — one path per line, `~` expanded, blank lines and `#` comments
  skipped, same format as `check-git-repos`' `~/.config/check-git-repos-source/ignore.txt`
  (a **separate** file, though: that one is which repos to skip *scanning*, this one is which
  repos gitcf must never *commit or push to* — a repo can need ordinary fetching to stay in
  sync while still being unsafe to write into by hand, e.g. `~/Projects/private/pim-records`,
  which is Radicale's own auto-committed history mirrored from `web1`). A match prints
  `ERROR: <repo> is denylisted for gitcf (see ~/.config/gitcf/ignore.txt) — use plain git
  commands instead.` and exits 1 — no `git status` is run, no picker opens. This is a hard
  block with **no `--force`/bypass flag**: plain git commands still work in a denylisted repo,
  only gitcf's automatic commit+push is refused. A missing `ignore.txt` means an empty
  denylist, not an error. The file itself is host-local config, not tracked in any repository.
- **The target branch is always announced.** gitcf has no branch awareness of its own — it
  commits and pushes whatever is currently checked out, main, a feature branch, or a
  worktree's own branch, without distinguishing between them. Before anything else it prints
  `Committing to branch: <branch>` to stderr, so the branch about to receive commits/push is
  always visible rather than assumed. If the branch name matches an issue-key pattern
  (`[A-Z][A-Z0-9]*-\d+`, e.g. `KDA-10`, `KEVIN-91`) it also prints a reminder that
  `when-creating-a-youtrack-ticket.md` §12 expects a comment on that issue for each commit —
  gitcf makes no YouTrack calls itself, this is a printed nudge only. The same branch name is
  echoed again in the `Pushing <branch> to origin...` line before the push runs.
- **The branch is compared against its upstream before the picker opens, and a stale branch is
  warned about.** gitcf used to contact the remote for the first time at push time, so it would
  commit onto a branch the remote had moved past and only discover it when the push was
  rejected — by which point the commit already existed on a diverged branch (`KTA-13`). It now
  runs `git fetch --quiet origin`, compares with
  `git rev-list --left-right --count HEAD...@{upstream}`, and prints to stderr when the branch
  is behind:

  ```text
  WARNING: main has diverged from origin/main — 1 ahead, 2 behind.
    A push will be rejected until you reconcile:
        git pull --rebase origin main
    Continuing anyway; Ctrl-C to stop.
  ```

  It says `has diverged from` when there are local commits too and `is behind` when there are
  not — git's own push hint says "is behind" for both, which is the wrong word for the first.

  **This is advisory and never blocks**, matching the branch-name print, the `CHECKPOINT.md`
  note and the project-branch reminder around it: gitcf is a picker, not a policy enforcer, and
  committing onto a stale branch is recoverable. The one hard block in this tool remains the
  repo denylist above.

  Three cases produce no warning at all, deliberately: a branch that is up to date, a branch
  with **no upstream** (a brand-new local branch has nothing to be behind), and a run given
  `--no-fetch`. **A failed fetch is not fatal** — gitcf is useful without a network, so an
  unreachable origin prints `Note: could not reach origin — comparing <branch> against the last
  known state of <upstream>.` and carries on against whatever the last fetch left behind. Note
  that those stale refs are exactly what hides a divergence, so a `--no-fetch` run or an offline
  one can legitimately stay silent about a branch that is in fact behind.
- `git status --porcelain -z` enumerates untracked, modified, staged-add,
  staged-modify, renamed and deleted entries.
- **A rename or copy git has already detected (`R`/`C` codes — e.g. after `git mv`, or
  `git add -A` over a moved file) is labeled and committed as one.** `git status -z` emits
  both the destination path and the source path for these records; gitcf keeps both, shows
  `old-name.txt → new-name.txt` in the picker instead of just the destination, and commits
  with `Renamed <old> → <new>` (or `Copied <old> → <new>` for a `C` code) instead of the
  generic `Modified <name>` it used to fall through to.
- **A rename git has *not* yet detected — a plain `mv` with no `git add` — still shows up as
  two separate entries, and deletions in general are offered like anything else.** This used
  to be hidden, on the theory that a removed file's name made no meaningful message. That
  quietly hid the second half of every plain-`mv` rename: moving or promoting a file leaves
  the new name untracked beside the old name as a not-yet-staged deletion, and committing
  only the half gitcf showed stranded the
  deletion in the working tree, where it resurfaced later as a mystery `deleted:` entry in
  `git status`. Select both halves and the rename lands whole. Give a memo while you are at
  it: batch mode stages both into one commit, where git pairs them and records an actual
  `R100` rename. Per-file mode (no memo) is still correct — two commits, nothing stranded —
  it just cannot show the pairing, because the halves land one commit apart. (Confirmed
  during the KDA-9 review — this was already working correctly; no code change was needed
  for it.)
- **`CHECKPOINT.md` is withheld from the picker outright, and its presence is announced.**
  `CHECKPOINT.md` is deliberately left untracked but visible at a repo's root — it is the
  handoff marker between AI sessions and must never be committed (see
  `~/ai/directives/gitignore.md`'s "Must never do" and `project-planning-with-ai.md`). gitcf
  excludes it from `git status` output before the picker ever sees it, so it cannot be
  selected, committed, or pushed by this tool under any circumstance. If a `CHECKPOINT.md`
  exists at the repo root, gitcf also prints a one-line note to stderr before the picker
  opens — `Note: CHECKPOINT.md present at repo root — AI work may be in flight; review the
  picker carefully before committing.` — since its presence is a signal that a session may
  still have work in progress, even though the file itself never appears as a pickable entry.
- **Unresolved merge conflicts are withheld, and named.** The seven unmerged codes
  (`UU`, `DD`, `AU`, `UD`, `UA`, `DU`, `AA`) never reach the picker: `git add` on one of
  them marks the conflict resolved and stages whatever is in the file, `<<<<<<<` markers
  included. They are printed to stderr before the TUI opens — `Skipping N unresolved merge
  conflict(s) — resolve, then git add:` — so they are visibly withheld rather than silently
  missing. If nothing else is pending, gitcf says so and exits 1 without opening the picker.
  A conflict that has been resolved and staged reports with a blank worktree column —
  a staged modification, addition or deletion — and appears normally.
- The TUI shows each entry as `[XY]  path` with an urwid `CheckBox`. Keys:
  - `Space` toggles selection
  - `↑` / `↓` move focus
  - `Enter` confirms
  - `q` / `Esc` cancels (no commits, no push)
- After confirming selection, the script prompts once for `Commit memo (optional, Enter for default):`
  - **With a memo**: all selected files are staged together and committed in a
    single `git commit -m "<memo>"`.
  - **Without a memo** (press Enter): each file gets its own commit using the
    default scheme — `Added <basename>` for an untracked entry (`??`),
    `Deleted <basename>` for a deletion, whether or not that deletion has
    already been staged, `Modified <basename>` otherwise.
- **Staging skips anything already in the index.** Before either commit path,
  each selected entry is staged with `git add` — *unless* its porcelain
  worktree column is blank, which means the change is already recorded in the
  index in full and `git add` has nothing left to do. That covers a staged
  deletion, modification, addition or rename alike. For a staged deletion
  (index column `D`, worktree column blank) the skip is load-bearing rather
  than tidy: the path is gone from the working tree *and* gone from the index,
  so the pathspec matches nothing and git exits 128. Any other staging failure prints
  `ERROR: could not stage <path>: <git's message>` — in the per-file path that
  file is skipped and the run continues, in the batch path the run aborts
  without committing, since the memo was written for the whole selection.
- **Commit message prefix.** Both message paths above are prepended with
  `Committed by gitcf tool:` and a trailing space before the commit is made, so
  every gitcf commit is greppable in history. Pass `--no-prefix` to skip it for that run.
  Prefixing is idempotent — a message that already starts with the prefix is
  left alone, which matters at the retry prompt below (it echoes the previous,
  already-prefixed message back).
- **Empty-index skip.** Before each commit, and again after any commit
  failure, gitcf runs `git diff --cached --quiet` to ask whether anything is
  actually staged. If nothing is, the file is skipped with
  `Skipping <path>: already committed by an earlier commit in this run` (or
  `Nothing to commit: the selected files are already committed.` in the batch
  path) instead of entering the retry prompt below. See *Troubleshooting* for
  why this case exists.
- If a `git commit` fails — typically a `pre-commit` / `commit-msg` hook such
  as the spellcheck hook — the script does not crash. It prompts
  `Commit failed. Enter a new message, or press Enter to retry '<prev>', or 'q' to abort:`
  and retries with the message you supply (prefix reapplied per the rule
  above). Entering `q` aborts with git's exit code; already-made commits stay
  in place. The prompt is offered **only** when something is still staged — an
  empty index is never a message problem, so it is never retried.
- After all commits are made, `git push origin HEAD` is run once.
- **A rejected push is explained, not raised.** The push used to be the one git call in the
  commit path with no error handling, so an ordinary non-fast-forward rejection surfaced as an
  uncaught Python traceback and the summary below never printed — leaving no record of what the
  run had just committed (`KTA-13`). It is now wrapped: on failure gitcf prints the run's
  commits under `Committed N files this run, NOT pushed:`, then re-reads the ahead/behind
  counts and says what to do about them:

  ```text
  Push of main to origin failed.
    main has diverged from origin/main — 1 ahead, 2 behind.
    Reconcile, then push:
        git pull --rebase origin main
        git push origin main
    Your commits are safe on the local branch until then.
  ```

  When the branch is *not* behind — the push failed for some other reason, a permissions
  problem or a rejecting hook — it says so plainly and points at git's own output above,
  rather than guessing. Either way the exit is git's own non-zero code with no traceback, and
  the commits stay on the local branch.
- On success, a final summary lists each commit message alongside the
  absolute path of the file it covered:

  ```text
  Committed and pushed 2 files:
    Committed by gitcf tool: Added foo.txt      /Users/me/repo/foo.txt
    Committed by gitcf tool: Modified bar.go    /Users/me/repo/sub/bar.go
  ```

  If every selected file was skipped, the summary is replaced by
  `No new commits were made in this run.` (the push still runs, so any
  pre-existing local commits are flushed).
- A failing `git commit` is handled by the retry prompt described above, and a rejected
  `git push` by the explanation above. A failing `git add` still raises `CalledProcessError`
  and exits non-zero with git's own output visible. No partial-state cleanup in any case —
  already-made commits stay in place so the user can retry the push or fix the issue.

### Troubleshooting

#### The retry prompt repeats forever and no message works

**Symptom.** The first file commits fine, then gitcf prints a `git status`
dump ending in `no changes added to commit` followed by
`Commit failed. Enter a new message, or press Enter to retry '…', or 'q' to abort:`
— over and over, no matter what message is typed.

**Cause.** The repo has a `pre-commit` hook that regenerates derived files and
re-stages them. `~/KnowledgeVault` is the known case: its
`.githooks/pre-commit` refreshes `PKM/toc.md`, `PKM/index.md`,
`PKM/runbooks/index.md`, and `PKM/moc-map.md`, then `git add`s whichever
changed. If you select several of those files in the picker, the **first**
commit sweeps all of them in. gitcf then reaches the second one, stages
nothing, and `git commit` exits non-zero with an empty index. Before the fix
below, gitcf assumed every commit failure was a message problem and looped on
the retry prompt, which can never succeed.

**Resolution.** Fixed 2026-08-08 by the empty-index skip described under
*Behavior*: gitcf now checks `git diff --cached --quiet` and skips the file
rather than prompting. On a gitcf build without that check, press `q` to
abort — the earlier commits are already made and the tree is intact; then
re-run `gitcf` and select only files that are genuinely still modified.

**Verify.** In `~/KnowledgeVault`, select two or more of the hook-generated
files in one run. Expected output is one commit followed by
`Skipping PKM/moc-map.md: already committed by an earlier commit in this run
(a pre-commit hook swept it in).` and no retry prompt.

#### `fatal: pathspec '<file>' did not match any files`, then a Python traceback

**Symptom.** After the memo prompt, gitcf prints
`fatal: pathspec '<file>' did not match any files` and dies on a
`subprocess.CalledProcessError` traceback ending in `returned non-zero exit
status 128`. Nothing is committed, though some of the selection has been
staged.

**Cause.** The named file's deletion was **already staged** — porcelain index
column `D` with a blank worktree column, which `git status` shows under
*Changes to be committed*. gitcf offered it in
the picker (correctly: it is committable) and then ran `git add` on it anyway.
A path that is gone from the working tree *and* gone from the index matches
nothing, so git exits 128, and gitcf had no handler for a failing `git add`.

Typically reached by `rm`ing a file, running `gitcf`, and hitting this on a
*different* file that an earlier aborted run had already staged — so the
filename in the error moves between runs, which makes it look like a
spreading problem rather than one repeated state.

**Resolution.** Fixed 2026-09-20 under
<https://youtrack.kevininscoe.com/issue/APP-40> by the staging skip described
under *Behavior*. On a gitcf build without it, stage the rest of the deletion
by hand — `git rm --cached <file>` is not needed; the deletion is already
staged, so just `git commit` — or `git reset` to unstage everything and
re-run.

**Verify.** In a throwaway repo, `rm a.txt && git add a.txt` to stage the
deletion, `rm b.txt` to leave one unstaged, then run gitcf and select both.
Expected: both commit, in either memo or per-file mode, with no traceback.

#### `! [rejected] HEAD -> <branch> (non-fast-forward)`, then a Python traceback

**Symptom.** The commit succeeds and is announced, then the push is rejected and gitcf dies on
a `subprocess.CalledProcessError` traceback ending in `returned non-zero exit status 1`. The
`Committed and pushed N files:` summary never appears, so the run ends with no record of what
it committed.

**Cause.** Two things at once. The branch had fallen behind its upstream — usually because a
pull request was merged on the forge, or another machine pushed, while the working tree sat
idle — so the push could not fast-forward. And the push was the one git call in the commit
path with no `CalledProcessError` handler, so an ordinary git outcome surfaced as a stack
trace.

The commit itself is fine. It exists on the local branch; only the push failed.

Git's own hint compounds the confusion by saying the branch *"is behind"* when it has in fact
diverged — a local commit plus remote commits, not simply a lagging branch.

**Resolution.** Fixed 2026-09-20 under
<https://youtrack.kevininscoe.com/issue/KTA-13> by the pre-commit freshness warning and the
push error handling described under *Behavior*. Reconcile and push by hand:

```bash
git pull --rebase origin <branch>
git push origin <branch>
```

On a gitcf build without the fix, the same two commands resolve it — the traceback is noise,
not damage.

**Verify.** With a throwaway bare repo and two clones: push a commit from the second clone so
the first falls behind, commit locally in the first, then run gitcf there. Expected: the
freshness warning before the picker, and — if you continue anyway — a rejected push that
prints the run's commits and the `git pull --rebase` remedy, with no traceback.

### First-run venv bootstrap

If `urwid` is not importable from the system Python, the script creates
`~/.local/share/gitcf-venv/`, `pip install`s `urwid` into it, and re-execs
itself under that venv's interpreter. Subsequent runs reuse the venv with
no further setup.

### Dependencies

`git`, `python3`, `urwid` (auto-installed into a per-user venv on first
run). `readline` is imported when present so backspace / line-editing
work in any future `input()` prompts.

---

## `ai-checkpoint`

Change **one lane section** of a repository's `CHECKPOINT.md` safely, and keep a verified
recovery copy of every version **outside the repository**. It exists because an agent emptied
`~/Projects/private/matamo/CHECKPOINT.md` with a failed inline `awk` edit, and the only way
back was `/home_backup` (<https://youtrack.kevininscoe.com/issue/AI-99>).

The rules it implements are in `~/ai/directives/project-planning-with-ai.md`. That directive
requires every checkpoint mutation to go through this helper, and says what to do if it is
unavailable: leave the checkpoint unchanged and report the blocker. Never fall back to an
improvised edit.

### What it protects against, and what it does not

- **Protects against editing mistakes**: a failed or partial rewrite, an agent clobbering
  another lane, a truncated or empty file, two agents writing at once, and an interrupted write.
- **Does not protect against losing the disk.** The history lives on the same machine as the
  checkpoint. Disk loss is covered by the ordinary filesystem backups. On the FLDW that is
  `backup-local-disks.service`, which mirrors `/home` (the history included) to `/home_backup`
  five times a day.

### Installation

There is nothing to install beyond this repository. `ai-checkpoint` is a single Python file
(standard library only) at the root of `~/tools`, which is on `PATH` on every host that has a
`~/tools` clone. After the change merges, each host picks it up with `git pull` (see *Rollout*).

```bash
command -v ai-checkpoint      # expect ~/tools/ai-checkpoint
ai-checkpoint --help
```

### Usage

Run it from anywhere inside the repository. A linked worktree under `ai-wt/` is fine: the
checkpoint is always the one at the **primary working tree's root**. `--repo PATH` names the
repository explicitly.

```bash
# Add this lane's section (fails, unchanged, if the lane already exists)
ai-checkpoint add    --lane "$LANE_ID" --section ~/tmp/my-lane.md

# Replace this lane's section (fails, unchanged, if the lane is not there)
ai-checkpoint update --lane "$LANE_ID" --section ~/tmp/my-lane.md

# Remove this lane's section. The file is deleted only when nothing else is left in it
# (see "Removing a lane is not deleting the file" below)
ai-checkpoint remove --lane "$LANE_ID"

# The same, with the section on stdin, against another repository
ai-checkpoint update --repo ~/Projects/private/matomo --lane "$LANE_ID" --section - < my-lane.md

# Read-only
ai-checkpoint status            # lanes, lock holder, history location
ai-checkpoint status --json --lane "$LANE_ID" --since TIME   # lane evidence (see below)
ai-checkpoint where             # the checkpoint, lock, id file and history paths
ai-checkpoint history           # recovery versions, newest first
ai-checkpoint show VERSION      # one version's source, time, operation and lanes
ai-checkpoint show VERSION --content
ai-checkpoint diff VERSION      # that version against the current file
ai-checkpoint diff VERSION OTHER
ai-checkpoint repos             # every recovery history on this host
ai-checkpoint lock-status
```

`--section` takes the lane's **complete section**, from its `## Lane <id>` heading to its last
line, and nothing else. An agent never supplies the whole file. The section must hold exactly
that one lane and meet the directive's required metadata:

- a `Started: YYYY-MM-DD HH:MM` line before the first `###` subsection;
- at most one `Ticket:` line, of the form `Ticket: KEY-N — URL`. Work with no ticket omits the
  line, and `N/A`, `none`, `TBD` and the like are refused;
- a non-empty `### Summary` and a non-empty `### Collision scope`;
- at least one task checkbox line (`- [ ] …` or `- [x] …`).

Outside a git repository the helper never chooses a location. Pass the directory Kevin chose:

```bash
ai-checkpoint add --dir ~/Projects --lane "$LANE_ID" --section ~/tmp/my-lane.md
```

There the lock is `<dir>/.ai-lanes.lock` and the checkout identity is `<dir>/.ai-checkpoint-id`.
`--dir` pointing inside a git repository is refused.

### Every mutation is one validated transaction

`add`, `update`, `remove`, `restore` and `migrate` all run the same sequence:

1. Take the shared lock (`<git-common-dir>/ai-lanes.lock`, the same `mkdir` lock the directive
   has always used, so every worktree shares it).
2. Reread `CHECKPOINT.md` under the lock.
3. If the file exists, save and **verify** a recovery copy of it. If that fails, stop: the
   checkpoint is left unchanged (exit 7).
4. Generate the proposed file in memory, from the current file and the one lane section.
5. Validate it: every lane heading well formed and unique, exactly the intended lane added,
   replaced or removed, **every other lane byte for byte as it was**, the header unchanged, and
   nothing empty or truncated. A line count is not used as a check.
6. Write it to a uniquely named temporary file beside the checkpoint
   (`.ai-checkpoint-tmp.<host>.<pid>.<random>`, on the same filesystem), with the current
   file's mode and group, then read it back and compare.
7. Confirm the live file has not been changed by something else meanwhile, and that the lock
   is still this process's.
8. Publish: an atomic `rename` over the live file. Removing the last lane **deletes** the file
   instead only when nothing else is in it; an empty `CHECKPOINT.md` is never written. A first creation is published with
   `link`, so it never overwrites a file that appeared meanwhile and never exposes a partial
   header.
9. Record the resulting version, or an intentional-deletion record.
10. Release the lock, remove temporary files, then apply retention.

A file that exists but holds no lane sections (the matamo failure) is refused by `add`,
`update` and `remove`, with a pointer to `history` and `diff`. It is a recovery case for Kevin
to decide, not something to write on top of.

**Removing a lane is not deleting the file (AI-99).** `remove` takes out one lane section and
nothing else. The file is deleted only when nothing is left in it: no other lane and no older
work record. A checkpoint written before lane sections existed (its own level-2 headings and
unfinished `- [ ]` tasks above the first `## Lane` heading, like `PIM-18` in
`host-rpi5-core-config`) is such a record. When it is there, removing the last lane keeps the
file, and everything outside the removed lane stays byte for byte as it was, with the same
lock, recovery snapshot, validation and atomic replacement as any other change. A lane-less
file that still holds such a record can take a new lane with `add`; a lane-less file that holds
only the standing header is still treated as damaged. `remove` refuses, changing nothing, when
the target lane's boundary is ambiguous: a malformed `## Lane` heading anywhere in the file, or
a level-1 or level-2 heading (other than `## Lane`) inside the target lane, which may be another record pasted after it.

### Migrating legacy lane headings (AI-106)

Older writers put a title, ticket or status after the lane id, as in
`## Lane ABC-123 — example title — PAUSED 2026-10-22 12:05`. Every mutation parses the
whole file first, so **one** such heading refuses `add`, `update` and `remove` for every lane in
the repository (exit 6, `malformed lane heading`). `migrate` repairs that and nothing else:

```bash
ai-checkpoint migrate --repo ~/Projects/example            # preview (exit 9)
ai-checkpoint migrate --repo ~/Projects/example --yes \
    --approved "AI-106 comment 2026-10-28"                          # apply
```

- Each malformed heading becomes `## Lane <id>`, where `<id>` is the first word after
  `## Lane` (minus a trailing `,;:.`). The rest of the old heading is kept, not dropped: it goes
  on a `Title:` line under a blank line directly beneath the new heading.
- Nothing else in the file changes. Well-formed lanes, the header, an older work record above
  the first lane, and every line of the migrated lanes' bodies are all kept byte for byte, and
  line endings (`\n` or `\r\n`) are preserved.
- A preview is the default. The headings belong to other lanes, so applying needs both `--yes`
  and `--approved WHERE`, naming where Kevin directed it. That text is recorded in the version's
  summary.
- It runs as one transaction like every other mutation (operation `migrate`), so the original is
  in the recovery history and `restore` can put it back.
- It refuses, changing nothing (exit 6), when a malformed heading has no usable lane id, or when
  the rewritten id would duplicate another lane. The duplicate case is when the same session
  wrote a second section for a second ticket. Choosing a new id for it is Kevin's decision.
- **`--id LINE=NEWID`** (repeatable) gives the legacy heading on line `LINE` (the line number the
  preview prints) the id `NEWID` instead of its first word. Use it once Kevin has chosen the id
  for a duplicate. The heading's whole old text after `## Lane`, original id included, becomes
  its `Title:` line, so nothing is lost:

  ```bash
  ai-checkpoint migrate --repo ~/Projects/example --id 463=abc123-DEF-42                # preview
  ai-checkpoint migrate --repo ~/Projects/example --id 463=abc123-DEF-42 --yes \
      --approved "AI-106 comment 2026-10-28"                                              # apply
  ```

  `--id` is refused (exit 2, nothing changed) when it names a line that is not a legacy heading
  (`migrate` never renames a well-formed lane), a line past the end of the file, the same line
  twice, or an invalid id. A new id that still duplicates another lane is refused as above
  (exit 6).
- It does not add the `Started:`, `Ticket:`, `### Summary` or `### Collision scope` that a
  legacy lane may lack. Those are checked only when the lane's owner next writes it with `update`.
- A file with no malformed heading, or no file at all, is reported and left alone (exit 0).

### Lane evidence for ConTower (`status --json`, AI-175)

ConTower's ALL STOP (CT-84) must establish that a session saved its checkpoint lane for the
current shutdown request. It does this without parsing this helper's storage and without reading
checkpoint text. `status --json` gives it that evidence:

```bash
ai-checkpoint status --json --repo /path/in/repo --lane "$LANE_ID" --since 2026-12-16T19:30:00-05:00
ai-checkpoint status --json --dir "$CHOSEN_DIR" --lane "$LANE_ID"   # outside git
ai-checkpoint status --json                                         # every lane, no verdict
```

It is strictly read-only. It takes no lock. It creates no repository id file, history directory
or temporary file, and it never prunes. It prints no checkpoint text, only lane ids, version
ids, times, operations and the helper's own fixed messages. Errors other than usage errors go
into the JSON, never to stderr, so no file content can leak through them. Plain `status` is unchanged, and `--lane` and
`--since` are refused without `--json`. `--since` is RFC 3339 with seconds and an offset (`Z`
or `±HH:MM`, optional fraction). Times are compared as instants, so
`2026-12-17T00:30:00Z` and `2026-12-16T19:30:00-05:00` are the same request.

**A lane's evidence is its own last change.** It is the newest recovery record whose `lane` is
the requested lane and whose operation is `add`, `update` or `remove`. A newer version that
only carries an unchanged copy of the lane, because another lane changed, is not its evidence.
The record is believed only when all of these hold:

- its repository id, checkpoint path, primary checkout and location kind match the location
  asked about, so the same lane id in another repository or a copied directory never counts;
- its version id matches its file name and its time;
- its stored copy matches its checksum, size and lane list;
- the lane's current text is byte for byte the text in that copy.

A lane edited by hand, or last changed by `restore` or `migrate`, therefore reads as
unconfirmed until its next `update`. So does a lane whose record was pruned after 90 days.

The document, schema `ai-checkpoint.status/1` (pinned by `tests/test_ai_checkpoint.py`), with
synthetic values:

```json
{
 "applicable": true,
 "basis": null,
 "checkpoint": "present",
 "exit_code": 0,
 "generated_at": "2026-12-17T00:41:07.512204Z",
 "lane": {"confirmed": true, "lane": "0aaa1111-2222-4333-8444-555555555555", "operation": "update",
          "problem": null, "state": "present", "updated_since": true,
          "utc": "2026-12-17T00:40:55.118342Z", "version": "20261217T004055.118342Z-3f2a9c1e"},
 "lanes": [{"confirmed": true, "lane": "0aaa1111-2222-4333-8444-555555555555", "operation": "update",
            "problem": null, "state": "present", "updated_since": true,
            "utc": "2026-12-17T00:40:55.118342Z", "version": "20261217T004055.118342Z-3f2a9c1e"}],
 "location": {"checkpoint": "/work/example/CHECKPOINT.md", "kind": "git", "root": "/work/example"},
 "problems": [],
 "repository_id": "6c1f0e9a2b7d4c3e8f5a1b2c3d4e5f60",
 "schema": "ai-checkpoint.status/1",
 "since": "2026-12-17T00:30:00.000000Z"
}
```

A lane's `state` is `present`, `removed` (its last recorded change removed it) or `missing`
(no record of it, and not in the file). `confirmed` is true only for a present lane whose
evidence passed every check above; otherwise `problem` says why. `updated_since` is set when
`--since` was given and the lane's last change is known.

| Exit | Without `--lane` | With `--lane` |
| --- | --- | --- |
| `0` | The location was read. It confirms no lane; read `lanes` | The lane is present and confirmed, and changed at or after `--since` if given |
| `1` | Cannot be established: git failed, timed out or is missing; the directory, checkpoint or history cannot be read; the checkpoint cannot be split into lanes; or something changed during the read | The same, or the lane's evidence failed a check (`lane.problem`) |
| `2` | Invalid usage: a bad `--since` or lane id, `--lane`/`--since` without `--json`, or `--dir` inside a git repository | The same |
| `3` | — | The lane is `missing` or `removed` |
| `10` | Not applicable: the path is positively outside any git repository and no `--dir` was given | The same |
| `11` | — | The lane is present and confirmed, but its last change is before `--since` |

**Not applicable is reported only when it is positively established.** git must answer
"not a git repository" from a search nothing limited. A search stopped at a filesystem boundary
is asked again across filesystems, and a repository found only that way counts as an error.
Dubious ownership, a timeout, a missing `git`, or a directory that cannot be read is exit `1`,
never `10`. An error never waives a checkpoint obligation.

**Consistency.** The read takes no lock, so it is not an atomic snapshot. It reads the
checkpoint, the id file and the history records it needs. Then it checks them again: every
file it read must be unchanged, and no new record for a lane it reported may have appeared.
Anything changed, gone, incomplete or contradictory is exit `1` ("changed during
observation"); ask again. The answer describes the moment it was read. A change made after the
re-check is not seen.

**Execution time.** Each git call times out after 10 seconds (`AI_CHECKPOINT_GIT_TIMEOUT`
overrides it), and at most two are made. The rest is local file reads: at most every history
record's metadata, plus one stored copy per reported lane. With about 1,000 recorded versions
the command runs in about 0.1 seconds. That is a practical bound, not a guarantee, because a
stalled filesystem can block a read indefinitely. The caller must enforce its own timeout.

**The consumer contract (CT-84).** For ALL STOP, ConTower must:

1. Give the lane's own checkpoint location (`--repo` for its working directory, or the `--dir`
   that holds its checkpoint), its lane id, and the shutdown request's time as `--since`.
2. Ask again for each request, and never reuse an earlier answer.
3. Run it under an external timeout, and treat a timeout as unconfirmed.
4. Treat only exit `0` with `--lane` and `--since` as evidence that the lane was saved for this
   request. Treat `3` (missing or removed), `11` (stale), `1` (error, malformed, inconsistent or
   changed) and anything unexpected as unconfirmed.
5. Accept `10` as not applicable only for the location it named, and never because of an error.
6. Never take exit `0` alone as ALL STOP completion. This is checkpoint evidence only. It does
   not establish that memory was saved, work stopped, elapsed time was recorded or Claude Code
   exited.

### Failure behavior and exit status

The last line of output always says which case happened. `ERROR (checkpoint unchanged)` means
nothing was published. `CHANGED … TOOK EFFECT` means the change is live and a later step
failed.

| Code | Meaning | What to do |
| --- | --- | --- |
| `0` | Done | — |
| `1` | Failed before publication. **Unchanged** | Read the message |
| `2` | Invalid usage. **Unchanged** | Fix the command |
| `3` | `update`/`remove` of a lane that is not there. **Unchanged** | Check the lane id; use `add` for a new lane |
| `4` | `add` of a lane that already exists. **Unchanged** | Use `update` |
| `5` | The lock could not be taken. **Unchanged** | Report it to Kevin; see *Locks* |
| `6` | Validation rejected the section or the result. **Unchanged** | Fix the section |
| `7` | The recovery copy could not be saved. **Unchanged** | Check `~/.local/state` space and permissions |
| `8` | **The change took effect**, but a later step (usually recording the result) failed | **Do not retry.** Check with `status` and `history` |
| `9` | `restore` needs `--yes` and/or `--takeover-approved`, or `migrate` needs `--yes --approved`. **Unchanged** | See *Recovery* or *Migrating legacy lane headings* |

`SIGINT`, `SIGTERM` and `SIGHUP` are handled. An interruption before publication leaves the
checkpoint as it was and removes the temporary file. An interruption after it is reported as
exit `8`.

### Locks

The lock is a directory, because `mkdir` is atomic on Linux and macOS and over the Mac's shared
home. Its `owner` file records the lane, operation, host, machine id, boot id, PID namespace,
PID, the process's start time and a nonce.

**Age never removes a lock.** A lock is cleared automatically only when the helper can prove its
owner is gone, all from the same machine:

- the owner's boot id differs from this boot (the host rebooted, the power-loss case); or
- the owner's PID no longer exists, or now belongs to a different process, in the same PID
  namespace.

A lock taken on another machine or container (for example, by the Mac on a checkout in
`mac-container`'s `/work`), in another PID namespace (a sandbox), or written by an older inline
writer cannot be proven dead from here. The helper waits up to 30 seconds and then stops with
exit `5`, printing the owner and a **fingerprint**. It never takes the lock over. Whether to
remove the lock is then Kevin's call:

```bash
ai-checkpoint lock-status                       # who holds it; prints the fingerprint
ai-checkpoint break-lock --expect <fingerprint> # only after checking that writer is gone
```

`break-lock` refuses if the lock changed after it was inspected. **An AI agent does not run
`break-lock` unless Kevin tells it to.**

### Storage layout

```text
~/.local/state/ai-checkpoints/                 0700  /work/.local/state/ai-checkpoints/ in mac-container
└── <repository-id>/                           0700  one per checkout
    ├── location.json                          0600  the hosts and paths it was seen from
    └── versions/                              0700
        ├── 20261019T234644.544275Z-cec17df8.md     0600  an independent copy of the file
        └── 20261019T234644.544275Z-cec17df8.json   0600  its metadata
```

- **Repository id.** A random id stored in the checkout itself: `<git-common-dir>/ai-checkpoint-id`,
  or `<dir>/.ai-checkpoint-id` outside git. It identifies *this checkout*, not its remote or
  directory name, so two clones of the same remote have two histories, and every worktree of
  one checkout shares one. It is created by the first mutation.
- **Version id.** UTC time to the microsecond plus 32 random bits. Files are linked into place
  exclusively, so two versions can never share a name, even within one microsecond.
- **Kinds.** `before` (the file as it was, saved before a change), `after` (the published
  result) and `deleted` (an intentional-deletion record with no content: the last lane was
  removed, so earlier versions are history, not current work).
- **Metadata.** Version, kind, operation, lane, UTC time, host, user, primary checkout path,
  checkpoint path, mode, SHA-256, size, lane ids, the transaction, and the related version.
- **Copies, not links.** Every `.md` is written independently and verified by reading it back.
  None is ever a hard link to the live file.
- **Not in Git, not synced, not in `~/evidence`.** The history is never committed, never pushed,
  and never restored into another checkout automatically. Removing a lane, a worktree or a
  branch does not touch it.

**`mac-container` (KTA-133).** Inside it (detected by `/mac-home`), the history root is
`/work/.local/state/ai-checkpoints`. The Mac and the container do not share a history: since
WMI-45, `/mac-home` is a read-only mirror, and the container has its own checkouts in `/work`.
`/work` survives a rebuild; the container's own `~/.local` does not, so it is not used. If
`/work` is missing or not writable, the command stops with exit `7` and changes nothing. Before
KTA-133 the root was `/mac-home/.local/state/ai-checkpoints`, and from WMI-45 on every change
failed that way unless `AI_CHECKPOINT_STATE_DIR` was set.

`AI_CHECKPOINT_STATE_DIR` overrides the history root on any host. The test suite uses it, and it
is no longer needed in `mac-container`. `XDG_STATE_HOME` is deliberately not consulted.

### Backup parameters (approved by Kevin under AI-99, 2026-10-19; `mac-container` destination under KTA-133, 2026-12-21)

| Parameter | Value |
| --- | --- |
| Destination | `~/.local/state/ai-checkpoints/<repository-id>/` on the host the checkout lives on (`/work/.local/state/ai-checkpoints/<repository-id>/` inside `mac-container`) |
| Type | A verified file copy of `CHECKPOINT.md`, plus JSON metadata |
| Scope | The one `CHECKPOINT.md` of the checkout being changed. Nothing else |
| Frequency | Every mutation: a `before` copy before any change to an existing file, and an `after` copy or a `deleted` record after it. No schedule |
| Versioning | A new timestamped version every time. Nothing is ever replaced |
| Retention | **90 days**, enforced by the helper itself after every successful mutation, and by `ai-checkpoint prune`. No scheduled job |
| Long-term retention | Not required |
| LTR periods | Not applicable |

**Job names.** Script: `~/tools/ai-checkpoint`. Service, timer and monitor: none. The copies
are taken synchronously inside each mutation, and a failed copy stops the mutation with exit
`7`, so a failure is always visible to the agent making the change.

**Retention.** Only files the helper recognises are removed: `<version>.json`/`<version>.md`
pairs older than 90 days by their recorded UTC time, and `.tmp-*` leftovers by modification
time. Anything else in the history directories is left alone. Check what would go with:

```bash
ai-checkpoint prune --dry-run
```

**Size.** A version is the size of the checkpoint, usually a few kilobytes, and each mutation
writes two. Check the total with `du -sh ~/.local/state/ai-checkpoints`.

### Recovery

A missing checkpoint is **never** restored automatically: absence may mean the work finished.
Recovery is a deliberate, reviewed act.

1. Find the version you want.

   ```bash
   cd ~/Projects/private/matomo        # any path in the affected checkout
   ai-checkpoint status
   ai-checkpoint history
   ```

   Look for the last `after` version before the damage, or the `before` copy the damaging
   operation saved. A `deleted` record later in the list means the file was removed on purpose.

2. Inspect it.

   ```bash
   ai-checkpoint show 20261019T234644.544275Z-cec17df8
   ai-checkpoint diff 20261019T234644.544275Z-cec17df8          # against the current file
   ai-checkpoint show 20261019T234644.544275Z-cec17df8 --content
   ```

3. Preview the restore. It prints the version's source, time and lanes, the lanes it would
   add, remove or change, any later intentional deletion, and the full diff. Nothing changes.

   ```bash
   ai-checkpoint restore 20261019T234644.544275Z-cec17df8 --lane "$LANE_ID"
   ```

4. Restore it. A restore replaces the **whole file**, so it affects every lane it changes. When
   the only lane it changes is the caller's own (`--lane`), `--yes` is enough. When it changes
   any other lane, the directive's takeover rules apply. Kevin must direct it, and the restore
   says where:

   ```bash
   ai-checkpoint restore 20261019T234644.544275Z-cec17df8 --lane "$LANE_ID" --yes
   ai-checkpoint restore 20261019T234644.544275Z-cec17df8 --yes \
     --takeover-approved "Kevin, AI-99 comment, 2026-10-19"
   ```

   The current file, even an empty or damaged one, is saved as a `before` version first, so a
   restore can itself be undone the same way.

5. Prove it worked.

   ```bash
   ai-checkpoint status        # the expected lanes are listed
   ai-checkpoint diff 20261019T234644.544275Z-cec17df8   # "(no differences)"
   git status --short          # shows ?? CHECKPOINT.md
   ```

**When the helper itself is unavailable**, copy a version back by hand. It is a plain file:

```bash
cp ~/.local/state/ai-checkpoints/<repository-id>/versions/<version>.md ~/tmp/recovered.md
```

Then review it, and ask Kevin before putting it in place.

**When the history is gone too** (disk loss), restore the checkpoint from the filesystem backup
(`/home_backup/...` on the FLDW).

### Troubleshooting

| Symptom | Cause | Resolution |
| --- | --- | --- |
| `is not inside a git repository … pass that directory as --dir` | Run outside a repository | Ask Kevin where the checkpoint goes, then use `--dir` |
| `the section is missing …` (exit 6) | The section lacks required metadata | Add what the message lists |
| `the section must hold exactly one lane` | Wrong `--lane`, or a second `## Lane` heading in the section | Supply only this lane |
| `exists but holds no lane sections` | The file was emptied or damaged | Follow *Recovery*; ask Kevin |
| `changed while this transaction held the lock` | Something wrote the file without the helper | Find the writer; nothing was changed |
| `lock … is still held` (exit 5) | Another writer, or a lock that cannot be proven dead | `ai-checkpoint lock-status`; report to Kevin |
| `cannot save a recovery copy` (exit 7) | `~/.local/state` full, read-only or not a directory | Fix the state directory; nothing was changed |
| `owned by uid … would change its owner` | The checkpoint belongs to another user | Run as that user, or ask Kevin |
| `TOOK EFFECT` (exit 8) | Published, then recording failed | Do not retry; `status` and `history` |
| `… is readable by other users` warning | A pre-existing history directory has loose permissions | Ask Kevin before changing it |

### Tests

```bash
python3 tests/test_ai_checkpoint.py
```

The suite builds real Git repositories, clones, worktrees and history directories in a
temporary directory, and never touches a real `CHECKPOINT.md` or `~/.local/state`. It covers:
failed generation and malformed results, recovery-storage failure, other lanes kept byte for
byte (CRLF included), concurrent writers, unique version ids under rapid and same-microsecond
writes, removal of the last lane, restore safety, permissions, retention, separate clones,
two paths to one checkout, the `mac-container` history location, locks that must not be
broken by age, `SIGTERM` before publication, and interrupted first creation, and `status --json` lane evidence (applicability, lane-specific and consistent evidence, time boundaries, no write and no checkpoint text).

Fault injection uses `AI_CHECKPOINT_TEST_HOOK`, which is for the test suite only.

**Verified** (2026-10-19): 36 tests pass on the FLDW (Fedora 43, x86_64, Python 3.14 and 3.9)
and on `core` (Debian Trixie, aarch64, Python 3.13). 2026-12-21 (KTA-133): all 89 tests pass in
`mac-container` (Fedora 44, aarch64, Python 3.14), and `add`, `update` and `remove` on a scratch
repository kept their history in `/work`. **Not verified:** macOS, so `ioreg`, `sysctl` and the BSD
`ps` start-time read have not been run. Run the suite there before relying on it.

### Rollout

`~/tools` is pulled by hand on each host. After the change merges, `git -C ~/tools pull` on
the FLDW, `core`, the Mac and `mac-container`, then run the test suite once on each.

### Dependencies

`python3` 3.9 or later (standard library only) and `git` 2.31 or later
(`rev-parse --path-format`), on Linux or macOS.

---

## `difftool`

Print or save the Git diff of **one tracked file**, so a change can be reviewed or handed to an
AI reviewer without making before-and-after copies by hand. The typical case: a coding agent
reports "I changed `RUNBOOK.md` in this worktree", and you give `difftool` that file's path.

`difftool` only reads. It never fetches, stages, commits, switches branches, changes Git
configuration or touches the reviewed file. The only thing it writes is the `-o` file you name.

### Usage

```bash
# Working file against this worktree's HEAD: staged and unstaged changes, net
difftool RUNBOOK.md

# Absolute path, from any directory
difftool ~/private-tools/ai-wt/KTA-52/RUNBOOK.md

# Save the diff for uploading
difftool RUNBOOK.md -o ~/tmp/KTA-52-RUNBOOK.diff

# Index against HEAD: staged changes only
difftool --staged RUNBOOK.md

# Working file against index: unstaged changes only
difftool --unstaged RUNBOOK.md

# Two committed versions
difftool --from HEAD~1 --to HEAD RUNBOOK.md
difftool --from abc1234 --to HEAD RUNBOOK.md

# Branch tip against its common ancestor with the target branch
difftool --merge-base origin/main HEAD RUNBOOK.md

# More surrounding context (default 20 lines)
difftool --context 40 RUNBOOK.md

# Replace an existing output file
difftool RUNBOOK.md -o ~/tmp/review.diff --force
```

Exactly one file path is required. A relative path is relative to the current directory.
Give a name that starts with `-` after `--`, for example `difftool -- -notes.md`.

### Choosing the comparison

| Option | Compares | Shows |
| --- | --- | --- |
| *(none)* | working file against `HEAD` | every uncommitted change, staged and unstaged, as one net change |
| `--staged` | index against `HEAD` | staged changes only |
| `--unstaged` | working file against index | unstaged changes only |
| `--from A --to B` | commit `A` against commit `B` | the change between two commits, directly |
| `--merge-base A B` | the merge base of `A` and `B`, against commit `B` | what `B` changed since it left `A` |

The options are mutually exclusive, and `--from` and `--to` must be given together. The default
is the same comparison as
`git diff --no-ext-diff --no-textconv --no-color --unified=20 HEAD -- FILE`.

Things to know when reviewing an agent's work:

- **Use the path inside the agent's actual worktree.** The repository and worktree are found
  from the path, so `~/private-tools/RUNBOOK.md` and `~/private-tools/ai-wt/KTA-52/RUNBOOK.md`
  are different comparisons. Linked worktrees are supported.
- **After the change is committed, the default shows no differences.** The working file then
  equals `HEAD`. Use `--from`/`--to`, or `--merge-base origin/main HEAD` for everything the
  branch changed.
- **A diff may not be enough context for a thorough review.** Raise `--context`, or give the
  reviewer the whole file as well.
- **A working-tree or index comparison is not a snapshot.** Both can change a moment later, and
  neither has a commit ID. Only `--from`/`--to` and `--merge-base` compare fixed versions.
- **Renames are not followed.** Output is limited to the one path you give. For a file that was
  renamed, give the name it has in the versions being compared.

Commit references are resolved to full commit IDs before the comparison runs. If a reference
does not resolve, or `A` and `B` have no merge base or more than one, `difftool` reports the
error. It never falls back to a different comparison.

### Output

The diff goes to **stdout** and the summary and every diagnostic go to **stderr**, so both of
these give a clean patch file:

```bash
difftool RUNBOOK.md -o ~/tmp/review.diff
difftool RUNBOOK.md > ~/tmp/review.diff
```

The summary names the worktree root, the repository-relative path, the comparison, the full
commit IDs involved, and which endpoints are the working tree or the index:

```text
difftool: worktree: /home/kinscoe/private-tools/ai-wt/KTA-52
difftool: file:     RUNBOOK.md
difftool: mode:     working tree vs HEAD (default: staged and unstaged changes, net)
difftool: from:     commit 938dac2c0f3d4b6e8a1c5d7f9b2e4a6c8d0f1e3b (HEAD)
difftool: to:       working tree (mutable, not identified by a commit hash)
difftool: output:   /home/kinscoe/tmp/review.diff
```

A saved file holds only Git's patch output, byte for byte: no header, timestamp, color or
Markdown is added, and the bytes are never decoded.

When there is nothing to show, `difftool` prints `No differences for this comparison` on stderr
and exits `0`. With `-o` it then writes nothing, so an existing file at that path is left as it
was. Check the message before uploading an older file by mistake.

Rules for `-o`:

- The destination's directory must already exist.
- An existing destination is refused unless `--force` is given. That includes a symlink, even a
  dangling one.
- A destination symlink is never followed. `--force` replaces the link itself.
- The destination can never be the reviewed file, another name for it (a hard link or a
  symlink), or anything inside a `.git` directory. `--force` does not change this.
- The diff is generated first. It is written to a temporary file beside the destination and
  moved into place, so the destination is either complete or untouched.

### What it accepts and refuses

| The file is | Result |
| --- | --- |
| Tracked and modified | The diff |
| Tracked and deleted from the working tree | A deletion diff. It works even when the directory is gone too |
| Newly staged (`git add`) | An addition diff for the default and `--staged` |
| Absent now, present in a compared commit | The diff, with `--from`/`--to` or `--merge-base` |
| A tracked symlink | The diff of the link itself. Its target is not followed |
| Binary | Git's `Binary files ... differ` notice, plus a `binary difference` warning on stderr. There is no textual patch to review |
| Untracked | Refused. `difftool` needs a Git version to compare, and never stages a file to make one |
| A directory | Refused. Give one file |

File names are matched literally, so `*.md`, `[ab].txt` and `:(exclude)x` name exactly that
file and never select others.

### Exit status

| Code | Meaning |
| --- | --- |
| `0` | The comparison ran, with or without differences |
| `1` | Git, path, comparison or output failure |
| `2` | Invalid command-line usage |

### Troubleshooting

- **`No differences` but the agent said it changed the file.** The change is probably
  committed. Run `difftool --merge-base origin/main HEAD FILE`. Also check that the path is in
  the agent's worktree, not the primary checkout.
- **`is untracked`.** The file was never added. Ask the agent to `git add` it, or review the
  file itself. There is no earlier version to compare.
- **`have 2 merge bases, not one`.** The branches were merged into each other. Choose the
  commit you mean and use `--from`/`--to`.
- **`output file already exists`.** Add `--force`, or choose another name.

### Tests

```bash
python3 tests/test_difftool.py
```

The suite builds real Git repositories and linked worktrees in a temporary directory. Around
every `difftool` run it compares a full snapshot of the repository, `.git` included, to prove
nothing was changed.

### Dependencies

`python3` (standard library only) and `git` 2.24 or later, on Linux or macOS. Developed and
tested against Git 2.55.

`difftool` always runs Git with `--no-optional-locks` and `diff.autoRefreshIndex=false`. Without
the second setting, `git diff` rewrites `.git/index` after a file's timestamp changes, even
though the first is set. It also ignores `GIT_DIR` and `GIT_WORK_TREE`, so the repository is
always the one that contains the path.

---

## `mainbranch`

Switch back to the repo's default branch and clean up the feature branch or
linked worktree. Companion to `work-ticket`, which lives in the private
`~/private-tools` repository (it was `ticket` here until 2026-08-16).

### Usage

```bash
mainbranch            # confirm, then switch/remove
mainbranch -f | --force   # also discard uncommitted changes via reset --hard
mainbranch -h | --help
```

### Behavior

- If run from a linked worktree: `cd`s to the main repo, runs
  `git worktree remove --force`, deletes the branch, then pulls on the
  default branch.
- If run from a non-default branch in the main repo: checks out the default
  branch, deletes the feature branch, and pulls.
- Warns about uncommitted/unstaged/stashed changes but does not abort — git
  itself will refuse the checkout if anything would be overwritten. Use
  `-f` to `reset --hard` and `clean -fd` first.
- Aborts if a tmux session named after the ticket (branch suffix after
  `kevini/`) is still active.
- Worktree detection normalizes `--git-dir` and `--git-common-dir` to
  absolute paths before comparing — they can otherwise disagree in format
  and falsely flag the main working tree as a linked worktree.
- Refuses to run if `git remote show origin` can't resolve the default
  branch (e.g. network/auth failure returning `(unknown)`), so the worktree
  and branch aren't deleted before a failing `git checkout`.
- Before `git worktree remove`, asserts cwd resolves to the main repo root
  and is not inside the worktree being deleted.

### Dependencies

`git`, `tmux`

---

## `mdf`

Pick a Markdown file from the current directory and open it in the `mdfried`
terminal Markdown viewer. Replaces a plain `find | fzf` one-liner with a styled
`fzf` chooser that shows a live `glow`-rendered preview of the highlighted file.

### Usage

```bash
mdf              # run from any directory containing Markdown files
mdf -h | --help
```

No file arguments — the chooser is the only interface.

### Behavior

- `find . -maxdepth 1 -type f \( -iname '*.md' -o -iname '*.markdown' \)`
  collects Markdown files in the **current directory only** (no recursion),
  as basenames, sorted alphabetically.
- Exits `1` with a message when the current directory has no Markdown files.
- The chooser is `fzf` styled with a rounded border, a border label, an inline
  info line, cycling, and a right-hand preview pane (60% width) that renders the
  highlighted file through `glow --style=auto` (adapts to a light or dark
  terminal). Preview width tracks `FZF_PREVIEW_COLUMNS`.
- Type to fuzzy-filter; `Enter` opens the highlighted file via `exec mdfried`.
- `Esc` / `Ctrl-C` (fzf exit code 130) is treated as a clean cancel — the
  script exits `0` and opens nothing.
- Argument handling: `-h`/`--help` prints usage; any other argument prints an
  error plus usage and exits `2`.

### Dependencies

`fzf`, `glow` (preview pane), `mdfried` (viewer). Standard `find`/`sort` from
coreutils/findutils. Uses the GNU `find -printf` extension (present on Fedora).

---

## `pull-requests`

Scan all git repos under a root directory for open GitHub PRs authored by
`$GITHUB_USER` (default: `kevinpinscoe`).

### Usage

```bash
pull-requests [ROOT_DIR]   # defaults to ~/Projects
```

### Filtering

- Whitelist: `~/.config/pull-request/whitelist.txt`
- Blacklist: `~/.config/pull-request/blacklist.txt`
- One path per line; `#` comments supported.
- `node_modules` and `.trash` are always skipped.

### Dependencies

`git`, `gh` (authenticated), `python3`

---

## `backup`

Copy a file into `~/.backups/` mirroring its absolute path.

### Usage

```bash
backup <file>        # back up to ~/.backups/<abs-path-without-leading-slash>/
backup -l            # list all backed-up files with timestamps
backup -r <path>     # remove a backup (use the PATH shown by -l)
backup -c            # remove all backups (prompts)
backup -h
```

### Notes

- `-r` removes empty parent directories under `~/.backups` after deletion.
- Cross-platform `stat` handling for timestamps (macOS vs Linux).

---

## `restore`

Restore a previously `backup`-ed file into the current directory. The CWD is
treated as the original path.

### Usage

```bash
restore <basename>   # copies ~/.backups/<cwd>/<basename> back to ./<basename>
```

---

## `json-stats`

Report statistics about a JSON file: modified date/time, file size, line count, number of
top-level JSON documents, counts of each JSON data type, whether the JSON is nested, the maximum
nesting depth, and the size and path of the largest object/array.

A "file" may hold more than one top-level JSON document back to back with no enclosing array or
separating commas (NDJSON-style concatenated JSON, e.g. an event/session log). `json-stats`
detects this, counts the documents, and aggregates every statistic across all of them — it does
not require or assume a single JSON document per file.

### Usage

```bash
json-stats FILE          # human-readable report (default)
json-stats -j FILE       # raw JSON stats object
json-stats -j FILE | jq .max_object_members
```

### Behavior

Validates the file is JSON (`jq empty`) before computing anything, and exits non-zero with a
message on stderr for a missing file, an unreadable file, or invalid JSON.

Default (human-readable) output:

```text
File:                   some-file.json
Modified:               2026-09-13 09:22
File size:              1,382.16 KB (1.35 MB)
Lines:                  1,284
JSON documents:         1
Total JSON values:      8,291

JSON data types
  Objects:              812
  Arrays:               146
  Strings:              4,932
  Numbers:              1,937
  Booleans:             438
  Nulls:                26

Structure
  Nested JSON:          Yes
  Maximum nesting:      7 levels
  Largest object:       43 members
  Largest object path:  .config.nested
  Largest array:        218 elements
  Largest array path:   .users[2].roles
```

`-j` output is the same data as a single raw JSON object instead:

```json
{
  "lines": 8291,
  "modified": "2026-09-13T09:22:23-0400",
  "file_size_kb": 1382.16,
  "documents": 1,
  "total_values": 8291,
  "data_types": {
    "object": 812, "array": 146, "string": 4932,
    "number": 1937, "boolean": 438, "null": 26
  },
  "max_object_members": 43,
  "max_array_elements": 218,
  "largest_object_path": ".config.nested",
  "largest_array_path": ".users[2].roles",
  "objects": 812,
  "arrays": 146,
  "nesting_depth": 7,
  "nested_json": true
}
```

`lines` is the file's physical line count (`wc -l`), independent of how many JSON documents it
holds. `documents` is the number of top-level JSON values found in the file — `1` for an
ordinary single-document JSON file, higher for an NDJSON-style file of concatenated records.
`nesting_depth`/`nested_json` reflect the deepest nesting found in *any* document in the file, and
`max_object_members`/`max_array_elements` are the largest object/array found across all of them.
`modified` is the file's last-modified time (`stat` mtime) — `%Y-%m-%d %H:%M` in the human
report, ISO 8601 (`%Y-%m-%dT%H:%M:%S%z`) in `-j` output. `file_size_kb` is the file size in KiB
(bytes / 1024, 2 decimal places); the human report additionally shows MiB.

`largest_object_path`/`largest_array_path` are jq-style paths (`.a.b[2].c`) locating the largest
object/array within the file, `.` meaning the top-level document itself is the largest. When the
file holds more than one document, the path is prefixed with the document's index, e.g.
`[31].attachment.tools[1].schema` — document indices are 0-based, matching jq's own indexing.

Internally this loads every top-level document with `jq -n '[inputs] ...'` rather than reading
the file as `.` — reading it the ordinary way makes `jq` re-run the filter once per top-level
document on a multi-document file, producing interleaved/duplicated output instead of one
aggregated report. The largest-object/array path is found via jq's `path(..)` walk over each
document, tracked alongside the existing size tally.

`stat`/`date` flags differ between macOS/BSD and GNU/Linux for reading mtime and formatting it;
`json-stats` branches on `uname -s` to handle both, matching the pattern already used by `backup`.

### Dependencies

`jq`

---

## `jsonfmt`

Format JSON with `jq`.

### Usage

```bash
jsonfmt FILE                 # validate, save .jsonfmt backup, pretty-print in place
some-command | jsonfmt       # stdin → pretty-printed stdout
```

### Dependencies

`jq`

---

## `myclaude`

Launch `claude` inside a named `abduco` session with `script` logging to
disk, and write a cleaned text sibling next to the raw log when the session
exits. `myclaude-screen` is the legacy `screen`-based version preserved for
platforms where `abduco` is unavailable.

### Usage

```bash
myclaude                          # run from any directory under $HOME
myclaude --clean <log-file>       # post-process a raw .log into a .txt sibling
```

### Behavior

- Prompts for a session name before launching. Rules:
  - Leading and trailing whitespace is stripped.
  - Remaining spaces are replaced with hyphens.
  - All non-alphanumeric, non-hyphen characters are stripped.
  - The result is lowercased.
  - Empty input (or input that sanitizes to empty) → exits 1 with an error.
  - Result longer than 15 characters → exits 1 with an error.
  - Example: `"Today's Journal"` → `todays-journal` (13 chars, valid).
- Errors out if the current directory is not under `$HOME`.
- Errors out if an abduco session with the same name already exists
  (attach the existing one with `abduco -a <name>`).
- `script -a -f -q -c 'date && exec claude' <log-file>` runs inside the
  abduco session: `script` starts logging immediately, then `date` prints a
  timestamp and `exec claude` replaces the shell with claude. When claude
  exits, script exits and the abduco session ends.
- `CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN=1` is exported so Claude Code
  (>= 2.1.132) renders into the terminal's native scrollback rather than
  the fullscreen alt-screen renderer — yields significantly cleaner logs.
- `PARZIVAL_IDENTITY` is defaulted to `ai` for everything launched in the
  session, so credential fetches made by an agent run under a restricted
  identity rather than an unlabelled one. **Why:** this script records the
  entire session to disk (the raw `.log` and its cleaned `.txt`), so any
  credential printed here is captured permanently — on top of the agent's own
  context, the model provider, and the terminal scrollback. Parzival policy
  rules can gate on delivery mode, so a rule such as
  `{"identities": ["ai"], "modes": ["exec","mount"]}` lets an agent *use* a
  credential via `parzival exec` / `parzival mount` while refusing
  `parzival get`, which writes the raw value straight into this log.
  - It sets a **default only**: an explicit `--as` flag beats the environment,
    and a `PARZIVAL_IDENTITY` exported before running `myclaude` is preserved.
  - The identity is **self-asserted and is not an authentication boundary** —
    it scopes honest callers and labels the audit trail. A process that wants
    to bypass it can.
  - Harmless if parzival is not installed: nothing reads the variable.
  - Parzival lives at `~/Projects/public/parzival`; see its `THREAT-MODEL.md`
    §4b ("Accidental disclosure to a recording sink").
- Log path: `<LOG_ROOT>/_<REL>/YYYY-MM-DD-HH-MM.log`
  where `<REL>` is the cwd relative to `$HOME` with `/` replaced by `-`
  (so `~/.environment` → `_.environment`, `~/Projects/foo` → `_Projects-foo`,
  and `$HOME` itself → `_home`). The leading `_` makes the per-cwd directory
  stand out in listings. The full directory is auto-created.
- After `abduco` returns, the script checks the abduco session listing to
  distinguish a true exit (session gone) from a detach (Ctrl+\ — session
  still recording):
  - **True exit:** runs the cleanup pipeline and prints `myclaude: cleaned
    log -> <path>.txt` next to the raw `.log` line.
  - **Detach:** prints a reattach hint and does **not** clean (the log is
    still being written). Run `myclaude --clean <log-file>` once the
    session has truly ended.
- The script's exit code is `abduco`'s exit code (i.e., the inner
  `date && exec claude` exit code on true exit, or 0 on detach).

### Session management

| Action | Command |
| --- | --- |
| Detach | Ctrl+\ |
| List sessions | `abduco` |
| Reattach | `abduco -a <session-name>` |

### Migration from myclaude-screen (screen → abduco)

```text
┌─────────────────┬────────────────────────────────────┬───────────────────┐
│                 │ old myclaude (now myclaude-screen) │   new myclaude    │
├─────────────────┼────────────────────────────────────┼───────────────────┤
│ Session manager │ screen                             │ abduco            │
├─────────────────┼────────────────────────────────────┼───────────────────┤
│ Detach key      │ Ctrl-A D                           │ Ctrl+\            │
├─────────────────┼────────────────────────────────────┼───────────────────┤
│ Reattach        │ screen -r SESSION                  │ abduco -a SESSION │
├─────────────────┼────────────────────────────────────┼───────────────────┤
│ List sessions   │ screen -ls                         │ abduco            │
├─────────────────┼────────────────────────────────────┼───────────────────┤
│ Logger          │ screen -L via screenrc             │ script(1)         │
└─────────────────┴────────────────────────────────────┴───────────────────┘
```

### Cleanup pipeline

The cleaner produces `<basename>.txt` next to the raw `<basename>.log`:

1. Drop alt-screen toggle blocks (`CSI ?1049h … ?1049l`, `?1047`, `?47`)
   if any are present, including unmatched-enter through EOF (covers a
   crash mid-session).
2. Strip remaining ANSI escape sequences via `ansifilter` (preferred) or
   `ansi2txt`.
3. `col -b` to fold backspace overwrites.
4. `tr -d '\r'` to drop carriage returns left over from in-place redraws.
5. `cat -s` to squeeze runs of blank lines.

`LC_ALL=C` is set on the byte-oriented filters so BSD (macOS) builds don't
abort with "Illegal byte sequence" on UTF-8 multi-byte input.

**Fidelity caveat.** With `CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN=1`, step 1's
alt-screen toggle stripping is typically a no-op (no toggles emitted), and
final prompts + assistant turns settle into the scrollback as readable text.
Some control-sequence noise still slips through during a live session
(status line, streaming-response animation, autocomplete suggestions), but
the trailing redraws no longer overwrite committed turns. Useful for grep
and diary skim, not a substitute for the structured JSONL transcript Claude
already writes under `~/.claude/projects/`.

If neither `ansifilter` nor `ansi2txt` is installed, the cleaner skips the
`.txt` sibling and prints an install hint. The raw `.log` is unaffected.

### Configuration

Log root is read from one of:

| Platform | Config file |
| --- | --- |
| macOS | `~/.environment/claude-diary-log-path-for-mac.txt` |
| Fedora (x86_64) | `~/.environment/claude-diary-log-path-for-fedora.txt` |
| Raspberry Pi (arm64) | `~/.environment/claude-diary-log-path-for-rpi.txt` |

Each file contains a single line: the log root directory (leading `~` is
expanded to `$HOME`). The script errors out if the file is missing or empty.

### Dependencies

- `abduco` — session management (`dnf install abduco`; `brew install abduco`)
- `script` from `util-linux-script` — terminal session recorder
  (`sudo dnf install util-linux-script` on Fedora; included in `util-linux`
  on most other Linux distros and macOS)
- `claude` >= 2.1.132 — required for `CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN`
  (the script auto-runs `claude update` and re-checks if the installed
  version is older; see [Claude Code 2.1.132 release notes](https://code.claude.com/docs/en/changelog#2-1-132))
- `bash`, `date`, `mkdir`, `sort` (for `sort -V` semver comparison)
- Cleanup pipeline also needs: `perl`, `col`, `tr`, `cat`, and one of
  `ansifilter` (preferred) or `ansi2txt`
  (`brew install ansifilter` on macOS; `dnf install ansifilter` or
  `dnf install colorized-logs` on Fedora)

---

## `myclaude-screen`

Legacy `screen`-based version of `myclaude`, preserved for platforms where
`abduco` is unavailable. Identical to the original `myclaude` before the
abduco migration. See `## myclaude` for the current version and log format.

### Usage

```bash
myclaude-screen                   # run from any directory under $HOME
myclaude-screen --clean <log-file>
```

### Dependencies

`screen` >= 4.06 (required for `-Logfile`; on macOS install via Homebrew).
All other dependencies same as `myclaude`.

---

## `mycodex`

Launch `codex` inside a named `abduco` session with `script` logging to disk,
and write a cleaned text sibling next to the raw log when the session exits.
Identical in structure to `myclaude` but targets the `codex` CLI instead of
`claude`. Logs land under a `CODEX/` subdirectory of the shared log root;
`myclaude` writes straight into the root, with no subdirectory of its own.

### Usage

```bash
mycodex                          # run from any directory under $HOME
mycodex --clean <log-file>       # post-process a raw .log into a .txt sibling
```

### Behavior

- Prompts for a session name before launching. Rules:
  - Leading and trailing whitespace is stripped.
  - Remaining spaces are replaced with hyphens.
  - All non-alphanumeric, non-hyphen characters are stripped.
  - The result is lowercased.
  - Empty input (or input that sanitizes to empty) → exits 1 with an error.
  - Result longer than 15 characters → exits 1 with an error.
- Errors out if the current directory is not under `$HOME`.
- Errors out if an abduco session with the same name already exists.
- `script -a -f -q -c 'date && exec codex' <log-file>` runs inside the
  abduco session: `script` starts logging immediately, then `date` prints a
  timestamp and `exec codex` replaces the shell with codex.
- `PARZIVAL_IDENTITY` is defaulted to `ai`, exactly as in `myclaude` and for
  the same reason: the session is recorded to disk, so a credential printed
  here is captured permanently. A parzival rule such as
  `{"identities": ["ai"], "modes": ["exec","mount"]}` lets an agent *use* a
  credential while being refused `parzival get`, which would write the raw
  value into this log. Both launchers share the one identity, so a single
  policy rule covers them. Default only — an explicit `--as` flag wins, and a
  pre-exported `PARZIVAL_IDENTITY` is preserved. Self-asserted, not an
  authentication boundary. See `~/Projects/public/parzival` THREAT-MODEL.md §4b.
- Log path: `<LOG_ROOT>/CODEX/_<REL>/YYYY-MM-DD-HH-MM.log`
  where `<REL>` is the cwd relative to `$HOME` with `/` replaced by `-`
  (e.g. `~/.environment` → `_.environment`, `~/Projects/foo` → `_Projects-foo`,
  `$HOME` itself → `_home`).
- After `abduco` returns, detach vs. true exit is detected via the abduco
  session listing:
  - **True exit:** runs the cleanup pipeline and writes a `.txt` sibling.
  - **Detach:** prints a reattach hint; run `mycodex --clean <log-file>` once
    the session has truly ended.

### Session management

| Action | Command |
| --- | --- |
| Detach | Ctrl+\ |
| List sessions | `abduco` |
| Reattach | `abduco -a <session-name>` |

### Cleanup pipeline

Same pipeline as `myclaude` — see `## myclaude` for full details. Produces
`<basename>.txt` next to the raw `<basename>.log`:

1. Drop alt-screen toggle blocks via `perl`.
2. Strip ANSI escapes via `ansifilter` (preferred) or `ansi2txt`.
3. `col -b` to fold backspace overwrites.
4. `tr -d '\r'` to drop carriage returns.
5. `cat -s` to squeeze blank-line runs.

### Configuration

Uses the same log-root config files as `myclaude`:

| Platform | Config file |
| --- | --- |
| macOS | `~/.environment/claude-diary-log-path-for-mac.txt` |
| Fedora (x86_64) | `~/.environment/claude-diary-log-path-for-fedora.txt` |
| Raspberry Pi (arm64) | `~/.environment/claude-diary-log-path-for-rpi.txt` |

### Dependencies

- `abduco` — session management (`dnf install abduco`; `brew install abduco`)
- `script` from `util-linux-script` — terminal session recorder
  (`sudo dnf install util-linux-script` on Fedora)
- `codex` — must be on `$PATH`
- `bash`, `date`, `mkdir`
- Cleanup pipeline: `perl`, `col`, `tr`, `cat`, and one of `ansifilter` or
  `ansi2txt` (`brew install ansifilter` on macOS; `dnf install ansifilter` on
  Fedora)

---

## `claude-log-view`

Curses TUI picker for `myclaude` session logs. Reads the log root from the
same per-platform config file `myclaude` uses — one of
`~/.environment/claude-diary-log-path-for-{mac,fedora,rpi}.txt`, selected by
platform — and browses `<LOG_ROOT>/_<REL>/*.log`, where each `_<REL>`
directory groups logs by the cwd `myclaude` was launched from (e.g.
`_.environment`, `_tools`, `_Projects-foo`, `_home`).

### Usage

```bash
claude-log-view
```

### Behavior

- Opens on the `_<REL>` cwd-directory matching the current cwd (mirrors
  `myclaude`'s session-naming rule: `/` → `-`, `$HOME` itself → `_home`);
  falls back to the most recently modified `_<REL>` directory if the
  current cwd has no logs.
- Press `d` to switch to a list of all `_<REL>` directories that contain
  logs (sorted newest-first by mtime); Enter on a directory drops into
  its file list.
- Enter on a log views it in `less` via
  `<stripper> | col -b | tr -d '\r' | cat -s | less` (cleaned,
  readable), where `<stripper>` is `ansifilter` if available, otherwise
  `ansi2txt`. `col -b` collapses backspaces; `tr -d '\r'` removes the
  carriage returns a TUI emits on every redraw; `cat -s` squeezes
  consecutive blank lines.
- `col` and `tr` are run with `LC_ALL=C` so BSD (macOS) builds don't
  abort with "Illegal byte sequence" on UTF-8 multi-byte input; `less`
  keeps the user's locale so unicode still renders.
- If no stripper is present the cleaned view falls back to raw and the
  header indicates so: `[cleaned→raw (no stripper: brew install ansifilter)]`.
- `r` toggles raw mode — raw mode uses `less -R` on the unprocessed file
  (expect garbled output for TUI sessions; useful for sanity checks).
- `q` / `Esc` quits; in cwds mode `Esc` / `d` returns to the file list.
- If no ANSI stripper is available, cleaned view silently falls back to
  `less -R`.

### Dependencies

`python3` (stdlib only), `less`. For cleaned view, `col` plus an ANSI
stripper — either `ansifilter` or `ansi2txt` (from `colorized-logs`).

Install one of the strippers:

- macOS: `brew install ansifilter`
  (`colorized-logs` is **not** in Homebrew.)
- Debian trixie: `sudo apt install ansifilter` or `sudo apt install colorized-logs`
- Fedora: `sudo dnf install ansifilter` or `sudo dnf install colorized-logs`

---

## `claude-settings-baseline.sh`

Brings `~/.claude/settings.json` up to the Claude Code baseline on the current
host. Two settings:

- `permissions.defaultMode` = `"auto"` — a safety classifier approves routine
  actions instead of prompting for each one.
- `skillOverrides.<name>` = `"user-invocable-only"` for every skill in
  `~/.claude/skills` — the skill is dropped from the name-and-description
  listing Claude reads at the start of every session, but `/name` and
  skills-tui still run it. With ~108 skills this saves about 3.8k tokens of
  context per session.

### Usage

```zsh
bash ~/tools/claude-settings-baseline.sh
SKILLS_DIR=/some/other/skills bash ~/tools/claude-settings-baseline.sh
```

No flags and no output on success. Takes effect at the next `claude` launch.

### Behavior

- **Fill-only.** A key that is already set is never changed, so a deliberate
  per-skill `"on"` / `"name-only"` / `"off"`, or a different `defaultMode`,
  survives every re-run. To bring a hidden skill back into Claude's listing,
  set it to `"on"` rather than deleting the key — a deleted key is re-added on
  the next run.
- **Re-run it; do not apply it once.** Skills are added over time, and one added
  since the last run stays listed until the script runs again. mac-container
  calls it from `container-zshrc.sh` on every shell start (~0.15s).
- Skill names are taken from directory names, which match each `SKILL.md`'s
  frontmatter `name`. Broken symlinks are skipped, as are names containing
  anything outside `[A-Za-z0-9_.:-]`.
- Creates the settings file as `{}` if it is missing or empty. Refuses to touch
  a file that is not valid JSON (exit 1) — Claude Code would already be ignoring
  such a file wholesale.
- Rewrites the file in place, and only when the content actually changed, so the
  inode, owner and mode are kept.

**Trade-off of `user-invocable-only`:** Claude can no longer pick a skill from a
plain-language request, and a skill whose instructions tell Claude to run
another skill may not be able to start that second skill through the Skill
tool. Run the inner skill yourself, or set that skill to `"name-only"`.

### Dependencies

`bash` (3.2+), `jq` >= 1.6 (`--args`), `mktemp`, `cmp`.

---

## `eks`

Python urwid TUI for switching to an EKS cluster. Reads
`~/.environment/eks-clusters.dat`, performs AWS SSO login for the selected
profile, writes the profile to `~/.environment/.env_set.sh`, and runs
`aws eks update-kubeconfig` to merge the cluster into `~/.kube/config`.

### Usage

```bash
eks
```

No arguments. The TUI is the only interface.

### Data file format

`~/.environment/eks-clusters.dat` — one cluster per line:

```text
<cluster-name>:(<aws-profile>):<optional description>
```

Example:

```text
my-cluster:(my-sso-profile):Production EKS
```

Lines beginning with `#` and blank lines are ignored. Entries are sorted
alphabetically by cluster name before display.

### Behavior

- Opens a full-screen urwid RadioButton picker showing Cluster, Profile, and
  Description columns.
- `Space` selects; `Enter` confirms and exits the TUI; `Q` / `Esc` cancels.
- On confirmation:
  1. `aws sso login --profile <profile>` — authenticates (opens browser).
  2. Writes `~/.environment/.env_set.sh` exporting `AWS_PROFILE`,
     `AWS_DEFAULT_PROFILE`, and unsetting `AWS_ACCESS_KEY_ID` /
     `AWS_SECRET_ACCESS_KEY`.
  3. Waits 2 seconds for the SSO token to settle.
  4. `aws eks update-kubeconfig --name <cluster> --profile <profile>` — merges
     the cluster into `~/.kube/config` using the correct profile (non-fatal if
     it fails).
  5. If `~/bin/what_aws_eks_cluster_am_i_in.sh` exists, runs it to print a
     confirmation banner.

### Dependencies

`aws` CLI (v2, authenticated SSO), `python3`, `urwid`

---

## `k3s`

Python urwid TUI for switching the default kubectl context to a k3s cluster.
Reads `~/.environment/k3s-clusters.dat` and runs `kubectl config use-context`
on the selected entry.

### Usage

```bash
k3s
```

No arguments. The TUI is the only interface.

### Data file format

`~/.environment/k3s-clusters.dat` — one cluster per line:

```text
<cluster-name>:(<context-name>):<optional description>
```

Example:

```text
lab:(lab)
dev:(dev)
prod:(prod)
```

Lines beginning with `#` and blank lines are ignored. Entries are sorted
alphabetically by cluster name before display.

### Behavior

- Opens a full-screen urwid RadioButton picker showing Cluster, Context, and
  Description columns.
- `Space` selects; `Enter` confirms and exits the TUI; `Q` / `Esc` cancels.
- On confirmation, runs:
  1. `kubectl config use-context <context>` — sets the default context.
  2. `kubectl config current-context` — prints confirmation to stdout.
- Cancelled or empty selection exits 0 with `Cancelled.` on stderr.

### First-run venv bootstrap

If `urwid` is not importable from the system Python the script will fail
with an `ImportError`. Install urwid system-wide or into a venv:

```bash
pip install urwid          # user-level
sudo dnf install python3-urwid   # Fedora system-wide
```

### Dependencies

`kubectl` (configured and on `$PATH`), `python3`, `urwid`

---

---

## `file-tools/` subdirectory

Tools for locating, searching, or manipulating files.

### `newest-file`

Wrapper script for `file-tools/list_recursively_newest_file.py`. Finds and
prints the single most recently modified file under the current directory,
skipping any path components that begin with a dot (`.git`, `.terraform`, etc.).

#### Usage

```bash
newest-file          # run from any directory
```

#### Output

```text
<relative/path/to/file>  YYYY-MM-DD HH:MM:SS
```

#### Dependencies

`python3`

---

## `ddir`

Compare two directories recursively. Reports files missing from either side and
runs a side-by-side diff on any files that exist in both directories but differ
in content. Hidden files and directories (names starting with `.`) are skipped.

The `ddir` shell wrapper calls `ddir.py` from `~/tools/`.

### Usage

```bash
ddir <dir-a> <dir-b>
```

### Output

```text
-- Missing <path>          File exists in one directory but not the other
** <a> and <b> differ      Side-by-side diff of files with differing content
Summary statistics at the end (file counts, missing, differing)
```

### Dependencies

`python3`, `diff`

---

## `check-git-repos`

Go program that walks `$HOME` recursively, finds every git repository, and reports any whose current branch is out of sync with its remote. Repos with no configured upstream are silently skipped. All repos are checked concurrently.

Source lives in `~/tools/check-git-repos-source/`; the compiled binary installs to `~/bin/check-git-repos`.

Install by curling the release binary (see `check-git-repos-source/README.md` for per-platform URLs) or via `make install` (`~/bin`) / `make install-local` (`~/.local/bin`) from source.

### Homebrew formula → cask migration

`check-git-repos` (and `check-git-branch`) shipped as Homebrew **formulae** until the `kevinpinscoe/tap` repo migrated both to **casks**. A Mac that installed either one before the migration still has the old formula-based install linked in the Cellar, pointed at a tap file that no longer exists — so `brew outdated` silently drops it from its report instead of erroring, since it has nothing left to diff the installed formula against.

Symptom: the tool is missing from `brew outdated` / doesn't show as needing an upgrade, even though the tap has a newer version. Fix:

```sh
brew uninstall --formula check-git-repos check-git-branch
brew install --cask kevinpinscoe/tap/check-git-repos kevinpinscoe/tap/check-git-branch
```

If the cask install then fails with `Refusing to write insecure trust store: trust store directory ~/.homebrew is group or world writable`, Homebrew's cask trust store rejected a group-writable `~/.homebrew` directory. Fix with `chmod -R go-w ~/.homebrew` and re-run the install.

### Usage

```bash
check-git-repos                 # scan and report
check-git-repos --batch-mode    # scan without progress spinner (systemd/cron)
check-git-repos --checkpoint    # report only repos holding a CHECKPOINT.md
check-git-repos --disable-lock  # avoid git lock files (skips fetch — see warning)
check-git-repos --ignore-prefix # treat ignore entries as text prefixes (see below)
check-git-repos --remove-locks  # clear stale .git/*.lock files before scanning
check-git-repos --lock-stale-after 5m   # age before a lock counts as stale
check-git-repos --worktree      # report WT for repos with a linked git worktree
check-git-repos --stale-days 5  # age before a worktree counts as stale (default 3)
check-git-repos --version       # print version and exit
check-git-repos --help          # print usage and exit
```

`--disable-lock` is for running alongside another git process (IDE, concurrent
scan) that may hold `.git/index.lock` or `.git/FETCH_HEAD`. It skips `git fetch`
and passes `--no-optional-locks` to every git invocation.

**Warning:** with `--disable-lock`, no fetch runs, so `AHEAD` / `BEHIND` reflect
whatever the last fetch saw and will be stale relative to the remote. Dirty-tree
detection (`STAGED` / `UNSTAGED` / `UNTRACKED` / `CHECKPOINT`) is unaffected.

`--ignore-prefix` changes how `ignore.txt` entries are matched. By default an
entry only matches an exact path or a parent directory (e.g.
`~/Projects/workspaces/DOSD` skips `…/DOSD/foo` but not `…/DOSD-5844/foo`). With
`--ignore-prefix`, each entry is treated as a plain text path-prefix, so the
same entry also skips `…/DOSD-5844`, `…/DOSD-5904`, and any sibling whose name
starts with `DOSD`. Useful for ticket-prefix-style workspace layouts.

### `--checkpoint` — where is the unfinished AI work?

Added in v1.13.0. Reports only repositories containing a `CHECKPOINT.md` — the
crash-resumable work file an AI agent writes before starting multi-step work and
deletes when it finishes — and prints nothing else:

```text
$ check-git-repos --checkpoint
/opt/containers is CHECKPOINT
~/Projects/private/gitops is CHECKPOINT
~/admin is CHECKPOINT
```

**Nothing found means nothing printed.** No summary, no count, no
`All repos are up to date`. Silence is the whole signal — an empty run means no
unfinished AI work is outstanding anywhere on the machine. That is deliberate:
the mode is meant to be run habitually, and a "none found" line every time is
noise that trains you to stop reading it.

It skips `git fetch`, the ahead/behind comparison, `git status` and the lock
scan entirely, finishing in seconds against the several minutes a full scan
takes. It therefore takes precedence over `--disable-lock`, `--remove-locks` and
`--lock-stale-after`, which have nothing to do in this mode. `ignore.txt` and
`CHECK_GIT_REPOS` apply as normal; output is sorted.

It tests the filesystem rather than reading `git status`, which makes it find
three things the `CHECKPOINT` status cannot:

1. **Checkpoints below the repo root.** Each repository's whole working tree is
   searched. In a tracking repo — `~/admin`, `/home/containers` — a project's
   `CHECKPOINT.md` belongs in that project's own subdirectory, so a root-only
   test would not be enough.
2. **Checkpoints in a brand-new untracked directory.** `git status --porcelain`
   collapses those into one `?? dir/` entry, so the `CHECKPOINT` status reports
   the repo as plain `UNTRACKED` instead.
3. **A committed `CHECKPOINT.md`.** It is never supposed to be tracked, so one
   that was committed by mistake is worth surfacing rather than hiding.

A checkpoint inside a nested repository is attributed to that nested repo, not
to the repo enclosing it.

**Troubleshooting — a repo you expected is missing.** In order of likelihood:
the `CHECKPOINT.md` was deleted because that work actually finished; the repo or
one of its parents is listed in `~/.config/check-git-repos-source/ignore.txt`;
the repo is outside `$HOME` and not listed in `$CHECK_GIT_REPOS`; or the file is
named something else (`CHECKPOINT.md.bak` and `MY-CHECKPOINT.md` do not count —
only the exact basename `CHECKPOINT.md`). Confirm with
`find <repo> -name CHECKPOINT.md`.

### Lock detection — `LOCKED`, `--remove-locks`, `--lock-stale-after`

A repo is reported `LOCKED` when its `.git/` tree contains a `*.lock` file older
than `--lock-stale-after` (default `5m`). That normally means a git process was
killed or crashed mid-operation and left its lock behind.

`--remove-locks` deletes those stale locks from every discovered repo before the
scan runs, printing each removed path, or `no stale locks found` if there were
none. It honours the same threshold, so a lock held by a live git process is left
alone.

`--lock-stale-after` accepts any Go duration (`90s`, `5m`, `1h`) and applies to
both the `LOCKED` status and `--remove-locks`. Setting it to `0` disables the age
test — every `*.lock` file counts as stale and `--remove-locks` will delete locks
that live git processes are still holding, which corrupts the operation holding
them. Only use `0` when nothing else is touching these repos.

**Known bug fixed in v1.11.0.** Through v1.10.2 the tool routinely reported
`LOCKED` for repos that had no lock files, and `--remove-locks` would print
`no stale locks found` in the same run that then reported a dozen repos locked.
Cause: `git fetch` spawns a detached `git maintenance run --auto` that outlives
it and creates `*.lock` files under `.git/`, and the lock scan ran after the
fetch with no staleness test — so the tool was reporting locks it had just
created itself. v1.11.0 runs the fetch with `maintenance.auto=false` and
`gc.auto=0`, moves the lock scan ahead of every git invocation, and adds the age
threshold above. Full write-up in `check-git-repos-source/README.md`.

### Checkpoint detection — `CHECKPOINT` (v1.12.0+)

A repo is reported `CHECKPOINT` when it has an untracked file whose basename is
`CHECKPOINT.md`. That is the crash-resumable work checkpoint an AI agent writes
before starting multi-step work and deletes once the work is finished, so a
leftover one means work was started here and never completed.

`CHECKPOINT.md` is deliberately never committed *and* deliberately never added to
`.gitignore` (see `~/ai/directives/project-planning-with-ai.md`) — being
untracked in `git status` is exactly how a leftover one gets noticed. Through
v1.11.0 that meant every repo with an in-flight AI session reported `UNTRACKED`,
which reads as forgotten commits and hides the genuinely untracked files among
the false ones. v1.12.0 gives it its own status so the signal survives without
being mistaken for something else.

Rules:

- A repo whose only untracked file is `CHECKPOINT.md` reports `CHECKPOINT` alone,
  never `UNTRACKED`.
- A repo with both reports both: `~/Projects/wip is UNTRACKED, CHECKPOINT`.
- Only the exact basename matches. `CHECKPOINT.md.bak` and `MY-CHECKPOINT.md`
  are ordinary untracked files.
- The match is on basename, so a `CHECKPOINT.md` in a subdirectory counts too —
  which is what the tracking repos (`personal-projects`, `vanco-project-tracking`,
  `~/admin`) need, since their checkpoints live in each project's own directory
  rather than at the repo root.
- A *tracked* `CHECKPOINT.md` with uncommitted edits is `UNSTAGED`, unchanged.

**Known limitation.** `git status --porcelain` collapses an entirely-untracked
directory into one `?? dir/` entry instead of listing its contents, so a
`CHECKPOINT.md` inside a brand-new untracked directory still reports as
`UNTRACKED`. Fixing it would need `--untracked-files=all`, which is materially
slower across every repo under `$HOME`, so it is left as-is.

### Stash detection — `STASH`, `STALE`, `--stash-stale-after`

Added in v1.14.0.

A repo is reported `STASH` when it holds any stashes, and `STALE` when at least
one of them is older than `--stash-stale-after` (default `14d`). The two are
mutually exclusive: a repo holding both a fresh stash and an old one reports
`STALE`, because the old one is the actionable finding.

**This is the only status that reports something `git status` cannot show you.**
A repository holding a six-month-old stash presents a perfectly clean working
tree — nothing in normal use will ever mention it, while the content sits in no
commit on no branch. That is not hypothetical: stashes months old were found on
this workstation, on repos that had been reporting clean the whole time.

`--stash-stale-after` accepts `d` and `w` as well as Go's own duration units, so
`14d`, `2w`, `36h` and `90m` all work. Setting it to `0` treats every stash as
stale.

```bash
check-git-repos --stash-stale-after 30d   # more forgiving
check-git-repos --stash-stale-after 0     # every stash counts as stale
```

Stashes live in `refs/stash` in the **common** git directory, so they belong to
the repository rather than to any one worktree — a stash made inside a linked
worktree is reported once, against the repo. A repository that has never stashed
has no `refs/stash`, so the check costs one git call that returns immediately.
Full-sweep timing is unchanged in practice: 139s against 151s for v1.13.0 across
this host.

Before acting on a finding, look at what the stash actually holds:

```bash
git -C <repo> stash list
git -C <repo> stash show --include-untracked --name-only 'stash@{0}'
git -C <repo> ls-tree -r --name-only 'stash@{0}^3'   # the untracked payload
```

The `^3` matters — untracked files stashed with `--include-untracked` live in a
third parent commit, and a plain `stash show` will not list them.

### Worktree detection — `WT`, `STALE`, `--worktree`, `--stale-days`

Added in v1.15.0.

Off by default. With `--worktree`, a repo reports `WT` when `git worktree list`
shows any linked worktree beyond its own primary working tree. This host's AI
agents work exclusively out of `ai-wt/<ISSUE-ID>/` worktrees (human work uses
`wt/` instead, by the same global convention across the work and personal
environments — see the AI directives), so `--worktree` is primarily how to
notice one of those left behind after a session ended without cleaning up.

A worktree found this way that is also older than `--stale-days` (default `3`,
a whole number of days) additionally reports `STALE`:

```bash
check-git-repos --worktree                  # report WT / WT, STALE
check-git-repos --worktree --stale-days 7   # more forgiving
check-git-repos --worktree --stale-days 0   # every worktree found counts as stale
```

Unlike `STASH`/`STALE`, `WT` and `STALE` are **not** mutually exclusive — a stale
worktree reports `WT, STALE` together, since both facts are worth seeing at once.
If a repo has both an old stash and a stale worktree, `STALE` is still printed
only once.

**Age is the worktree directory's own modification time**, not the age of its
HEAD commit or its last checkout — git records no creation timestamp for a
worktree itself. In ordinary use that mtime is set when the worktree is created
and changes again only if a top-level entry inside it is added or removed;
editing a file already present, or committing, does not touch it. That makes it
a reasonable stand-in for "when was this worktree created" without extra git
plumbing, though a worktree whose top level was touched more recently (a new
file dropped at its root) will read younger than it actually is. Full write-up
in `check-git-repos-source/README.md`.

### Output

```text
~/Projects/foo is AHEAD
~/Projects/bar is BEHIND
~/Projects/baz is AHEAD and BEHIND (diverged)
~/Projects/qux is STAGED, UNTRACKED
~/Projects/wedged is LOCKED
~/Projects/marky is CHECKPOINT
~/Projects/spike is STASH
~/Projects/oldwork is STALE
~/tools is WT                       # with --worktree
~/private-tools is WT, STALE        # with --worktree, worktree older than --stale-days
```

Prints `All repos are up to date` when nothing is out of sync.

### Ignore file

`~/.config/check-git-repos-source/ignore.txt` — one path per line (`~` is
expanded). Any repo whose path starts with an ignored prefix is skipped
entirely during the walk. Lines beginning with `#` are treated as comments.
The file is optional; if it does not exist the tool runs without error.

Example:

```text
# skip archived work
~/archives/playbook
```

### Nested repos inside gitignored directories

If a repo lives inside another repo that gitignores it (e.g. a reference clone
dropped into a subdirectory that the parent lists in `.gitignore`), it is
automatically skipped — no ignore file entry is needed. Detection happens
post-walk: the tool runs `git check-ignore` against the enclosing repo and
excludes the nested repo if the parent gitignores its path.

### Build

```sh
cd ~/tools/check-git-repos-source
make install         # rebuild and reinstall to ~/bin/check-git-repos
make install-local   # rebuild and reinstall to ~/.local/bin/check-git-repos
make build           # build only
make clean           # remove local build artifact
```

`make install-local` creates `~/.local/bin` if it is missing. Like `make install`, it does not
stamp a version, so a local build reports `check-git-repos vdev`; only release builds carry the tag version.

### Dependencies

`go` 1.26+, `git`

---

## `check-git-branch`

Go program that walks git repositories under `$HOME` (and any extra paths in `$CHECK_GIT_BRANCH`) and reports any whose current branch is not the remote default, or that have non-default local branches left over from previous work. Purely local — no `git fetch` is performed. All repos are checked concurrently. Silent when everything is clean.

Source lives in `~/tools/check-git-branch-source/`; the compiled binary installs to `~/bin/check-git-branch`.

Install by curling the release binary (see `check-git-branch-source/README.md` for per-platform URLs) or via `make install` from source.

**Homebrew formula → cask migration:** see the note under [`check-git-repos`](#check-git-repos) — the same tap migration and old-formula/`~/.homebrew` trust-store gotcha applies here too.

### Usage

```bash
check-git-branch                 # scan and report
check-git-branch --batch-mode    # scan without progress spinner (systemd/cron)
check-git-branch --ignore-prefix # treat ignore entries as text prefixes (see below)
check-git-branch --version       # print version and exit
check-git-branch --help          # print usage and exit
```

### Output

```text
~/Projects/foo - NOT AT DEFAULT BRANCH (feature/login)
~/Projects/bar - non-current local branches: feature/old-work, hotfix/123
~/Projects/baz - NOT AT DEFAULT BRANCH (feature/wip) | non-current local branches: feature/old-work
~/Projects/qux - LOCAL ONLY
~/Projects/lib - ORIGIN/HEAD ISN'T SET
```

One line per repo, silent when clean. Both conditions appear on the same line separated by ` | ` when both fire.

| Status | Meaning |
| -------- | --------- |
| `NOT AT DEFAULT BRANCH (name)` | Current branch is not the remote default |
| `non-current local branches: …` | Non-default local branches exist (stale work from a previous feature) |
| `LOCAL ONLY` | No remote configured |
| `ORIGIN/HEAD ISN'T SET` | origin exists but `HEAD` ref is unset — run `git remote set-head origin --auto` to fix |
| `REMOTE CANNOT BE DETERMINED` | git remote query failed |

### Extra scan roots — `CHECK_GIT_BRANCH`

The tool always scans `$HOME`. Set `CHECK_GIT_BRANCH` to a colon-separated list
of **additional** paths to scan as well:

```sh
export CHECK_GIT_BRANCH=/srv/repos:/opt/src
```

`~` is expanded. Every listed path must exist and be a directory or the program
exits with an error. `$HOME` is always scanned regardless of this variable, and a
repo reachable through more than one root is reported once. Repos found outside
`$HOME` are displayed with their full absolute path.

**Changed in v2.0.0 (breaking).** This variable used to *replace* `$HOME` rather
than add to it — setting it meant `$HOME` was not scanned at all. It is now
additive, matching `CHECK_GIT_REPOS` in `check-git-repos`; the two variables
previously looked identical but behaved oppositely, which is what prompted the
change. On this host `CHECK_GIT_BRANCH` is set to `/opt/containers` in
`~/.dotfiles/bash/.bash.d/01_bashrc_fedora_env`, and `$HOME` is picked up
automatically. To keep part of `$HOME` out of the scan, use the ignore file
below — that is now the only mechanism for it.

### Ignore file

`~/.config/check-git-branch/ignore.txt` — one path per line (`~` expanded). Any repo whose path starts with an ignored prefix is skipped entirely. Lines beginning with `#` are comments. File is optional.

### `--ignore-prefix`

Changes ignore-file matching to treat each entry as a plain text path-prefix rather than an exact path/parent. Useful for ticket-prefix workspace layouts (e.g. one entry skips `DOSD-5844`, `DOSD-5904`, etc.).

### Build

```sh
cd ~/tools/check-git-branch-source
make install   # rebuild and reinstall to ~/bin/check-git-branch
make build     # build only
make clean     # remove local build artifact
```

### Dependencies

`go` 1.26+, `git`

---

## `pull`

**Purpose:** Guarantee that no commit existing on a remote is missing from this machine. `pull` fetches every remote of every git repo it can find and fast-forwards **every** local branch that is behind its upstream. Anything that cannot be made current — a failed fetch, a divergence, a fast-forward git refuses — is reported individually and makes the run exit non-zero. Nothing is ever skipped silently.

**Platforms:** macOS, Fedora, Debian/Trixie, Raspberry Pi 5, or any machine where `~/tools` is on `PATH`.

**Dependencies:**

- `bash`, `git`, `find`. **Does not depend on `check-git-repos`** — see *History* below for why.
- Never calls `gh`, so the `gh` wrapper on work-macbook does not affect it. GitHub is reached by `git fetch` alone, over each remote's own transport (SSH on work-macbook).

**Files:**

- `~/tools/pull`: executable script
- `~/tools/tests/pull-no-prompt.test.sh`: offline test of the non-interactive fetch (KTA-136); `bash ~/tools/tests/pull-no-prompt.test.sh`, exit 0 and `9/9 checks passed` on success
- `~/tools/tests/pull-retry.test.sh`: offline test of the fetch retries; `bash ~/tools/tests/pull-retry.test.sh`, exit 0 on success
- `~/.config/check-git-repos-source/ignore.txt`: ignore list, **shared with `check-git-repos`**. Entries are matched as plain path prefixes (equivalent to that tool's `--ignore-prefix` mode) and pruned inside `find`, so an ignored tree is never walked. On the container host this also excludes `/mac-home/go/pkg/` — the Go module cache, which holds no `.git` directories but is large enough on the slow `/mac-home` bind mount to cost ~20s of dead walking if left in.

**Usage:**

```bash
pull                       # every repo under $HOME (+ $CHECK_GIT_REPOS)
pull --dry-run             # report what would happen; change nothing
pull ~/Projects/private    # limit the sweep to given paths
pull --autostash           # stash local changes that block a fast-forward
pull --no-fetch            # no network; fast-forward from refs already on disk
pull -j 16                 # more parallel fetches (default 4)
PULL_RETRY_DELAYS= pull    # do not retry failed connections (default "5 15")
pull -q                    # only repos that needed something, plus the summary
```

**How it works:**

1. **Discovery.** Walks `$HOME` plus any colon-separated paths in `$CHECK_GIT_REPOS` (or just the `PATH...` arguments, if given) for `.git` directories, pruning ignore-file prefixes. Clones that an enclosing repo gitignores — vendored checkouts, example repos — are dropped, matching `check-git-repos`.
2. **Fetch.** Runs `git fetch --all --prune --quiet` in every repo, `-j` at a time in parallel (~5s for 43 repos on the Pi). `maintenance.auto=false` and `gc.auto=0` are set per invocation so a sweep over every repo on the box never kicks off background repacks in all of them. **Every fetch's exit status is checked**, and a failure is reported with git's own error text. **Every fetch is non-interactive** (KTA-136): it runs with `GIT_TERMINAL_PROMPT=0`, an ssh command carrying `-o BatchMode=yes`, and stdin from `/dev/null`, so a fetch that would have to ask for something fails and is reported, and never hangs the sweep (see *Non-interactive fetches* below).
3. **Fast-forward.** For each repo, enumerates *all* local branches with `git for-each-ref` and, for each one with an upstream:
   - **Behind only** → fast-forwarded. If the branch is checked out (in this repo or a linked worktree), that is `git merge --ff-only` run *in that worktree*, so the index and working tree move with the ref. If it is checked out nowhere, the ref is moved directly with `git update-ref -m "pull: fast-forward to …" refs/heads/<br> <new> <old>` — the old value is passed so a concurrent update fails rather than clobbers, and `-m` leaves the move in the branch reflog.
   - **Diverged** (ahead *and* behind) → left completely alone and listed as needing attention. The commits are local after the fetch; merge vs rebase vs reset is a human's decision.
   - **Not behind** → nothing.
   - **No upstream** → skipped. Nothing tracks it, so it cannot be behind anything.
   - **Upstream configured but gone** (merged-and-deleted remote branch that `--prune` removed) → printed as a note only. It is not a failure and does not affect the exit status: a branch that no longer exists on the remote has no commits to be missing.
4. **Summary.** `pull: done — N branch(es) fast-forwarded, N repo(s) already current, N failure(s), N needing attention`, then every attention item on stderr. Exits zero only when there were no failures and nothing needs attention.

**Progress spinner:**

On a real terminal (`[[ -t 2 ]]`), a braille spinner runs on stderr during discovery and fetch — the same `⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏` frames, 80ms cadence, and `\r`/`\r\033[K` redraw-and-clear style as `check-git-repos`. It shows `scanning for repositories…` during discovery, then `fetching N repo(s) (J parallel)… (done/N)` per completed fetch batch, and is cleared before the fast-forward loop starts printing its own per-repo lines. It never appears when stderr isn't a terminal (cron, CI, piped output) or during `--dry-run`/`--no-fetch`, since those paths are effectively instant. This exists because discovery alone can take the better part of a minute when `$HOME`/`$CHECK_GIT_REPOS` crosses a slow bind mount (e.g. the container's `/mac-home`) — without it, a slow run looks indistinguishable from a hang, since `say()` only prints a line for a repo that changed, diverged, or needs attention.

**Retries:**

A fetch that fails on a connection error is retried, so a forge that is briefly restarting or refusing connections does not leave repos listed as needing a human. After the first pass, `pull` waits 5 seconds and fetches only the repos that failed to connect, then waits 15 seconds and tries once more. Each round prints `N fetch(es) failed to connect — retrying in Ns` (not with `-q`). Only a repo whose last attempt failed is reported.

- **Retried:** connection refused, reset or closed, DNS failures, and unreachable networks or hosts.
- **Not retried:** refused credentials, anything that would have prompted, and missing repositories, because a retry cannot fix them. Timeouts are not retried either: each can take minutes to fail, so a host that is really down would hold up the run.
- `PULL_RETRY_DELAYS` sets the waits, in whole seconds separated by spaces, with one retry per entry. An empty value disables retries.

**Non-interactive fetches (KTA-136):**

The fetches run as background jobs, so a prompt has no one to answer it: the job would block, and the run would hang instead of reporting the repo. That can happen several ways:

- An HTTPS remote that needs a credential no helper supplies. On work-macbook the github.com credential helper (`~/.config/git/github-credential-helper`) deliberately returns nothing, so a **private** repo cloned over HTTPS there would fall through to git's terminal username prompt. Public repos fetch over HTTPS without a credential and are unaffected.
- An SSH key whose passphrase is not loaded in the agent.
- An unknown or changed SSH host key.

What `pull` sets on each fetch:

| Setting | Effect |
|---|---|
| `GIT_TERMINAL_PROMPT=0` | git never prompts on the terminal. Credential helpers still run, so mac-container's GitHub App helper keeps working. |
| `-o BatchMode=yes` on the ssh command | ssh never prompts for a passphrase, password, or host-key confirmation. |
| stdin `</dev/null` | nothing can read the terminal through stdin. |

The ssh command keeps whatever git would otherwise use, following git's own order: `$GIT_SSH_COMMAND`, then the repo's `core.sshCommand`, then `$GIT_SSH`, then plain `ssh`. `-o BatchMode=yes` is appended to it, not swapped in. Consequences:

- ssh keeps the **first** value it sees for an option, so a configured command that already says `-o BatchMode=no` keeps prompting. That is the configured command's choice, not something `pull` overrides.
- A `core.sshCommand` that is a wrapper script rather than ssh receives the extra `-o BatchMode=yes` arguments, and must pass them on to ssh.

A repo that would have prompted shows up as `FETCH FAILED` with git's or ssh's error text (for example `terminal prompts disabled`, or `Permission denied (publickey)`), and the run exits non-zero. Fix it by hand: switch the remote to SSH, load the key into the agent with `ssh-add`, or accept the host key with an interactive `ssh -T git@<host>`.

**Notes:**

- **The unit of work is a branch, not a repo.** A repo whose `main` is current but whose `topic` is 5 behind gets `topic` fast-forwarded.
- `--ff-only` is the whole contract: `pull` never creates a merge commit and never rewrites history, regardless of the host's `pull.rebase` / `pull.ff` config.
- **Dirty trees.** By default a fast-forward that git refuses because uncommitted changes are in the way is reported as a failure — nothing is stashed, reset, or committed behind your back. `--autostash` opts into stashing and restoring. Be aware that `git merge --autostash` **exits zero even when re-applying the stash conflicts**; `pull` therefore checks the index afterwards and reports `the autostash conflicted` as needing attention. Your changes are safe in `git stash` when that happens, but the worktree has conflict markers in it.
- **Remote branches with no local branch** are not turned into local branches. Their commits are local in `refs/remotes` after the fetch, which is what the contract requires; inventing a local branch per remote branch is noise, not correctness.
- **Detached HEAD** repos are fetched and their branches fast-forwarded normally; the detached HEAD itself is left where it is.
- `--no-fetch` makes the run purely local — useful when the network is down or when a fetch has just been done and you only want the fast-forward half.
- A repo whose fetch fails is still fast-forwarded from whatever remote-tracking refs are already on disk, so a broken remote degrades rather than blocks — but it is counted as a failure.
- Paths containing spaces are handled throughout (discovery is `-print0`/NUL-delimited).
- Requires bash; avoids `mapfile`, `wait -n`, and associative arrays so it also runs under the bash 3.2 that ships with macOS.

**History — why this does not shell out to `check-git-repos`:**

`pull` used to run `check-git-repos --ignore-prefix` and pull whatever it reported as `BEHIND`. That inherited four ways for remote commits to stay unpulled while the run still reported success:

1. **A failed fetch was invisible.** `check-git-repos` runs `git fetch` and *ignores its exit status* (`check-git-repos-source/main.go`, `checkRepo`), so an unreachable host, an unloaded SSH key, or a DNS hiccup makes a repo report **no status at all** — indistinguishable from up to date. Most repos on a given machine tend to share one forge, so a single bad moment for that host silently hid nearly all of them and `pull` cheerfully exited zero.
2. **Only the checked-out branch was ever compared.** Any other local branch could sit arbitrarily far behind and was never even mentioned.
3. **A repo whose HEAD had no upstream** (detached HEAD, or an untracked branch) produced no ahead/behind data, therefore no status line, therefore `pull` never heard about it.
4. **The scan took minutes.** Anything that fell behind *during* the scan was missed for that run, and the pre-pull re-verification could only ever cancel a pull, never discover one.

Doing the fetch here fixes all four and is roughly 30× faster.

**History — where this script came from:**

`pull` lived in the private `private-tools` repository until 2026-08-12, when it moved here so it sits alongside `check-git-repos`, whose ignore file it shares. Its history before that date is in `ssh://git@git.kevininscoe.com:2223/kinscoe/private-tools.git`.

---

## `menu-app`

Go program (Bubble Tea TUI) that reads a `.menu-app.yaml` file from the **git root** of the current directory and presents its entries as a selectable menu of scripts. Selecting an item runs its script — from the git root — and then returns to the menu.

Source lives in `~/tools/menu-app-source/`; the compiled binary installs to `~/bin/menu-app`. A starter config template lives at `~/tools/menu-app-template.yaml`.

### Install

#### Homebrew (macOS / Linux)

```sh
brew tap kevinpinscoe/homebrew-tap
brew install --cask menu-app
```

`menu-app` shipped as a formula until the cask migration. If an older install
is present, `brew uninstall menu-app` first — a formula and a cask of the same
name cannot coexist.

#### APT (Debian, Ubuntu, Raspberry Pi OS)

```sh
curl -sL https://kevinpinscoe.github.io/apt/gpg.key \
  | sudo gpg --dearmor -o /etc/apt/keyrings/kevinpinscoe.gpg

echo "deb [signed-by=/etc/apt/keyrings/kevinpinscoe.gpg] \
  https://kevinpinscoe.github.io/apt stable main" \
  | sudo tee /etc/apt/sources.list.d/kevinpinscoe.list

sudo apt update
sudo apt install menu-app
```

#### DNF (Fedora, RHEL)

```sh
sudo curl -fsSL https://kevinpinscoe.github.io/rpm/kevinpinscoe.repo \
  -o /etc/yum.repos.d/kevinpinscoe.repo
sudo dnf install menu-app
```

For binary download or build-from-source, see `menu-app-source/README.md`.

### Usage

```bash
menu-app             # open the menu for the current repository
menu-app --version   # print version and exit
menu-app --help      # print usage and exit
```

### Config file — `.menu-app.yaml`

Must live at the git root. Flat list of items; each item has a `name` (shown in the menu) and a `script` (path **relative to the git root**), plus an optional `prompt`:

```yaml
items:
  - name: Run tests
    script: scripts/test.sh
  - name: Build project
    script: scripts/build.sh
  - name: Deploy to URL
    script: scripts/deploy.sh
    prompt: "Enter URL:"
```

- Scripts must be executable (`chmod +x scripts/test.sh`).
- Scripts run with the git root as their working directory.
- `prompt` is optional (added in v2.0.0). When present, selecting the item shows a text input labeled with the prompt text first; the typed value is passed to the script as its sole argument. Esc cancels back to the menu without running the script.

### Behavior

| Situation | Behavior |
| ----------- | ---------- |
| Not inside a git repository | Prints `not a git initialized directory` to stderr, exits `1` |
| `git` not on `PATH` | Prints `git is not installed or not found in PATH`, exits `1` |
| Inside a repo, no `.menu-app.yaml` | Prompts `Create one from the template? [y/N]`; on `y` writes the template to the git root, then exits |
| `.menu-app.yaml` present, has items | Opens the menu |
| `items:` empty or missing | Prints an error, exits `1` |
| Item missing `name` or `script` | Prints an error, exits `1` |
| Malformed YAML | Prints the parse error with the file path, exits `1` |
| Item has a `prompt` | Shows a text input first; Enter runs the script with the typed text as its sole argument, Esc cancels back to the menu |
| Selected script missing / a directory | Shows an error screen, returns to the menu |
| Selected script exits non-zero | Shows the exit code, returns to the menu |

The git root is found with `git rev-parse --show-toplevel`.

### Keys

| Key | Action |
| ----- | -------- |
| `Enter` | Run the highlighted script |
| `/` | Filter the list |
| `q` / `Ctrl+C` | Quit |
| any key (result screen) | Return to the menu |

### Build

```sh
cd ~/tools/menu-app-source
make install   # rebuild and reinstall to ~/bin/menu-app
make build     # build only (outputs ./menu-app)
make clean     # remove local build artifact
```

`make build`/`make install` stamp the version from the latest `menu-app-v*`
git tag (`git describe`, with the `menu-app-v` prefix stripped so only the
bare number/suffix is injected — `main.go`'s `--version` output adds the `v`
itself), so `menu-app --version` reports e.g. `v1.0.0` or
`v1.0.0-3-gabc123` when ahead of a tag; it falls back to `dev` outside git. A
bare `go build` (no ldflags) reports `dev`.

### Dependencies

`go` 1.26+, `git`. Go modules: `bubbletea`, `bubbles`, `lipgloss`, `gopkg.in/yaml.v3`.

### Release history

Each release is a `menu-app-v*` tag on `main`, picked up by the
`menu-app-release.yml` GitHub Actions workflow, which builds binaries and
`.deb`/`.rpm` packages, cuts the GitHub release, and repository-dispatches
`new-release` to `kevinpinscoe/apt` and `kevinpinscoe/rpm` plus a Homebrew
cask update to `kevinpinscoe/homebrew-tap` — all three install paths above
update together from one tag push.

| Version | Date | Changes |
| --- | --- | --- |
| `v1.0.0` | 2026-06-25 | Initial release. |
| `v1.0.1` | 2026-06-30 | Added `.deb`/`.rpm` packaging via `nfpm` and the APT/RPM repo dispatch; fixed `sha256sum -c` checksum verification of the downloaded `nfpm` tarball (it resolves paths relative to cwd, so verification must run from `/tmp` against the original filename). |
| `v1.0.2` | 2026-07-11 | Fixed `VERSION` derivation drift — redundant/inconsistent `menu-app-v` prefix stripping between the Makefile and the release workflow. |
| `v2.0.0` | 2026-07-21 | Added an optional per-item `prompt` field to `.menu-app.yaml`: shows a text input before running a script and passes the typed value as the script's sole argument. |

---

## `skill`

Compiled Go binary; source is not in this repo. Listed in `.gitignore`.

---

## `create-ticket-in-youtrack` / `create-ticket-in-youtrack.py`

Interactively create a new YouTrack issue in either `Work - Inbox` or
`Kevin - Inbox`. The `create-ticket-in-youtrack` shell wrapper calls
`create-ticket-in-youtrack.py` from the same directory.

### Usage

```sh
create-ticket-in-youtrack
# or directly:
python3 ~/tools/create-ticket-in-youtrack.py
```

No CLI args — all input is interactive.

### Behavior

1. Prompts `Is this work (Y/n):` — chooses `Work - Inbox` (default) or
   `Kevin - Inbox`.
2. Prompts for a required `Description` and an optional `Ticket link` URL.
3. Derives the issue summary from the first line of the description
   (truncated to 120 chars with `…` if longer).
4. Resolves the target project ID via `GET /api/admin/projects` by name,
   and resolves the `Assignee` user ID via `GET /api/users` (login
   `admin`, i.e. Kevin Inscoe).
5. Creates the issue via `POST /api/issues`, requesting both the
   internal `id` and the human-readable `idReadable` (e.g. `WORK-123`).
   `Assignee` is always set to Kevin Inscoe, regardless of the
   `Is this work` answer.
6. If a ticket link was supplied, sets the `Ticket link` custom field.
   Failure to set it is logged as `WARN:` and does not abort.
7. Prints two final lines on success:
   - `CREATED: <idReadable> in <project name>`
   - `URL: <YOUTRACK_SERVER>/issue/<idReadable>` — a clickable link to
     the issue. Falls back to the internal `id` if `idReadable` is
     missing from the response.

Exit codes: `0` = success (a failed ticket-link set still returns `0`),
`1` = missing env var, unreadable token, project not found, or HTTP error.

### Configuration

- `YOUTRACK_SERVER` env var — full URL of the YouTrack instance
  (e.g. `https://youtrack.example.com`). Set in
  `~/.environment/self-hosted-services.sh`, sourced by `~/.bashrc` and
  `~/.zshrc`. The script exits immediately with an error if this var is
  not set.
- API token: `app/youtrack/work` in OpenBao. The `create-ticket-in-youtrack`
  wrapper delivers it via `parzival exec --as youtrack-work youtrack-work`
  when the AppRole is provisioned on this host (KSA-19 on work-macbook,
  KSA-23 on FLDW) — the wrapper checks for either SecretID storage shape
  inline (a `.cred` file, `systemd-creds encrypt --user`-protected, on FLDW;
  a plaintext `.secret-id` file on work-macbook, which has no systemd) and
  renders the token to a RAM-backed env-file, which the `.py` reads via
  `credential_from_parzival()`. Deliberately self-contained — does not call
  vanco-skills' `lib/with-credentials.sh`, a private repo this public one
  shouldn't depend on at runtime. Where the AppRole isn't provisioned, or the
  `.py` is run directly (`python3 create-ticket-in-youtrack.py`), it falls
  back to `bao_env_for_host()`: the mac-local instance's cached login on
  work-macbook, a `~/.environment/.vault-token` session token on other Home
  hosts (`core`), or — on the FLDW specifically — a clear error telling you
  to use the `create-ticket-in-youtrack` wrapper instead (KSA-21: the FLDW's
  copy of that file was permanently removed by PARZIVAL-2, so it is no
  longer a live fallback there). No permanent token file is used.

### Dependencies

Python 3 standard library only (`urllib`, `json`, `pathlib`). No `pip install`
required.

The wrapper finds `parzival` on `PATH` first, and falls back to
`/usr/bin/parzival` (the Fedora RPM path) when it is not there.

---

## `pause`

Compiled Go binary that wraps `sleep` with a live countdown status line on
stderr. Source lives in `pause-source/`; binary is installed at
`~/tools/pause` (git-ignored).

### Usage

```bash
pause <seconds>      # sleep with live countdown
pause --version      # print version and exit
pause --help         # print this help
```

`<seconds>` is a required non-negative integer.

### Status line (TTY)

When stderr is a terminal a single overwriting line is shown and refreshed
continuously:

- Total ≤ 60 s: `Pausing for 45 seconds   ⠙   32s remaining`
- Total > 60 s: `Pausing for 1m 30s   ⠙   1m 15s remaining`

The braille spinner rotates every 100 ms; the remaining-time counter
decrements each second. When the pause ends the status line is erased.

### Non-TTY

When stderr is not a terminal (pipe, redirect, cron, systemd), a single
line is printed once and the process sleeps silently:

```text
Waiting for 1m 30s
```

### Build

```sh
cd ~/tools/pause-source
make install   # rebuild and reinstall to ~/tools/pause
make build     # local build only (outputs ./pause)
make clean     # remove local build artifact
```

### Dependencies

`go` 1.26+

---

## `what-did-i` / `what-did-i-accomplish-today.py`

Queries today's git commits from GitHub and Gitea and writes a dated Markdown
summary to the Journal accomplishments directory. Also prints to stdout.

The `what-did-i` shell wrapper calls `what-did-i-accomplish-today.py` from the
same directory.

### Usage

```bash
what-did-i                # summarise today's commits
what-did-i yesterday      # summarise yesterday's commits
what-did-i 2026-07-21     # summarise a specific date (backfill a missed day)
what-did-i -h | --help    # show usage and exit
```

### Output file

| OS | Path |
| --- | --- |
| Linux (Fedora) | `~/Journal/personal-journal/ACCOMPLISHMENTS/YYYY-MM/git-work-for-YYYY-MM-DD.md` |
| macOS | `~/Journal/Professional/ACCOMPLISHMENTS/YYYY-MM/git-work-for-YYYY-MM-DD.md` |

The directory is grouped by month (`YYYY-MM`) and created automatically if it does not exist. The filename itself is still date-stamped (`YYYY-MM-DD`) so files within a month sort naturally.

The `what-did-i` wrapper detects the OS via `uname -s` and exports `JOURNAL_PATH` before invoking Python. Running the `.py` script directly without that env var set will exit with an error.

### Output format

```markdown
# What did I accomplish today

Date: YYYY-MM-DD

## Commits

### GitHub

#### kevinpinscoe/<repo>

- `<sha>` <commit message> (YYYY-MM-DD HH:MM)

### Gitea (git.kevininscoe.com)

#### kinscoe/<repo>

- `<sha>` <commit message> (YYYY-MM-DD HH:MM)
```

Sections show "*(no commits today)*" (or "*(no commits yesterday)*") when nothing was found and
coverage is complete. When GitHub coverage is incomplete, the GitHub section shows the INCOMPLETE
reasons and, if nothing was found, "*(none found in the part of GitHub's activity that could be
read)*", never "no commits" (KSA-358 R2-2).

### Behavior

**`yesterday` argument** — passing the literal word `yesterday` (case-insensitive) as an argument shifts the target date one day back. The output file is named for the shifted date (`git-work-for-YYYY-MM-DD.md`) and placed in the corresponding month directory. The heading becomes `# What did I accomplish YYYY-MM-DD` instead of "today".

**`YYYY-MM-DD` argument** — passing an ISO date targets that specific day, for backfilling a run that was missed or failed. It takes precedence over `yesterday` if both are given. Note that backfilling rewrites the run marker (below) with the backfilled date, which will make the monitoring check see a stale date — re-run `what-did-i yesterday` afterwards to restore it.

**Run marker** — after writing the note, the script writes `~/.local/state/what-did-i-last-run.json`:

```json
{
  "date": "2026-07-25",
  "output_file": "/home/kinscoe/Journal/personal-journal/ACCOMPLISHMENTS/2026-07/git-work-for-2026-07-25.md",
  "output_bytes": 3416,
  "github_ok": true,
  "github_complete": true,
  "github_error": "",
  "github_token_expires": "2027-12-19 09:00:00 -0500",
  "github_login": "kevinpinscoe",
  "gitea_ok": true,
  "github_commits": 1,
  "gitea_commits": 30,
  "written_at": "2026-07-26T22:39:52.705236+00:00",
  "invocation_id": "0f9c…",
  "github_discovery": "repository-listing+activity",
  "github_repos_listed": 97,
  "github_repos_checked": ["kevinpinscoe/git.kevininscoe.com (listing)", "kevinpinscoe/tools (listing)"],
  "github_requests": 12,
  "github_warnings": []
}
```

`github_ok` / `gitea_ok` are **reachability probes** (`gh api /user` and Gitea `/user`), not commit counts — a quiet day and a broken credential both produce zero commits, so counts cannot tell them apart. `~/admin/check-what-did-i/` asserts against these flags. `github_complete` is false when any GitHub read that coverage depends on failed, and `github_error` lists every reason (KSA-358 F2, KTA-131): a failed, rate-limited, timed-out or unreadable response on **any** page of the repository listing, a repository's activity log or a branch's commits; a listing longer than 3,000 repositories, an activity log longer than 1,000 entries, more than 40 changed branch tips in one repository or more than 1,000 commits on one tip; a day older than the activity log's one-year reach; or the run's request budget or time limit being used up. What was read before the failure stays in the note. `github_warnings` lists trouble that leaves coverage intact: the supplementary events feed being unreadable, a repository it names that no longer exists, or a rewritten branch tip GitHub no longer holds. `github_repos_listed`, `github_repos_checked` (each with the source that found it) and `github_requests` show what the run covered. `github_login` is the account `/user` returned (on Linux it must be `kevinpinscoe`), and `invocation_id` is systemd's `INVOCATION_ID` for the run (empty outside systemd), which the acceptance harness matches against the unit it started. `github_token_expires` is the workload PAT's expiry from GitHub's `github-authentication-token-expiration` header (a date, never the token); `~/admin/check-github-token-expiry` reads it (KSA-358).

**GitHub credential (Linux, KSA-358).** GitHub is read with a dedicated, read-only, fine-grained
workload PAT, OpenBao `app/what-did-i-github`, never with a human's or an AI agent's credential:

- The `what-did-i` wrapper nests `parzival exec --as what-did-i what-did-i-github` inside the
  Gitea exec. Only the inner call carries `PARZIVAL_OPENBAO_*`, naming the dedicated `what-did-i`
  AppRole (`~/.config/parzival/what-did-i.role-id`, `what-did-i.cred`), so Gitea keeps the host's
  default AppRole and the GitHub fetch uses only the dedicated one.
- The profile renders a `gh` `hosts.yml` into a RAM-backed `GH_CONFIG_DIR`. The `.py` runs
  `/usr/bin/gh` by full path (not `~/private-tools/gh`, whose routing is for humans and agents),
  strips `GH_TOKEN`, `GITHUB_TOKEN`, the enterprise variants and `GH_HOST` from gh's environment
  (Linux only), and accepts only a `GH_CONFIG_DIR` that is a Parzival exec runtime directory —
  `$XDG_RUNTIME_DIR/parzival/run-<hex>` or `/dev/shm/parzival-<uid>/run-<hex>`, owned by the user,
  mode `0700` — whose `hosts.yml` configures `github.com` and nothing else. `/user` must answer
  `kevinpinscoe`. The wrapper also unsets `GH_BIN` and `GH_HOST` and forces `GITHUB_USER`.
- **Fail closed.** No AppRole files, no brokered `GH_CONFIG_DIR`, a refused token, or an unreadable
  repository listing, activity log or commit page: the note's GitHub section says **GitHub UNAVAILABLE** or **GitHub
  INCOMPLETE** with the reason (never "no commits"), the marker records it, and the run exits 1.
  If Parzival cannot fetch the token at all, the run fails before writing anything. There is no
  fallback to `~/.config/gh`, `run-as-kevin.sh` or the agents' `github-pr-kevinpinscoe`.
- macOS is unchanged: gh from `PATH` (the `~/private-tools/gh` wrapper there) with its
  environment inherited untouched, `GH_TOKEN` included (KSA-358 F3); an incomplete GitHub section
  is shown in the note but still exits 0.
- Tests: `bash tests/what-did-i-github.test.sh` (hermetic; 180 checks). They cover the credential
  isolation above and every-page failures, 401/403 denial, rate limits (primary and secondary),
  timeouts, the request budget, truncation, "no commits" suppressed when incomplete and the macOS
  environment. They also cover KTA-131 discovery: a private repository with no PushEvent, a new
  repository, a non-default (AI agent) branch, PR merges, force pushes, deleted branches,
  duplicates, author versus pusher, Link pagination of the listing and activity, and renamed,
  deleted, archived, empty and not-owned repositories.

- Live acceptance (KTA-131): `bash ~/tools/tests/what-did-i-acceptance.sh`, run by Kevin in
  his own terminal (rule 56 is `deny_agents`, and it starts system units with `sudo -A`). It runs
  the installed `what-did-i 2026-12-20` and requires the private fixture
  `kevinpinscoe/git.kevininscoe.com` @ `5b997eb`, a push whose PushEvent GitHub never published,
  in the GitHub section, found through the listing. It then starts `what-did-i.service`, which
  must be a new successful execution, and cross-checks its journal against an independent read
  made with the same credential. It also checks:
  - Parzival and OpenBao attribution of every PAT read to `what-did-i`;
  - no token disclosure and no leftover runtime directory;
  - the three monitoring units and both hermetic suites.

  Exit codes: 0 ACCEPTED, 1 FAILED, 3 PENDING. PENDING means only that yesterday had no
  private-repository push; no artificial push is made. Evidence is written to
  `~/evidence/KTA-131/<UTC>-acceptance/`.

Provisioning, the PAT's exact settings and Kevin's steps:
`~/Projects/private/parzival-k-fed-config/provisioning/what-did-i-github.md`.

**GitHub — discovery and retrieval (KTA-131).** Until 2026-12-20 repositories were found only
from PushEvents in `/users/kevinpinscoe/events`. That day GitHub published no PushEvent at all
for about 45 hours, so a private push (`kevinpinscoe/git.kevininscoe.com` @ `5b997eb`) and two
`kevinpinscoe/tools` pushes never reached the note, although the credential could read them. The
Events API is now only a supplement.

1. **Discover.** `GET /user/repos?visibility=all&affiliation=owner,collaborator,organization_member`,
   every page by its `Link` header (at most 30 pages). This is every repository the credential can
   read, public and private, owned or not. New repositories appear in it automatically, renamed
   ones under their new name, and deleted ones simply drop out. Nothing is maintained by hand.
2. **Narrow, soundly.** A repository is read only if its `pushed_at` is at or after the day's
   start (UTC). `pushed_at` is the time of the newest ref update of any kind and never moves
   backwards, so any repository that received a push carrying that day's commits, on that day or
   later, is still a candidate. `updated_at` is not used: it does not track pushes. On
   2026-12-20, 2 of 97 listed repositories were candidates.
3. **Supplement.** PushEvents at or after the day's start add any repository the listing does not
   hold (read through `GET /repos/{name}`). A repository that is listed but not pushed since the
   day began is not read even when the feed names it. Events problems are warnings only.
4. **Read each candidate's own activity log.** `GET /repos/{owner}/{repo}/activity` with the
   shortest `time_period` that reaches back past the day's start, every page. It records every ref
   update with its actor, including those the Events API omitted: pushes, force pushes, PR and
   merge-queue merges, and branch creation and deletion. From the entries at or after the day's
   start, the branch tips to read are:
   - the default branch, by name;
   - the newest pushed SHA of every other ref updated, including AI coding-agent branches;
   - the tip a force push or a branch deletion left behind, so the day's commits on a rewritten or
     deleted branch are not lost.
5. **Read commits per tip.** `GET /repos/{owner}/{repo}/commits?sha=<tip>&since=<day>T00:00:00Z&until=<next>T00:00:00Z&author=kevinpinscoe`,
   every page. Commits are de-duplicated by full SHA, so one on several branches is listed once,
   and sorted newest first.

**Semantics (unchanged from before KTA-131).** A commit is reported when GitHub attributes its
**author** to `kevinpinscoe` and its committer date falls within the UTC day. Who pushed it does
not matter: a Kevin-authored commit pushed by an agent or merged by someone else is reported, and
another author's commit pushed by Kevin is not. A PR merge commit is reported when Kevin is its
author, as GitHub records for a merge made in the web UI. The difference now is the branches read:
every branch touched since the day began, not only the default branch.

**Bounds.** At most 600 GitHub requests and 900 seconds per run
(`WHATDIDI_GH_MAX_REQUESTS`, `WHATDIDI_GH_DEADLINE`), and 60 s per request. A rate limit, primary
or secondary, stops the run's GitHub work. Every limit reached is reported as INCOMPLETE, naming
what was not read.

**Request volume.** `1 (/user) + ceil(repos/100) (listing) + 1–3 (events) + per candidate:
pages of activity (normally 1) + one commits request per tip read`. A typical day with 2–3 active
repositories costs about 10–15 requests. On 2026-12-20 the diagnostic used 8 requests, against a
budget of 5,000 per hour.

**Remaining limits.**

- The activity log reaches back one year, so a backfill older than that reads only the default
  branch and reports INCOMPLETE.
- A fine-grained PAT can read only what its resource owner grants. Private repositories of another
  account or organization are outside the listing; the events feed may name them but they cannot
  be read.
- A commit whose branch was rewritten or deleted and then collected by GitHub before the run is
  gone; this is reported as a warning.
- Commit attribution follows GitHub's author mapping, so a commit made with an email address not
  linked to `kevinpinscoe` is not reported, as before.

**Gitea** — resolves the token from OpenBao (`mount=app`, path `gitea`, field
`token`), preferring delivery via `parzival` (identity `what-did-i`, profile
`what-did-i-gitea`) and falling back to the on-disk vault token otherwise. Both
the OpenBao address and the vault-token path are host-aware (WMI-24, 2026-09-30):

| Host | `BAO_ADDR` | Vault token path |
| --- | --- | --- |
| `work-macbook` / `mac-container` | mac-local (`http://127.0.0.1:8200` / `http://host.docker.internal:8200`), resolved via `vanco-skills/lib/bao-endpoint.sh` | `~/.vault-token` |
| Every other host (Fedora, RPi5) | `https://openbao.kevininscoe.com` (unchanged default) | `~/.environment/.vault-token` |

Before WMI-24, both were hardcoded to the home instance unconditionally, so a
Mac run crossed the LAN even though mac-local OpenBao already has its own
`app/gitea`. If `~/Projects/private/vanco-skills/lib/bao-endpoint.sh` is
missing, or doesn't detect the host, the script falls back to the original
home-instance default — it never guesses a mac-local address. On the on-disk
fallback: the on-disk `~/.config/gitea/api` was shredded 2026-07-12, and the
code path that honoured it was removed on 2026-08-02 so a reappearing file
cannot silently shadow OpenBao with a stale token. If OpenBao does not yield a
token the run degrades to a GitHub-only report rather than aborting. Lists all repos via
`GET /api/v1/repos/search` (paginated, 50 per page). Filters to repos whose
`updated_at` field falls on today's date, then calls
`GET /api/v1/repos/{owner}/{repo}/commits?since=<today>&limit=50` for each.
Commits are filtered to those authored by `kevin.inscoe@gmail.com`.

All timestamps are converted from UTC to local time in the output.

### Configuration

No configuration files are needed beyond the standard tool authentication:

- **Linux:** the `what-did-i` AppRole and the `what-did-i-github` profile must be provisioned
  (see *GitHub credential* above). Native `gh auth` is not used and must not be restored for this
  job. **macOS:** `gh` on `PATH` must be able to call `gh api /user`.
- **Gitea, Linux:** delivered only by `parzival exec --as what-did-i what-did-i-gitea` (KSA-23).
  On that brokered path (`WHATDIDI_BROKERED=1`, set by the wrapper) there is **no** fallback to an
  ambient OpenBao session token (KSA-358 F5): if Parzival delivers nothing, Gitea is reported
  unavailable (`gitea_ok=false`). The FLDW's ambient `~/.environment/.vault-token` was retired by
  PARZIVAL-2 and is not a prerequisite. **work-macbook:** `work-ai-bao` (AI-85). The session-token
  fallback remains only for a direct, unbrokered run on a host that still has its own token.

**`BAO_BIN`** — the `bao` binary is located via `$BAO_BIN`, then
`shutil.which("bao")`, then `~/.local/bin/bao`. The fallback matters: systemd's
default `PATH` excludes `~/.local/bin`, which broke the nightly timer for six
days in July 2026 while the command still worked interactively. Set `BAO_BIN`
explicitly to test against a different binary.

### Systemd timer

A systemd service and timer run `what-did-i yesterday` automatically at 00:30 daily. Unit files and the full operational runbook live at `~/admin/what-did-i/RUNBOOK.md` (repo: `ssh://git@git.kevininscoe.com:2223/kinscoe/fedora-admin.git`).

The unit sets `Environment=PATH=/home/kinscoe/.local/bin:/usr/local/bin:/usr/bin:/bin` so `bao` resolves — see `BAO_BIN` under Configuration.

A companion check, `check-what-did-i.service`/`.timer` (daily 08:00), monitors this job and alerts to Telegram on failure. See `~/admin/check-what-did-i/RUNBOOK.md`.

### Dependencies

`python3` (stdlib only — no `pip install` needed), `gh` (authenticated)

## `trufflehog.sh`

Bash wrapper around `trufflehog filesystem` that scans credential-relevant paths for secrets. Detects the current platform (Fedora, macOS, Raspberry Pi) from `uname -s` and adjusts the scan paths accordingly. Paths that do not exist on the current machine are silently skipped. After scanning it prints a summary grouped by detector type to stdout. Raw findings (one JSON object per line) are written to an output file for further inspection.

Use the output to compare against `~/.environment/.credentials-map.md` and identify undocumented credential locations.

### Usage

```bash
trufflehog.sh [OUTFILE]
```

`OUTFILE` defaults to `/tmp/trufflehog-findings.json`. The file is overwritten on each run.

### Paths scanned

**All platforms:**
`~/.secrets`, `~/.config`, `~/.aws`, `~/.environment`, `~/.dotfiles`, `~/.vault-token`, `~/.codex`, `~/.jenkins_scripts_token`, `~/tools`, `~/admin`, `~/skills`, `~/todo`

**macOS only (additional):**
`~/.homebrew`, `~/.gh_token`, `~/.realm-release`, `~/Library/Application Support/Claude/claude_desktop_config.json`

### Behavior

- Runs `trufflehog filesystem` with `--json --no-verification` (no external API calls).
- Logs scan metadata (host, date, paths) to stderr before starting.
- After the scan, a Python inline script reads the output file and prints total finding count and a per-detector breakdown with source file paths.

### Reading results

High-signal detectors: `AWS`, `AWSSessionKey`, `GCP`, `GCPApplicationDefaultCredentials`, `PrivateKey`, `JWT`, `GoogleOauth2`.

Typical noise to filter out: browser SQLite databases (`librewolf`, `Slack` service-worker caches), compiled app JS caches (`Claude/Code Cache/`), VM bundle binaries (`.vhdx`), and reference documentation (`codex` plugin docs, cheatsheets).

### Dependencies

`trufflehog` (install: `curl -sSfL https://raw.githubusercontent.com/trufflesecurity/trufflehog/main/scripts/install.sh | sh -s -- -b ~/.local/bin`), `python3` (stdlib only)

---

## `title`

Convert text to a markdown-filename-friendly slug. The intended use is turning
cut-and-pasted headings or freeform text into clean Markdown filenames.

**This tool processes text only.** To rename an actual file on disk, use
`fix-file-name.sh`.

### Usage

```bash
title "Some String Here"
title ALSO WORKS WITHOUT QUOTES
```

All arguments are joined into a single string before processing.

### Transformation rules

1. All contiguous runs of non-alphanumeric characters (spaces, underscores,
   brackets, punctuation, etc.) are replaced with a single `-`.
2. The result is lowercased.
3. Any leading or trailing hyphens are stripped.

Dots are treated as punctuation and are replaced like any other non-alphanumeric
character. If the input contains a dot, `title` assumes you accidentally passed
a filename, prints a warning, recommends `fix-file-name.sh`, and exits 1.

### Examples

```text
"My Meeting Notes"       →  "my-meeting-notes"
"Q1 Report (Draft)"      →  "q1-report-draft"
"  leading spaces  "     →  "leading-spaces"
"hello__world"           →  "hello-world"
"report.txt"             →  error: use fix-file-name.sh
```

### Dependencies

`bash`, `sed`, `tr`

---

## `youtube-md`

Save a YouTube video as a Markdown file in `~/tmp`, whatever directory the
command is run from. The page is parsed with `defuddle` when that works; when it
does not, the file is built from `yt-dlp`'s metadata instead (KTA-102).

### Usage

```bash
youtube-md [URL]
```

If `URL` is omitted the script prompts interactively.

### Behavior

1. Validates that `yt-dlp` and `python3` are on `$PATH`; exits 1 if either is
   missing. `defuddle` is optional: without it the yt-dlp path is used.
2. Trims whitespace from the URL and rejects anything that is not an
   `http(s)` URL on `youtube.com`, `youtu.be` (or the `www.`, `m.`, `music.`
   subdomains) with `error: not a YouTube URL: '<input>'`, exit 1, before
   `yt-dlp` runs (KTA-98).
3. Fetches the video's metadata once with
   `yt-dlp --dump-single-json --skip-download`. Exits 1 with
   `error: could not fetch video title from <URL>`, followed by yt-dlp's own
   stderr, if no title comes back (private or removed video, network failure).
4. Slugifies the title using the same rules as `fix-file-name.sh`: runs of
   non-alphanumeric characters (except dots) collapse to a single hyphen; a
   hyphen immediately before a dot is dropped; leading/trailing hyphens are
   stripped; the result is lowercased. Creates `~/tmp` if needed.
5. Runs `defuddle parse --md "$URL"`. Its output is used only if defuddle exits
   0 **and** the output holds something other than blank lines and bare image
   embeds. defuddle's stderr is always discarded: on YouTube, defuddle 0.18.x
   prints `Failed to parse URL: TypeError: Invalid URL ... input: 'undefined'`
   stack traces that are harmless (fixed upstream in 0.19).
6. Otherwise prints
   `defuddle extracted no content; building Markdown from yt-dlp metadata` to
   stderr, makes a second `yt-dlp` call for English subtitles
   (`--write-subs --write-auto-subs --sub-langs en,en-US,en-GB,en-orig`), and
   writes:

   ```markdown
   # <title>

   - **Channel:** [<channel>](<channel URL>)
   - **Published:** YYYY-MM-DD
   - **Duration:** H:MM:SS
   - **Source:** <URL>

   ## Description

   <description>

   ## Transcript

   <caption text, one paragraph>
   ```

   Lines with no value are omitted. The transcript prefers a manual caption
   track over the auto-generated one, strips VTT timing and inline tags, and
   drops the repeated lines auto-captions produce as each cue rolls in.
7. If neither path produced content, prints
   `error: no content could be extracted from <URL>; nothing saved` and exits 1
   without touching `~/tmp`.
8. Otherwise moves the result to `~/tmp/<slug>.md` (warning on stderr if it
   already exists; it is overwritten) and prints `Saved: <full path>`.

### Why the fallback exists

On 2026-11-29 YouTube began serving the FLDW a "Sign in to confirm you're not
a bot" page (`playabilityStatus: LOGIN_REQUIRED`) for anonymous requests. That
page has no title, description or captions, so defuddle returned only
`![](<URL>)` and the old script saved it and reported success. yt-dlp still gets
the title, channel, date and description through its other player clients, but
**not captions** while the wall is up: the transcript section appears only when
YouTube lets yt-dlp fetch subtitles. Getting past the wall for transcripts would
need browser cookies (`yt-dlp --cookies-from-browser`), which this script
deliberately does not use.

### Examples

```bash
youtube-md https://www.youtube.com/watch?v=dQw4w9WgXcQ
# → Saved: /home/<user>/tmp/rick-astley-never-gonna-give-you-up-official-video-4k-remaster.md

youtube-md   # prompts for URL
```

### Tests

```bash
bash tests/youtube-md.test.sh                     # stubbed yt-dlp/defuddle, no network
YOUTUBE_MD_LIVE=1 bash tests/youtube-md.test.sh   # plus one run against real YouTube
```

The harness stubs `yt-dlp` and `defuddle` on `PATH` and uses a throwaway
`HOME`. It covers: defuddle content used and its traces suppressed; the
bot-wall fallback and every metadata line; the transcript; defuddle failing or
absent; no title (exit 1, nothing written); KTA-98 rejection before `yt-dlp`
runs; and overwrite. It exits non-zero on any failure and copies the failing
cases' output to `~/evidence/youtube-md-test/<UTC timestamp>/`. Whether the
Markdown for a real video reads usefully stays a human judgment.

### Dependencies

`yt-dlp`, `python3` (stdlib only), `bash`, `grep`, `mkdir`, `mktemp`, `mv`,
`sed`, `tr`; optionally `defuddle`

---

## `clip-md`

Save whatever Markdown is on the clipboard to `~/tmp/<slug>.md`, whatever
directory the command is run from (KTA-104). Built for Obsidian Web Clipper in
LibreWolf, whose *Save file…* menu offers only *Add to Obsidian* and *Copy to
clipboard*: clip with *Copy to clipboard*, then run `clip-md`. Web Clipper runs
in the signed-in browser, so it gets YouTube transcripts that `youtube-md`
cannot while YouTube's bot wall is up (KTA-102).

### Usage

```bash
clip-md [-n NAME] [-f] [-h]
```

| Flag | Meaning |
| --- | --- |
| `-n`, `--name NAME` | Name the file from `NAME` instead of the clip |
| `-f`, `--force` | Replace an existing file instead of saving as `<slug>-2.md` |
| `-h`, `--help` | Show usage and exit 0 |

An unknown argument, or `--name` with no value, exits 1 with usage on stderr.

### Behavior

1. Reads the clipboard into a temporary file without altering it, using the
   first tool that applies: `wl-paste --no-newline` when `$WAYLAND_DISPLAY` is
   set (the FLDW's KDE Plasma); `xclip -o -selection clipboard`, then
   `xsel -ob`, when `$DISPLAY` is set; `pbpaste` (macOS). With none available:
   `error: no clipboard tool found (need wl-paste, xclip, xsel or pbpaste)`,
   exit 1.
2. An empty or whitespace-only clipboard (including `wl-paste` reporting
   "Nothing is copied") prints `error: clipboard is empty; nothing saved` and
   exits 1. Nothing is written.
3. Chooses the name from, in order: `--name`; the `title:` field of YAML
   frontmatter at the top of the clip (surrounding single or double quotes
   removed; Web Clipper's default template writes one); the first `# ` heading
   outside the frontmatter; otherwise `clip-YYYYMMDD-HHMMSS`.
4. Slugifies it with the `youtube-md` / `fix-file-name.sh` rules: runs of
   characters other than letters, digits and dots become one hyphen; a hyphen
   before a dot is dropped; leading and trailing hyphens are stripped;
   lowercased. A name that slugifies to nothing falls back to the timestamp.
5. Creates `~/tmp` if needed. If `~/tmp/<slug>.md` exists, it is kept and the
   clip is saved as the first free `<slug>-2.md`, `<slug>-3.md`, … with a
   warning on stderr; with `--force` the existing file is replaced, also with a
   warning.
6. Copies the clip to the file byte for byte and prints `Saved: <full path>`.

### Examples

```bash
clip-md
# → Saved: /home/<user>/tmp/pragmatism-vs.-prudence-in-the-church-a-study-story-with-taylor-diroberto.md

clip-md --name "church study notes"   # → ~/tmp/church-study-notes.md
clip-md --force                       # replace a clip saved earlier under the same name
```

### Tests

```bash
bash tests/clip-md.test.sh
```

A stub `wl-paste` (or `pbpaste`) on `PATH` serves fixture clips, and `HOME` is
a throwaway directory, so neither the real clipboard nor `~/tmp` is touched. It
covers: frontmatter titles (quoted and unquoted), heading, timestamp fallback,
`--name`, empty and whitespace-only clipboards, collision to `-2` and `-3`,
`--force`, the macOS path, no clipboard tool, bad arguments and `--help`, and
compares every saved file with the clip byte for byte. It exits non-zero on
any failure and copies the failing cases to
`~/evidence/clip-md-test/<UTC timestamp>/`. The real browser-to-file run is a
manual check: clip in LibreWolf, run `clip-md`, read the file.

### Dependencies

`bash`, `awk`, `sed`, `tr`, `grep`, `head`, `cp`, `mkdir`, `mktemp`, `date`;
one of `wl-paste` (`wl-clipboard`), `xclip`, `xsel` or `pbpaste`

---

## `fix-file-name.sh`

Rename a file so its name contains only lowercase alphanumeric characters, dots,
and hyphens. Consecutive runs of anything else (spaces, underscores, brackets,
punctuation) collapse to a single hyphen; a hyphen immediately before a dot is
dropped; leading and trailing hyphens are stripped.

### Usage

```bash
fix-file-name.sh <file>
```

One positional argument: the path to the file (relative or absolute). The file
must already exist.

### Behavior

- Processes the basename only; the directory component is preserved unchanged.
- Each contiguous run of characters that are not `[a-zA-Z0-9.]` is replaced with
  a single `-`.
- A hyphen immediately before a dot (`-.`) is removed, so trailing punctuation
  before an extension does not produce names like `report-.pdf`.
- Leading and trailing hyphens produced by the above are stripped.
- The entire name (after the substitutions above) is lowercased via `tr`.
- If the computed new name equals the original, prints `No change needed:` and
  exits 0 — no `mv` is run.
- If the destination already exists, exits 1 with an error message.

### Examples

```text
"Hello World (2024)!.txt"  →  "hello-world-2024.txt"
"  leading spaces.pdf"     →  "leading-spaces.pdf"
"Report_Q1.XLSX"           →  "report-q1.xlsx"
```

### Dependencies

`bash`, `sed`, `tr`

---

## `wd`

Print the current working directory. If the cwd is anywhere inside `$HOME`,
the `$HOME` prefix is replaced with `~` so the output is relative to home.

### Usage

```bash
wd
```

No arguments.

### Output examples

| cwd | output |
| ----- | -------- |
| `/home/kinscoe/ai` | `~/ai` |
| `/home/kinscoe` | `~` |
| `/tmp/work` | `/tmp/work` |

### Dependencies

`bash`

---

## `radar.sh`

Full-screen terminal weather radar viewer. Downloads animated GIF radar
loops from `radar.weather.gov`, plays them looped via `mpv`, and
auto-refreshes every 2 minutes in the background. Originally adapted from a
[public gist](https://gist.github.com/craigderington/c30f7237be9499b6af60f855435e5d0b)
with macOS-specific fixes.

### Usage

```bash
./radar.sh
```

No arguments — it's fully interactive. On start it downloads the default
station (Morristown TN / KMRX) and begins playback.

### Controls

| Key | Action |
| ----- | -------- |
| `c` `n` `s` `w` `p` | Regional views: CONUS, Northeast, Southeast, Great Lakes, Pacific NW |
| `1`–`9`, `0` | City stations: Melbourne, Miami, Jacksonville, Atlanta, NYC, Chicago, Dallas, Denver, Seattle, Los Angeles |
| `m` | Morristown TN (KMRX) — default station, includes the "you are here" marker |
| `r` | Force an immediate refresh of the current station |
| `h` / `?` | Show the controls panel |
| `q` | Quit and clean up |

### Behavior

- Detects the terminal's graphics renderer (`kitty` protocol under Kitty or
  Ghostty, `tct` otherwise) and passes it to `mpv --vo`. Inside `tmux` the
  kitty graphics protocol isn't forwarded, so it falls back to mpv's default
  GUI window instead of `--vo`.
- Radar loop GIFs download to `/tmp/radar.gif` via `wget`; a background loop
  refreshes that file every 120 seconds and swaps it in place (`mv`) so
  playback isn't interrupted mid-download.
- If `mpv` fails to launch, falls back to opening the GIF in the macOS
  default viewer (`open -g`) — that fallback does not carry the "you are
  here" marker overlay described below.
- All temp files (`/tmp/radar.gif`, `/tmp/radar_weather.json`,
  `/tmp/radar_status.txt`) and the `mpv` background process are cleaned up
  on exit via a `trap` on `EXIT INT TERM`.

### "You are here" marker

The station lookup table (`get_radar_entry`) carries an optional 4th field —
a `PIXEL_X,PIXEL_Y` position on that station's 600×550 standard-loop image.
Only the `m` (KMRX / Morristown TN) entry has one set, calibrated to 10
miles west of Greeneville, TN (`343,275`). When a station has a calibrated
position, `start_mpv` adds an `mpv --vf=lavfi=[drawbox=...,drawbox=...]`
filter chain that draws a filled marker directly into the video frames: a
black outer square (`MARK_SIZE + 2×MARK_BORDER` px) for contrast, with a red
inner square (`MARK_SIZE` px, default 16px, 4px border) on top. The border
is necessary because a plain red fill can blend into the radar colormap's
own red/orange storm-intensity pixels.

To calibrate a marker for a different station or location: play that
station, take an mpv screenshot (`s`), overlay a pixel grid on it, and
locate the target pixel using nearby cities with known lat/long as
reference points (simple linear interpolation is accurate enough at this
map scale — no need to account for the projection's curvature). Add the
`PIXEL_X,PIXEL_Y` as a 4th `|`-delimited field to that station's
`get_radar_entry` case.

### Dependencies

`bash`, `mpv`, `wget`. `tput` is used for cursor hiding/terminal cleanup but
degrades gracefully (`|| true`) if unavailable.

---

## `find-obsidian-vaults`

List the live Obsidian vaults under a root, one path per line. A **locator, not
an auditor** — read "Relationship to `discover-vaults.py`" below before reaching
for it.

### Usage

```bash
find-obsidian-vaults              # every live vault under $HOME
find-obsidian-vaults -r ~/web     # scan a subtree instead
find-obsidian-vaults -0           # NUL-separated, for `xargs -0`
find-obsidian-vaults -a           # also list vaults inside linked git worktrees
find-obsidian-vaults -h
```

### Behavior

Finds every `.obsidian` directory under the root and prints its parent — the
vault directory. `.obsidian` itself is pruned, so the plugin tree beneath it is
never walked.

**Linked git worktrees are excluded by default.** The non-work project workflow
creates one worktree per YouTrack issue, and a worktree of a vault repository
carries its own `.obsidian`. Without this filter every open project branch
invents a phantom vault — on 2026-08-20 that was 13 of 37 reported paths. The
test is structural rather than path-based:

```bash
git -C <vault> rev-parse --path-format=absolute --git-dir --git-common-dir
```

A linked worktree's `--git-dir` is `<repo>/.git/worktrees/<name>` while its
`--git-common-dir` is still `<repo>/.git`. In a primary checkout the two are
equal, and in a submodule they are also equal, so this distinguishes a worktree
from both. Path matching cannot do the job: worktrees usually live at
`<repo>/ai-wt/<ISSUE-ID>/`, but a repository whose root *is* the vault cannot
host one inside itself, so those are created at
`~/sandbox/obsidian/<repo>-<ISSUE-ID>/`, outside the repository entirely.

`--path-format=absolute` is not optional. Without it `--git-common-dir` can
answer with a bare `.git`, which compares unequal to an absolute `--git-dir` and
reports every repository as a worktree.

**Pruned rather than descended:** `$HOME/.local/share/containers`,
`$HOME/.local/share/Trash`, `$HOME/.cache`, `$HOME/.Trash`,
`$HOME/Library/Caches`, and any `node_modules`, `.venv`, or `.git` directory.
These hold no vaults, account for most of the run time, and on Fedora produce
dozens of `Permission denied` lines from the podman overlay store that bury the
answer. Whatever still reaches stderr is therefore worth reading.

**Use `-0` from scripts.** Two vault names contain a space or an apostrophe
(`Obsidian Hacks`, `Kevin's Bible Study`), so newline-separated output is unsafe
in a `for` loop or an unquoted expansion.

### Relationship to `discover-vaults.py`

`~/Projects/private/obsidian-hacks/scripts/discover-vaults.py` is the
**authoritative** vault tool. It does everything this script does, then
reconciles the result against `~/.config/obsidian/obsidian.json`, audits each
vault's layout against rule 1 of `~/ai/directives/obsidian-best-practices.md`,
and grades `obsidian-paste-image-rename` conformance — in text, Markdown or
JSON. Anything feeding the vault catalogue uses that script.

Prefer it wherever it is checked out. This script exists for the cases it cannot
cover: a host without that repository — the Mac work environment, a fresh
machine — or a one-off where a plain list of paths is all that is wanted. Both
agreed exactly on the 24 live vaults when this was written, 2026-08-20.

### Dependencies

`find` and `git`. Without `git` the worktree filter cannot run: the script warns
on stderr and lists worktree copies rather than failing.

Portable to macOS — no GNU-only `find` predicates. In particular not `-printf`,
which the previous version relied on and which BSD `find` does not have.

---

## `set-ghostty-tab-name`

Name the terminal tab the calling process is running in, so a ticket being worked
is visible at a glance on the status bar.

### Terminology — "tab"

Throughout this entry, **tab** means one labelled entry on the tmux status bar:

```text
main   0:FLDW-19   1:FC-1   2:zsh   7:KTA-1   10:travel
       └─ tab 0 ─┘ └tab 1─┘
```

tmux calls these *windows*; Ghostty calls its own things *tabs* and they are not
the same object. Because Ghostty is configured with
`command = /usr/bin/tmux new-session -A -s main`, there is exactly **one** Ghostty
tab, and everything visible on that bar is tmux's. This entry uses "tab" for what
is on the bar, because that is what is actually being looked at.

Ghostty's own titlebar is **not** involved. `set-titles` is `off`, so tmux never
sends it a title. Turning that on (`set-titles on`, `set-titles-string "#W"` in
`~/.dotfiles/tmux/.tmux.conf`) would make the titlebar follow the active tab's
name — but that is a separate label and this script does not touch it.

### Usage

```bash
set-ghostty-tab-name FLDW-12          # name this tab (work Jira ticket)
set-ghostty-tab-name KTA-1            # name this tab (personal YouTrack issue)
set-ghostty-tab-name KTA-1c           # that issue, now closed ("c" = closed)
set-ghostty-tab-name --reset          # release it (see below — not literally "zsh")
set-ghostty-tab-name --show           # print this tab's name
set-ghostty-tab-name -t 8 FLDW-12     # name tab 8 instead
```

A closed ticket is marked by re-naming the tab, not by releasing it: append a
lowercase `c` to the same key. A tab still reading `KTA-1` claims work in flight,
while a released tab loses which ticket the session was on; `KTA-1c` says both.
The suffix is a tab-label convention only — the key in YouTrack or Jira is
unchanged, and so is the `Ghostty tab name` field on the issue.

| Option | Effect |
| --- | --- |
| `-t TARGET` | Act on another tab. Normally the number on the bar (`8`). Any tmux target also works: `%8` (pane id), `main:7`, or a tab's name. |
| `-r`, `--reset` | Release the tab back to naming itself. Not the ticket-close move — that is the `c` suffix above. |
| `-s`, `--show` | Print the tab's name and exit. |
| `-h`, `--help` | Usage. |

Tab numbers have **gaps** — deleting a tab does not renumber the rest, so a bar
reading `… 5:KOA-17  7:claude …` has no tab 6. `-t 6` errors rather than picking
a neighbour.

Silent on success. Nothing is printed unless something went wrong.

### The human equivalent

Right-click a tab on the status bar → **`Rename`** → type the name. That menu is
tmux's (`MouseDown3Status`), drawn inside the Ghostty window, which is why it
looks like Ghostty's own. It runs `rename-window`, exactly as this script does,
and has exactly the same side effect described under *Naming a tab opts it out*
below.

### Required by directive

Naming the tab is **not optional** when working a ticket:

| Directive | Requires |
| --- | --- |
| `when-creating-a-youtrack-ticket.md` §7 | Name the tab the issue key when `Status` moves to `In Progress` |
| `when-creating-a-youtrack-ticket.md` §9 | Rename the tab to that key plus a lowercase `c` — `KTA-1c` — when the issue reaches `Done` or `Wont do` |
| `when-in-work-context.md` instruction 8 | The same for a Jira ticket, on a Work host |

Both directives require the rule to be **skipped silently** where it cannot
apply — a host whose `~/tools` has not been synced has no such command on `PATH`,
and outside tmux there is no bar to label. Neither may block a status change. A
tab the human has renamed is left alone.

The tab's name is also recorded on the YouTrack issue in `Ghostty tab name`
(prototype `157-25`, 128 chars), so the mapping can be read from either end. That
field's width is where this script's own 128-character limit comes from.

### Behavior

**It always targets the caller's own tab.** This is the reason the script exists
rather than agents calling `tmux rename-window` directly. A bare
`tmux rename-window NAME` renames whichever tab the *client is currently
viewing* — wherever the human happens to be looking — **not** the tab the calling
process is in. Observed directly: two identical `tmux display-message` calls
minutes apart reported different tabs, because the human had switched tabs in
between. With several agents running in several tabs, a naive rename silently
relabels somebody else's work.

The tab is resolved from `$TMUX_PANE`, falling back to walking the caller's
process ancestry against `tmux list-panes -a -F '#{pane_pid} #{pane_id}'` if that
variable has been scrubbed. If neither resolves the script fails and asks for
`-t`; it never degrades to an untargeted tmux call.

**Naming a tab opts it out of automatic naming — permanently.** tmux normally
names a tab after whatever is running in it (`automatic-rename on`, format
`#{pane_current_command}`), which is why an untouched tab reads `zsh` when idle
and `vim` while vim runs. `rename-window` sets `automatic-rename off` on that tab,
so a tab that has ever been named — by this script, or by the right-click
`Rename` — stops following the program until it is reset.

This is the usual cause of "the tab name does nothing": the tab was renamed at
some point in the past and is doing exactly what it was told. `--show` will not
reveal it; check `tmux display-message -p -t <tab> '#{automatic-rename}'`, where
`0` means opted out.

**`--reset` does not write a fixed name — and does not necessarily produce
`"zsh"`.** It unsets that window-level `automatic-rename`, handing naming back to
tmux, which then names the tab after whatever is running in it:

| What is running in the tab | Name after `--reset` |
| --- | --- |
| an idle shell | `zsh` |
| a Claude Code session | `claude` |
| vim | `vim` |

`zsh` is the idle case, not the reset case. A `--reset` that yields `claude` while
Claude is running is correct behaviour, not a defect.

If `automatic-rename` is off *globally* — where unsetting the per-tab option would
change nothing and leave a stale label — the script names the tab after `$SHELL`'s
basename instead, so `--reset` always does something.

Note that `--reset` is **not** what closes out a ticket, and has not been since
2026-08-23: the directives call for the `c` suffix instead, precisely because a
reset tab forgets the ticket. `--reset` is for a tab with no finished ticket to
remember.

**In a split tab, the name follows the active pane.** A tab holds one or more
panes; only tabs have names. With automatic naming on, the name tracks whichever
pane is focused and re-evaluates the moment focus moves — so a long build in an
unfocused pane will not show.

**Name validation.** Rejects an empty name, any name containing control
characters (which would corrupt the status bar, or outside tmux allow further
escape sequences to be injected), and names longer than 128 characters.

**Target validation uses `list-panes`, not `display-message`.** A bad target does
not make `display-message` fail: `tmux display-message -p -t main:999
'#{window_index}'` exits `0` and answers about the *current* tab, so a typo in
`-t` would read or rename the wrong tab silently. `tmux list-panes -t` exits `1`
on a bad target, so that is what the guard uses.

### Outside tmux

A bare Ghostty tab, or macOS without tmux: the script emits a BEL-terminated
`OSC 2` title escape instead, which is how a terminal tab is titled directly.
`--show` cannot work there — a terminal does not report its own title — and says
so rather than guessing.

The write target is probed with a real `open()` rather than `[[ -w /dev/tty ]]`:
that test reports writable even when the process has no controlling terminal, and
the open then fails with `ENXIO`. Falls back to stderr, which is still the
terminal in the common case of stdout having been redirected.

### Dependencies

`tmux` when inside tmux; `ps` for the ancestry fallback. Nothing beyond a POSIX
shell outside tmux.

---

## `human-only-search-guard` (`rg` / `ugrep`)

Requires an interactive human to confirm before `rg` (ripgrep) or `ugrep` runs at all.
`rg` and `ugrep` in this repo are symlinks to `human-only-search-guard`; the script reads
`$0`'s basename to know which real binary it stands in for.

**Why it exists:** on 2026-09-03 (FLDW-50), two separate AI sessions each ran an unscoped
recursive search (`ugrep -r ~/.config`, `rg ... /home/kinscoe`) that hammered the FLDW's
spinning `/home` disk (`sda`) for tens of megabytes a second — the exact failure mode
`~/ai/directives/unscoped-recursive-searches.md` exists to prevent. Directive discipline
alone hadn't stopped it, so this closes the gap mechanically: an AI agent's Bash tool call,
a sandboxed `exec` (e.g. Codex's `codex-linux-sandbox`), or any other non-interactive caller
has no TTY to answer the confirmation prompt with, and is denied outright rather than left
hanging or allowed through.

### Usage

Nothing to invoke directly — once this repo is ahead of the real binaries on `$PATH` (it is,
by default: `~/tools` precedes `/usr/bin` in the standard FLDW `$PATH`), plain `rg` or
`ugrep` commands hit the guard transparently:

```text
$ rg -n foo .
Are you human? Only a human is authorized to run this command. [y/N] y
<normal rg output>
```

Answering anything other than `y`/`yes` (case-insensitive), letting the 15-second prompt
time out, or having no TTY on stdin at all (`rg foo . < /dev/null`, or any non-interactive
caller) denies the call — the real binary is never exec'd.

### How it works

1. Resolves `$0`'s basename (`rg` or `ugrep`) to know which real command to stand in for.
2. Walks `$PATH`, skipping its own directory, for an executable of that same name — this is
   how it finds the real binary without hardcoding a path, and why it works regardless of
   where `rg`/`ugrep` are actually installed.
3. If stdin is not a TTY (`[ ! -t 0 ]`), denies immediately with no prompt — this is what
   makes it fail closed against non-interactive callers rather than hanging on a `read`
   nothing will ever answer.
4. Otherwise prompts `Are you human? Only a human is authorized to run this command.` with a
   15-second read timeout. `y`/`yes` (any case) `exec`s the real binary with the original
   arguments; anything else denies.

### Scope

Deliberately a `$PATH` shim only — it does not touch `/usr/bin/rg` or a `ugrep` binary at
its real install path. Both incidents that motivated this used bare command names
(`rg ...`, `ugrep ...`), which is what a `$PATH` shim catches. A caller that invokes
`/usr/bin/rg` by absolute path bypasses this entirely; closing that would mean replacing an
RPM-owned file, which `dnf update` would silently revert — see the scope-decision comment on
FLDW-50 for why that was deferred rather than taken on here.

### Dependencies

`bash`. No real `ugrep` binary was found installed anywhere on `$PATH` on the FLDW as of
2026-09-03 — the guard still installs correctly under that name and will report
`no real 'ugrep' binary found on $PATH outside <dir>` (exit 127) until one exists somewhere
else on `$PATH`; the `rg` side is unaffected and was verified end-to-end against the real
`/usr/bin/rg`.

---

## `reset` — retired (KTA-51)

`~/tools/reset` was a `$PATH` shim over the `reset` terminal command, added under KHC-46: it ran
`set-ghostty-tab-name --reset` to put an idle tab's label back to `zsh`, then `exec`ed the real
`reset`. It was removed under KTA-51.

- **`reset` is the system terminal-repair command again** — `/usr/bin/reset` (a link to `tset`).
  Use it when a terminal has stopped behaving; it no longer touches the tab label.
- **To return a tab to idle after an AI session, run `zero`** — a zsh function in
  `~/.dotfiles/bash/.bash.d/12_zsh_zero` that `cd`s to `$HOME`, runs
  `set-ghostty-tab-name --reset`, clears the screen, and clears the current tmux pane's
  scrollback. It is a function, not a script here, because only the shell itself can change
  its own working directory. Documented in `~/.dotfiles/bash/.bash.d/RUNBOOK.md`.

If `whence -va reset` still lists `~/tools/reset` first, this repo has not been pulled since
KTA-51.

---

## Release signing (compiled binaries)

The compiled Go tools (`check-git-repos`, `check-git-branch`, `pause`,
`menu-app`) each have a per-tool release workflow in `.github/workflows/`
triggered by a `<tool>-v*` tag (e.g. `menu-app-v1.0.0`). Each workflow
cross-compiles the binaries, writes a `checksums.txt` (SHA-256), signs it with
[cosign](https://github.com/sigstore/cosign) (keyless / Sigstore OIDC), and
publishes a GitHub release.

### Release notes

Each workflow builds its release body with `.github/release-notes.sh <tool>
<tag>`, which walks the git log between the preceding `<tool>-v*` tag and the
one being released — restricted to that tool's `<tool>-source/` directory — and
groups the commit subjects by conventional-commit type (security fixes first,
then breaking changes, features, bug fixes, other). `docs:`, `test:`, `chore:`,
`ci:`, and merge commits are filtered out.

GitHub's built-in `generate_release_notes` is deliberately not used: it cannot
scope commits to one tool's directory in a monorepo, and it lists only merged
pull requests, so work committed directly to `main` — most of this repo — would
be omitted. Before 2026-07-26 no body was set at all and every release here
published empty; existing releases were backfilled with the same script.

Preview the notes for any tag locally before tagging:

```bash
cd ~/tools
bash .github/release-notes.sh menu-app menu-app-v2.0.0
```

The workflows check out with `fetch-depth: 0` because the script needs full
history and tags.

### Packaging

All four workflows additionally build `.deb` (amd64/arm64) and `.rpm`
(x86_64/aarch64) packages using `nfpm` and upload them alongside the
binaries. After the release is published they dispatch `new-release` events
to `kevinpinscoe/apt` and `kevinpinscoe/rpm`, which automatically ingest the
packages into the GitHub Pages-hosted APT and RPM repositories. (`menu-app`
had this from the start; `check-git-repos`, `check-git-branch`, and `pause`
gained it on 2026-07-11 — before that their apt/rpm packages silently
drifted behind GitHub Releases with every tag that wasn't manually
repackaged.)

Each workflow's binary embeds its version via `-ldflags "-X
main.version=..."` at build time (derived from the release tag) rather than
a hardcoded constant in `main.go` — this was also fixed on 2026-07-11 after
`check-git-repos`'s `--version` output was found to have drifted from its
actual released version.

All four per-tool workflows also update `kevinpinscoe/homebrew-tap`'s
`Casks/<tool>.rb` directly at the end of the job, using `HOMEBREW_TAP_TOKEN`.
The job clones the tap, runs `.github/homebrew-cask.py` (shared by all four
workflows) to write the whole cask from `checksums.txt` and the release tag,
then commits and pushes.

Before the 2026-07-27 cask migration each workflow embedded its own copy of a
formula generator that regex-patched `Formula/<tool>.rb` in place — rewriting
`version`, the per-platform `url`, and `sha256` line by line. Two things were
wrong with that. It failed silently if the formula's layout drifted, shipping a
formula still pointed at the previous release; and `brews:`/formulas are the
deprecated path (GoReleaser deprecated `brews:` in v2.10, removal announced for
v2.16). `homebrew-cask.py` writes the file whole instead, so the output is a
pure function of the checksums and the tag, and it errors out if an expected
binary is missing from `checksums.txt` rather than emitting a partial cask.

The generated cask deliberately matches what GoReleaser's `homebrew_casks:`
emits for the standalone Go repos (`get-wx`, `metar-tool`, `skills-tui`,
`aws-linux-memory-tools`), so every cask in the tap reads the same regardless
of which pipeline produced it. Casks serve Linux as well as macOS —
Homebrew/brew#19121 added Linux binary support — so nothing was lost by moving
off formulas.

Earlier history: the old repo-level `release.yml` (GoReleaser, triggered on an
unprefixed `vX.Y.Z` tag) published three formulas once for `v1.0.0` and nothing
replaced it afterward, so the tap was pinned to v1.0.0 until the per-tool
generators were added on 2026-07-11. `menu-app` had no formula at all until
that same date despite being documented as `brew install`-able.

Each workflow also accepts `workflow_dispatch` with a required `tag` input,
so a past release tag can be re-run (`gh workflow run
<tool>-release.yml --ref main -f tag=<tool>-vX.Y.Z`) to backfill packages
for a version that was tagged before this packaging step existed. The
`tag` input is required because `workflow_dispatch` only honors triggers
present in the workflow file at the ref being dispatched — dispatching
directly against an old tag (which predates the trigger) fails, so dispatch
against `main` and pass the historical tag explicitly instead.

### Signature format — Sigstore bundle

As of June 2026 the workflows sign `checksums.txt` into a single Sigstore
**bundle** file, `checksums.txt.bundle`, using:

```bash
cosign sign-blob --yes --bundle checksums.txt.bundle checksums.txt
```

The bundle contains both the signature and the signing certificate.

> **Why the change:** newer cosign (pulled by `cosign-installer`) defaults to
> the new bundle format and **ignores** the older `--output-signature` /
> `--output-certificate` flags, then fails with `create bundle file: open :
> no such file or directory`. All four release workflows were switched to
> `--bundle` to fix this.

- **Releases tagged from June 2026 onward** attach `checksums.txt` +
  `checksums.txt.bundle`.
- **Older releases** still attach the legacy `checksums.txt.sig` +
  `checksums.txt.pem` pair. Verify whichever assets a given release shipped.

### Verifying a download

```sh
# 1. Confirm the binary matches the published checksum
sha256sum --check checksums.txt        # run from the dir holding the binaries

# 2. Verify the checksum file's Sigstore bundle (new format)
cosign verify-blob \
  --bundle checksums.txt.bundle \
  --certificate-identity-regexp 'https://github.com/kevinpinscoe/tools/.*' \
  --certificate-oidc-issuer 'https://token.actions.githubusercontent.com' \
  checksums.txt
```

For an older release, verify with the legacy flags instead:

```sh
cosign verify-blob \
  --signature checksums.txt.sig \
  --certificate checksums.txt.pem \
  --certificate-identity-regexp 'https://github.com/kevinpinscoe/tools/.*' \
  --certificate-oidc-issuer 'https://token.actions.githubusercontent.com' \
  checksums.txt
```

### Dependencies

`cosign` (for verification), `sha256sum` (coreutils)

---

## Cross-platform sync after a release

The four hosts that share `~/tools` do **not** sync automatically — the repo is
pulled by hand on each one. After pushing a tag and/or releasing any tool here
(a script update counts, not just a compiled binary), append a dated entry to
the `~/todo` file of every host other than the one you are on, so the sync is
not forgotten.

`~/todo` is a separate repo (`todo-os` on Gitea) with one directory per host:

| `~/todo` file | Host | Platform |
| --- | --- | --- |
| `FLDW/TODO.md` | FLDW — Kevin's Fedora desktop, `hostname` = `kevin` | linux/amd64 |
| `mac/TODO.md` | macOS work machine | darwin/arm64 |
| `rpi/TODO.md` | Raspberry Pi 5, aka **rpi5** / **core**, `hostname` = `core` | linux/arm64 |
| `mac-container/TODO.md` | Docker container running Fedora Linux, hosted on the macOS work machine | linux/amd64 |

Releases are normally cut from the FLDW, so the usual case is entries in the
other three. **`mac-container` is the one that gets missed** — it shares the
Mac's hardware but is a distinct host with its own `~/tools` clone and needs its
own `git pull`.

**Minimum entry for every release** — a `git pull` to pick up the latest scripts:

```text
YYYY-MM-DD cd ~/tools && git pull  # <tool-name> vX.Y.Z: <one-line summary of what changed>
```

**Additional entry when a compiled binary was released** — the binary also has
to be downloaded and installed. Add a second entry on each platform the binary
runs on, using the install command from that tool's `README.md`:

```text
YYYY-MM-DD <install command from the tool's README.md>  # install <tool-name> vX.Y.Z binary
```

Mind the architecture column above when writing those: `mac` is darwin/arm64
while `mac-container` is linux/amd64 despite running on the same physical Mac,
so the two need different download URLs. Never copy the `mac` entry verbatim
into `mac-container`.

Use today's date, and commit the `~/todo` changes in the same session as the
release — `todo: remind mac+rpi+mac-container to sync tools after <tool-name>
vX.Y.Z`.

> This section mirrors "Cross-platform sync after any release" in
> `~/tools/CLAUDE.md`. Update both together.
