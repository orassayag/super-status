# Plan: make each statusline refresh cheaper

**Size: M.** Almost all of it is in one file (`statusline.sh`), but it touches helpers used across the whole script.

Line numbers are for v2.16.3. Re-check them before editing.

## Goal

One refresh launches about 270 processes. Bring that down a lot **without changing what the statusline shows**.

| Metric (warm refresh) | Now | Target |
|---|---|---|
| Processes launched | 264-314 | **80 or fewer** |
| Time | ~0.55-0.6 s | **0.25 s or less** |
| Leftover `index.*` files | 1,491 (most of a 145 MB cache) | **0 new ones** |
| `tokei` outside a repository | Scans the whole folder, even `$HOME` | **Never runs** |

The two targets for processes and time are goals, not proven limits. If one can't be reached safely, stop and report the number you got.

## Why it matters

Every open Claude session refreshes on its own. With 15 sessions and `refreshInterval: 2`, the Mac launched about 1,900 processes per second and drew about 28 W. v2.16.3 raised the default interval to 30, which fixed the drain, but each refresh costs the same as before. Busy sessions also refresh on events, which the interval doesn't limit.

## What was measured

Measured on 23/12/2026: macOS, bash 3.2.57, `"preset": "full"`, warm cache.

- **First refresh of the run:** 586 processes. **Later ones:** 264-314, with one noisy run at 386.
- **Programs seen in one trace:** `date` 36, `stat` 12, `tr` 10, `awk` 8, `mkdir` 6, `timeout` 5 (each wraps a `git`), `jq` 3, `cat` 3, about 8 others.
- **The rest, roughly two thirds,** are bash subshells from `$(helper ...)`.

| Source | Where | Problem |
|---|---|---|
| Helpers that print their result | `sanitize_text` :725, `trim_ws` :699, `resolve_color` :252, `render_bar` :652, `segment_value`, `usage_color`, `muted` | Each `$(...)` call starts a process. `sanitize_text` starts a second one for `trim_ws` |
| `date` | `format_reset_marker` :544-552, `parse_subscription_date` :571-573, and about ten "what time is it" calls in the main body | 36 per refresh |
| `file_mtime` | :690 | Tries GNU `stat` first, so every call on macOS costs two |
| Cache keys | :1868, :1905, :2037 | `echo ... \| tr '/' '_'` |
| `model_params_label` | :395-397 | `tr` for each configured model |
| `git_root` fallback | :1685 | Outside a repository it becomes the current folder, so `tokei` (:1865-1880) scans all of it. `tokei` was seen scanning `/Users/<name>` |
| `snapshot_worktree_tree` | :2022-2031 | No cleanup if the script is killed between `mktemp` and `rm` |

**Not confirmed, check before relying on it:**
- The leftover `index.*` files probably come from refreshes killed partway through.
- The snapshot runs `git add -A` into a temporary index about every 10 seconds per session. That writes objects into the repo's `.git/objects`, and may have contributed to the high `fseventsd` load.

## Rules

1. **Never commit in `~/Repos/super-status` or in a git worktree of it.** Its post-commit hook pushes, tags and publishes a **public release** on every commit, on any branch. Worktrees share that hook. Work in a separate clone, which has no hooks:

   ```
   git clone https://github.com/orassayag/super-status.git ~/Repos/super-status-perf
   git -C ~/Repos/super-status-perf switch -c perf/fewer-processes
   ```

2. **Stay compatible with bash 3.2**, macOS, Linux and Git Bash. That rules out `${ cmd; }`, `printf '%(...)T'`, `declare -A`, `local -n`, `$EPOCHSECONDS` and `${var,,}`.
3. **Same output.** No config key, default, colour or label changes. The one intended difference is that the lines-of-code segment disappears outside a repository.
4. **Keep the safety behaviour:** git timeouts and hardening flags in `git_run`, text sanitising, atomic cache writes, and the private cache folder.
5. Don't edit `versions/`, `CHANGELOG.md` or the plugin version.
6. Don't edit `~/.claude/super-status/`. The hook updates it.

## Steps

Make one commit per step in the clone, and record the process count after each.

### 1. Measuring script (S)

Add `scripts/count-processes.sh`:
- Give it a payload file. It runs `statusline.sh` once to warm the cache, then five more times.
- Count processes by comparing the PID of a throwaway `sh -c 'echo $$'` before and after. Handle PID wraparound and subtract the empty-run baseline.
- Report the **lowest** of the five, since other programs only add to the count.
- Use a temporary `XDG_CACHE_HOME`, `HOME` and git repository, never the real ones.

