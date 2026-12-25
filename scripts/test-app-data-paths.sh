#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

for id in iuxt.Rabbit iuxt.Rabbit.debug; do
    grep -Fq "PRODUCT_BUNDLE_IDENTIFIER = $id;" Rabbit.xcodeproj/project.pbxproj ||
        { echo "Missing Rabbit bundle ID $id" >&2; exit 1; }
done

cat > "$tmpdir/main.swift" <<'SWIFT'
import Foundation

let support = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let files = FileManager.default
precondition(About.bundleIdentifier == "iuxt.Rabbit")
for debug in [false, true] {
    let id = About.bundleIdentifier + (debug ? ".debug" : "")
    let preferred = support.appendingPathComponent(debug ? "Rabbit Dev/rabbit-debug.db" : "Rabbit/rabbit.db")
    let old = support.appendingPathComponent(debug ? "org.Petrichor.debug" : "org.Petrichor")
        .appendingPathComponent(debug ? "petrichor-debug.db" : "petrichor.db")
    func paths() -> AppDataPaths { AppDataPaths(support: support, bundleID: id) }
    precondition(paths().database == preferred)
    try files.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: old)
    precondition(paths().database == old)
    precondition(paths().directory == old.deletingLastPathComponent())
    try files.createDirectory(at: preferred.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: preferred)
    precondition(paths().database == preferred)
    precondition(files.fileExists(atPath: old.path))
}
print("New and existing library path checks passed")
SWIFT

sed -n '/^enum About {/,/^}/p' Utilities/Constants.swift > "$tmpdir/About.swift"
swiftc "$tmpdir/About.swift" Utilities/AppDataPaths.swift "$tmpdir/main.swift" -o "$tmpdir/paths"
"$tmpdir/paths" "$tmpdir"
