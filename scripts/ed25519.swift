// Ed25519 helpers for the release scripts, compatible with Sparkle's keys and signatures. A private key file
// holds the base64 of the 32-byte seed, as `generate_keys -x` writes it. Private keys are never printed.
//
//   swift scripts/ed25519.swift verify <public key> <signature> <file>
//   swift scripts/ed25519.swift check <private key file> <public key>   prints the key file's public key
//   swift scripts/ed25519.swift generate <private key file>            for tests; prints the public key
import CryptoKit
import Foundation

func publicKey(_ base64: String) -> Curve25519.Signing.PublicKey? {
    Data(base64Encoded: base64).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
}

func succeed(_ success: Bool) -> Never { exit(success ? 0 : 1) }

let arguments = Array(CommandLine.arguments.dropFirst())
switch (arguments.first, arguments.count) {
case ("verify", 4):
    guard let key = publicKey(arguments[1]), let signature = Data(base64Encoded: arguments[2]),
        let file = try? Data(contentsOf: URL(fileURLWithPath: arguments[3]), options: .mappedIfSafe)
    else { exit(1) }
    succeed(key.isValidSignature(signature, for: file))
case ("check", 3):
    guard let text = try? String(contentsOfFile: arguments[1], encoding: .utf8),
        let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
        let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    else { exit(1) }
    let derived = key.publicKey.rawRepresentation.base64EncodedString()
    print(derived)
    let message = Data("SmartSpool signing key check".utf8)
    guard derived == arguments[2], let expected = publicKey(arguments[2]),
        let signature = try? key.signature(for: message)
    else { exit(1) }
    succeed(expected.isValidSignature(signature, for: message))
case ("generate", 2):
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(
        atPath: arguments[1], contents: Data(key.rawRepresentation.base64EncodedString().utf8),
        attributes: [.posixPermissions: 0o600])
    else { exit(1) }
    print(key.publicKey.rawRepresentation.base64EncodedString())
default:
    FileHandle.standardError.write(Data("usage: ed25519.swift verify|check|generate ...\n".utf8))
    exit(2)
}
