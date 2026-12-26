import Foundation
import Security

/// The account's secrets in the Keychain: generic passwords of this app, readable after the
/// first unlock, never synchronised to other devices and never in a backup that leaves this
/// device. Nothing here is logged.
final class KeychainVault: AccountVault {
  private let service = "com.plantdiseases.ios.account"

  private func query(_ item: AccountVaultItem) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: item.rawValue,
      kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
    ]
  }

  func read(_ item: AccountVaultItem) throws -> Data? {
    var request = query(item)
    request[kSecReturnData as String] = kCFBooleanTrue
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw AccountError.storage }
    return result as? Data
  }

  func write(_ item: AccountVaultItem, _ data: Data?) throws {
    guard let data else {
      let status = SecItemDelete(query(item) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw AccountError.storage
      }
      return
    }
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var status = SecItemUpdate(query(item) as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      var insert = query(item)
      insert.merge(attributes) { _, new in new }
      status = SecItemAdd(insert as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw AccountError.storage }
  }
}
