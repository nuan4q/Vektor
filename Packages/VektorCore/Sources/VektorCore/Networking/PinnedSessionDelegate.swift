import CryptoKit
import Foundation
import Security

/// Certificate pinning for a gateway.
///
/// Two modes are supported because self-hosted gateways differ:
///
/// - `pinnedCertificateSHA256` — SHA-256 of the leaf certificate's DER bytes.
/// - `pinnedPublicKeySHA256` — SHA-256 of the leaf certificate's SubjectPublicKeyInfo,
///   which survives certificate renewal when the key pair is reused.
///
/// An empty pin set disables pinning entirely and the system trust evaluation is used.
public struct PinningConfiguration: Sendable, Equatable {
  public var pinnedCertificateSHA256: Set<String>
  public var pinnedPublicKeySHA256: Set<String>

  public init(pinnedCertificateSHA256: Set<String> = [], pinnedPublicKeySHA256: Set<String> = []) {
    self.pinnedCertificateSHA256 = pinnedCertificateSHA256
    self.pinnedPublicKeySHA256 = pinnedPublicKeySHA256
  }

  public var isEnabled: Bool {
    !pinnedCertificateSHA256.isEmpty || !pinnedPublicKeySHA256.isEmpty
  }

  /// Builds a configuration from the comma- or newline-separated strings a user pastes
  /// into gateway settings. `sha256/` is an accepted prefix so fingerprints copied from
  /// other tools work unchanged.
  public static func fromUserInput(_ raw: String) -> PinningConfiguration {
    var certificates: Set<String> = []
    var publicKeys: Set<String> = []
    for line in raw.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == ";" }) {
      var value = line.trimmingCharacters(in: .whitespaces)
      guard !value.isEmpty else { continue }
      if value.lowercased().hasPrefix("spki:") {
        value = String(value.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        if value.lowercased().hasPrefix("sha256/") {
          value = String(value.dropFirst(7))
        }
        publicKeys.insert(value)
      } else if value.lowercased().hasPrefix("sha256/") {
        value = String(value.dropFirst(7))
        certificates.insert(value)
      } else {
        certificates.insert(value)
      }
    }
    return PinningConfiguration(pinnedCertificateSHA256: certificates, pinnedPublicKeySHA256: publicKeys)
  }
}

public enum PinningError: Error, LocalizedError {
  case noCertificate
  case mismatch

  public var errorDescription: String? {
    switch self {
    case .noCertificate:
      return "Шлюз не предоставил сертификат."
    case .mismatch:
      return "Сертификат шлюза не совпадает с закреплённым отпечатком."
    }
  }
}

public enum SPKIHash {
  /// Standard ASN.1 SubjectPublicKeyInfo headers prepended to raw key bytes from
  /// `SecKeyCopyExternalRepresentation` so the SHA-256 matches `openssl … -pubout | sha256`.
  public enum KeyAlgorithm: Sendable, Equatable {
    case rsa2048
    case rsa4096
    case ecSecp256r1
    case ecSecp384r1

    var asn1Header: [UInt8] {
      switch self {
      case .rsa2048:
        return [
          0x30, 0x82, 0x01, 0x22, 0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86,
          0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x82, 0x01, 0x0F, 0x00,
        ]
      case .rsa4096:
        return [
          0x30, 0x82, 0x02, 0x22, 0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86,
          0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x82, 0x02, 0x0F, 0x00,
        ]
      case .ecSecp256r1:
        return [
          0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02,
          0x01, 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03,
          0x42, 0x00,
        ]
      case .ecSecp384r1:
        return [
          0x30, 0x76, 0x30, 0x10, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02,
          0x01, 0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x22, 0x03, 0x62, 0x00,
        ]
      }
    }
  }

  public static func sha256Base64(rawKeyData: Data, algorithm: KeyAlgorithm) -> String {
    var spki = Data(algorithm.asn1Header)
    spki.append(rawKeyData)
    return Data(SHA256.hash(data: spki)).base64EncodedString()
  }

  public static func algorithm(for keyType: CFString, keySizeInBits: Int) -> KeyAlgorithm? {
    if keyType == kSecAttrKeyTypeRSA {
      if keySizeInBits == 2048 { return .rsa2048 }
      if keySizeInBits == 4096 { return .rsa4096 }
    } else if keyType == kSecAttrKeyTypeECSECPrimeRandom {
      if keySizeInBits == 256 { return .ecSecp256r1 }
      if keySizeInBits == 384 { return .ecSecp384r1 }
    }
    return nil
  }
}

final class PinnedSessionDelegate: NSObject, URLSessionDelegate {
  private let configuration: PinningConfiguration

  init(configuration: PinningConfiguration) {
    self.configuration = configuration
  }

  func urlSession(
    _ session: URLSession,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
          let trust = challenge.protectionSpace.serverTrust else {
      completionHandler(.performDefaultHandling, nil)
      return
    }

    guard configuration.isEnabled else {
      completionHandler(.performDefaultHandling, nil)
      return
    }

    // Always evaluate standard TLS trust (expiration, hostname, chain) before checking pins.
    let policy = SecPolicyCreateSSL(true, challenge.protectionSpace.host as CFString)
    SecTrustSetPolicies(trust, policy)
    var trustError: CFError?
    guard SecTrustEvaluateWithError(trust, &trustError) else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }

    guard let certificate = PinnedSessionDelegate.leafCertificate(of: trust) else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }

    let certificateData = SecCertificateCopyData(certificate) as Data
    let certificateHash = Data(SHA256.hash(data: certificateData)).base64EncodedString()
    let publicKeyHashes = PinnedSessionDelegate.publicKeyHashes(of: certificate)

    let certificateMatches = configuration.pinnedCertificateSHA256.contains(certificateHash)
    let publicKeyMatches = !publicKeyHashes.isDisjoint(with: configuration.pinnedPublicKeySHA256)

    if certificateMatches || publicKeyMatches {
      completionHandler(.useCredential, URLCredential(trust: trust))
    } else {
      completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }

  private static func leafCertificate(of trust: SecTrust) -> SecCertificate? {
    if let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first {
      return leaf
    }
    if SecTrustGetCertificateCount(trust) > 0 {
      return SecTrustGetCertificateAtIndex(trust, 0)
    }
    return nil
  }

  /// Returns both the standard ASN.1 SPKI SHA-256 hash (when the algorithm is recognized)
  /// and the legacy raw-key SHA-256 hash for backwards compatibility with existing user pins.
  private static func publicKeyHashes(of certificate: SecCertificate) -> Set<String> {
    guard let key = SecCertificateCopyKey(certificate),
          let keyData = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
      return []
    }
    var hashes: Set<String> = []
    // Legacy raw-key digest (compatibility).
    hashes.insert(Data(SHA256.hash(data: keyData)).base64EncodedString())

    if let attrs = SecKeyCopyAttributes(key) as? [CFString: Any],
       let keyType = attrs[kSecAttrKeyType] as? String,
       let keySize = attrs[kSecAttrKeySizeInBits] as? Int,
       let algorithm = SPKIHash.algorithm(for: keyType as CFString, keySizeInBits: keySize) {
      hashes.insert(SPKIHash.sha256Base64(rawKeyData: keyData, algorithm: algorithm))
    }
    return hashes
  }
}
