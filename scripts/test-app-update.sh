#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/rabbit-update.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# Run only the notes step against a disposable history. Never publish or build a DMG.
cd "$tmp"
git init -q
git config user.name Test
git config user.email test@example.invalid
git config commit.gpgsign false
git config tag.gpgsign false
git commit --allow-empty -qm "Previous change"
git tag 3.0.9
git commit --allow-empty -qm "Fix playback"
git tag 3.0.10-beta
git commit --allow-empty -qm "改进歌词显示"
git commit --allow-empty -qm "Bump version to 3.0.10"
mkdir -p .github/scripts
cp "$root/.github/scripts/changelog.py" .github/scripts/
ruby -ryaml -e '
  steps = YAML.load_file(ARGV[0]).fetch("jobs").fetch("build-and-release").fetch("steps")
  puts steps.find { |step| step["name"] == "Prepare release notes" }.fetch("run")
' "$root/.github/workflows/release.yml" > prepare.sh
export GITHUB_SHA="$(git rev-parse HEAD)" VERSION=3.0.10 DMG_PATH=Rabbit-3.0.10-Universal-local.dmg
echo 'test-checksum' > "$DMG_PATH.sha256"
bash prepare.sh
grep -Fq 'compare/3.0.9...3.0.10' release-notes.md
grep -Fq 'test-checksum' release-notes.md
git tag "$VERSION"
mv release-notes.md initial.md
bash prepare.sh
cmp initial.md release-notes.md

if [[ " $* " == *" --signing "* ]]; then
    # Exercise the actual CI step with a throwaway key and a dummy archive.
    mkdir -p Configuration
    cp "$root/.github/scripts/appcast.swift" .github/scripts/
    cp "$root/Configuration/Info.plist" Configuration/
    export RUNNER_TEMP="$tmp"
    cp "$root/build/local-AppleSilicon/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update" .
    ruby -ryaml -e '
      steps = YAML.load_file(ARGV[0]).fetch("jobs").fetch("build-and-release").fetch("steps")
      puts steps.find { |step| step["name"] == "Sign and verify update" }.fetch("run")
    ' "$root/.github/workflows/release.yml" > sign.sh
    echo fixture > "$DMG_PATH"
    python3 - <<'PY'
import os, plistlib, subprocess, xml.etree.ElementTree as ET
from pathlib import Path

def keypair():
    return subprocess.check_output(["swift", "-e", """
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
print(key.rawRepresentation.base64EncodedString())
print(key.publicKey.rawRepresentation.base64EncodedString())
"""], text=True).splitlines()

key, public = keypair()
plist = Path("Configuration/Info.plist")
info = plistlib.loads(plist.read_bytes())
info["SUPublicEDKey"] = public
plist.write_bytes(plistlib.dumps(info))
subprocess.run(["bash", "sign.sh"], env=dict(os.environ, SPARKLE_KEY=key), check=True)
feed = ET.parse("appcast.xml")
ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
assert feed.findtext(f"channel/{ns}bundleIdentifier") == "iuxt.Rabbit"
assert feed.findtext(f"channel/item/{ns}version") == "3.0.10"
asset = feed.find("channel/item/enclosure")
assert asset.get("url") == "https://github.com/iuxt/Rabbit/releases/download/3.0.10/" + os.environ["DMG_PATH"]
assert int(asset.get("length")) == Path(os.environ["DMG_PATH"]).stat().st_size
assert asset.get(ns + "edSignature")
wrong_key, _ = keypair()
bad = subprocess.run(["bash", "sign.sh"], env=dict(os.environ, SPARKLE_KEY=wrong_key), capture_output=True)
assert bad.returncode != 0 and b"Invalid update archive" in bad.stderr
print("Signed appcast and mismatched signing key checks passed")
PY
fi

cat > Checks.swift <<'SWIFT'
import Foundation

final class UnavailableGitHub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        precondition(url.absoluteString == "https://api.github.com/repos/iuxt/Rabbit/releases/latest")
        let response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
