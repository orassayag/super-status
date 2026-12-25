---
name: status-improve
description: "Triggered by /status-improve. Read-only audit of the super-status repo itself, used here instead of /improve, for bugs, unsafe-input holes, test and CI gaps, validator warnings, lint, install drift, dead code and refactors. Runs the repo's own checks, probes the scripts with hostile input, verifies every finding, always measures the startup context with ways to reduce it, and writes one ranked table (issue, evidence, priority, risk, effort, status) to docs/self-improve/ so later sessions can fix rows one batch at a time. With --model-change, also lists the rules that only made up for an older model. Edits nothing else."
argument-hint: "[path ...] [--model-change]"
disable-model-invocation: true
---

# /status-improve — audit super-status, print one ranked table

```
/status-improve                          # whole repo
/status-improve statusline.sh tests      # only these paths
/status-improve --model-change           # also list rules that only made up for an older model
```

**Read-only except for its report.** The one file it writes is
`docs/self-improve/self-improve-report-<dd-mm-yyyy>.md` (a second run the same day appends
`-2`, `-3`). It never edits anything else and never runs `git add` or `git commit`: a commit here
tags, pushes and publishes a release. The report is gitignored, because this repo is public and
the report holds unfixed security findings and the developer's own Claude Code setup. It exists so
fixes can be spread over many sessions: each later session reads it cold, does a few rows, and
marks them — see "Fixing rows in a later session".

This is the super-status counterpart of `/self-improve`, which audits only the
`agentic-sdlc-factory` repo. The steps, ranking and report shape are the same; the checks and
probes are this repo's. Its name differs because a personal skill wins over a project skill of the
same name.

## Step 0 — Guard and scope

- Set `REPO="$(git rev-parse --show-toplevel)"`. Stop unless `$REPO/.claude-plugin/plugin.json`
  has `"name": "super-status"`.
- Stop if `git -C "$REPO" check-ignore -q docs/self-improve/x.md` fails: the report would be
  publishable. Say that the `docs/self-improve` line is missing from `.gitignore`.
- Scope = the paths given as arguments, else the whole repo. Skip `backup/`, `drafts/` and
  `flows/cache/` (gitignored; the last is third-party).
- Read the newest `docs/self-improve/self-improve-report-*.md`, if any. Its `✅ Done` and
  `⏭️ Won't fix` rows are not re-reported; its `⬜ Open` rows are re-verified in Step 5 and
  carried into the new report with a `(was R<n> in <old-report>)` note, or dropped if the code no
  longer shows them.
- Read `docs/rejected/`, `DECISIONS.md` and `docs/plans/` too. A finding that one of those already
  weighed and declined is not reported — unless the record's "what would change the answer"
  condition now holds, in which case report it and cite the record. A finding a plan already covers
  cites the plan.

## Step 1 — Mechanical baseline (run, don't reason)

Run each from `$REPO` and keep the raw output as evidence. A missing tool is a skipped check, said
so in the footer — never a stop. Independent checks run at the same time.

| Check | Command |
|---|---|
| Tests | the sharded run below |
| Shell lint | `git ls-files '*.sh' \| xargs shellcheck -S warning -f gcc` |
| Lint as CI runs it | `shellcheck statusline.sh doctor.sh install.sh` |
| Bash 3.2 syntax (macOS) | `git ls-files '*.sh' \| while read -r f; do /bin/bash -n "$f"; done` |
| README currency | `bats tests/readme-options.bats` (part of the sharded run) |
| Plugin manifest | `claude plugin validate . --strict` |
| Version | `plugin.json` version, newest tag and newest `versions/<year>.md` row all agree |
| Links | every relative link in `git ls-files '*.md'` resolves to an existing file |
| GitHub About | `gh repo view --json description,homepageUrl,repositoryTopics` against `README.md` and `plugin.json` |
| Live install drift | `cmp` of `statusline.sh`, `doctor.sh` and `usage-feeder.sh` with `~/.claude/super-status/` (or `$CLAUDE_CONFIG_DIR/super-status/`), and `diff -r commands ~/.claude/commands/super-status` |
| Git hooks | `.git/hooks/post-commit`, `post-merge` and `post-rewrite` exist, are executable, and call `scripts/sync-local.sh` |

The whole suite takes over two minutes in one process. The three name filters below split it
without overlap or gaps:

