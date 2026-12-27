#!/usr/bin/env python3
"""Physical Skill Cold-Archiver (zero external dependencies).

Moves non-core skill symlinks out of active CLI discovery directories
(`~/.gemini/config/skills`, `~/.claude/skills`, `${CODEX_HOME:-~/.codex}/skills`)
into sibling `skills-archive/` directories so overlapping or low-frequency skills
consume zero always-on system-prompt tokens.

Only moves symlinks by default (never moves a real directory referenced by other CLIs,
and never destroys pre-existing non-symlink archive directories).
Defaults to --dry-run so nothing is moved unless --apply is passed.
"""
from __future__ import annotations

import argparse
import os
import shutil
import time
from pathlib import Path

DEFAULT_CORE_SKILLS = {
    "brainstorming",
    "grilling",
    "writing-plans",
    "test-driven-development",
    "systematic-debugging",
    "subagent-driven-development",
    "code-review",
    "receiving-code-review",
    "ponytail",
    "research",
    "pr",
}


def collect_candidates(skills_dir: Path, keep: set[str], include_dirs: bool) -> list[Path]:
    if not skills_dir.is_dir():
        return []
    candidates: list[Path] = []
    for item in sorted(skills_dir.iterdir()):
        if item.name.startswith(".") or item.name in keep:
            continue
        if item.is_symlink():
            candidates.append(item)
        elif include_dirs and item.is_dir() and (item / "SKILL.md").is_file():
            candidates.append(item)
    return candidates


def process_target(label: str, skills_dir: Path, archive_dir: Path, keep: set[str], include_dirs: bool, apply: bool) -> int:
    if not skills_dir.is_dir():
        print(f"[{label}] Skills directory does not exist: {skills_dir}")
        return 0

    to_archive = collect_candidates(skills_dir, keep, include_dirs)
    if not to_archive:
        print(f"✓ [{label}] Clean: all active skills in {skills_dir} are in the allowlist ({len(keep)} allowed).")
        return 0

    if not apply:
        print(f"[dry-run][{label}] Would archive {len(to_archive)} non-core skill(s) -> {archive_dir}:")
        for item in to_archive:
            print(f"  - {item.name}")
        return len(to_archive)

    archive_dir.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y%m%d-%H%M%S")
    for src in to_archive:
        dest = archive_dir / src.name
        if dest.is_symlink():
            dest.unlink()
        elif dest.exists():
            # Preserve any pre-existing real file/directory in archive rather than deleting it
            backup_dest = archive_dir / f"{src.name}.bak-{stamp}"
            shutil.move(str(dest), str(backup_dest))
        shutil.move(str(src), str(dest))
        print(f"  → [{label}] Archived: {src.name}")
    print(f"✅ [{label}] Archived {len(to_archive)} skill(s) to {archive_dir}")
    return len(to_archive)


def main() -> int:
    parser = argparse.ArgumentParser(description="Archive non-core skill symlinks across CLIs to save context tokens.")
    parser.add_argument(
        "--cli",
        choices=["agy", "claude", "codex", "all"],
        default="agy",
        help="Target CLI(s) when --skills-dir is not explicitly set (default: agy; use 'all' for all 3 CLIs)",
    )
    parser.add_argument(
        "--skills-dir",
        default="",
        help="Explicit active skills directory override",
    )
    parser.add_argument(
        "--archive-dir",
        default="",
        help="Explicit cold archive directory override",
    )
    parser.add_argument(
        "--keep",
        default="",
        help="Comma-separated extra skill names to keep active",
    )
    parser.add_argument(
        "--include-dirs",
        action="store_true",
        help="Also archive non-symlink top-level skill directories",
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="Actually move skills (default is dry-run preview)",
    )
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    keep = set(DEFAULT_CORE_SKILLS)
    if (repo_root / "skills").is_dir():
        keep.update(p.name for p in (repo_root / "skills").iterdir() if (p / "SKILL.md").is_file())
    if args.keep:
        keep.update(x.strip() for x in args.keep.split(",") if x.strip())

    home = Path.home()
    codex_home = Path(os.environ.get("CODEX_HOME", str(home / ".codex"))).expanduser()

    if args.skills_dir:
        s_dir = Path(args.skills_dir).expanduser()
        a_dir = Path(args.archive_dir).expanduser() if args.archive_dir else s_dir.parent / "skills-archive"
        targets = [("custom", s_dir, a_dir)]
    else:
        preset = {
            "agy": ("agy", home / ".gemini" / "config" / "skills", home / ".gemini" / "config" / "skills-archive"),
            "claude": ("claude", home / ".claude" / "skills", home / ".claude" / "skills-archive"),
            "codex": ("codex", codex_home / "skills", codex_home / "skills-archive"),
        }
        targets = list(preset.values()) if args.cli == "all" else [preset[args.cli]]

    total = 0
    for label, s_dir, a_dir in targets:
        total += process_target(label, s_dir, a_dir, keep, args.include_dirs, args.apply)
    if total > 0 and not args.apply:
        print("Pass --apply to move them.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
