#!/usr/bin/env python3
""":"
exec python3 "$0" "$@"
":"""
# The opening string also lets Bash invoke this Python entry point.

import argparse
import fcntl
import os
from pathlib import Path
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "build" / "installers"


def main():
    parser = argparse.ArgumentParser(description="Package Petrichor as an unsigned macOS DMG in build/installers/.")
    architectures = parser.add_mutually_exclusive_group()
    architectures.add_argument("--universal", dest="arch", action="store_const", const="--universal",
                               help="Build for both Apple Silicon and Intel")
    architectures.add_argument("--arm-only", dest="arch", action="store_const", const="--arm-only",
                               help="Build for Apple Silicon")
    architectures.add_argument("--intel-only", dest="arch", action="store_const", const="--intel-only",
                               help="Build for Intel")
    parser.add_argument("--no-check", action="store_true", help="Skip the version consistency check")
    parser.add_argument("--verbose", action="store_true", help="Show full Xcode build output")
    args = parser.parse_args()

    command = [str(ROOT / "scripts" / "build-installer.sh"), "--local", "--output-dir", str(OUTPUT)]
    if args.arch:
        command.append(args.arch)
    if args.no_check:
        command.append("--no-check")
    if args.verbose:
        command.append("--verbose")

    try:
        OUTPUT.mkdir(parents=True, exist_ok=True)
        directory = os.open(OUTPUT, os.O_RDONLY)
        try:
            # A repeated build publishes the DMG and checksum under the same names.
            fcntl.flock(directory, fcntl.LOCK_EX)
            return subprocess.call(command, cwd=ROOT)
        finally:
            os.close(directory)
    except OSError as error:
        parser.exit(1, f"Error: {error}\n")


if __name__ == "__main__":
    sys.exit(main())