struct Checks {
    static func main() async throws {
        let notes = try String(contentsOfFile: "release-notes.md", encoding: .utf8)
        let base = "https://github.com/iuxt/Rabbit/releases"
        let name = "Rabbit-3.0.10-Universal-local.dmg"
        let url = "\(base)/download/3.0.10/\(name)"
        let dmg = ["name": name, "state": "uploaded", "browser_download_url": url]
        let checksum = ["name": name + ".sha256", "state": "uploaded", "browser_download_url": url + ".sha256"]
        var release: [String: Any] = [
            "tag_name": "3.0.10", "html_url": "\(base)/tag/3.0.10", "body": notes,
            "prerelease": false, "draft": false, "assets": [checksum, dmg]
        ]
        func check(_ current: String) throws -> AppUpdate? {
            try AppUpdate.availableUpdate(from: JSONSerialization.data(withJSONObject: release), currentVersion: current)
        }
        let update = try check("3.0.9")
        precondition(update?.version == "3.0.10" && update?.downloadURL?.absoluteString == url && update?.appcastURL == nil)
        precondition(update?.notes == "• 改进歌词显示\n• Fix playback")
        let feed = "\(base)/download/3.0.10/appcast.xml"
        let appcast = ["name": "appcast.xml", "state": "uploaded", "browser_download_url": feed]
        release["assets"] = [dmg, appcast]
        let signed = try check("3.0.9")
        precondition(signed?.appcastURL?.absoluteString == feed && signed?.downloadURL?.absoluteString == url)
        let standardName = "Rabbit-3.0.10-Universal.dmg"
        let standardURL = "\(base)/download/3.0.10/\(standardName)"
        let standard = ["name": standardName, "state": "uploaded", "browser_download_url": standardURL]
        for assets in [[standard, dmg, appcast], [appcast, dmg, standard]] {
            release["assets"] = assets
            let both = try check("3.0.9")
            precondition(both?.downloadURL?.absoluteString == url, "Must match the CI appcast enclosure")
        }
        release["assets"] = [dmg, standard]
        let manual = try check("3.0.9")
        precondition(manual?.appcastURL == nil && manual?.downloadURL?.absoluteString == standardURL)
        release["assets"] = [standard, appcast]
        let standardOnly = try check("3.0.9")
        precondition(standardOnly?.downloadURL?.absoluteString == standardURL)
        for current in ["3.0.10", "3.1.0", "4.0.0"] {
            let result = try check(current)
            precondition(result == nil)
        }
        for invalid in ["3.0", "3.a.0", "3..0", "3.00.0", "3.0.65535", "3.0.1-beta"] {
            do { _ = try check(invalid); fatalError("Invalid version accepted") } catch {}
        }
        release["body"] = "Rabbit 3.0.10\r\n\r\n## 安装与首次打开\r\nInstructions"
        let legacy = try check("3.0.9")
        precondition(legacy?.notes == "" && legacy?.downloadURL != nil)
        release["body"] = NSNull()
        for changes in [["state": "new"], ["browser_download_url": "https://example.org/file.dmg"]] {
            release["assets"] = [checksum, dmg.merging(changes) { _, new in new }]
            let pending = try check("2.99.0")
            precondition(pending != nil && pending?.notes == "" && pending?.downloadURL == nil)
        }
        for key in ["draft", "prerelease"] {
            release[key] = true
            do { _ = try check("3.0.9"); fatalError("Unexpected release accepted") } catch {}
            release[key] = false
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UnavailableGitHub.self]
        do {
            _ = try await AppUpdate.check(currentVersion: "3.0.9", session: URLSession(configuration: config))
            fatalError("HTTP error mistaken for a successful check")
        } catch let error as URLError {
            precondition(error.code == .badServerResponse)
        }
        if CommandLine.arguments.contains("--live") {
            let live = try await AppUpdate.check(currentVersion: "0.0.0")
            guard let live, let url = live.downloadURL else { fatalError("Missing live DMG") }
            print("Latest GitHub release", live.version, url.lastPathComponent)
        }
        print("Release notes and app update checks passed")
    }
}
SWIFT
swiftc -parse-as-library "$root/Core/AppUpdate.swift" Checks.swift -o checks
./checks "$@"
