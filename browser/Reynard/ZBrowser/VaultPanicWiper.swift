//
//  VaultPanicWiper.swift
//  ZBrowser
//

import Foundation
import Security

extension Notification.Name {
    static let zbrowserDidPanicWipe = Notification.Name("ZBrowser.DidPanicWipe")
}

enum VaultPanicWiper {
    /// Immediately wipes all Hidden Layer data: tabs, history, bookmarks, downloads,
    /// Gecko profile/cookies/cache/addons, and sync credentials.
    /// Surface Layer WKWebView state and decoy bookmarks are left untouched.
    static func wipeAllHiddenData() {
        // 1. Close active hidden tabs if Gecko layer was loaded
        BrowserWindowManager.shared.removeAllTabs()

        // 2. Wipe hidden sync credentials and settings
        ZBrowserSyncConfig.shared.clearAll()

        // 3. Wipe Reynard / Gecko on-disk directories (Application Support, Documents, Caches/Gecko, tmp)
        let fm = FileManager.default
        let preserveNames: Set<String> = ["SurfaceBrowser"]

        if let appSupport = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            removeChildren(in: appSupport, preserving: preserveNames)
        }
        if let docs = try? fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            removeChildren(in: docs, preserving: preserveNames)
        }
        if let caches = try? fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            if let items = try? fm.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil) {
                for url in items {
                    let name = url.lastPathComponent.lowercased()
                    if name.contains("gecko") || name.contains("mozilla") || name.contains("reynard") || name.contains("addon") {
                        try? fm.removeItem(at: url)
                    }
                }
            }
        }

        // 4. Clear Reynard-specific UserDefaults keys (keep surface keys & auth keys)
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys {
            if !key.hasPrefix("zbrowser.surface.") && !key.hasPrefix("zbrowser.vault.") {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.synchronize()

        NotificationCenter.default.post(name: .zbrowserDidPanicWipe, object: nil)
    }

    private static func removeChildren(in directory: URL, preserving: Set<String>) {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for item in contents {
            if preserving.contains(item.lastPathComponent) {
                continue
            }
            try? fm.removeItem(at: item)
        }
    }
}
