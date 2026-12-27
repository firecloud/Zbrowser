//
//  VaultAuthManager.swift
//  ZBrowser
//

import CryptoKit
import Foundation
import Security

enum PasscodeMatch: Equatable {
    case none
    case unlock
    case panic
}

enum VaultAuthError: LocalizedError {
    case emptyUnlockPasscode
    case sameUnlockAndPanicPasscode
    case keychainFailure(OSStatus)

    var errorDescription: String? {
        switch self {
        case .emptyUnlockPasscode:
            return "解锁密码不能为空"
        case .sameUnlockAndPanicPasscode:
            return "紧急自毁密码不能与解锁密码相同"
        case let .keychainFailure(status):
            return "钥匙串保存失败 (\(status))"
        }
    }
}

final class VaultAuthManager {
    static let shared = VaultAuthManager()

    private let service = "com.zbrowser.app.vault.auth"
    private let unlockHashAccount = "unlock_hash"
    private let unlockSaltAccount = "unlock_salt"
    private let panicHashAccount = "panic_hash"
    private let panicSaltAccount = "panic_salt"
    private let iterations = 80_000

    private let autoLockKey = "zbrowser.vault.autoLockSeconds"

    private init() {}

    var isInitialized: Bool {
        readKeychainData(account: unlockHashAccount) != nil
            && readKeychainData(account: unlockSaltAccount) != nil
    }

    var hasPanicPasscode: Bool {
        readKeychainData(account: panicHashAccount) != nil
            && readKeychainData(account: panicSaltAccount) != nil
    }

    /// 0 = lock immediately when entering background
    var autoLockSeconds: Int {
        get { UserDefaults.standard.integer(forKey: autoLockKey) }
        set { UserDefaults.standard.set(max(0, newValue), forKey: autoLockKey) }
    }

    func configurePasscodes(unlock: String, panic: String?) throws {
        let trimmedUnlock = unlock.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUnlock.isEmpty else {
            throw VaultAuthError.emptyUnlockPasscode
        }

        let trimmedPanic = panic?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedPanic.isEmpty && trimmedPanic == trimmedUnlock {
            throw VaultAuthError.sameUnlockAndPanicPasscode
        }

        let unlockSalt = randomSalt()
        let unlockHash = deriveHash(passcode: trimmedUnlock, salt: unlockSalt)
        try saveKeychainData(unlockSalt, account: unlockSaltAccount)
        try saveKeychainData(unlockHash, account: unlockHashAccount)

        if !trimmedPanic.isEmpty {
            let panicSalt = randomSalt()
            let panicHash = deriveHash(passcode: trimmedPanic, salt: panicSalt)
            try saveKeychainData(panicSalt, account: panicSaltAccount)
            try saveKeychainData(panicHash, account: panicHashAccount)
        } else {
            deleteKeychainItem(account: panicSaltAccount)
            deleteKeychainItem(account: panicHashAccount)
        }
    }

    func verify(_ rawInput: String) -> PasscodeMatch {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return .none }

        if let panicSalt = readKeychainData(account: panicSaltAccount),
           let panicHash = readKeychainData(account: panicHashAccount) {
            let candidate = deriveHash(passcode: input, salt: panicSalt)
            if constantTimeEquals(candidate, panicHash) {
                return .panic
            }
        }

        if let unlockSalt = readKeychainData(account: unlockSaltAccount),
           let unlockHash = readKeychainData(account: unlockHashAccount) {
            let candidate = deriveHash(passcode: input, salt: unlockSalt)
            if constantTimeEquals(candidate, unlockHash) {
                return .unlock
            }
        }

        return .none
    }

    // MARK: - Crypto Helpers

    private func randomSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    private func deriveHash(passcode: String, salt: Data) -> Data {
        var current = Data()
        current.append(salt)
        current.append(Data(passcode.utf8))
        var digest = Data(SHA256.hash(data: current))
        for _ in 0..<iterations {
            var next = Data(capacity: digest.count + salt.count)
            next.append(digest)
            next.append(salt)
            digest = Data(SHA256.hash(data: next))
        }
        return digest
    }

    private func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= (a ^ b)
        }
        return diff == 0
    }

    // MARK: - Keychain Helpers

    private func saveKeychainData(_ data: Data, account: String) throws {
        deleteKeychainItem(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw VaultAuthError.keychainFailure(status)
        }
    }

    private func readKeychainData(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private func deleteKeychainItem(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
