//
//  ZBrowserSyncEngine.swift
//  ZBrowser
//

import Foundation
import Security

struct ZBrowserSyncSummary: Sendable {
    let pulledBookmarks: Int
    let pulledHistory: Int
    let pushedBookmarks: Int
    let pushedHistory: Int
}

enum ZBrowserSyncError: LocalizedError {
    case notConfigured
    case invalidURL
    case serverError(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "尚未配置同步服务器或 Token"
        case .invalidURL:
            return "同步服务器地址格式无效"
        case let .serverError(code, body):
            return "同步失败 (HTTP \(code)): \(body)"
        }
    }
}

final class ZBrowserSyncConfig {
    static let shared = ZBrowserSyncConfig()

    private let service = "com.zbrowser.app.vault.sync"
    private let urlAccount = "sync_server_url"
    private let tokenAccount = "sync_token"
    private let lastSyncKey = "zbrowser.sync.lastServerTime"

    private init() {}

    var serverURL: String {
        get { readString(account: urlAccount) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                delete(account: urlAccount)
            } else {
                saveString(trimmed, account: urlAccount)
            }
        }
    }

    var token: String {
        get { readString(account: tokenAccount) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                delete(account: tokenAccount)
            } else {
                saveString(trimmed, account: tokenAccount)
            }
        }
    }

    var isConfigured: Bool {
        !serverURL.isEmpty && !token.isEmpty
    }

    var lastSyncTimestamp: Double {
        get { UserDefaults.standard.double(forKey: lastSyncKey) }
        set { UserDefaults.standard.set(newValue, forKey: lastSyncKey) }
    }

    func clearAll() {
        delete(account: urlAccount)
        delete(account: tokenAccount)
        UserDefaults.standard.removeObject(forKey: lastSyncKey)
    }

    private func saveString(_ value: String, account: String) {
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private func readString(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

final class ZBrowserSyncEngine {
    static let shared = ZBrowserSyncEngine()

    private var isSyncing = false

    private init() {}

    func syncIfConfigured() async {
        guard ZBrowserSyncConfig.shared.isConfigured else { return }
        _ = try? await syncNow()
    }

    func syncNow() async throws -> ZBrowserSyncSummary {
        guard ZBrowserSyncConfig.shared.isConfigured else {
            throw ZBrowserSyncError.notConfigured
        }
        guard !isSyncing else {
            return ZBrowserSyncSummary(pulledBookmarks: 0, pulledHistory: 0, pushedBookmarks: 0, pushedHistory: 0)
        }

        isSyncing = true
        defer { isSyncing = false }

        let base = ZBrowserSyncConfig.shared.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let token = ZBrowserSyncConfig.shared.token
        let since = ZBrowserSyncConfig.shared.lastSyncTimestamp

        // 1. Pull remote delta
        guard let pullURL = URL(string: "\(base)/api/v1/sync?since=\(since)") else {
            throw ZBrowserSyncError.invalidURL
        }
        var pullReq = URLRequest(url: pullURL)
        pullReq.httpMethod = "GET"
        pullReq.timeoutInterval = 20
        pullReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let pullData = try await performRequest(pullReq)
        let pullResponse = try JSONDecoder().decode(PullResponse.self, from: pullData)

        var pulledBookmarks = 0
        for item in pullResponse.bookmarks where item.deleted == 0 {
            guard let url = URL(string: item.url),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                continue
            }
            if BookmarkStore.shared.bookmark(savedFor: url) == nil {
                _ = BookmarkStore.shared.addBookmark(title: item.title.isEmpty ? url.absoluteString : item.title, url: url)
                pulledBookmarks += 1
            }
        }

        var pulledHistory = 0
        for item in pullResponse.history {
            guard let url = URL(string: item.url),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                continue
            }
            let visitedAt = Date(timeIntervalSince1970: item.visit_time)
            HistoryStore.shared.recordVisit(url: url, title: item.title, visitedAt: visitedAt)
            pulledHistory += 1
        }

        // 2. Push local bookmarks & recent history
        let localBookmarks = collectAllLocalBookmarks()
        let localHistory = HistoryStore.shared.currentSnapshot(limit: 500, offset: 0).items.map { item in
            HistoryPayload(
                url: item.url.absoluteString,
                title: item.title,
                visit_time: item.lastVisitedAt.timeIntervalSince1970,
                visit_count: 1
            )
        }

        guard let pushURL = URL(string: "\(base)/api/v1/sync") else {
            throw ZBrowserSyncError.invalidURL
        }
        var pushReq = URLRequest(url: pushURL)
        pushReq.httpMethod = "POST"
        pushReq.timeoutInterval = 30
        pushReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        pushReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        pushReq.httpBody = try JSONEncoder().encode(
            PushRequest(bookmarks: localBookmarks, history: localHistory)
        )

        let pushData = try await performRequest(pushReq)
        let pushResponse = try JSONDecoder().decode(PushResponse.self, from: pushData)

        ZBrowserSyncConfig.shared.lastSyncTimestamp = max(pullResponse.server_time, pushResponse.server_time)

        return ZBrowserSyncSummary(
            pulledBookmarks: pulledBookmarks,
            pulledHistory: pulledHistory,
            pushedBookmarks: pushResponse.upserted_bookmarks,
            pushedHistory: pushResponse.upserted_history
        )
    }

    private func collectAllLocalBookmarks() -> [BookmarkPayload] {
        var results: [BookmarkPayload] = []
        var visitedFolders = Set<String>()

        func walk(folderGUID: String?, parentTitle: String) {
            let key = folderGUID ?? "__root__"
            guard !visitedFolders.contains(key) else { return }
            visitedFolders.insert(key)

            let contents = BookmarkStore.shared.contents(of: folderGUID)
            for item in contents.items {
                switch item {
                case let .folder(folder):
                    walk(folderGUID: folder.guid, parentTitle: folder.title)
                case let .bookmark(bookmark):
                    results.append(BookmarkPayload(
                        guid: bookmark.guid,
                        parent_title: parentTitle,
                        title: bookmark.title,
                        url: bookmark.url.absoluteString,
                        date_added: bookmark.dateAdded.timeIntervalSince1970,
                        deleted: 0
                    ))
                }
            }
        }

        walk(folderGUID: nil, parentTitle: "")
        return results
    }

    private func performRequest(_ request: URLRequest) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    continuation.resume(throwing: ZBrowserSyncError.serverError(0, "无响应"))
                    return
                }
                let responseData = data ?? Data()
                guard (200..<300).contains(http.statusCode) else {
                    let message = String(data: responseData, encoding: .utf8) ?? ""
                    continuation.resume(throwing: ZBrowserSyncError.serverError(http.statusCode, message))
                    return
                }
                continuation.resume(returning: responseData)
            }
            task.resume()
        }
    }
}

// MARK: - Wire Models

private struct BookmarkPayload: Codable {
    let guid: String
    let parent_title: String
    let title: String
    let url: String
    let date_added: Double
    let deleted: Int
}

private struct HistoryPayload: Codable {
    let url: String
    let title: String
    let visit_time: Double
    let visit_count: Int
}

private struct PullResponse: Decodable {
    let server_time: Double
    let bookmarks: [BookmarkPayload]
    let history: [HistoryPayload]
}

private struct PushRequest: Encodable {
    let bookmarks: [BookmarkPayload]
    let history: [HistoryPayload]
}

private struct PushResponse: Decodable {
    let server_time: Double
    let upserted_bookmarks: Int
    let upserted_history: Int
}
