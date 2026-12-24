import Foundation
import Security

// MARK: - Keychain

enum Keychain {
  private static let service = FineTextSession.keychainService("app.rxlab.finetext.providers")

  private static func query(_ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
  }

  static func set(_ value: String, account: String) {
    SecItemDelete(query(account) as CFDictionary)
    guard !value.isEmpty else { return }
    var item = query(account)
    item[kSecValueData as String] = Data(value.utf8)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    SecItemAdd(item as CFDictionary, nil)
  }

  static func get(account: String) -> String {
    var item = query(account)
    item[kSecReturnData as String] = true
    item[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: AnyObject?
    guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
    return String(decoding: data, as: UTF8.self)
  }

  static func delete(account: String) {
    SecItemDelete(query(account) as CFDictionary)
  }
}
