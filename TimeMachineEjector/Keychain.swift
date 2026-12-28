//
//  Keychain.swift
//  TimeMachineEjector
//

import Foundation
import os
import Security

/// テストで実際のキーチェーンに触らないよう、読み取りを差し替えられるようにする。
protocol KeychainReading: Sendable {
    func password(for volumeUUID: String) async -> Data?
}

/// Finder やディスクユーティリティで「キーチェーンに保存」した、暗号化ボリュームのパスワードを読む。
/// `security` コマンドを使うと「常に許可」の対象がこのアプリではなく `security` になり、他のプロセスからも読めてしまうので、直接読む。
struct KeychainReader: KeychainReading {
    static func query(for volumeUUID: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: volumeUUID,
            kSecAttrAccount: volumeUUID,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
    }

    /// 許可を求めるダイアログに答えるまで SecItemCopyMatching が戻らないので、メインスレッドでは呼ばない。
    func password(for volumeUUID: String) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var item: CFTypeRef?
                let status = SecItemCopyMatching(Self.query(for: volumeUUID) as CFDictionary, &item)
                if status != errSecSuccess {
                    Logger.app.error("Couldn't read the password for \(volumeUUID, privacy: .public) from the keychain (\(status))")
                }
                continuation.resume(returning: item as? Data)
            }
        }
    }
}
