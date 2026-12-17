import CryptoKit
import Foundation

// Ephemeral fixture key only. No Security/Keychain API or existing key is used.
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedString()
    .write(to: root.appendingPathComponent("test-key"), atomically: true, encoding: .utf8)
try key.publicKey.rawRepresentation.base64EncodedString()
    .write(to: root.appendingPathComponent("test-public-key"), atomically: true, encoding: .utf8)