```sh
out="$(mktemp -d)"
for f in tests/*.bats; do
  for part in '^[a-gA-G]' '^[h-rH-R]' '^[^a-rA-R]'; do
    n=$((${n:-0} + 1)); bats -f "$part" "$f" > "$out/$n.log" 2>&1 &
  done
done; wait
grep -h '^not ok' "$out"/*.log; grep -hc '^ok' "$out"/*.log | paste -sd+ - | bc
grep -hc '^@test' tests/*.bats | paste -sd+ - | bc
```

The two totals must match. Re-run a failing test alone before reporting it: a timing test can fail
only because the machine was busy.

**Never run these during an audit:** `./doctor.sh` or `./install.sh` against the real config (both
rewrite `settings.json`), `usage-feeder.sh run|once|stop`, `scripts/*.sh`, or
`prek run` (its fixers edit files). To exercise the first two, use the isolated environment
from Step 2.

**Plugin validator triage:** it reads the folder on disk. Check a file it names with
`git ls-files <file>`; an untracked one is not shipped and is not a finding.

## Step 1b — Startup context (every run, never skipped)

Measure what a session holds before the developer types anything, and suggest how to shrink it.
This runs whatever paths were given as scope, and its section is always in the report.

```sh
claude -p "/context" --chrome < /dev/null
```

Run it from `$REPO`. It prints Claude Code's own breakdown without a model turn: total, each
category, and every memory file, skill and MCP tool with its tokens. **Deferred** rows are not
in the total, so never count them as savings. Headless mode can miss servers that only an
interactive session loads; say so, and ask the developer to run `/context` if they want that
number. If the command fails, the section says so with the error and falls back to `wc -c` of
`~/.claude/CLAUDE.md`, the rules without `paths:`, this repo's `CLAUDE.md` and the memory index, at
4 characters per token, labelled an estimate.

Then look for cuts, largest first, and compare with the previous report's numbers:

- **Plugins, connectors, synced and bundled skills** nobody uses. Count real use in
  `~/.claude/projects/*/*.jsonl` (`"skill":"<name>"`, `<command-name>/<name>`, tool names) before
  suggesting one. Switches, all in `~/.claude/settings.json`: `enabledPlugins`,
  `disableClaudeAiConnectors`, `enableArtifact`, and `skillOverrides` (`name-only` keeps it
  callable, `user-invocable-only` keeps only the slash command, `off` removes it; plugin skills
  ignore it).
- **`CLAUDE.md` and rules without `paths:`** — text repeated in two files, reasoning a hook
  already enforces, or a section that matters only for some files and can move to a path-scoped
  rule. Separate this repo's `CLAUDE.md` from the global files.
- **Own skills and `commands/*.md`** listed for the model that only the developer ever starts
  (`disable-model-invocation: true`), or with a long description. The commands ship to every user
  of the plugin, so a saving there is a saving for them too.

Each suggestion states the tokens saved (from the measurement), what is lost, and the exact
change. This skill applies none of them. No worthwhile cut left is a valid result: say so.

## Step 2 — Probe the scripts with hostile input

The tests in Step 1 cover known cases; this looks for new holes. The gates here are the places
where text the developer did not write reaches the terminal, a command, a file or the network. For
each one, write 5–15 adversarial inputs plus a few ordinary ones that must still render:

| Gate | What to try | Must hold |
|---|---|---|
| Statusline JSON on stdin | escape codes in every text field, wrong types, huge or negative numbers, missing keys, truncated JSON, empty input | exit 0, clean text, no invented numbers |
| Session log (`transcript_path`) | escape and bidi characters in file, agent, todo and tool names; half-written last line; missing or unreadable file | nothing from the log reaches the terminal as a control code |
| `config.json` | wrong types, unknown values, oversized file, symlink, odd paths in `external_usage_path` / `external_usage_write_path` | defaults plus one warning line; no write outside the named file |
| The repository being shown | hostile branch, folder, filter, fsmonitor and hook names in its local git config | none of its commands run |
| Caches and usage snapshot | corrupt, stale, symlinked or world-readable files; two renders at once | the bad file is ignored; no secret is stored readable by others |
| API keys | grep the caches, `last-payload.json`, debug output and `doctor.sh --report` for a fake key | the key appears nowhere |
| `doctor.sh` / `install.sh` | broken or missing `settings.json`, spaces in the config path, a second run | other settings survive; nothing is half-written |

