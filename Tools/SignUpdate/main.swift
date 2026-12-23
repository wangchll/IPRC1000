import CryptoKit
import Foundation
import Darwin

// Keep the signing key outside the repository. Only the public key is bundled.
let args = CommandLine.arguments
guard args.count >= 3 else { exit(64) }
let keyURL = URL(fileURLWithPath: args[2]).standardizedFileURL
switch args[1] {
case "generate" where args.count == 3:
    umask(0o077)
    try Curve25519.Signing.PrivateKey().rawRepresentation.write(to: keyURL, options: .withoutOverwriting)
case "sign" where args.count == 5:
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: keyURL))
    let package = URL(fileURLWithPath: args[4])
    let bytes = try Data(contentsOf: package, options: .mappedIfSafe)
    let message = UpdateSignature.message(version: args[3], package: bytes)
    let signature = try key.signature(for: message)
    guard UpdateSignature.verify(version: args[3], package: bytes, signature: signature,
                                 publicKey: key.publicKey.rawRepresentation) else { exit(1) }
    try signature.write(to: package.appendingPathExtension("sig"), options: .atomic)
case "public" where args.count == 4:
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: keyURL))
    try key.publicKey.rawRepresentation.write(to: URL(fileURLWithPath: args[3]), options: .atomic)
default: exit(64)
}
