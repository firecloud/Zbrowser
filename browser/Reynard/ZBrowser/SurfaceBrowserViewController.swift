//
//  SurfaceBrowserViewController.swift
//  ZBrowser
//

import Foundation
import UIKit
import WebKit

/// Surface Layer (表层): lightweight domestic Chinese browser powered by WKWebView.
/// Completely isolated from Gecko engine and Hidden Layer data.
final class SurfaceBrowserViewController: UIViewController {
    var onUnlockHiddenLayer: (() -> Void)?
    var onPanicWipeTriggered: (() -> Void)?

    private struct QuickSite {
        let title: String
        let subtitle: String
        let urlString: String
        let color: UIColor
    }

    private let quickSites: [QuickSite] = [
        QuickSite(title: "百度", subtitle: "m.baidu.com", urlString: "https://m.baidu.com", color: .systemBlue),
        QuickSite(title: "必应", subtitle: "cn.bing.com", urlString: "https://cn.bing.com", color: .systemTeal),
        QuickSite(title: "知乎", subtitle: "zhihu.com", urlString: "https://www.zhihu.com", color: .systemIndigo),
        QuickSite(title: "哔哩哔哩", subtitle: "bilibili.com", urlString: "https://m.bilibili.com", color: .systemPink),
        QuickSite(title: "微博", subtitle: "weibo.cn", urlString: "https://m.weibo.cn", color: .systemOrange),
        QuickSite(title: "豆瓣", subtitle: "douban.com", urlString: "https://m.douban.com", color: .systemGreen),
        QuickSite(title: "京东", subtitle: "jd.com", urlString: "https://m.jd.com", color: .systemRed),
        QuickSite(title: "IT之家", subtitle: "ithome.com", urlString: "https://m.ithome.com", color: .systemPurple)
    ]

    private let topBar = UIView()
    private let addressField = UITextField()
    private let progressView = UIProgressView(progressViewStyle: .bar)
    private let homeContainer = UIScrollView()
    private let webView: WKWebView
    private let bottomBar = UIToolbar()

    private lazy var backButton = UIBarButtonItem(
        image: UIImage(systemName: "chevron.backward"),
        style: .plain,
        target: self,
        action: #selector(goBack)
    )
    private lazy var forwardButton = UIBarButtonItem(
        image: UIImage(systemName: "chevron.forward"),
        style: .plain,
        target: self,
        action: #selector(goForward)
    )
    private lazy var homeButton = UIBarButtonItem(
        image: UIImage(systemName: "house"),
        style: .plain,
        target: self,
        action: #selector(goHome)
    )
    private lazy var reloadButton = UIBarButtonItem(
        image: UIImage(systemName: "arrow.clockwise"),
        style: .plain,
        target: self,
        action: #selector(reloadOrStop)
    )
    private lazy var clearButton = UIBarButtonItem(
        image: UIImage(systemName: "trash"),
        style: .plain,
        target: self,
        action: #selector(confirmClearSurfaceData)
    )

    private var progressObservation: NSKeyValueObservation?
    private var hasPresentedInitialSetup = false

    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        progressObservation?.invalidate()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupTopBar()
        setupWebView()
        setupHomeView()
        setupBottomBar()
        setupConstraints()
        showHome(animated: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentFirstLaunchSetupIfNeeded()
    }

    func loadExternalURLString(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        navigateNormally(to: trimmed)
    }

    func resetToCleanDomesticPage() {
        addressField.text = nil
        addressField.resignFirstResponder()
        if let url = URL(string: "https://m.baidu.com") {
            homeContainer.isHidden = true
            webView.isHidden = false
            webView.load(URLRequest(url: url))
        } else {
            showHome(animated: false)
        }
    }

    // MARK: - UI Setup

    private func setupTopBar() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.backgroundColor = .secondarySystemBackground
        view.addSubview(topBar)

        addressField.translatesAutoresizingMaskIntoConstraints = false
        addressField.placeholder = "搜索或输入网址"
        addressField.borderStyle = .none
        addressField.backgroundColor = .tertiarySystemBackground
        addressField.layer.cornerRadius = 10
        addressField.layer.masksToBounds = true
        addressField.font = .systemFont(ofSize: 15)
        addressField.clearButtonMode = .whileEditing
        addressField.autocapitalizationType = .none
        addressField.autocorrectionType = .no
        addressField.spellCheckingType = .no
        addressField.keyboardType = .webSearch
        addressField.returnKeyType = .go
        addressField.delegate = self

