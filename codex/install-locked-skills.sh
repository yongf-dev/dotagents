#!/usr/bin/env bash
# Download, SHA-256 verify, and patch pinned third-party skill suites from codex/skills.lock
# into an immutable shared store (${DOTAGENTS_SKILL_STORE:-~/.dotagents-cache/locked-skills}),
# then broadcast flat leaf-skill symlinks to Codex (~/.codex/skills/), Antigravity (~/.gemini/config/skills/),
# and Claude Code (~/.claude/skills/) so archiving a skill on any CLI never breaks symlinks on another.
#
# Usage:
#   ./codex/install-locked-skills.sh               Install store + symlink leaf skills across all 3 CLIs
#   ./codex/install-locked-skills.sh --codex-only  Symlink leaf skills only into ${CODEX_HOME:-~/.codex}/skills/
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
codex_only=0
for arg in "$@"; do
  case "$arg" in
    --codex-only) codex_only=1 ;;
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

store="${DOTAGENTS_SKILL_STORE:-$HOME/.dotagents-cache/locked-skills}"
mkdir -p "$store" "$store/backups"
store="$(cd "$store" && pwd)"

sha256_verify() {
  local expected="$1" file="$2"
  if command -v shasum >/dev/null 2>&1; then
    printf '%s  %s\n' "$expected" "$file" | shasum -a 256 -c -
  else
    printf '%s  %s\n' "$expected" "$file" | sha256sum -c -
  fi
}

stage="$(mktemp -d "$store/.dotagents-stage.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

while read -r name repo tag archive hash; do
  [[ -z "${name:-}" || "$name" == \#* ]] && continue
  echo "↓ Fetching $repo@$tag ($name)..."
  curl --fail --silent --show-error --location \
    "https://codeload.github.com/$repo/tar.gz/refs/tags/$tag" -o "$stage/$name.tar.gz"
  sha256_verify "$hash" "$stage/$name.tar.gz"
  tar -xzf "$stage/$name.tar.gz" -C "$stage" "$archive/skills"
  mv "$stage/$archive/skills" "$stage/$name"
  [[ -n "$(find "$stage/$name" -name SKILL.md -print -quit)" ]]
done < "$here/skills.lock"

if [[ -d "$stage/ponytail" && -f "$here/patches/ponytail-codex.patch" ]]; then
  patch --batch -d "$stage/ponytail" -p1 < "$here/patches/ponytail-codex.patch"
  rm -f "$stage/ponytail/plugin.json"
fi

backup=""
for name in superpowers grill-me ponytail; do
  [[ -d "$stage/$name" ]] || continue
  dest="$store/$name"
  if [[ -e "$dest" || -L "$dest" ]]; then
    if [[ -z "$backup" ]]; then
      backup="$(mktemp -d "$store/backups/dotagents.XXXXXX")"
      echo "📦 Backing up previous locked store to $backup"
    fi
    mv "$dest" "$backup/$name"
  fi
  mv "$stage/$name" "$dest"
  echo "✓ Unpacked locked skill suite: $dest"
done

stamp="$(date +%Y%m%d-%H%M%S)"
flat_backup="$HOME/.dotagents-backups/$stamp"
codex_root="${CODEX_HOME:-$HOME/.codex}"

targets=("codex:$codex_root/skills:$codex_root/skills-archive")
if [[ "$codex_only" -eq 0 ]]; then
  targets+=(
    "agy:$HOME/.gemini/config/skills:$HOME/.gemini/config/skills-archive"
    "claude:$HOME/.claude/skills:$HOME/.claude/skills-archive"
  )
fi

link_flat_skill() {
  local src="$1" label="$2" root_dir="$3" arch_dir="$4" skill_name
  skill_name="$(basename "$src")"
  mkdir -p "$root_dir"
  # Respect skills already cold-archived by skill-archive.py
  if [[ -e "$arch_dir/$skill_name" || -L "$arch_dir/$skill_name" ]]; then
    return 0
  fi
  local link_dest="$root_dir/$skill_name"
  if [[ -L "$link_dest" && "$(readlink "$link_dest")" == "$src" ]]; then
    return 0
  fi
  if [[ -e "$link_dest" && ! -L "$link_dest" ]]; then
    mkdir -p "$flat_backup"
    mv "$link_dest" "$flat_backup/${label}-${skill_name}"
  fi
  ln -sfn "$src" "$link_dest"
}

leaf_count=0
for name in superpowers grill-me ponytail; do
  suite_dir="$store/$name"
  [[ -d "$suite_dir" ]] || continue
  # Clean up any legacy nested suite directory inside codex/skills/ after repointing any external symlinks referencing it
  legacy_suite="$codex_root/skills/$name"
  if [[ -d "$legacy_suite" && ! -L "$legacy_suite" && ! -f "$legacy_suite/SKILL.md" ]]; then
    legacy_real="$(cd "$legacy_suite" && pwd -P)"
    unmapped=0
    for ext_dir in "$HOME/.gemini/config/skills" "$HOME/.gemini/config/skills-archive" "$HOME/.claude/skills" "$HOME/.claude/skills-archive"; do
      [[ -d "$ext_dir" ]] || continue
      for ext_link in "$ext_dir"/*; do
        [[ -L "$ext_link" ]] || continue
        resolved_tgt="$(cd "$(dirname "$ext_link")" && cd "$(readlink "$ext_link")" 2>/dev/null && pwd -P || true)"
        if [[ "$resolved_tgt" == "$legacy_real/"* ]]; then
          rel_sub="${resolved_tgt#$legacy_real/}"
          if [[ -d "$suite_dir/$rel_sub" ]]; then
            ln -sfn "$suite_dir/$rel_sub" "$ext_link"
          else
            unmapped=1
          fi
        fi
      done
    done
    if [[ "$unmapped" -eq 0 ]]; then
      mkdir -p "$flat_backup"
      mv "$legacy_suite" "$flat_backup/codex-suite-$name"
    fi
  fi
  while IFS= read -r skill_md; do
    [[ -n "$skill_md" ]] || continue
    leaf_dir="$(dirname "$skill_md")"
    for t in "${targets[@]}"; do
      IFS=':' read -r t_label t_skills t_arch <<< "$t"
      link_flat_skill "$leaf_dir" "$t_label" "$t_skills" "$t_arch"
    done
    leaf_count=$((leaf_count + 1))
  done < <(find "$suite_dir" -name SKILL.md | LC_ALL=C sort)
done

echo "✓ Broadcast $leaf_count locked leaf skill(s) as symlinks across ${#targets[@]} CLI(s)"