**Isolate every probe**, as `tests/hardening.bats` does: a scratch `HOME`, `XDG_CACHE_HOME` and
`CLAUDE_CONFIG_DIR`, with `SUPER_STATUS_CONFIG`, `SUPER_STATUS_DISABLE`, `ANTHROPIC_BASE_URL`,
`OPENROUTER_API_KEY` and `ANTHROPIC_ADMIN_KEY` unset. A probe that needs a key uses a fake one and a
stub `curl` first on `PATH`, so nothing reaches the network.

**Put probe inputs in scratchpad files, never inline in a Bash call.** The developer's live hooks
scan the Bash command text and can block a probe before it runs. Write one input per file with the
Write tool and loop over them with a small script. Compare the raw bytes of the output, not the
ANSI-stripped text.

Also check each script fails **safely** when a tool it needs is missing (`jq`, `python3`, `git`,
`curl`) — hide it with a symlink farm of `PATH` minus that binary, since macOS ships
`/usr/bin/jq`. Safe means a clear message or an absent segment, never wrong numbers.

## Step 3 — Inventory and structure

- Every function in `statusline.sh`, and every script, exercised by some `tests/*.bats`; an
  untested one that handles outside input, keys or file writes ranks above an untested display one.
- Functions and config keys nothing uses. `git grep` the name, including the dynamic uses (layout
  segment names, `case` dispatch), before calling one dead.
- Scripts without `set -u` / `pipefail`; functions far past their peers in size (refactor
  candidates — rank by risk, since `statusline.sh` runs on every refresh).
- `.github/workflows/` and `.pre-commit-config.yaml` vs. what Step 1 runs: a check that runs
  locally but not in CI, or a script that CI does not lint.
- Repo hygiene: tracked junk (`.DS_Store`, `*.bak`), secrets patterns, `.gitignore` gaps.

## Step 3b — Model-habit rules (`--model-change` only)

Run after the developer moves to a new Claude model. Read this repo's `CLAUDE.md`, `AGENTS.md`,
`commands/*.md` and `.claude/skills/*/SKILL.md`. List each rule whose own stated reason is a habit
of the model — a nudge away from a tool it overused, a reminder it kept needing, a wording it got
wrong — and not a harm it prevents. Never list a rule about secrets, destructive commands,
force-push, staging or shared writes. The global rules and hooks under `~/.claude` belong to
`/self-improve --model-change`; leave them out.

Each entry gets: the file and line, the stated reason quoted, and the evidence the habit is
still current — a `~/.claude/bank/lessons/` entry, a `/note`, or a session from the last month that
shows it (grep `~/.claude/projects/*/*.jsonl`). No evidence found is said plainly; it is
the reason to consider retiring, never proof. These entries go in the report's
`## Model-habit rules` section, not the ranked table: they are keep-or-retire questions for
the developer, not defects, and this skill retires nothing.

## Step 4 — Judgment pass

Read the highest-leverage code in scope — `statusline.sh`, `usage-feeder.sh`, `doctor.sh`,
`install.sh`, `scripts/*.sh`, then the largest `commands/*.md` files — for real bugs: fail-open
paths, unquoted expansions, bash-3.2 incompatibilities (macOS `/bin/bash` is 3.2: no `mapfile`, no
`${x,,}`, empty-array `"${a[@]}"` under `set -u` errors), BSD-vs-GNU `sed`/`date`/`stat` flags, Git
Bash differences, processes started on every refresh that could be avoided, and prose (`README.md`,
`AGENTS.md`, `commands/*.md`) that contradicts the code it describes.

## Step 5 — Verify, then rank

Every row must carry evidence: `path:line`, a command and its output, or a probe result.
A suspicion you could not confirm is dropped, or kept with `(unverified)` in the Issue cell —
never presented as fact.

- **Priority** — **High**: hostile input reaching the terminal or a shell, a leaked key, data loss,
  a broken install or sync, a wrong number shown as fact, or red CI. **Med**: missing tests/CI
  coverage on a gate, a validator warning, a real but narrow bug. **Low**: hygiene, dead code,
  size, cosmetic lint.
- **Risk** — the level of the risk of fixing, on Priority's scale: **High** / **Med** / **Low**
  (a fix that can break nothing is Low).
