#!/usr/bin/env bash
# Unified Multi-CLI Installer (Antigravity + Claude Code + Codex)
# Safely symlinks global constitutions, shared skills/*, ~/.ai-memory, and global gitignore rules.
# Never modifies your CLI settings.json or API keys. Any pre-existing files are backed up first.
#
# Usage:
#   ./install.sh                    Link rules, skills/*, ~/.ai-memory, and global gitignore entries
#   ./install.sh --dry-run          Preview every symlink/backup/gitignore action without touching disk
#   ./install.sh --with-hooks       Also set global git core.hooksPath (only if not already set)
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
stamp="$(date +%Y%m%d-%H%M%S)"
backup_root="$HOME/.dotagents-backups/$stamp"
dry_run=0
with_hooks=0

for arg in "$@"; do
  case "$arg" in
    --dry-run) dry_run=1 ;;
    --with-hooks) with_hooks=1 ;;
    -h|--help)
      sed -n '2,9s/^# \{0,1\}//p' "$0"
      exit 0
      ;;
    *)
      echo "❌ Unknown argument: $arg (use --help)" >&2
      exit 2
      ;;
  esac
done

safe_link() {
  local src="$1" dest="$2" label="$3"
  if [[ -L "$dest" && "$(readlink "$dest")" == "$src" ]]; then
    echo "  = $label already linked ($dest)"
    return 0
  fi
  if [[ "$dry_run" -eq 1 ]]; then
    if [[ -e "$dest" || -L "$dest" ]]; then
      echo "  [dry-run] backup $dest -> $backup_root/ and link -> $src"
    else
      echo "  [dry-run] link $dest -> $src"
    fi
    return 0
  fi
  mkdir -p "$(dirname "$dest")"
  if [[ -e "$dest" || -L "$dest" ]]; then
    mkdir -p "$backup_root"
    local flat_name
    flat_name="$(printf '%s' "${dest#$HOME/}" | tr '/' '__')"
    mv "$dest" "$backup_root/$flat_name"
    echo "  📦 Backed up $dest -> $backup_root/$flat_name"
  fi
  ln -sfn "$src" "$dest"
  echo "  ✓ Linked $label: $dest -> $src"
}

ensure_global_gitignore() {
  local excludes_raw excludes_file xdg_ignore
  excludes_raw="$(git config --global --get core.excludesfile 2>/dev/null || true)"
  xdg_ignore="${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore"
  if [[ -z "$excludes_raw" ]]; then
    # Use Git's native XDG default global ignore path so any pre-existing XDG rules are preserved
    excludes_file="$xdg_ignore"
  else
    excludes_file="${excludes_raw/#\~/$HOME}"
  fi

  local entry
  for entry in ".ai-memory.md" ".githooks/post-commit" ".husky/post-commit"; do
    if [[ -f "$excludes_file" ]] && grep -qxF "$entry" "$excludes_file"; then
      echo "  = Global gitignore already contains '$entry' ($excludes_file)"
    elif [[ "$dry_run" -eq 1 ]]; then
      echo "  [dry-run] append '$entry' to $excludes_file"
    else
      mkdir -p "$(dirname "$excludes_file")"
      touch "$excludes_file"
      printf '%s\n' "$entry" >> "$excludes_file"
      echo "  ✓ Added '$entry' to global gitignore ($excludes_file)"
    fi
  done
}

echo "▶ 1. Checking CORE block consistency across 3 CLI constitutions..."
bash "$here/scripts/sync-core.sh" --check

echo "▶ 2. Linking global CLI constitutions & shared memory..."
claude_root="$HOME/.claude"
agy_root="$HOME/.gemini/config"
codex_root="${CODEX_HOME:-$HOME/.codex}"

safe_link "$here/agy/AGENTS.md"   "$agy_root/AGENTS.md"    "Antigravity AGENTS.md"
safe_link "$here/CLAUDE.md"       "$claude_root/CLAUDE.md" "Claude Code CLAUDE.md"
safe_link "$here/codex/AGENTS.md" "$codex_root/AGENTS.md"  "Codex AGENTS.md"
safe_link "$here/memory"          "$HOME/.ai-memory"       "Shared memory (~/.ai-memory)"

echo "▶ 3. Ensuring global Git ignore rules (.ai-memory.md & post-commit symlinks)..."
ensure_global_gitignore

echo "▶ 4. Broadcasting custom skills (skills/*) across all 3 CLIs..."
if [[ -d "$here/skills" ]]; then
  for skill_dir in "$here/skills"/*; do
    [[ -d "$skill_dir" && -f "$skill_dir/SKILL.md" ]] || continue
    skill_name="$(basename "$skill_dir")"
    safe_link "$skill_dir" "$agy_root/skills/$skill_name"    "Skill [$skill_name -> agy]"
    safe_link "$skill_dir" "$claude_root/skills/$skill_name" "Skill [$skill_name -> claude]"
    safe_link "$skill_dir" "$codex_root/skills/$skill_name"  "Skill [$skill_name -> codex]"
  done
fi

if [[ "$dry_run" -eq 0 ]]; then
  git -C "$here" config core.hooksPath .githooks
  if [[ "$with_hooks" -eq 1 ]]; then
    cur_hooks="$(git config --global --get core.hooksPath || true)"
    if [[ -z "$cur_hooks" ]]; then
      git config --global core.hooksPath "$here/hooks"
      echo "  ✓ Enabled global git core.hooksPath -> $here/hooks"
    elif [[ "$cur_hooks" != "$here/hooks" ]]; then
      echo "  ℹ️  Global core.hooksPath is already set to '$cur_hooks' (left untouched)."
    fi
  fi
fi

echo "✅ Done."
