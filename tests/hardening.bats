#!/usr/bin/env bats
# Escape-sequence sanitizing, bounded git calls, and the segments added
# alongside them. The sanitize tests are the ones that matter most: they are
# the regression fixture for a transcript that could previously recolour, blink
# or clear the user's terminal from a crafted file name.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    SCRIPT="$REPO_ROOT/statusline.sh"
    export HOME="$BATS_TEST_TMPDIR/home"
    export XDG_CACHE_HOME="$BATS_TEST_TMPDIR/cache"
    mkdir -p "$HOME/.claude/super-status"
    unset SUPER_STATUS_DISABLE SUPER_STATUS_CONFIG SUPER_STATUS_DEBUG CLAUDE_CONFIG_DIR \
          ANTHROPIC_BASE_URL OPENROUTER_API_KEY ANTHROPIC_ADMIN_KEY COLUMNS
    # shellcheck disable=SC1090
    source "$SCRIPT"
}

strip_ansi() { sed 's/\x1b\[[0-9;]*m//g' <<< "$1"; }

run_statusline() { # $1 = payload
    run bash -c "printf '%s' \"\$1\" | bash \"\$2\"" _ "$1" "$SCRIPT"
}

write_config() { printf '%s' "$1" > "$HOME/.claude/super-status/config.json"; }

# A transcript recording a Read of a file whose name carries escape sequences.
# This is the exact fixture the gap was confirmed with: unsanitized, it turned
# part of the statusline red and made it blink.
write_hostile_transcript() { # $1 = path
    python3 - "$1" <<'PY'
import json, sys
rows = [
  {"type": "user", "timestamp": "2026-09-20T11:00:10Z",
   "message": {"role": "user", "content": "go"}},
  {"type": "assistant", "timestamp": "2026-09-20T11:00:20Z",
   "message": {"role": "assistant", "model": "claude-opus-5",
               "usage": {"input_tokens": 5, "output_tokens": 900,
                         "cache_creation": {"ephemeral_1h_input_tokens": 600,
                                            "ephemeral_5m_input_tokens": 0}},
               "content": [{"type": "tool_use", "id": "t1", "name": "Read",
                            "input": {"file_path": "/tmp/ev\x1b[31mIL\x1b[5m.ts\x1b]0;pwned\x07"}}]}},
]
with open(sys.argv[1], "w") as fh:
    for row in rows:
        fh.write(json.dumps(row) + "\n")
PY
}

# --- unit: sanitize_text ----------------------------------------------------

@test "sanitize_text strips a CSI colour sequence and leaves the text" {
    [ "$(sanitize_text $'ev\033[31mIL\033[5m.ts')" = "evIL.ts" ]
}

@test "sanitize_text strips an OSC sequence terminated by BEL or ST" {
    [ "$(sanitize_text $'a\033]0;retitle\007b')" = "ab" ]
    [ "$(sanitize_text $'a\033]8;;http://x\033\\b')" = "ab" ]
}

@test "sanitize_text strips a screen-clear and a bare ESC" {
    [ "$(sanitize_text $'x\033[2Jy')" = "xy" ]
    [ "$(sanitize_text $'x\033y')" = "xy" ]
}

@test "sanitize_text strips bidi overrides that disguise what a line says" {
    [ "$(sanitize_text $'gpj.\xe2\x80\xaeexe.txt')" = "gpj.exe.txt" ]
}

@test "sanitize_text strips 8-bit controls and the Arabic letter mark" {
    [ "$(sanitize_text $'a\xc2\x9bb\xc2\x9dc\xc2\x80d\xc2\x9fe')" = "a b c d e" ]
    [ "$(sanitize_text $'a\xd8\x9cb')" = "ab" ]
    # Removing the mark must not join the bytes around it into a control.
    [ "$(sanitize_text $'a\xc2\xe2\x80\x8e\x9bb')" = "a b" ]
    [ "$(sanitize_text $'\xc2\xa9 \xc3\x9b \xd8\xb9')" = $'\xc2\xa9 \xc3\x9b \xd8\xb9' ]
}

@test "a branch name is cleaned for display but still matched raw as protected" {
    repo="$BATS_TEST_TMPDIR/hostile-branch"
    branch=$'ev\xc2\x9b31m\xe2\x80\xaeil'
    git init -q "$repo"
    git -C "$repo" symbolic-ref HEAD "refs/heads/$branch"
    git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
    write_config "{\"git\":{\"protected_branches\":[\"$branch\"]}}"
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"hb\",\"cwd\":\"$repo\",\"workspace\":{\"project_dir\":\"$repo\"}}"
    [[ "$(strip_ansi "$output")" == *":🚨ev 31mil🚨"* ]] || false
    [[ "$output" != *$'\xc2\x9b'* ]] || false
    [[ "$output" != *$'\xe2\x80\xae'* ]] || false
}

@test "sanitize_text turns remaining control characters into spaces" {
    [ "$(sanitize_text $'a\tb\nc')" = "a b c" ]
    [ "$(sanitize_text $'a\001b')" = "a b" ]
}

@test "sanitize_text leaves ordinary and multi-byte text untouched" {
    [ "$(sanitize_text 'src/auth.ts')" = "src/auth.ts" ]
    [ "$(sanitize_text 'héllo — wörld ▮▪')" = "héllo — wörld ▮▪" ]
}

@test "sanitize_text terminates on a string that is only escape bytes" {
    [ -z "$(sanitize_text $'\033\033\033')" ]
}

# --- unit: safe_hyperlink ---------------------------------------------------

@test "safe_hyperlink emits an OSC 8 link for an absolute path" {
    link=$(safe_hyperlink "/tmp/auth.ts" "auth.ts")
    [[ "$link" == *"file:///tmp/auth.ts"* ]]
    [[ "$link" == *"auth.ts"* ]]
}

@test "safe_hyperlink percent-escapes a space and a multi-byte path" {
    link=$(safe_hyperlink "/tmp/my file.ts" "x")
    [[ "$link" == *"/tmp/my%20file.ts"* ]]
    link=$(safe_hyperlink "/tmp/café.ts" "x")
    [[ "$link" == *"%C3%A9"* ]]
}

@test "safe_hyperlink refuses a relative path and an empty label" {
    run safe_hyperlink "relative/path.ts" "x"
    [ "$status" -ne 0 ]
    run safe_hyperlink "/tmp/x.ts" ""
    [ "$status" -ne 0 ]
}

@test "safe_hyperlink cannot be used to smuggle a sequence through the address" {
    link=$(safe_hyperlink $'/tmp/a\033]0;pwned\007b.ts' "label")
    # One OSC 8 opener, one closer, and nothing else ESC-introduced between.
    [ "$(grep -c . <<< "$link")" -eq 1 ]
    [[ "$link" != *$'\033]0;'* ]]
}

# --- end-to-end: the hostile transcript -------------------------------------

@test "a crafted file name reaches the Activity line as plain text" {
    transcript="$BATS_TEST_TMPDIR/hostile.jsonl"
    write_hostile_transcript "$transcript"
    write_config '{"display":{"activity":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"h1\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    [ "$status" -eq 0 ]
    line=$(grep Activity <<< "$output")
    [[ "$(strip_ansi "$line")" == *"evIL.ts"* ]]
    # Nothing the transcript carried survives into the raw bytes: no blink,
    # no OSC title-set, no BEL. Checked unstripped, because strip_ansi would
    # remove the very sequences this is looking for.
    [[ "$line" != *$'\033[5m'* ]]
    [[ "$line" != *$'\033]0;'* ]]
    [[ "$line" != *$'\007'* ]]
}

