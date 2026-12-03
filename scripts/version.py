#!/usr/bin/env python3
"""Synchronize Petrichor's version fields with the repository's VERSION file."""

import argparse
from contextlib import ExitStack
import fcntl
import os
from pathlib import Path
import re
import stat
import tempfile


ROOT = Path(__file__).resolve().parents[1]
VERSION_FILE = ROOT / "VERSION"
VERSION_PATTERN = rb"(?:0|[1-9][0-9]{0,4})(?:\.(?:0|[1-9][0-9]{0,4})){2}"
MAX_COMPONENT = 65534
BUMP_COMPONENTS = {"bump-major": 0, "bump-minor": 1, "bump-patch": 2}

# Each pattern covers the entire declaration and captures only its version value.
MANIFESTS = (
    (
        "Petrichor.xcodeproj/project.pbxproj",
        rb'^[ \t]*MARKETING_VERSION[ \t]*=[ \t]*(?P<quote>"?)(?P<version>[^"; \t\r\n]+)(?P=quote)[ \t]*;[ \t]*\r?$',
        2,
    ),
    (
        "Utilities/Constants.swift",
        rb'^[ \t]*static[ \t]+let[ \t]+appVersion[ \t]*=[ \t]*"(?P<version>[^"\r\n]*)"[ \t]*\r?$',
        1,
    ),
    (
        "website/hugo.toml",
        rb"""^[ \t]*version[ \t]*=[ \t]*(?P<quote>['"])(?P<version>[^'"\r\n]*)(?P=quote)[ \t]*\r?$""",
        1,
    ),
)


def parse_version(version, source):
    if not re.fullmatch(VERSION_PATTERN, version):
        raise ValueError(f"{source}: expected a major.minor.patch version")
    components = [int(component) for component in version.split(b".")]
    if max(components) > MAX_COMPONENT:
        raise ValueError(f"{source}: version components must be at most {MAX_COMPONENT}")
    return components


def manifest_contents(path, pattern, count, target):
    original = path.read_bytes()
    matches = list(re.finditer(pattern, original, re.MULTILINE))
    if len(matches) != count:
        raise ValueError(f"{path.relative_to(ROOT)}: expected {count} version declaration(s), found {len(matches)}")
    for match in matches:
        parse_version(match["version"], path.relative_to(ROOT))

    updated = original
    for match in reversed(matches):
        start, end = match.span("version")
        updated = updated[:start] + target + updated[end:]
    return original, updated


def stage_file(path, contents, mode, cleanup):
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=f".{path.name}.", delete=False) as file:
        staged = Path(file.name)
        cleanup.callback(staged.unlink, missing_ok=True)
        file.write(contents)
        file.flush()
        os.fchmod(file.fileno(), mode)
    return staged


def write_changes(changes):
    with ExitStack() as cleanup:
        staged = []
        for path, original, updated in changes:
            if original != updated:
                mode = stat.S_IMODE(path.stat().st_mode)
                backup = stage_file(path, original, mode, cleanup)
                replacement = stage_file(path, updated, mode, cleanup)
                staged.append((path, backup, replacement))

        replaced = []
        try:
            for path, backup, replacement in staged:
                os.replace(replacement, path)
                replaced.append((path, backup))
        except (OSError, KeyboardInterrupt):
            for path, backup in reversed(replaced):
                os.replace(backup, path)
            raise


def run(command):
    original = VERSION_FILE.read_bytes()
    version = original.rstrip(b"\r\n")
    newline = original[len(version):]
    if newline not in (b"", b"\n", b"\r\n"):
        raise ValueError("VERSION: expected one line")
    components = parse_version(version, "VERSION")
    if command == "get":
        print(version.decode("ascii"))
        return

    target = version
    if command in BUMP_COMPONENTS:
        index = BUMP_COMPONENTS[command]
        components[index] += 1
        components[index + 1:] = [0] * (2 - index)
        target = ".".join(map(str, components)).encode("ascii")
        parse_version(target, "VERSION")

    changes = []
    for filename, pattern, count in MANIFESTS:
        path = ROOT / filename
        before, after = manifest_contents(path, pattern, count, target)
        changes.append((path, before, after))
    if command == "check":
        mismatches = [str(path.relative_to(ROOT)) for path, before, after in changes if before != after]
        if mismatches:
            raise ValueError(f"VERSION differs from {', '.join(mismatches)}. Run ./scripts/version.py sync.")
        return

    changes.append((VERSION_FILE, original, target + newline))
    write_changes(changes)
    if command in BUMP_COMPONENTS:
        print(target.decode("ascii"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("get", "check", "sync", *BUMP_COMPONENTS))
    args = parser.parse_args()
    try:
        # A lock on the directory remains valid when VERSION is atomically replaced.
        directory = os.open(ROOT, os.O_RDONLY)
        try:
            mode = fcntl.LOCK_SH if args.command in ("get", "check") else fcntl.LOCK_EX
            fcntl.flock(directory, mode)
            run(args.command)
        finally:
            os.close(directory)
    except (OSError, ValueError) as error:
        parser.exit(1, f"Error: {error}\n")


if __name__ == "__main__":
    main()
