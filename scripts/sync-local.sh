#!/usr/bin/env bash
# Copies the committed statusline.sh, doctor.sh and commands/*.md into the live
# install under ${CLAUDE_CONFIG_DIR:-~/.claude}, so what is in use always matches
# the repo's HEAD. Run by the post-commit, post-merge and post-rewrite git hooks;
# safe to run by hand.
#
# Reads from HEAD, not the working tree, so uncommitted edits never go live.
# Each file is replaced with an atomic rename: Claude Code runs statusline.sh
# every couple of seconds and must never read a half-written file.
# Slash commands sync only where commands/super-status already exists: a plugin
# install serves its own copies, and creating the folder would duplicate them.
# A command deleted from the repo is not deleted from the install.
# settings.json is left alone — run install.sh once for the initial wiring.
set -uo pipefail

repo_root="$(git rev-parse --show-toplevel)" || exit 0
config_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
dest_dir="$config_dir/super-status"
commands_dir="$config_dir/commands/super-status"
[ -d "$dest_dir" ] || exit 0

synced=()
sync_file() { # $1 = path in HEAD, $2 = destination folder, $3 = file mode
  local name="${1##*/}"
  local tmp="$2/.$name.sync.$$"
  git -C "$repo_root" show "HEAD:$1" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return; }
  if cmp -s "$tmp" "$2/$name"; then
    rm -f "$tmp"
    return
  fi
  chmod "$3" "$tmp"
  mv -f "$tmp" "$2/$name"
  synced+=("$1")
}

for file in statusline.sh doctor.sh; do
  sync_file "$file" "$dest_dir" 755
done

if [ -d "$commands_dir" ]; then
  while IFS= read -r file; do
    case "$file" in *.md) sync_file "$file" "$commands_dir" 644 ;; esac
  done < <(git -C "$repo_root" ls-tree --name-only HEAD commands/)
fi

[ "${#synced[@]}" -gt 0 ] && echo "🔄 Synced ${synced[*]} to $config_dir"
exit 0