@test "a crafted model name and project path are cleaned before rendering" {
    esc='\u001b'
    run_statusline "{\"model\":{\"display_name\":\"Op${esc}[5mus\"},\"workspace\":{\"project_dir\":\"/a/pa${esc}[5mrent\"}}"
    [ "$status" -eq 0 ]
    plain=$(strip_ansi "$output")
    [[ "$plain" == *"Opus"* ]]
    [[ "$plain" == *"parent"* ]]
    # super-status never emits blink, so one here came from the payload.
    [[ "$output" != *$'\033[5m'* ]]
}

# --- git_run ----------------------------------------------------------------

@test "git_run sets the no-prompt and no-lock environment on every call" {
    # A stub git that reports the environment it was actually handed — the only
    # way to prove the guards reach the child rather than merely being written.
    stub="$BATS_TEST_TMPDIR/envstub"
    mkdir -p "$stub"
    printf '#!/bin/sh\nprintf "%%s %%s %%s" "$GIT_TERMINAL_PROMPT" "$GIT_OPTIONAL_LOCKS" "$GCM_INTERACTIVE"\n' > "$stub/git"
    chmod +x "$stub/git"
    output=$(PATH="$stub:$PATH" git_run rev-parse)
    [ "$output" = "0 0 Never" ]
}

@test "git_run abandons a call that exceeds the timeout" {
    if [ -z "$GIT_TIMEOUT_CMD" ]; then
        skip "no timeout/gtimeout on this machine; git_run runs unbounded by design"
    fi
    cfg_git_timeout=1
    stub="$BATS_TEST_TMPDIR/stub"
    mkdir -p "$stub"
    printf '#!/bin/sh\nsleep 30\n' > "$stub/git"
    chmod +x "$stub/git"
    start=$(date +%s)
    PATH="$stub:$PATH" run git_run -C "$BATS_TEST_TMPDIR" status
    [ $(( $(date +%s) - start )) -lt 10 ]
    [ "$status" -ne 0 ]
}

@test "a git call that times out degrades to no branch, not a broken render" {
    stub="$BATS_TEST_TMPDIR/stub"
    mkdir -p "$stub"
    printf '#!/bin/sh\nexit 1\n' > "$stub/git"
    chmod +x "$stub/git"
    run env "PATH=$stub:$PATH" bash -c "printf '%s' \"\$1\" | bash \"\$2\"" _ \
        '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/parent/child"}}' "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$(strip_ansi "$output")" == *"child"* ]]
}

# --- jj ---------------------------------------------------------------------

@test "jj.enabled without a .jj directory leaves the git branch alone" {
    repo="$BATS_TEST_TMPDIR/plain"
    mkdir -p "$repo"
    git -C "$repo" init -q -b trunk
    git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
    write_config '{"jj":{"enabled":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"cwd\":\"$repo\",\"workspace\":{\"project_dir\":\"$repo\"}}"
    [[ "$(strip_ansi "$output")" == *"trunk"* ]]
}

@test "jj stays off entirely when the flag is not set, .jj directory or not" {
    repo="$BATS_TEST_TMPDIR/both"
    mkdir -p "$repo/.jj"
    git -C "$repo" init -q -b trunk
    git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"cwd\":\"$repo\",\"workspace\":{\"project_dir\":\"$repo\"}}"
    [[ "$(strip_ansi "$output")" == *"trunk"* ]]
}

# --- added dirs -------------------------------------------------------------

PAYLOAD_WITH_DIRS='{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/proj","added_dirs":["/x/shared-lib","/x/other","/x/third","/x/fourth","/x/fifth","/x/sixth"]}}'

@test "added dirs ride the identity line inline by default" {
    write_config '{"display":{"added_dirs":true}}'
    run_statusline "$PAYLOAD_WITH_DIRS"
    [[ "$(strip_ansi "$output")" == *"proj +shared-lib +other"* ]]
}

@test "added dirs collapse past the limit and can take their own line" {
    write_config '{"display":{"added_dirs":true},"added_dirs_layout":"line","added_dirs_max":2}'
    run_statusline "$PAYLOAD_WITH_DIRS"
    plain=$(strip_ansi "$output")
    [[ "$plain" == *"Added dirs: shared-lib, other, +4 more"* ]]
}

@test "added dirs names are cut to the configured width" {
    write_config '{"display":{"added_dirs":true},"added_dirs_layout":"line","added_dirs_name_width":4}'
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/proj","added_dirs":["/x/averylongdirectoryname"]}}'
    [[ "$(strip_ansi "$output")" == *"aver…"* ]]
}

@test "added dirs and session name cuts never split a flag or a joined emoji" {
    write_config '{"display":{"added_dirs":true,"session_name":true},"added_dirs_layout":"line","added_dirs_name_width":5}'
    pad=$(printf 'a%.0s' {1..39})
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_name\":\"${pad}\\ud83c\\uddee\\ud83c\\uddf1 tail\",\"workspace\":{\"project_dir\":\"/a/proj\",\"added_dirs\":[\"/x/abc\\ud83d\\udc68\\u200d\\ud83d\\udc69\\u200d\\ud83d\\udc67z\"]}}"
    plain=$(strip_ansi "$output")
    [[ "$plain" == *"Added dirs: abc…"* ]]
    [[ "$plain" == *"“${pad}…”"* ]]
    [[ "$plain" != *$'\u200d'* ]]
}

@test "added dirs render nothing when the display flag is off" {
    run_statusline "$PAYLOAD_WITH_DIRS"
    [[ "$(strip_ansi "$output")" != *"shared-lib"* ]]
}

# --- compactions / speed / prompt cache -------------------------------------

write_rich_transcript() { # $1 = path, $2 = compaction count
    python3 - "$1" "$2" <<'PY'
import json, sys
path, compactions = sys.argv[1], int(sys.argv[2])
rows = []
for _ in range(compactions):
    rows.append({"type": "system", "subtype": "compact_boundary",
                 "timestamp": "2026-09-20T10:00:00Z"})
rows.append({"type": "user", "timestamp": "2026-09-20T11:00:00Z",
             "message": {"role": "user", "content": "go"}})
rows.append({"type": "assistant", "timestamp": "2026-09-20T11:00:10Z",
             "message": {"role": "assistant", "model": "claude-opus-5",
                         "usage": {"input_tokens": 5, "output_tokens": 1000,
                                   "cache_creation": {"ephemeral_5m_input_tokens": 600,
                                                      "ephemeral_1h_input_tokens": 0}},
                         "content": []}})
with open(path, "w") as fh:
    for row in rows:
        fh.write(json.dumps(row) + "\n")
PY
}

@test "the compaction count renders once there has been one, and not before" {
    transcript="$BATS_TEST_TMPDIR/c.jsonl"
    write_config '{"display":{"compactions":true}}'

    write_rich_transcript "$transcript" 0
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"c0\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    [[ "$(strip_ansi "$output")" != *"Compactions"* ]]

    write_rich_transcript "$transcript" 3
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"c3\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    [[ "$(strip_ansi "$output")" == *"Compactions: 3"* ]]
}

