#!/usr/bin/env bash
# Download, SHA-256 verify, and patch pinned third-party skill suites from codex/skills.lock
# into ${CODEX_HOME:-~/.codex}/skills/ (backing up any replaced directories).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
target="${CODEX_HOME:-$HOME/.codex}"
mkdir -p "$target/skills" "$target/backups"
target="$(cd "$target" && pwd)"

sha256_verify() {
  local expected="$1" file="$2"
  if command -v shasum >/dev/null 2>&1; then
    printf '%s  %s\n' "$expected" "$file" | shasum -a 256 -c -
  else
    printf '%s  %s\n' "$expected" "$file" | sha256sum -c -
  fi
}

stage="$(mktemp -d "$target/.dotagents-stage.XXXXXX")"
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
  dest="$target/skills/$name"
  if [[ -e "$dest" || -L "$dest" ]]; then
    if [[ -z "$backup" ]]; then
      backup="$(mktemp -d "$target/backups/dotagents.XXXXXX")"
      echo "📦 Backing up existing skills to $backup"
    fi
    mv "$dest" "$backup/$name"
  fi
  mv "$stage/$name" "$dest"
  echo "✓ Installed locked skill suite: $dest"
done
