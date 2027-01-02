// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import CryptoKit
import Flutter
import Foundation
import Security

/// The same proof as DeviceProof.kt on Android: a sign-in only works on the
/// phone it was made on. The private key is made in the Secure Enclave and
/// never leaves it; the keychain keeps a sealed reference that no other phone
/// can open, and that is in no backup.
enum DeviceProof {
  private static let service = "hellodoctor.session.proof.v1"
  private static let worker = DispatchQueue(label: service, qos: .userInitiated)

  private enum Failure: Error { case keychain(OSStatus) }

  static func register(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "hellodoctor/device_proof", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "sign" else { return result(FlutterMethodNotImplemented) }
        guard let arguments = call.arguments as? [String: Any],
          let method = arguments["method"] as? String,
          let path = arguments["path"] as? String, path.hasPrefix("/"),
          let binding = arguments["binding"] as? String
        else {
          return result(
            FlutterError(code: "PROOF_INVALID", message: "Session proof unavailable", details: nil))
        }
        let signedAt =
          (arguments["iat"] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970)
        worker.async {
          let proof = try? sign(method: method, path: path, binding: binding, at: signedAt)
          DispatchQueue.main.async {
            result(
              proof
                ?? FlutterError(
                  code: "PROOF_UNAVAILABLE", message: "Please sign in again", details: nil))
          }
        }
      }
  }

  private static func sign(method: String, path: String, binding: String, at: Int64) throws
    -> String
  {
    let key = try signingKey()
    // 0x04, then 32 bytes of x and 32 bytes of y.
    let point = key.publicPoint
    let header: [String: Any] = [
      "alg": "ES256", "typ": "hd-device+jwt",
      "jwk": [
        "kty": "EC", "crv": "P-256",
        "x": base64url(point.dropFirst().prefix(32)), "y": base64url(point.suffix(32)),
      ],
    ]
    let body: [String: Any] = [
      "htm": method, "htu": path, "iat": at, "jti": UUID().uuidString.lowercased(),
      "binding": base64url(Data(SHA256.hash(data: Data(binding.utf8)))),
    ]
    let unsigned = try [header, body].map {
      base64url(
        try JSONSerialization.data(withJSONObject: $0, options: [.withoutEscapingSlashes]))
    }.joined(separator: ".")
    return unsigned + "." + base64url(try key.sign(Data(unsigned.utf8)))
  }

  private static func base64url<D: DataProtocol>(_ bytes: D) -> String {
    Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private struct SigningKey {
    let publicPoint: Data
    let sign: (Data) throws -> Data
  }

  private static func signingKey() throws -> SigningKey {
    #if targetEnvironment(simulator)
      // For trying the app on a Mac only: a simulator may have no Enclave.
      let key = try stored().map { try P256.Signing.PrivateKey(rawRepresentation: $0) } ?? {
        let new = P256.Signing.PrivateKey()
        try store(new.rawRepresentation)
        return new
      }()
    #else
      let key =
        try stored().map { try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: $0) }
        ?? {
          // Usable after the first unlock, so that a call can go on behind
          // the lock screen.
          guard
            let access = SecAccessControlCreateWithFlags(
              nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil)
          else { throw Failure.keychain(errSecParam) }
          let new = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
          try store(new.dataRepresentation)
          return new
        }()
    #endif
    return SigningKey(
      publicPoint: key.publicKey.x963Representation,
      // Already the fixed R and S that the server expects.
      sign: { try key.signature(for: $0).rawRepresentation })
  }

  private static let item: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: service,
    kSecAttrAccount as String: "key",
  ]

  private static func stored() throws -> Data? {
    var found: CFTypeRef?
    let query = item.merging([kSecReturnData as String: true]) { $1 }
    let status = SecItemCopyMatching(query as CFDictionary, &found)
    if status == errSecItemNotFound { return nil }
    // Locked or busy is no reason to make a new key: that would end the sign-in.
    guard status == errSecSuccess else { throw Failure.keychain(status) }
    return found as? Data
  }

  private static func store(_ key: Data) throws {
    let status = SecItemAdd(
      item.merging([
        kSecValueData as String: key,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      ]) { $1 } as CFDictionary, nil)
    guard status == errSecSuccess else { throw Failure.keychain(status) }
  }
}