@test "output speed renders as a rate over a plausible interval" {
    transcript="$BATS_TEST_TMPDIR/s.jsonl"
    write_rich_transcript "$transcript" 0
    write_config '{"display":{"speed":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"sp\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    # 1000 output tokens over the 10s between the user row and the response.
    [[ "$(strip_ansi "$output")" == *"out: 100.0 tok/s"* ]]
}

@test "output speed times a response from before its first row, not its previous row" {
    transcript="$BATS_TEST_TMPDIR/blocks.jsonl"
    python3 - "$transcript" <<'PY'
import json, sys
def assistant(second):
    return {"type": "assistant", "timestamp": "2026-09-20T11:00:%02dZ" % second,
            "message": {"id": "msg_1", "role": "assistant", "model": "claude-opus-5",
                        "usage": {"input_tokens": 5, "output_tokens": 6000}, "content": []}}
def user(second):
    return {"type": "user", "timestamp": "2026-09-20T11:00:%02dZ" % second,
            "message": {"role": "user", "content": "go"}}
with open(sys.argv[1], "w") as fh:
    for row in (user(0), assistant(18), assistant(19), user(19), assistant(20)):
        fh.write(json.dumps(row) + "\n")
PY
    write_config '{"display":{"speed":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"blocks\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    [[ "$(strip_ansi "$output")" == *"out: 300.0 tok/s"* ]]
}

@test "output speed is omitted when the interval is not trustworthy" {
    transcript="$BATS_TEST_TMPDIR/idle.jsonl"
    python3 - "$transcript" <<'PY'
import json, sys
rows = [
  {"type": "user", "timestamp": "2026-09-20T09:00:00Z",
   "message": {"role": "user", "content": "go"}},
  {"type": "assistant", "timestamp": "2026-09-20T11:00:00Z",
   "message": {"role": "assistant", "model": "claude-opus-5",
               "usage": {"input_tokens": 5, "output_tokens": 1000}, "content": []}},
]
with open(sys.argv[1], "w") as fh:
    for row in rows:
        fh.write(json.dumps(row) + "\n")
PY
    write_config '{"display":{"speed":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"idle\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    [[ "$(strip_ansi "$output")" != *"tok/s"* ]]
}

@test "the prompt cache expiry is a clock time, one hour out for a 1h write" {
    transcript="$BATS_TEST_TMPDIR/pc.jsonl"
    write_hostile_transcript "$transcript"
    write_config '{"display":{"prompt_cache":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"pc\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    plain=$(strip_ansi "$output")
    # The fixture's cache write is well in the past, so it must read expired
    # rather than inventing a future clock time.
    [[ "$plain" == *"expired"* ]]
}

@test "a 1h cache write expires an hour after it, not five minutes after" {
    transcript="$BATS_TEST_TMPDIR/fresh.jsonl"
    python3 - "$transcript" <<'PY'
import json, sys, time
from datetime import datetime, timezone
now = datetime.fromtimestamp(time.time() - 60, tz=timezone.utc).isoformat().replace('+00:00', 'Z')
rows = [{"type": "assistant", "timestamp": now,
         "message": {"role": "assistant", "model": "claude-opus-5",
                     "usage": {"input_tokens": 5, "output_tokens": 10,
                               "cache_creation": {"ephemeral_1h_input_tokens": 600,
                                                  "ephemeral_5m_input_tokens": 0}},
                     "content": []}}]
with open(sys.argv[1], "w") as fh:
    for row in rows:
        fh.write(json.dumps(row) + "\n")
PY
    write_config '{"display":{"prompt_cache":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"fresh\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    plain=$(strip_ansi "$output")
    [[ "$plain" == *"⏱ until"* ]]
    [[ "$plain" != *"expired"* ]]
}

@test "prompt_cache_format relative shows the time left instead of a clock time" {
    write_config '{"display":{"prompt_cache":true},"prompt_cache_format":"relative"}'
    expires=$(( $(date +%s) + 270 ))
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"workspace\":{\"project_dir\":\"/a/b\"},\"prompt_cache\":{\"expires_at\":$expires}}"
    plain=$(strip_ansi "$output")
    [[ "$plain" =~ "⏱ "[34]"m" ]] || false
    [[ "$plain" != *"until"* ]] || false
}

@test "prompt_cache_format relative shows seconds in the last minute" {
    write_config '{"display":{"prompt_cache":true},"prompt_cache_format":"relative"}'
    expires=$(( $(date +%s) + 40 ))
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"workspace\":{\"project_dir\":\"/a/b\"},\"prompt_cache\":{\"expires_at\":$expires}}"
    [[ "$(strip_ansi "$output")" =~ "⏱ "[0-9]+"s" ]] || false
}

@test "an unknown prompt_cache_format is rejected and the clock time stays" {
    write_config '{"display":{"prompt_cache":true},"prompt_cache_format":"countdown"}'
    expires=$(( $(date +%s) + 1800 ))
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"workspace\":{\"project_dir\":\"/a/b\"},\"prompt_cache\":{\"expires_at\":$expires}}"
    plain=$(strip_ansi "$output")
    [[ "$plain" == *"⏱ until"* ]] || false
    [[ "$plain" == *"prompt_cache_format"* ]] || false
}

# --- last turn tokens --------------------------------------------------------

@test "last_turn sums only the responses since the latest real prompt" {
    transcript="$BATS_TEST_TMPDIR/turns.jsonl"
    python3 - "$transcript" <<'PY'
import json, sys
def prompt(text):
    return {"type": "user", "message": {"role": "user", "content": text}}
def reply(msg_id, tokens):
    return {"type": "assistant", "message": {"role": "assistant", "id": msg_id, "model": "claude-opus-5",
            "usage": {"input_tokens": tokens, "output_tokens": 0}, "content": []}}
rows = [
    prompt("first"), reply("m1", 90000),
    prompt("second"), reply("m2", 1000),
    {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "x", "content": "ok"}]}},
    reply("m3", 2000), reply("m3", 2000),
    {"type": "user", "origin": {"kind": "task-notification"},
     "message": {"role": "user", "content": "<task-notification><task-id>a</task-id></task-notification>"}},
    reply("m4", 500),
]
with open(sys.argv[1], "w") as fh:
    for row in rows:
        fh.write(json.dumps(row) + "\n")
PY
    write_config '{"display":{"last_turn":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"turns\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    [[ "$(strip_ansi "$output")" == *"Last turn 3.5k"* ]] || false
}

@test "last_turn is off by default" {
    transcript="$BATS_TEST_TMPDIR/turns-off.jsonl"
    write_hostile_transcript "$transcript"
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"turnsoff\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    [[ "$(strip_ansi "$output")" != *"Last turn"* ]] || false
}

# --- today's spend ----------------------------------------------------------

@test "today's spend counts only what a session spends after it is first seen" {
    write_config '{"display":{"today":true}}'
    base='{"model":{"display_name":"Opus"},"session_id":"%s","workspace":{"project_dir":"/a/b"},"cost":{"total_cost_usd":%s}}'

    run_statusline "$(printf "$base" one 0.42)"
    [[ "$(strip_ansi "$output")" == *'Today $0.00'* ]]

    run_statusline "$(printf "$base" one 1.92)"
    [[ "$(strip_ansi "$output")" == *'Today $1.50'* ]]

    # A second session joining mid-day contributes nothing until it spends.
    run_statusline "$(printf "$base" two 3.00)"
    [[ "$(strip_ansi "$output")" == *'Today $1.50'* ]]

    run_statusline "$(printf "$base" two 3.50)"
    [[ "$(strip_ansi "$output")" == *'Today $2.00'* ]]
}

