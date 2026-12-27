#!/usr/bin/env bash
# Sync core.md (single source of truth for shared cross-CLI rules) into all three global constitutions.
# Usage: scripts/sync-core.sh           write synced blocks
#        scripts/sync-core.sh --check   verify zero drift (exits 1 on mismatch; used by pre-commit)
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
mode="${1:-write}"
targets=(agy/AGENTS.md CLAUDE.md codex/AGENTS.md)
begin='<!-- CORE:BEGIN managed by core.md via scripts/sync-core.sh; do not edit inline -->'
end='<!-- CORE:END -->'

drift=0
for t in "${targets[@]}"; do
  file="$here/$t"
  grep -qxF "$begin" "$file" && grep -qxF "$end" "$file" || { echo "❌ $t is missing CORE markers" >&2; exit 2; }
  new="$(awk -v b="$begin" -v e="$end" -v core="$here/core.md" '
    $0 == b { print; while ((getline line < core) > 0) print line; skip = 1; next }
    $0 == e { skip = 0 }
    !skip { print }' "$file")"
  if [ "$new" != "$(cat "$file")" ]; then
    if [ "$mode" = --check ]; then
      echo "❌ $t drifted from core.md: run scripts/sync-core.sh" >&2
      drift=1
    else
      printf '%s\n' "$new" > "$file"
      echo "✓ Synced: $t"
    fi
  fi
done
[ "$mode" = --check ] && [ "$drift" = 0 ] && echo "✅ All 3 CLI constitutions match core.md"
exit "$drift"