- **Effort** — T-shirt XS–XL with the scope reason.
- **Risk of fixing** — the reason behind **Risk**: what the fix could break (existing users'
  configs, another platform's code path, refresh speed, tests that parse the README), not the risk
  of leaving it. `—` when there is nothing to add to the level.

## Output

Write the report, then print the same table and the Startup context section in the chat, followed by the report's clickable path.

```markdown
# Self-improve report — <dd-mm-yyyy>

Commit audited: <short sha> · Scope: <paths or "whole repo"> · Previous report: <path or "none">

**Progress:** 0 of <n> closed · **Left:** R1, R2, …

> **Fixing a row?** As soon as it is fixed and checked, and before starting the next one, set its
> Status here to `✅ Done (<short sha or "uncommitted">)` or `⏭️ Won't fix — <reason>`, and update the
> Progress line. Stopped midway: `⬜ Open — partly done: <what landed>. Still to do: <what remains>`.
> Fill in the sha after committing. Never commit this file. Full steps: "Fixing rows in a later
> session" in `.claude/skills/status-improve/SKILL.md`.

| # | Issue | Evidence | Priority | Risk | Effort | Risk of fixing | Status |
|---|---|---|---|---|---|---|---|
| R1 | … | `statusline.sh:42` — probe `branch-osc.json` printed a raw ESC | High | Low | S — … | … | ⬜ Open |

## Startup context
<always, from Step 1b>

Total: <n>k tokens (previous report: <n>k) · measured with `claude -p "/context" --chrome`

| Category | Tokens |
|---|---|

| Suggested cut | Saves | What is lost | Change |
|---|---|---|---|

## Model-habit rules
<only with --model-change: one row per Step 3b entry — file:line, stated reason, current evidence, keep / retire>

## Notes
<the three footer lines below>
```

Ids are `R1…Rn`, stable for the life of the report — never renumber. Sorted High → Low, then by
effort ascending. Every row starts `⬜ Open`. The Progress line counts `✅ Done` and `⏭️ Won't fix`
rows as closed and lists every `⬜ Open` id. Copy the "Fixing a row?" note word for word: a fix
session reads the report, not this skill. Write the Issue and Evidence cells so a session with no
memory of this run can act on a row from the report alone.

Footer, in at most three lines:

1. **Where fixes land:** edit this repo, never the installed copy. A commit syncs `statusline.sh`,
   `doctor.sh` and `commands/*.md` to the live install; `usage-feeder.sh`, `settings.json` and
   `config.json` are applied there by hand. Startup-context cuts under `~/.claude` belong to a
   session started there.
2. **Skipped checks**, if any, and why.
3. **Start with:** the 1–3 rows to do first and the one-line reason.

End the chat output with the prompt to paste into a fresh session, in its own code block:

```
Fix R1, R2 from docs/self-improve/self-improve-report-<dd-mm-yyyy>.md
Mark each row done in that file before starting the next one.
```

## Fixing rows in a later session

The developer, in a fresh session, names the report and either some row ids or just "continue".
That session is ordinary work, not this skill, but the report sets its contract:

1. Read the report. With named rows, take those; with "continue", take the `⬜ Open` rows in the
   footer's **Start with** order, then by id. Re-verify each row's evidence before changing code —
   a row can be stale if other work landed since. A row that no longer reproduces becomes
   `⏭️ Won't fix — no longer reproduces` and is skipped.
2. Work **one row at a time**: fix it, honouring the "Where fixes land" note, and run the checks
   the row's area needs (at least `shellcheck` on the script and the `bats` file that covers it; a
   bug fix adds a test that fails without it).
3. **Before starting the next row**, write that row's Status cell to the report:
   `✅ Done (<short sha or "uncommitted">)`, `⏭️ Won't fix — <reason>`, or, for a row stopped
   midway, `⬜ Open — partly done: <what landed>. Still to do: <what remains>`. The session can
   end at any point; whatever the report says is what the next session starts from. In the
   same edit, update the Progress line's count and Left list. Leave every other cell alone — the
   report is the record of what the audit found.
4. Once the session's rows are done, rewrite the footer's **Start with** line to name the next
   1–3 open rows, so a cold session knows where to resume. Check that the Progress line matches the
   Status column, and end the chat reply with the rows closed this session and the rows left.
5. Write `.git/version-note.md` before committing the fix, and keep unfixed security findings out
   of it and out of the commit message: both are public. The report stays uncommitted. A row marked
   `uncommitted` gets its sha filled in after the commit.