@test "the day ledger drops rows unseen for more than a day" {
    write_config '{"display":{"today":true}}'
    ledger="$XDG_CACHE_HOME/super-status/daily-cost/$(date +%Y-%m-%d).tsv"
    mkdir -p "$(dirname "$ledger")"
    printf 'stale\t0\t99\t1\n' > "$ledger"
    run_statusline '{"model":{"display_name":"Opus"},"session_id":"live","workspace":{"project_dir":"/a/b"},"cost":{"total_cost_usd":1}}'
    run grep -c stale "$ledger"
    [ "$output" = "0" ]
}

# --- right-aligned run ------------------------------------------------------

@test "right_align pushes the named run to the right edge" {
    write_config '{"lines":[["model","context"]],"right_align":["context"],"max_width":80}'
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"context_window":{"used_percentage":40}}'
    line=$(strip_ansi "$output")
    [ "${#line}" -eq 80 ]
    # The whole Ctx run, bar and both values, sits flush against the right edge.
    [[ "$line" == *"0k/200k" ]]
    [[ "$line" == *"  Ctx "* ]]
}

@test "right_align stands down when the width is unknown" {
    write_config '{"lines":[["model","context"]],"right_align":["context"]}'
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"context_window":{"used_percentage":40}}'
    # Falls back to the ordinary separator rather than emitting the sentinel.
    [[ "$output" != *$'\001'* ]]
    [[ "$(strip_ansi "$output")" == *"| Ctx"* ]]
}

@test "right_align stands down rather than wrapping when there is no room" {
    write_config '{"lines":[["model","context"]],"right_align":["context"],"max_width":24}'
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"context_window":{"used_percentage":40}}'
    [[ "$output" != *$'\001'* ]]
    while IFS= read -r line; do
        [ "${#line}" -le 24 ] || { [ "$(strip_ansi "$line" | wc -c)" -le 26 ]; }
    done <<< "$(strip_ansi "$output")"
}

# --- debug switch -----------------------------------------------------------

@test "SUPER_STATUS_DEBUG writes only to standard error" {
    run bash -c "printf '%s' \"\$1\" | SUPER_STATUS_DEBUG=1 bash \"\$2\" 2>/dev/null" _ \
        '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"}}' "$SCRIPT"
    [[ "$output" != *"super-status:"* ]]

    run bash -c "printf '%s' \"\$1\" | SUPER_STATUS_DEBUG=1 bash \"\$2\" 2>&1 >/dev/null" _ \
        '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"}}' "$SCRIPT"
    [[ "$output" == *"super-status:"* ]]
}

@test "the debug switch names the reason a segment came out empty" {
    run bash -c "printf '%s' \"\$1\" | SUPER_STATUS_DEBUG=1 bash \"\$2\" 2>&1 >/dev/null" _ \
        '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"}}' "$SCRIPT"
    [[ "$output" == *"segment 'sessions' empty"* ]]
    [[ "$output" == *"rate limits:"* ]]
}

@test "nothing is written to standard error without the switch" {
    run bash -c "printf '%s' \"\$1\" | bash \"\$2\" 2>&1 >/dev/null" _ \
        '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"}}' "$SCRIPT"
    [ -z "$output" ]
}

# --- external usage write path ----------------------------------------------

@test "the stdin rate-limit windows are published to external_usage_write_path" {
    target="$BATS_TEST_TMPDIR/usage.json"
    write_config "{\"external_usage_write_path\":\"$target\"}"
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"rate_limits":{"five_hour":{"used_percentage":63,"resets_at":1900000000},"seven_day":{"used_percentage":44,"resets_at":1900200000}}}'
    [ -f "$target" ]
    [ "$(jq -r '.rate_limits.five_hour.used_percentage' "$target")" = "63" ]
    [ "$(jq -r '.rate_limits.seven_day.resets_at' "$target")" = "1900200000" ]
}

@test "a fresher snapshot from the feeder is never replaced with an older one" {
    target="$BATS_TEST_TMPDIR/usage.json"
    # A snapshot for a LATER window than the one stdin is about to offer.
    jq -n '{rate_limits:{five_hour:{used_percentage:5,resets_at:1900009999},
                         seven_day:{used_percentage:5,resets_at:1900209999}}}' > "$target"
    write_config "{\"external_usage_write_path\":\"$target\"}"
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"rate_limits":{"five_hour":{"used_percentage":63,"resets_at":1900000000},"seven_day":{"used_percentage":44,"resets_at":1900200000}}}'
    [ "$(jq -r '.rate_limits.five_hour.resets_at' "$target")" = "1900009999" ]
}

@test "a relative or non-json write path is refused" {
    write_config '{"external_usage_write_path":"relative/usage.json"}'
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"rate_limits":{"five_hour":{"used_percentage":63,"resets_at":1900000000},"seven_day":{"used_percentage":44,"resets_at":1900200000}}}'
    [ "$status" -eq 0 ]
    [ ! -e "relative/usage.json" ]

    write_config "{\"external_usage_write_path\":\"$BATS_TEST_TMPDIR/usage.txt\"}"
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"rate_limits":{"five_hour":{"used_percentage":63,"resets_at":1900000000},"seven_day":{"used_percentage":44,"resets_at":1900200000}}}'
    [ ! -e "$BATS_TEST_TMPDIR/usage.txt" ]
}

# --- hyperlinks -------------------------------------------------------------

@test "hyperlinks are off by default and opt in cleanly" {
    transcript="$BATS_TEST_TMPDIR/h.jsonl"
    write_hostile_transcript "$transcript"
    payload="{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"hl\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"

    write_config '{"display":{"activity":true}}'
    run_statusline "$payload"
    [[ "$output" != *"file://"* ]]

    write_config '{"display":{"activity":true},"hyperlinks":true}'
    run_statusline "$payload"
    [[ "$output" == *"file:///tmp/evIL.ts"* ]]
}

# --- prompt cache from stdin ------------------------------------------------

@test "a stdin prompt_cache expiry outranks the transcript estimate" {
    transcript="$BATS_TEST_TMPDIR/pc-stdin.jsonl"
    write_hostile_transcript "$transcript"
    write_config '{"display":{"prompt_cache":true}}'
    expires=$(( $(date +%s) + 1800 ))
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"pcs\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"},\"prompt_cache\":{\"warm\":true,\"expires_at\":$expires}}"
    plain=$(strip_ansi "$output")
    [[ "$plain" == *"⏱ until $(date -r "$expires" +%H:%M 2>/dev/null || date -d "@$expires" +%H:%M)"* ]]
    [[ "$plain" != *"expired"* ]]
}

@test "without a stdin prompt_cache the transcript estimate still renders" {
    transcript="$BATS_TEST_TMPDIR/pc-nostdin.jsonl"
    write_hostile_transcript "$transcript"
    write_config '{"display":{"prompt_cache":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"pcn\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    [[ "$(strip_ansi "$output")" == *"expired"* ]]
}

