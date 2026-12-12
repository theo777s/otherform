import CryptoKit
import Foundation

// The signing seed is supplied only to this release step.
let env = ProcessInfo.processInfo.environment
guard let seed = Data(base64Encoded: env["OTHERFORM_SIGNING_KEY"] ?? ""), seed.count == 32,
      let publicKey = Data(base64Encoded: env["OTHERFORM_UPDATE_KEY"] ?? ""), CommandLine.arguments.count == 2 else {
    fatalError("Configure the release signing key and trusted public key.")
}
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
guard key.publicKey.rawRepresentation == publicKey else { fatalError("Release key mismatch.") }
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let digest = Data(SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe)))
let signature = try key.signature(for: digest)
guard key.publicKey.isValidSignature(signature, for: digest) else { fatalError("Signature failed verification.") }
try signature.write(to: url.appendingPathExtension("sig"))
