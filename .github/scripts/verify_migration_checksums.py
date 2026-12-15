#!/usr/bin/env python3
"""Migration immutability guard.

SQLx stores a SHA-384 of every applied migration and refuses to start when a
file's bytes change (VersionMismatch). Production broke that way on
2026-12-14 after a comment-only edit to eight applied migrations. This guard
fails CI when:

1. a migration listed in services/backend/migration-checksums.sha384 is
   missing or its bytes differ (any change, comments and line endings
   included);
2. a migration file is not listed in the manifest (new migrations are added
   by appending their line); or
3. with --base REF (pull requests), an existing migration file of any kind
   (.up.sql, .down.sql or .sql) was modified, renamed or deleted relative to
   REF, or a manifest line was changed or removed.

Run from the repository root:
    python3 .github/scripts/verify_migration_checksums.py [--base origin/main]
"""

import argparse
import hashlib
import pathlib
import subprocess
import sys

MIGRATIONS = pathlib.Path("services/backend/migrations")
MANIFEST = pathlib.Path("services/backend/migration-checksums.sha384")


def read_manifest(text):
    entries = {}
    for number, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        digest, _, name = line.partition("  ")
        if len(digest) != 96 or not name:
            raise SystemExit(f"{MANIFEST}:{number}: malformed line: {line!r}")
        if name in entries:
            raise SystemExit(f"{MANIFEST}:{number}: duplicate entry for {name}")
        entries[name] = digest
    return entries


def is_up_migration(name):
    return name.endswith(".up.sql") or (name.endswith(".sql") and not name.endswith(".down.sql"))


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", help="git ref to compare against (pull requests)")
    args = parser.parse_args()

    errors = []
    manifest = read_manifest(MANIFEST.read_text(encoding="utf-8"))
    files = {p.name: p for p in MIGRATIONS.iterdir() if p.is_file()}

    for name, digest in manifest.items():
        path = files.get(name)
        if path is None:
            errors.append(f"{name}: listed in the manifest but missing (applied migrations must never be removed)")
            continue
        actual = hashlib.sha384(path.read_bytes()).hexdigest()
        if actual != digest:
            errors.append(
                f"{name}: content changed (sha384 {actual[:16]}..., expected {digest[:16]}...). "
                "Applied migrations are immutable, comments included; restore the original bytes "
                "and put the change in a new migration."
            )

    for name in sorted(files):
        if is_up_migration(name) and name not in manifest:
            digest = hashlib.sha384(files[name].read_bytes()).hexdigest()
            errors.append(f"{name}: not in the manifest. If it is a new migration, append:\n    {digest}  {name}")

    if args.base:
        try:
            base_manifest = read_manifest(git("show", f"{args.base}:{MANIFEST.as_posix()}"))
        except subprocess.CalledProcessError:
            base_manifest = {}
        changed = git("diff", "--name-status", "--no-renames", f"{args.base}...HEAD", "--", str(MIGRATIONS))
        for line in changed.splitlines():
            status, _, path = line.partition("\t")
            if status == "A":
                continue
            name = pathlib.PurePosixPath(path).name
            # The one allowed change: restoring a migration to the bytes the
            # manifest records (as production applied them).
            restored = (
                status == "M"
                and name in files
                and manifest.get(name) == hashlib.sha384(files[name].read_bytes()).hexdigest()
                and base_manifest.get(name) in (None, manifest.get(name))
            )
            if not restored:
                errors.append(f"{path}: {status} relative to {args.base}; existing migration files may only be added, never changed")
        for name, digest in base_manifest.items():
            if manifest.get(name) != digest:
                errors.append(f"{MANIFEST}: the line for {name} was changed or removed; manifest lines are append-only")

    if errors:
        print("Migration immutability check FAILED:", file=sys.stderr)
        for error in errors:
            print(f"  - {error}", file=sys.stderr)
        return 1
    print(f"Migration immutability check passed: {len(manifest)} migrations match their recorded SHA-384.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