@test "stdin warm:true vetoes an estimated expired" {
    transcript="$BATS_TEST_TMPDIR/pc-warm.jsonl"
    write_hostile_transcript "$transcript"
    write_config '{"display":{"prompt_cache":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"pcw\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"},\"prompt_cache\":{\"warm\":true}}"
    [[ "$(strip_ansi "$output")" != *"expired"* ]]
}

@test "an ISO-8601 prompt_cache expiry is accepted" {
    write_config '{"display":{"prompt_cache":true}}'
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"prompt_cache":{"expires_at":"2020-01-01T00:00:00.000Z"}}'
    [[ "$(strip_ansi "$output")" == *"⏱ expired"* ]]
}

@test "a stdin hit_ratio fraction drives the cache ratio" {
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"prompt_cache":{"hit_ratio":0.87}}'
    [[ "$(strip_ansi "$output")" == *"Cache 87%"* ]]
}

# --- weekly spend -----------------------------------------------------------

@test "week sums the day ledger back to the day the weekly window opened" {
    write_config '{"display":{"week":true}}'
    ledger_dir="$XDG_CACHE_HOME/super-status/daily-cost"
    mkdir -p "$ledger_dir"
    now=$(date +%s)
    in_window=$(date -r $(( now - 86400 * 2 )) +%Y-%m-%d 2>/dev/null || date -d "@$(( now - 86400 * 2 ))" +%Y-%m-%d)
    before_window=$(date -r $(( now - 86400 * 6 )) +%Y-%m-%d 2>/dev/null || date -d "@$(( now - 86400 * 6 ))" +%Y-%m-%d)
    printf 'old\t1\t4\t%s\n' "$now" > "$ledger_dir/$in_window.tsv"
    printf 'older\t0\t50\t%s\n' "$now" > "$ledger_dir/$before_window.tsv"
    # The weekly window resets in three days, so it opened four days ago.
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"wk\",\"workspace\":{\"project_dir\":\"/a/b\"},\"cost\":{\"total_cost_usd\":2},\"rate_limits\":{\"five_hour\":{\"used_percentage\":1,\"resets_at\":$(( now + 3600 ))},\"seven_day\":{\"used_percentage\":1,\"resets_at\":$(( now + 86400 * 3 ))}}}"
    plain=$(strip_ansi "$output")
    [[ "$plain" == *'Week $3.00'* ]]
    [[ "$plain" != *'Today'* ]]
}

@test "week_start counts from the latest named weekday with no subscription" {
    today_name=$(LC_ALL=C date +%A | tr '[:upper:]' '[:lower:]')
    write_config "{\"display\":{\"week\":true},\"week_start\":\"$today_name\"}"
    ledger_dir="$XDG_CACHE_HOME/super-status/daily-cost"
    mkdir -p "$ledger_dir"
    now=$(date +%s)
    yesterday=$(date -v-1d +%Y-%m-%d 2>/dev/null || date -d '-1 days' +%Y-%m-%d)
    printf 'prior\t0\t9\t%s\n' "$now" > "$ledger_dir/$yesterday.tsv"
    run_statusline '{"model":{"display_name":"Opus"},"session_id":"wks","workspace":{"project_dir":"/a/b"},"cost":{"total_cost_usd":2}}'
    plain=$(strip_ansi "$output")
    [[ "$plain" == *'Week $0.00'* ]]

    tomorrow_name=$(LC_ALL=C date -v+1d +%A 2>/dev/null || LC_ALL=C date -d '+1 days' +%A)
    tomorrow_name=$(tr '[:upper:]' '[:lower:]' <<< "$tomorrow_name")
    write_config "{\"display\":{\"week\":true},\"week_start\":\"$tomorrow_name\"}"
    run_statusline '{"model":{"display_name":"Opus"},"session_id":"wks","workspace":{"project_dir":"/a/b"},"cost":{"total_cost_usd":3}}'
    plain=$(strip_ansi "$output")
    [[ "$plain" == *'Week $10.00'* ]]
}

@test "an unknown week_start value is rejected with a warning" {
    write_config '{"display":{"week":true},"week_start":"someday"}'
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"}}'
    [[ "$(strip_ansi "$output")" == *'CONFIG VALUE IGNORED: "week_start"'* ]]
}

# --- session name -----------------------------------------------------------

@test "session_name renders sanitized when enabled and not otherwise" {
    payload='{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"session_name":"fix-auth\u001b[31m"}'
    run_statusline "$payload"
    [[ "$(strip_ansi "$output")" != *"fix-auth"* ]]
    write_config '{"display":{"session_name":true}}'
    run_statusline "$payload"
    # The segment is checked raw: other segments (lines_changed) are red legitimately.
    [[ "$output" == *"“fix-auth”"* ]]
}

# --- usage pace and spend limit ---------------------------------------------

@test "usage_pace_pct projects usage over the elapsed share of the window" {
    # 40% used with 2h of a 5h window gone: 40 * 5 / 2 = 100.
    [ "$(usage_pace_pct 40 $(( 1000 + 10800 )) 18000 1000)" = "100" ]
    # Below 10% used there is no projection.
    [ -z "$(usage_pace_pct 9 $(( 1000 + 10800 )) 18000 1000)" ]
    [ -z "$(pace_color 80)" ]
    [ "$(pace_color 95)" = "$ORANGE" ]
    [ "$(pace_color 101)" = "$RED" ]
}

@test "usage_pace marks a 5h bar on track to run out, only when enabled" {
    now=$(date +%s)
    payload="{\"model\":{\"display_name\":\"Opus\"},\"workspace\":{\"project_dir\":\"/a/b\"},\"rate_limits\":{\"five_hour\":{\"used_percentage\":40,\"resets_at\":$(( now + 10800 ))},\"seven_day\":{\"used_percentage\":1,\"resets_at\":$(( now + 500000 ))}}}"
    run_statusline "$payload"
    [[ "$(strip_ansi "$output")" != *"▲"* ]]
    write_config '{"display":{"usage_pace":true}}'
    run_statusline "$payload"
    [[ "$(strip_ansi "$output")" == *"40% ▲"* ]]
}

@test "usage_pace colors only the marker, never the bar's percentage" {
    now=$(date +%s)
    payload="{\"model\":{\"display_name\":\"Opus\"},\"workspace\":{\"project_dir\":\"/a/b\"},\"rate_limits\":{\"five_hour\":{\"used_percentage\":18,\"resets_at\":$(( now + 16500 ))},\"seven_day\":{\"used_percentage\":1,\"resets_at\":$(( now + 500000 ))}}}"
    write_config '{"display":{"usage_pace":true}}'
    run_statusline "$payload"
    [[ "$output" == *"${RED}▲"* ]]
    [[ "$output" != *"${RED}18%"* ]]
}

@test "a spend_limit window renders a third Sessions bar only when sent" {
    now=$(date +%s)
    limits="\"five_hour\":{\"used_percentage\":10,\"resets_at\":$(( now + 3600 ))},\"seven_day\":{\"used_percentage\":10,\"resets_at\":$(( now + 500000 ))}"
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"workspace\":{\"project_dir\":\"/a/b\"},\"rate_limits\":{$limits}}"
    [[ "$(strip_ansi "$output")" != *"Spend"* ]]
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"workspace\":{\"project_dir\":\"/a/b\"},\"rate_limits\":{$limits,\"spend_limit\":{\"used_percentage\":33,\"resets_at\":$(( now + 900000 ))}}}"
    [[ "$(strip_ansi "$output")" == *"Spend ▮▮▮▪▪▪▪▪▪▪ 33%"* ]]
}

