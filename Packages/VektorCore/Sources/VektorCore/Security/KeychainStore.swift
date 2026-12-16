import Foundation
import Security

/// Minimal Keychain wrapper for gateway Bearer tokens.
///
/// One service, one account per gateway. `kSecAttrAccessibleAfterFirstUnlock` keeps a
/// background transcription upload possible while the phone is locked, without
/// exposing the token to a device that has never been unlocked since boot.
public enum KeychainStoreError: Error, LocalizedError {
  case unexpectedStatus(OSStatus)
  case emptyToken

  public var errorDescription: String? {
    switch self {
    case .unexpectedStatus(let status):
      return "Keychain error \(status)"
    case .emptyToken:
      return "The token is empty."
    }
  }
}

public enum KeychainStore {
  public static let defaultService = "com.vektor.credentials"

  private static func baseQuery(account: String, service: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }

  @discardableResult
  public static func save(token: String, account: String, service: String = defaultService) throws -> Bool {
    let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw KeychainStoreError.emptyToken }

    let data = Data(trimmed.utf8)
    var query = baseQuery(account: account, service: service)
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
    ]

    let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if updateStatus == errSecSuccess {
      return true
    }
    if updateStatus != errSecItemNotFound {
      // Some accessibility transitions require deleting and re-adding the item.
      SecItemDelete(query as CFDictionary)
    }

    query.merge(attributes) { _, updated in updated }
    let addStatus = SecItemAdd(query as CFDictionary, nil)
    guard addStatus == errSecSuccess else {
      throw KeychainStoreError.unexpectedStatus(addStatus)
    }
    return true
  }

  public static func token(account: String, service: String = defaultService) -> String? {
    var query = baseQuery(account: account, service: service)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne

    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }

  @discardableResult
  public static func delete(account: String, service: String = defaultService) -> Bool {
    let query = baseQuery(account: account, service: service)
    let status = SecItemDelete(query as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }

  /// Whether a token exists, without reading it into app memory.
  public static func hasToken(account: String, service: String = defaultService) -> Bool {
    var query = baseQuery(account: account, service: service)
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    let status = SecItemCopyMatching(query as CFDictionary, nil)
    return status == errSecSuccess
  }
}