Run it on the unchanged script and save the result as the baseline.

### 2. Two bugs (S)

- **`tokei`:** remember whether `git_root` came from git or jj, or from the :1685 fallback. Skip the lines-of-code segment for the fallback. Leave `git_root` itself alone, as other code uses it.
- **`tokei` pile-up:** when the 60-second cache expires, several sessions can start the same scan together. Let one scan run and have the others show the cached value. An `mkdir` lock is already used near :3244, including stale-lock handling, so follow that.
- **Leftover files:** remove the temporary index when the script exits or is killed. Check the existing `trap` at :3252 so neither replaces the other.
- **Old leftovers:** delete `index.*` files older than one day, only directly inside `$CACHE_ROOT`, and at most once a day.

### 3. Helpers without subshells (M, biggest gain)

Have the helpers set a variable, not print. For example:

```bash
trim_ws_to() {
    local _s="$2"
    _s="${_s#"${_s%%[![:space:]]*}"}"
    _s="${_s%"${_s##*[![:space:]]}"}"
    printf -v "$1" '%s' "$_s"
}
```

- Start with `sanitize_text`, `trim_ws`, `render_bar`, `resolve_color`, `segment_value`, `usage_color` and `muted`, then re-measure and take the next biggest.
- **Name clash:** `printf -v` writes to the helper's own local if the caller's variable has the same name. Use a distinct prefix for locals in these helpers.
- **Trailing newlines:** `$(...)` strips them and `printf -v` doesn't.
- **Leaking state:** `$(...)` also hid variable changes, `LC_ALL` and `exit` inside a helper. Make everything `local`.
- Convert every call of a helper, then delete the old version.

### 4. Fewer `date`, `stat` and `tr` calls (M)

- **Current time:** call `date` once at the start for every value needed, and reuse it.
- **Reset times and subscription dates:** the results only change when the input does, so cache them by input. Include the time zone in the key, and today's date for anything that prints differently on the day. Don't calculate local time by hand, because daylight saving will break it.
- **`stat`:** work out GNU or BSD once, then use only that one. Don't decide by OS name, as a Mac can have GNU `stat` first in `PATH`. Read several files in one call where possible.
- **`tr '/' '_'`:** use `${git_root//\//_}`. Keep the resulting names identical so current caches still work.
- **`mkdir -p`:** skip it when the folder exists.
- **`awk` for simple arithmetic:** use shell arithmetic only if rounding stays identical.

### 5. Test that keeps it fixed (S)

Add `tests/processes.bats`:
- Put small counting wrappers for `date`, `stat`, `tr`, `awk`, `jq`, `git`, `mkdir` and `cat` first in `PATH`, and fail if a warm refresh goes over a fixed limit. This gives the same count on every machine.
- Test that `tokei` isn't called outside a repository, using a fake `tokei`.
- Test that no `index.*` file remains after a normal refresh, or after one stopped with `TERM` during the snapshot.
- Test that a fresh `index.*` file is kept and an old one is removed.

Leave the PID-based total out of CI: it's noisy, and PIDs aren't sequential on Windows. Use the script from step 1 for that.

### 6. Update the docs (XS)

Update the refresh cost text in the README's "Live updates" section with the new numbers. Keep the default interval at 30.

## Checking it

```
shellcheck statusline.sh doctor.sh install.sh scripts/count-processes.sh
bats tests/
```

- All 225 existing tests pass **without being edited**, plus the new ones. If an existing test fails, treat it as a change in output and fix the code.
- Run the v2.16.3 script and the new one back to back on the same payloads and compare the output, colours included. Only clock and countdown values may differ. Cover: a clean repo, a repo with changes, no repo, a git worktree, no transcript, each preset, and invalid config.
- Give each version its own cache folder in that comparison, so neither reads the other's cache.
- Report a before/after table for processes and time.

## Finishing

1. Push `perf/fewer-processes` from the clone and open a PR assigned to `@me`. Pushing the branch from the clone doesn't publish a release.
2. Wait for CI on Ubuntu, macOS and Git Bash.
3. **Stop and ask the developer before merging.** Explain how the release will happen: a squash merge on GitHub doesn't run the local hook, so it creates no tag or release, while a commit made in `~/Repos/super-status` publishes one immediately.

## Out of scope

- Rewriting the script in another language.
- Changing the default interval, the presets or the layout.
- Replacing the session line counter's `git add -A` approach. If step 1 or 2 shows it's a large cost, report it as a follow-up.

**Next action:** create the clone, then do step 1 and record the baseline.