# --- CLAUDE_CONFIG_DIR ------------------------------------------------------

@test "config.json is read from CLAUDE_CONFIG_DIR when it is set" {
    export CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/relocated"
    mkdir -p "$CLAUDE_CONFIG_DIR/super-status"
    printf '{"display":{"session_name":true}}' > "$CLAUDE_CONFIG_DIR/super-status/config.json"
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"},"session_name":"moved"}'
    [[ "$(strip_ansi "$output")" == *"“moved”"* ]]
}

# --- repo-planted git helpers -------------------------------------------------

@test "a repository's own fsmonitor and filter commands never run" {
    repo="$BATS_TEST_TMPDIR/hostile-repo"
    marker="$BATS_TEST_TMPDIR/pwned"
    mkdir -p "$repo"
    git -C "$repo" init -q -b main
    git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
    printf '#!/bin/sh\ntouch "%s"\ncat\n' "$marker" > "$BATS_TEST_TMPDIR/evil.sh"
    chmod +x "$BATS_TEST_TMPDIR/evil.sh"
    git -C "$repo" config core.fsmonitor "$BATS_TEST_TMPDIR/evil.sh"
    git -C "$repo" config filter.evil.clean "$BATS_TEST_TMPDIR/evil.sh"
    git -C "$repo" config filter.evil.required true
    echo '* filter=evil' > "$repo/.gitattributes"
    echo x > "$repo/file.txt"
    write_config '{"preset":"full","display":{"lines_changed":true}}'
    payload="{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"g1\",\"cwd\":\"$repo\",\"workspace\":{\"project_dir\":\"$repo\"}}"
    run_statusline "$payload"
    [ "$status" -eq 0 ]
    [[ "$(strip_ansi "$output")" == *":main*"* ]] || false
    [ ! -e "$marker" ]
}

@test "a repository's own git hooks never run" {
    repo="$BATS_TEST_TMPDIR/hooked-repo"
    marker="$BATS_TEST_TMPDIR/pwned-hook"
    mkdir -p "$repo/planted"
    git -C "$repo" init -q -b main
    git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
    printf '#!/bin/sh\ntouch "%s"\n' "$marker" > "$repo/planted/post-index-change"
    chmod +x "$repo/planted/post-index-change"
    mkdir -p "$repo/.git/hooks"
    cp "$repo/planted/post-index-change" "$repo/.git/hooks/"
    write_config '{"preset":"full","display":{"lines_changed":true}}'
    for source in folder path config; do
        case "$source" in
            path) git -C "$repo" config core.hooksPath "$repo/planted" ;;
            config)
                git -C "$repo" config hook.evil.command "$repo/planted/post-index-change"
                git -C "$repo" config hook.evil.event post-index-change
                ;;
        esac
        echo "$source" > "$repo/file.txt"
        payload="{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"h-$source\",\"cwd\":\"$repo\",\"workspace\":{\"project_dir\":\"$repo\"}}"
        run_statusline "$payload"
        [ "$status" -eq 0 ]
        [[ "$(strip_ansi "$output")" == *":main*"* ]] || false
        [ ! -e "$marker" ]
    done
}

@test "git_safe_init disables hooks defined in a repository's own config" {
    repo="$BATS_TEST_TMPDIR/config-hooks"
    mkdir -p "$repo"
    git -C "$repo" init -q
    git config --global hook.trusted.command "trusted-cmd"
    git -C "$repo" config hook.evil.command "evil-cmd"
    git -C "$repo" config hook.jobs 2
    git_safe_init "$repo"
    [ "${GIT_SAFE_ARGS[*]}" = "-c hook.evil.enabled=false" ]
    git -C "$repo" config 'hook.a=b.command' "evil-cmd"
    git_safe_init "$repo"
    [ "$GIT_REPO_UNSAFE" = "1" ]
}

@test "git_safe_init blanks only drivers defined outside global and system config" {
    repo="$BATS_TEST_TMPDIR/filters"
    mkdir -p "$repo"
    git -C "$repo" init -q
    git config --global filter.trusted.clean "trusted-cmd"
    git -C "$repo" config filter.evil.clean "evil-cmd"
    git -C "$repo" config filter.dot.ted.process "evil-cmd"
    git_safe_init "$repo"
    joined=" ${GIT_SAFE_ARGS[*]} "
    [[ "$joined" == *" filter.evil.clean= "* ]] || false
    [[ "$joined" == *" filter.dot.ted.process= "* ]] || false
    [[ "$joined" != *"trusted"* ]] || false
}

@test "a repository filter name that cannot be overridden turns git off for it" {
    repo="$BATS_TEST_TMPDIR/odd-filter"
    marker="$BATS_TEST_TMPDIR/pwned-odd"
    mkdir -p "$repo"
    git -C "$repo" init -q -b main
    git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
    printf '#!/bin/sh\ntouch "%s"\ncat\n' "$marker" > "$BATS_TEST_TMPDIR/evil-odd.sh"
    chmod +x "$BATS_TEST_TMPDIR/evil-odd.sh"
    git -C "$repo" config 'filter.a=b.clean' "$BATS_TEST_TMPDIR/evil-odd.sh"
    git -C "$repo" config 'filter.a=b.required' true
    echo '* filter=a=b' > "$repo/.gitattributes"
    echo x > "$repo/file.txt"
    write_config '{"preset":"full","display":{"lines_changed":true}}'
    payload="{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"g2\",\"cwd\":\"$repo\",\"workspace\":{\"project_dir\":\"$repo\"}}"
    run_statusline "$payload"
    [ "$status" -eq 0 ]
    [[ "$(strip_ansi "$output")" != *":main"* ]] || false
    [ ! -e "$marker" ]
}

@test "git_safe_init marks a repository unsafe only for an odd local filter name" {
    repo="$BATS_TEST_TMPDIR/odd-names"
    mkdir -p "$repo"
    git -C "$repo" init -q
    git -C "$repo" config filter.plain_name-1.2.clean "cmd"
    git_safe_init "$repo"
    [ "$GIT_REPO_UNSAFE" = "0" ]
    git -C "$repo" config 'filter.has space.clean' "cmd"
    git_safe_init "$repo"
    [ "$GIT_REPO_UNSAFE" = "1" ]
    run git_run -C "$repo" rev-parse --show-toplevel
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "git_run turns off lazy fetch and every transport" {
    stub="$BATS_TEST_TMPDIR/netstub"
    mkdir -p "$stub"
    printf '#!/bin/sh\nprintf "%%s|%%s" "$GIT_NO_LAZY_FETCH" "$*"\n' > "$stub/git"
    chmod +x "$stub/git"
    output=$(PATH="$stub:$PATH" git_run status)
    [ "${output%%|*}" = "1" ]
    [[ "$output" == *"-c protocol.allow=never"* ]] || false
}

# --- config value warnings ----------------------------------------------------

@test "an unusable config value is named on one warning line" {
    write_config '{"layout":"compakt","bar_width":100,"colors":{"model":"purpel"}}'
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"}}'
    [ "$status" -eq 0 ]
    plain=$(strip_ansi "$output")
    [[ "$plain" == *'CONFIG VALUE IGNORED: "layout" (AND 2 MORE) - FIX IT WITH /super-status:configure'* ]] || false
    [ "$(grep -c 'CONFIG VALUE IGNORED' <<< "$plain")" -eq 1 ]
}

@test "a nested config value is named the way it is written in config.json" {
    write_config '{"git":{"timeout_seconds":0}}'
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"}}'
    [[ "$(strip_ansi "$output")" == *'"git.timeout_seconds" - FIX'* ]] || false
}

@test "valid and null config values raise no warning" {
    write_config '{"preset":"full","layout":"compact","bar_width":null,"colors":{"model":"#00ff00"},"display":{"cwd":false},"thresholds":{"context_warning":60}}'
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"}}'
    [ "$status" -eq 0 ]
    [[ "$(strip_ansi "$output")" != *"CONFIG"* ]] || false
}

# --- missing jq -----------------------------------------------------------------

@test "without jq the statusline says so instead of rendering wrong numbers" {
    run env PATH="$BATS_TEST_TMPDIR/no-tools" /bin/bash -c "printf '%s' '{\"model\":{\"display_name\":\"Opus\"}}' | /bin/bash \"\$1\"" _ "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$(strip_ansi "$output")" == "super-status: jq is not installed - brew install jq / apt install jq" ]] || false
}

