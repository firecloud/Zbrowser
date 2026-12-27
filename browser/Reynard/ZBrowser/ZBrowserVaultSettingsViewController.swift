//
//  ZBrowserVaultSettingsViewController.swift
//  ZBrowser
//

import Foundation
import UIKit

/// Settings panel accessible ONLY inside Hidden Layer (long-press the floating shield icon).
final class ZBrowserVaultSettingsViewController: UITableViewController {
    var onRequestLockToSurface: (() -> Void)?

    private enum Section: Int, CaseIterable {
        case sync
        case security
        case actions
    }

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "里层安全与同步"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(dismissSelf)
        )
    }

    @objc private func dismissSelf() {
        dismiss(animated: true)
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .sync: return "Chrome 数据同步（书签 / 历史 / 密码）"
        case .security: return "表里双层安全"
        case .actions: return "快捷操作"
        case .none: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .sync:
            return "密码同步请在里层安装 Bitwarden Firefox 扩展，并连接到你的自托管 Vaultwarden 服务。"
        case .security:
            return "单击悬浮盾牌可随时一键返回表层；切到后台将按超时自动锁定回表层。"
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .sync: return 2
        case .security: return 2
        case .actions: return 1
        case .none: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        switch Section(rawValue: indexPath.section) {
        case .sync:
            if indexPath.row == 0 {
                cell.textLabel?.text = "配置同步服务器与 Token"
                cell.detailTextLabel?.text = ZBrowserSyncConfig.shared.isConfigured
                    ? ZBrowserSyncConfig.shared.serverURL
                    : "未配置（点击填写）"
                cell.accessoryType = .disclosureIndicator
            } else {
                cell.textLabel?.text = "立即同步书签与浏览记录"
                let ts = ZBrowserSyncConfig.shared.lastSyncTimestamp
                if ts > 0 {
                    let df = DateFormatter()
                    df.dateFormat = "MM-dd HH:mm:ss"
                    cell.detailTextLabel?.text = "上次同步：\(df.string(from: Date(timeIntervalSince1970: ts)))"
                } else {
                    cell.detailTextLabel?.text = "尚未同步"
                }
                cell.textLabel?.textColor = .systemBlue
            }
        case .security:
            if indexPath.row == 0 {
                cell.textLabel?.text = "修改解锁密码 / 紧急自毁密码"
                cell.detailTextLabel?.text = VaultAuthManager.shared.hasPanicPasscode
                    ? "已开启紧急自毁密码"
                    : "未设置紧急自毁密码"
                cell.accessoryType = .disclosureIndicator
            } else {
                cell.textLabel?.text = "切后台自动返回表层"
                let sec = VaultAuthManager.shared.autoLockSeconds
                cell.detailTextLabel?.text = sec == 0 ? "立即返回" : "\(sec) 秒后返回"
                cell.accessoryType = .disclosureIndicator
            }
        case .actions:
            cell.textLabel?.text = "立即返回表层模式"
            cell.textLabel?.textColor = .systemRed
            cell.textLabel?.textAlignment = .center
        case .none:
            break
        }
        return cell
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .sync:
            if indexPath.row == 0 {
                presentSyncConfigAlert()
            } else {
                runManualSync()
            }
        case .security:
            if indexPath.row == 0 {
                let setupVC = PasscodeSetupViewController()
                let nav = UINavigationController(rootViewController: setupVC)
                present(nav, animated: true)
            } else {
                presentAutoLockPicker()
            }
        case .actions:
            dismiss(animated: true) { [weak self] in
                self?.onRequestLockToSurface?()
            }
        case .none:
            break
        }
    }

    private func presentSyncConfigAlert() {
        let alert = UIAlertController(title: "配置 ZBrowser Sync", message: "填入你的自建同步服务地址与 Token", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "https://your-sync-server.example.com"
            field.text = ZBrowserSyncConfig.shared.serverURL
            field.keyboardType = .URL
            field.autocapitalizationType = .none
        }
        alert.addTextField { field in
            field.placeholder = "Sync Token"
            field.text = ZBrowserSyncConfig.shared.token
            field.isSecureTextEntry = true
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            ZBrowserSyncConfig.shared.serverURL = alert.textFields?[0].text ?? ""
            ZBrowserSyncConfig.shared.token = alert.textFields?[1].text ?? ""
            self?.tableView.reloadData()
        })
        present(alert, animated: true)
    }

    private func runManualSync() {
        Task {
            do {
                let summary = try await ZBrowserSyncEngine.shared.syncNow()
                let msg = "拉取：书签 \(summary.pulledBookmarks) 条，历史 \(summary.pulledHistory) 条\n上传：书签 \(summary.pushedBookmarks) 条，历史 \(summary.pushedHistory) 条"
                showMessage(title: "同步成功", message: msg)
                tableView.reloadData()
            } catch {
                showMessage(title: "同步失败", message: error.localizedDescription)
            }
        }
    }

    private func presentAutoLockPicker() {
        let alert = UIAlertController(title: "切后台自动返回表层", message: nil, preferredStyle: .actionSheet)
        for (label, seconds) in [("立即返回（推荐）", 0), ("30 秒后", 30), ("2 分钟后", 120)] {
            alert.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in
                VaultAuthManager.shared.autoLockSeconds = seconds
                self?.tableView.reloadData()
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func showMessage(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}
