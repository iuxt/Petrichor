import CryptoKit
import Foundation

// Validate the archive against the public key shipped to clients before publishing.
let version = CommandLine.arguments[1]
let archive = URL(fileURLWithPath: CommandLine.arguments[2])
let signature = CommandLine.arguments[3]
let data = try Data(contentsOf: archive, options: .mappedIfSafe)
let plist = try Data(contentsOf: URL(fileURLWithPath: "Configuration/Info.plist"))
guard let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
      let publicKey = info["SUPublicEDKey"] as? String, let keyData = Data(base64Encoded: publicKey),
      let signatureData = Data(base64Encoded: signature),
      try Curve25519.Signing.PublicKey(rawRepresentation: keyData).isValidSignature(signatureData, for: data),
      version.wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+/#) != nil,
      archive.lastPathComponent == "Rabbit-\(version)-Universal-local.dmg" else {
    fputs("Invalid update archive, version or signing key.\n", stderr)
    exit(1)
}

let url = "https://github.com/iuxt/Rabbit/releases/download/\(version)/\(archive.lastPathComponent)"
print("""
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Rabbit</title>
    <sparkle:bundleIdentifier>iuxt.Rabbit</sparkle:bundleIdentifier>
    <item>
      <title>Rabbit \(version)</title>
      <sparkle:version>\(version)</sparkle:version>
      <sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <enclosure url="\(url)" length="\(data.count)" type="application/octet-stream" sparkle:edSignature="\(signature)" />
    </item>
  </channel>
</rss>
""")