        let leftPadding = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 36))
        addressField.leftView = leftPadding
        addressField.leftViewMode = .always
        topBar.addSubview(addressField)

        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.isHidden = true
        topBar.addSubview(progressView)
    }

    private func setupWebView() {
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isHidden = true
        view.addSubview(webView)

        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
            Task { @MainActor in
                guard let self else { return }
                let progress = Float(webView.estimatedProgress)
                self.progressView.isHidden = progress >= 1.0
                self.progressView.setProgress(progress >= 1.0 ? 0 : progress, animated: progress < 1.0)
            }
        }
    }

    private func setupHomeView() {
        homeContainer.translatesAutoresizingMaskIntoConstraints = false
        homeContainer.backgroundColor = .systemBackground
        homeContainer.alwaysBounceVertical = true
        homeContainer.keyboardDismissMode = .onDrag
        view.addSubview(homeContainer)

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 20
        stack.alignment = .fill
        homeContainer.addSubview(stack)

        let header = UILabel()
        header.text = "ZBrowser"
        header.font = .systemFont(ofSize: 28, weight: .bold)
        header.textAlignment = .center
        header.textColor = .label
        stack.addArrangedSubview(header)

        let subtitle = UILabel()
        subtitle.text = "常用站点"
        subtitle.font = .systemFont(ofSize: 14, weight: .medium)
        subtitle.textColor = .secondaryLabel
        stack.addArrangedSubview(subtitle)

        let columns = 2
        var rowStack: UIStackView?
        for (index, site) in quickSites.enumerated() {
            if index % columns == 0 {
                let row = UIStackView()
                row.axis = .horizontal
                row.spacing = 12
                row.distribution = .fillEqually
                stack.addArrangedSubview(row)
                rowStack = row
            }

            let button = makeQuickSiteButton(site: site, tag: index)
            rowStack?.addArrangedSubview(button)
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: homeContainer.contentLayoutGuide.topAnchor, constant: 36),
            stack.leadingAnchor.constraint(equalTo: homeContainer.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: homeContainer.frameLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: homeContainer.contentLayoutGuide.bottomAnchor, constant: -24)
        ])
    }

    private func makeQuickSiteButton(site: QuickSite, tag: Int) -> UIButton {
        let button = UIButton(type: .system)
        button.tag = tag
        button.backgroundColor = .secondarySystemBackground
        button.layer.cornerRadius = 12
        button.contentHorizontalAlignment = .left
        button.contentEdgeInsets = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)

        let title = NSMutableAttributedString(
            string: site.title + "\n",
            attributes: [
                .font: UIFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: site.color
            ]
        )
        title.append(NSAttributedString(
            string: site.subtitle,
            attributes: [
                .font: UIFont.systemFont(ofSize: 12),
                .foregroundColor: UIColor.secondaryLabel
            ]
        ))
        button.setAttributedTitle(title, for: .normal)
        button.titleLabel?.numberOfLines = 2
        button.addTarget(self, action: #selector(quickSiteTapped(_:)), for: .touchUpInside)
        return button
    }

    private func setupBottomBar() {
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        let flex = { UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil) }
        bottomBar.items = [
            backButton, flex(),
            forwardButton, flex(),
            homeButton, flex(),
            reloadButton, flex(),
            clearButton
        ]
        view.addSubview(bottomBar)
        updateNavigationButtons()
    }

    private func setupConstraints() {
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            addressField.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            addressField.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 12),
            addressField.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12),
            addressField.heightAnchor.constraint(equalToConstant: 38),
            addressField.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -8),

            progressView.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            progressView.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            progressView.heightAnchor.constraint(equalToConstant: 2),

            homeContainer.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            homeContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            homeContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            homeContainer.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            webView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        ])
    }

    // MARK: - First Launch Passcode Setup

    private func presentFirstLaunchSetupIfNeeded() {
        guard !hasPresentedInitialSetup, !VaultAuthManager.shared.isInitialized else { return }
        hasPresentedInitialSetup = true

        let setupVC = PasscodeSetupViewController()
        let nav = UINavigationController(rootViewController: setupVC)
        nav.isModalInPresentation = true
        present(nav, animated: true)
    }

    // MARK: - Navigation & Passcode Interception

    private func handleSubmittedInput(_ rawText: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Check unlock / panic passcode BEFORE any search or navigation!
        switch VaultAuthManager.shared.verify(trimmed) {
        case .unlock:
            addressField.text = webView.isHidden ? nil : webView.url?.absoluteString
            addressField.resignFirstResponder()
            onUnlockHiddenLayer?()
            return
        case .panic:
            addressField.text = nil
            addressField.resignFirstResponder()
            VaultPanicWiper.wipeAllHiddenData()
            onPanicWipeTriggered?()
            resetToCleanDomesticPage()
            return
        case .none:
            navigateNormally(to: trimmed)
        }
    }

    private func navigateNormally(to input: String) {
        addressField.resignFirstResponder()
        let targetURL: URL?
        if let direct = URL(string: input), let scheme = direct.scheme, ["http", "https"].contains(scheme.lowercased()) {
            targetURL = direct
        } else if input.contains(".") && !input.contains(" "),
                  let withScheme = URL(string: "https://\(input)") {
            targetURL = withScheme
        } else {
            let encoded = input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? input
            targetURL = URL(string: "https://m.baidu.com/s?wd=\(encoded)")
        }

        guard let url = targetURL else { return }
        homeContainer.isHidden = true
        webView.isHidden = false
        webView.load(URLRequest(url: url))
    }

    private func showHome(animated: Bool) {
        homeContainer.isHidden = false
        webView.isHidden = true
        addressField.text = nil
        updateNavigationButtons()
    }

    private func updateNavigationButtons() {
        backButton.isEnabled = !webView.isHidden && webView.canGoBack
        forwardButton.isEnabled = !webView.isHidden && webView.canGoForward
        reloadButton.isEnabled = !webView.isHidden
    }

    // MARK: - Actions

    @objc private func quickSiteTapped(_ sender: UIButton) {
        guard sender.tag >= 0 && sender.tag < quickSites.count else { return }
        navigateNormally(to: quickSites[sender.tag].urlString)
    }

    @objc private func goBack() {
        if webView.canGoBack {
            webView.goBack()
        } else {
            showHome(animated: true)
        }
    }

    @objc private func goForward() {
        webView.goForward()
    }

    @objc private func goHome() {
        showHome(animated: true)
    }

    @objc private func reloadOrStop() {
        if webView.isLoading {
            webView.stopLoading()
        } else {
            webView.reload()
        }
    }

    @objc private func confirmClearSurfaceData() {
        let alert = UIAlertController(title: "清除浏览数据", message: "清除当前浏览器的缓存与 Cookie？", preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "清除", style: .destructive) { [weak self] _ in
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
                Task { @MainActor in
                    self?.showHome(animated: true)
                }
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.barButtonItem = clearButton
        }
        present(alert, animated: true)
    }
}

