#!/usr/bin/env python3
"""Physical Skill Cold-Archiver (zero external dependencies).

Moves non-core skill symlinks out of ~/.gemini/config/skills/ into
~/.gemini/config/skills-archive/ so overlapping or rarely used skills
do not consume always-on system-prompt tokens or hijack routing.

Defaults to --dry-run so nothing is moved unless --apply is passed.
"""
from __future__ import annotations

import argparse
import shutil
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


def main() -> int:
    parser = argparse.ArgumentParser(description="Archive non-core skill symlinks to save context tokens.")
    parser.add_argument(
        "--skills-dir",
        default=str(Path.home() / ".gemini" / "config" / "skills"),
        help="Active skills directory (default: ~/.gemini/config/skills)",
    )
    parser.add_argument(
        "--archive-dir",
        default=str(Path.home() / ".gemini" / "config" / "skills-archive"),
        help="Cold archive directory (default: ~/.gemini/config/skills-archive)",
    )
    parser.add_argument(
        "--keep",
        default="",
        help="Comma-separated extra skill names to keep active",
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="Actually move symlinks (default is dry-run preview)",
    )
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    keep = set(DEFAULT_CORE_SKILLS)
    if (repo_root / "skills").is_dir():
        keep.update(p.name for p in (repo_root / "skills").iterdir() if (p / "SKILL.md").is_file())
    if args.keep:
        keep.update(x.strip() for x in args.keep.split(",") if x.strip())

    skills_dir = Path(args.skills_dir).expanduser()
    archive_dir = Path(args.archive_dir).expanduser()
    if not skills_dir.is_dir():
        print(f"Skills directory does not exist: {skills_dir}")
        return 0

    to_archive = [
        item for item in sorted(skills_dir.iterdir())
        if not item.name.startswith(".") and item.is_symlink() and item.name not in keep
    ]

    if not to_archive:
        print(f"✓ Clean: all symlinks in {skills_dir} are in the active allowlist ({len(keep)} allowed).")
        return 0

    if not args.apply:
        print(f"[dry-run] Would archive {len(to_archive)} non-core skill symlink(s) -> {archive_dir}:")
        for item in to_archive:
            print(f"  - {item.name}")
        print("Pass --apply to move them.")
        return 0

    archive_dir.mkdir(parents=True, exist_ok=True)
    for item in to_archive:
        dest = archive_dir / item.name
        if dest.exists() or dest.is_symlink():
            dest.unlink()
        shutil.move(str(item), str(dest))
        print(f"  → Archived: {item.name}")
    print(f"✅ Archived {len(to_archive)} skill symlink(s) to {archive_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
