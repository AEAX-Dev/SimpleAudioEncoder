//
//  KeychainService.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import Security

/// macOS のキーチェーンに文字列を 1 件保存・取得・削除する
struct KeychainService: Sendable {
    let service: String
    let account: String
    
    /// ベンダーの API キーの保存先
    static func apiKey(for provider: any AIProvider) -> KeychainService {
        KeychainService(
            service: "com.simpleaudioencoder.SimpleAudioEncoder",
            account: "\(provider.storageName)APIKey"
        )
    }
    
    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
    
    /// 項目があるかだけを調べる（値を読まないので、キーチェーンのアクセス確認は出ない）
    func exists() -> Bool {
        SecItemCopyMatching(baseQuery as CFDictionary, nil) == errSecSuccess
    }
    
    /// 保存されている文字列を返す（未保存なら nil）。
    /// アクセス確認のダイアログが出ている間は戻らないため、メインスレッドでは呼ばない
    func read() throws -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
                throw KeychainError(status: errSecDecode)
            }
            return value
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }
    
    /// 文字列を保存する（すでにあれば上書き）
    func save(_ value: String) throws {
        let attributes = [kSecValueData as String: Data(value.utf8)]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(baseQuery.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw KeychainError(status: status)
        }
    }
    
    /// 項目を削除する（なければ何もしない）
    func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }
}

struct KeychainError: LocalizedError {
    let status: OSStatus
    
    var errorDescription: String? {
        let detail = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
        return L10n.tr(
            "キーチェーンを利用できませんでした: \(detail)",
            "Could not access the Keychain: \(detail)"
        )
    }
}
