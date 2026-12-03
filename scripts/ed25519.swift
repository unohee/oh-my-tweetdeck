// Ed25519 helper for Sparkle update signing. Uses CryptoKit only, so it runs with nothing but the
// Xcode toolchain (no .build, no Sparkle tools, no network).
//
// Sparkle's EdDSA keys are Ed25519: SUPublicEDKey is the base64 32-byte public key, the private
// key is the base64 32-byte seed, and sparkle:edSignature is the base64 64-byte signature of the
// archive's bytes.
//
// Usage:
//   swift ed25519.swift public          < seed.b64   prints the base64 public key
//   swift ed25519.swift sign <file>     < seed.b64   prints the base64 signature of <file>
//   swift ed25519.swift verify <pub> <sig> <file>   exit 0 if the signature is valid, 1 if not
// The seed is read from stdin so it never appears in a process argument list.
import CryptoKit
import Foundation

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("ed25519: \(message)\n".utf8))
    exit(code)
}

func readSeed() -> Curve25519.Signing.PrivateKey {
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw = Data(base64Encoded: input) else { fail("stdin is not base64") }
    // Sparkle's legacy export is 64 bytes (seed + public key); the seed is the first 32.
    guard raw.count == 32 || raw.count == 64 else { fail("expected a 32-byte seed, got \(raw.count) bytes") }
    guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw.prefix(32)) else { fail("bad seed") }
    return key
}

func readFile(_ path: String) -> Data {
    guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    return data
}

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "public":
    print(readSeed().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard args.count == 2 else { fail("usage: sign <file>") }
    let signature = try readSeed().signature(for: readFile(args[args.startIndex + 1]))
    print(signature.base64EncodedString())
case "verify":
    guard args.count == 4 else { fail("usage: verify <public-key> <signature> <file>") }
    let a = Array(args)
    guard let pub = Data(base64Encoded: a[1]), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pub)
    else { fail("bad public key") }
    guard let sig = Data(base64Encoded: a[2]) else { fail("bad signature encoding", code: 1) }
    exit(key.isValidSignature(sig, for: readFile(a[3])) ? 0 : 1)
default:
    fail("usage: public | sign <file> | verify <public-key> <signature> <file>")
}