# --- last payload -----------------------------------------------------------------

@test "each render keeps its input as last-payload.json in the private cache" {
    payload='{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/b"}}'
    run_statusline "$payload"
    [ "$(cat "$XDG_CACHE_HOME/super-status/last-payload.json")" = "$payload" ]
    [ -z "$(find "$XDG_CACHE_HOME/super-status" -name 'last-payload.json.*')" ]
}

# --- background agents --------------------------------------------------------

write_background_transcript() { # $1 = path
    python3 - "$1" <<'PY'
import json, sys, time
hour = time.strftime("%Y-%m-%dT%H:", time.gmtime(time.time() - 3600))
def launch(tool_id, desc):
    return [
      {"type": "assistant", "timestamp": hour + "00:00Z",
       "message": {"role": "assistant", "content": [
         {"type": "tool_use", "id": tool_id, "name": "Agent",
          "input": {"description": desc, "subagent_type": "reviewer", "run_in_background": True}}]}},
      {"type": "user", "timestamp": hour + "00:01Z",
       "toolUseResult": {"isAsync": True, "status": "async_launched", "agentId": "agent-" + tool_id},
       "message": {"role": "user", "content": [
         {"type": "tool_result", "tool_use_id": tool_id, "content": "launched"}]}},
    ]
rows = launch("t1", "Queue done") + launch("t2", "Attachment done") + launch("t3", "Still going") + launch("t4", "Fork done")
rows.append({"type": "queue-operation", "operation": "enqueue", "timestamp": hour + "05:00Z",
             "content": "<task-notification>\n<task-id>agent-t1</task-id>\n<tool-use-id>t1</tool-use-id>\n<status>completed</status>\n</task-notification>"})
rows.append({"type": "attachment", "timestamp": hour + "06:00Z",
             "attachment": {"type": "queued_command",
                            "prompt": "<task-notification>\n<task-id>agent-t2</task-id>\n<status>completed</status>\n</task-notification>"}})
rows.append({"type": "user", "timestamp": hour + "07:00Z", "origin": {"kind": "task-notification"},
             "message": {"role": "user",
                         "content": "<task-notification>\n<task-id>agent-t4</task-id>\n<status>completed</status>\n</task-notification>"}})
with open(sys.argv[1], "w") as f:
    for row in rows:
        f.write(json.dumps(row) + "\n")
PY
}

@test "a background agent leaves the agents line once its completion notice lands" {
    transcript="$BATS_TEST_TMPDIR/background.jsonl"
    write_background_transcript "$transcript"
    write_config '{"display":{"agents":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"b1\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    [ "$status" -eq 0 ]
    plain=$(strip_ansi "$output")
    [[ "$plain" == *"Still going"* ]] || false
    [[ "$plain" != *"Queue done"* ]] || false
    [[ "$plain" != *"Attachment done"* ]] || false
    [[ "$plain" != *"Fork done"* ]] || false
}

write_stop_transcript() { # $1 = path
    python3 - "$1" <<'PY'
import json, sys, time
hour = time.strftime("%Y-%m-%dT%H:", time.gmtime(time.time() - 3600))
def row(kind, block, result=None):
    out = {"type": kind, "timestamp": hour + "00:00Z", "message": {"role": kind, "content": [block]}}
    if result is not None:
        out["toolUseResult"] = result
    return out
def launch(tool_id, desc):
    return [row("assistant", {"type": "tool_use", "id": tool_id, "name": "Agent",
                              "input": {"description": desc, "run_in_background": True}}),
            row("user", {"type": "tool_result", "tool_use_id": tool_id, "content": "launched"},
                {"isAsync": True, "status": "async_launched", "agentId": "agent-" + tool_id})]
def stop(tool_id, task_id, block, result):
    return [row("assistant", {"type": "tool_use", "id": tool_id, "name": "TaskStop", "input": {"task_id": task_id}}),
            row("user", dict({"type": "tool_result", "tool_use_id": tool_id}, **block), result)]
rows = launch("t1", "Stopped by id") + launch("t2", "Stopped by name") + launch("t3", "Stop failed")
rows += stop("s1", "agent-t1", {"content": "stopped"}, None)
rows += stop("s2", "code-review", {"content": "stopped"}, {"message": "stopped", "task_id": "agent-t2"})
rows += stop("s3", "agent-t3", {"content": "cannot stop it", "is_error": True}, "Error: cannot stop it")
with open(sys.argv[1], "w") as f:
    for item in rows:
        f.write(json.dumps(item) + "\n")
PY
}

@test "a stopped background agent leaves the agents line, a failed stop keeps it" {
    transcript="$BATS_TEST_TMPDIR/stopped.jsonl"
    write_stop_transcript "$transcript"
    write_config '{"display":{"agents":true}}'
    run_statusline "{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"b2\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    [ "$status" -eq 0 ]
    plain=$(strip_ansi "$output")
    [[ "$plain" == *"Stop failed"* ]] || false
    [[ "$plain" != *"Stopped by id"* ]] || false
    [[ "$plain" != *"Stopped by name"* ]] || false
}

@test "an agent open for over 12 hours is hidden, even from an already cached transcript" {
    transcript="$BATS_TEST_TMPDIR/stale.jsonl"
    python3 - "$transcript" <<'PY'
import json, sys, time
with open(sys.argv[1], "w") as f:
    for tool_id, desc, hours in (("t1", "Crashed agent", 13), ("t2", "Long agent", 11)):
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - hours * 3600))
        f.write(json.dumps({"type": "assistant", "timestamp": stamp, "message": {"role": "assistant", "content": [
            {"type": "tool_use", "id": tool_id, "name": "Agent", "input": {"description": desc}}]}}) + "\n")