extension SurfaceBrowserViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        handleSubmittedInput(textField.text ?? "")
        return true
    }
}

extension SurfaceBrowserViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        addressField.text = webView.url?.absoluteString
        updateNavigationButtons()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        addressField.text = webView.url?.absoluteString
        updateNavigationButtons()
    }
}

// MARK: - First-Launch Passcode Setup Sheet

final class PasscodeSetupViewController: UIViewController {
    private let unlockField = UITextField()
    private let confirmUnlockField = UITextField()
    private let panicField = UITextField()
    private let errorLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "初始化 ZBrowser"
        view.backgroundColor = .systemGroupedBackground

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 14
        view.addSubview(stack)

        let desc = UILabel()
        desc.text = "请设置进入里层模式的密码。以后只需在首页搜索框输入该密码并前往，即可无缝进入里层。本页面仅在首次启动时显示。"
        desc.numberOfLines = 0
        desc.font = .systemFont(ofSize: 14)
        desc.textColor = .secondaryLabel
        stack.addArrangedSubview(desc)

        configureField(unlockField, placeholder: "设置里层解锁密码（必填）")
        configureField(confirmUnlockField, placeholder: "再次确认解锁密码")
        configureField(panicField, placeholder: "设置紧急自毁密码（选填，输入即清空里层数据）")

        stack.addArrangedSubview(unlockField)
        stack.addArrangedSubview(confirmUnlockField)
        stack.addArrangedSubview(panicField)

        errorLabel.font = .systemFont(ofSize: 13)
        errorLabel.textColor = .systemRed
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        stack.addArrangedSubview(errorLabel)

        let saveButton = UIButton(type: .system)
        saveButton.setTitle("完成设置", for: .normal)
        saveButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        saveButton.backgroundColor = .systemBlue
        saveButton.setTitleColor(.white, for: .normal)
        saveButton.layer.cornerRadius = 10
        saveButton.heightAnchor.constraint(equalToConstant: 46).isActive = true
        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        stack.addArrangedSubview(saveButton)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20)
        ])
    }

    private func configureField(_ field: UITextField, placeholder: String) {
        field.placeholder = placeholder
        field.isSecureTextEntry = true
        field.borderStyle = .roundedRect
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.heightAnchor.constraint(equalToConstant: 44).isActive = true
    }

    @objc private func saveTapped() {
        let unlock = (unlockField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let confirm = (confirmUnlockField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let panic = (panicField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        guard !unlock.isEmpty else {
            showError("请输入解锁密码")
            return
        }
        guard unlock == confirm else {
            showError("两次输入的解锁密码不一致")
            return
        }

        do {
            try VaultAuthManager.shared.configurePasscodes(unlock: unlock, panic: panic.isEmpty ? nil : panic)
            dismiss(animated: true)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func showError(_ message: String) {
        errorLabel.text = message
        errorLabel.isHidden = false
    }
}
