import CryptoKit
import Foundation

enum UpdateSignature {
    static func message(version: String, package: Data) -> Data {
        var data = Data("local.iprc1000.adapter/GitHub-AdHoc/\(version)\n".utf8)
        data.append(contentsOf: SHA256.hash(data: package))
        return data
    }

    static func verify(version: String, package: Data, signature: Data, publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: message(version: version, package: package))
    }

    static func newerVersion(_ tag: String, than current: String) -> String? {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let fields = version.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3, fields.allSatisfy({ part in
            guard let number = UInt32(part) else { return false }
            return String(number) == part
        }), version.compare(current, options: .numeric) == .orderedDescending else { return nil }
        return version
    }
}