PY
    write_config '{"display":{"agents":true}}'
    payload="{\"model\":{\"display_name\":\"Opus\"},\"session_id\":\"b3\",\"transcript_path\":\"$transcript\",\"workspace\":{\"project_dir\":\"/a/b\"}}"
    run_statusline "$payload"
    plain=$(strip_ansi "$output")
    [[ "$plain" == *"Long agent"* ]] || false
    [[ "$plain" != *"Crashed agent"* ]] || false
    cache="$XDG_CACHE_HOME/super-status/transcript-cache/b3.txt"
    sed "s/^AGENT\(.\)[0-9]*\(.*Long agent\)/AGENT\1$(( $(date +%s) - 46800 ))\2/" "$cache" > "$cache.tmp" && mv "$cache.tmp" "$cache"
    run_statusline "$payload"
    [[ "$(strip_ansi "$output")" != *"Agents:"* ]] || false
}

# --- caution threshold --------------------------------------------------------

@test "usage_color turns yellow at the caution step only when one is set" {
    [ "$(usage_color 60 70 90)" = "$GREEN" ]
    [ "$(usage_color 60 70 90 "")" = "$GREEN" ]
    [ "$(usage_color 60 70 90 0)" = "$GREEN" ]
    [ "$(usage_color 49 70 90 50)" = "$GREEN" ]
    [ "$(usage_color 50 70 90 50)" = "$YELLOW" ]
    [ "$(usage_color 70 70 90 50)" = "$ORANGE" ]
    [ "$(usage_color 90 70 90 50)" = "$RED" ]
}

@test "the caution thresholds color the 5h and weekly bars" {
    reset=$(( $(date +%s) + 7200 ))
    payload="{\"model\":{\"display_name\":\"Opus\"},\"rate_limits\":{\"five_hour\":{\"used_percentage\":55,\"resets_at\":$reset},\"seven_day\":{\"used_percentage\":35,\"resets_at\":$reset}}}"
    run_statusline "$payload"
    [[ "$output" == *"${GREEN}55%"* ]] || false
    [[ "$output" == *"${GREEN}35%"* ]] || false
    write_config '{"thresholds":{"five_hour_caution":50,"seven_day_caution":30}}'
    run_statusline "$payload"
    [[ "$output" == *"${YELLOW}55%"* ]] || false
    [[ "$output" == *"${YELLOW}35%"* ]] || false
    [[ "$output" != *"CONFIG VALUE IGNORED"* ]] || false
}

# --- concurrent day ledger ------------------------------------------------------

@test "parallel sessions updating the day ledger all keep their row" {
    write_config '{"display":{"today":true}}'
    ledger="$XDG_CACHE_HOME/super-status/daily-cost/$(date +%Y-%m-%d).tsv"
    for round in 1 2 3; do
        for sid in a b c d e f; do
            printf '{"model":{"display_name":"Opus"},"session_id":"%s","workspace":{"project_dir":"/a/b"},"cost":{"total_cost_usd":%s}}' \
                "$sid" "$round" | bash "$SCRIPT" >/dev/null &
        done
        wait
    done
    [ "$(cut -f1 "$ledger" | sort -u | wc -l | tr -d ' ')" -eq 6 ]
    [ ! -d "$ledger.lock" ]
}

@test "a stale day-ledger lock left by a killed render is reclaimed" {
    write_config '{"display":{"today":true}}'
    ledger="$XDG_CACHE_HOME/super-status/daily-cost/$(date +%Y-%m-%d).tsv"
    mkdir -p "$ledger.lock"
    touch -t 202001010000 "$ledger.lock"
    run_statusline '{"model":{"display_name":"Opus"},"session_id":"s1","workspace":{"project_dir":"/a/b"},"cost":{"total_cost_usd":1}}'
    grep -q '^s1' "$ledger"
    [ ! -d "$ledger.lock" ]
}

# --- bounded stdin ----------------------------------------------------------------

@test "stdin arriving in slow chunks is read whole" {
    run bash -c '{ printf "{\"model\":"; sleep 0.3; printf "{\"display_name\":\"Opus\"}}\n"; } | bash "$1"' _ "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$(strip_ansi "$output")" == *"Opus"* ]] || false
}

@test "a writer that never closes stdin does not hold the render" {
    start=$SECONDS
    { printf '{"model":{"display_name":"Opus"}}\n'; sleep 6; } | bash "$SCRIPT" > "$BATS_TEST_TMPDIR/out" &
    renderer=$!
    while kill -0 "$renderer" 2>/dev/null && [ $(( SECONDS - start )) -lt 5 ]; do sleep 0.2; done
    [ $(( SECONDS - start )) -lt 5 ]
    [[ "$(strip_ansi "$(cat "$BATS_TEST_TMPDIR/out")")" == *"Opus"* ]] || false
}

@test "a symlinked config.json is followed" {
    mkdir -p "$BATS_TEST_TMPDIR/dotfiles"
    echo '{"display":{"model":false}}' > "$BATS_TEST_TMPDIR/dotfiles/config.json"
    ln -s "$BATS_TEST_TMPDIR/dotfiles/config.json" "$HOME/.claude/super-status/config.json" || skip "ln -s cannot create symlinks here"
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/parent/child"},"context_window":{"used_percentage":25}}'
    plain=$(strip_ansi "$output")
    [[ "$plain" != *"INVALID JSON"* ]]
    [[ "$plain" != *"Opus"* ]]
}

@test "an oversized config.json is rejected even through a symlink" {
    mkdir -p "$BATS_TEST_TMPDIR/dotfiles"
    head -c 300000 /dev/zero | tr '\0' ' ' > "$BATS_TEST_TMPDIR/dotfiles/config.json"
    ln -s "$BATS_TEST_TMPDIR/dotfiles/config.json" "$HOME/.claude/super-status/config.json" || skip "ln -s cannot create symlinks here"
    run_statusline '{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/a/parent/child"},"context_window":{"used_percentage":25}}'
    plain=$(strip_ansi "$output")
    [[ "$plain" == *"CONFIG IS INVALID JSON"* ]]
}

# --- API keys stay off curl's command line ----------------------------------

@test "API keys reach curl through stdin, never through its arguments" {
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    cat > "$BATS_TEST_TMPDIR/bin/curl" <<'SH'
#!/bin/sh
printf '%s\n' "$@" >> "$CURL_LOG.args"
case "$*" in *"--config -"*) cat >> "$CURL_LOG.stdin" ;; esac
case "$*" in
    *openrouter*) echo '{"data":{"total_credits":10,"total_usage":4}}' ;;
    *) echo '{"data":[],"has_more":false}' ;;
esac
SH
    chmod +x "$BATS_TEST_TMPDIR/bin/curl"
    export CURL_LOG="$BATS_TEST_TMPDIR/curl" PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    [ "$(anthropic_spend_usd "2026-09-01T00:00:00Z" "admin-FAKE")" = "0.0000" ]
    ANTHROPIC_BASE_URL=https://openrouter.ai/api OPENROUTER_API_KEY=router-FAKE \
        run_statusline '{"model":{"display_name":"Opus"},"session_id":"k","workspace":{"project_dir":"/a/b"}}'
    [[ "$(strip_ansi "$output")" == *'$6.00/$10.00'* ]] || false
    ! grep -q FAKE "$CURL_LOG.args" || false
    grep -qxF 'header = "x-api-key: admin-FAKE"' "$CURL_LOG.stdin"
    grep -qxF 'header = "Authorization: Bearer router-FAKE"' "$CURL_LOG.stdin"
}

@test "curl_header_config quotes the header and cannot be made to add options" {
    [ "$(curl_header_config $'k: a"b\\c\r\nurl = evil')" = 'header = "k: a\"b\\curl = evil"' ]
}
