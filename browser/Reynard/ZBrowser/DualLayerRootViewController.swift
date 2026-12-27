//
//  DualLayerRootViewController.swift
//  ZBrowser
//

import Foundation
import UIKit

/// Root controller coordinating Surface Layer (WKWebView) and Hidden Layer (Reynard Gecko).
/// Starts in Surface Layer on every launch; lazily boots Hidden Layer only after passcode unlock;
/// hides Hidden Layer from iOS App Switcher snapshots and locks back to Surface Layer on background.
final class DualLayerRootViewController: UIViewController {
    private let windowScene: UIWindowScene
    private let draggedTabID: UUID?

    private let surfaceVC = SurfaceBrowserViewController()
    private var hiddenBrowserWindow: BrowserWindow?
    private var hiddenRootVC: UIViewController?

    private var isUnlocked = false
    private var backgroundTimestamp: Date?

    private let privacyCoverView = UIView()
    private let hiddenOverlayButton = UIButton(type: .system)

    init(windowScene: UIWindowScene, draggedTabID: UUID?) {
        self.windowScene = windowScene
        self.draggedTabID = draggedTabID
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        embedChild(surfaceVC)
        surfaceVC.onUnlockHiddenLayer = { [weak self] in
            self?.unlockHiddenLayer()
        }
        surfaceVC.onPanicWipeTriggered = { [weak self] in
            self?.teardownHiddenLayerAfterPanic()
        }

        setupHiddenQuickButton()
        setupPrivacyCover()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePanicWipeNotification),
            name: .zbrowserDidPanicWipe,
            object: nil
        )
    }

    // MARK: - Layer Switching

    func unlockHiddenLayer() {
        guard !isUnlocked else { return }
        isUnlocked = true
        backgroundTimestamp = nil

        if hiddenBrowserWindow == nil {
            let bw = BrowserWindowManager.shared.connectEmbedded(windowScene, draggedTabID: draggedTabID)
            hiddenBrowserWindow = bw
            let root = bw.rootController
            hiddenRootVC = root
            embedChild(root)
        } else if let hiddenRootVC {
            hiddenRootVC.view.isHidden = false
            view.bringSubviewToFront(hiddenRootVC.view)
        }

        surfaceVC.view.isHidden = true
        hiddenOverlayButton.isHidden = false
        view.bringSubviewToFront(hiddenOverlayButton)

        hiddenBrowserWindow?.setForeground(true)
        hiddenBrowserWindow?.sceneDidBecomeActive()

        // Trigger incremental background sync in Hidden Layer
        Task {
            await ZBrowserSyncEngine.shared.syncIfConfigured()
        }
    }

    func lockToSurface() {
        guard isUnlocked else { return }
        isUnlocked = false

        hiddenBrowserWindow?.sceneWillResignActive()
        hiddenBrowserWindow?.setForeground(false)

        hiddenRootVC?.view.isHidden = true
        hiddenOverlayButton.isHidden = true
        surfaceVC.view.isHidden = false
        view.bringSubviewToFront(surfaceVC.view)
    }

    private func teardownHiddenLayerAfterPanic() {
        isUnlocked = false
        if let hiddenRootVC {
            hiddenRootVC.willMove(toParent: nil)
            hiddenRootVC.view.removeFromSuperview()
            hiddenRootVC.removeFromParent()
        }
        if let hiddenBrowserWindow {
            BrowserWindowManager.shared.disconnect(hiddenBrowserWindow)
        }
        hiddenRootVC = nil
        hiddenBrowserWindow = nil
        hiddenOverlayButton.isHidden = true
        surfaceVC.view.isHidden = false
        view.bringSubviewToFront(surfaceVC.view)
    }

    @objc private func handlePanicWipeNotification() {
        teardownHiddenLayerAfterPanic()
    }

    // MARK: - Scene Lifecycle Forwarding

    func sceneDidBecomeActive() {
        privacyCoverView.isHidden = true

        if isUnlocked, let bgTime = backgroundTimestamp {
            let elapsed = Date().timeIntervalSince(bgTime)
            if Int(elapsed) >= VaultAuthManager.shared.autoLockSeconds {
                lockToSurface()
            }
        }
        backgroundTimestamp = nil

        if isUnlocked {
            hiddenBrowserWindow?.sceneDidBecomeActive()
        }
    }

    func sceneWillResignActive() {
        if isUnlocked {
            // Cover Hidden Layer immediately so iOS App Switcher never leaks hidden content
            privacyCoverView.isHidden = false
            view.bringSubviewToFront(privacyCoverView)
            hiddenBrowserWindow?.sceneWillResignActive()
        }
    }

    func sceneWillEnterForeground() {
        if isUnlocked {
            hiddenBrowserWindow?.setForeground(true)
        }
    }

    func sceneDidEnterBackground() {
        if isUnlocked {
            backgroundTimestamp = Date()
            if VaultAuthManager.shared.autoLockSeconds == 0 {
                lockToSurface()
            } else {
                hiddenBrowserWindow?.setForeground(false)
            }
        }
    }

    func sceneDidDisconnect() {
        if let hiddenBrowserWindow {
            BrowserWindowManager.shared.disconnect(hiddenBrowserWindow)
        }
        hiddenBrowserWindow = nil
        hiddenRootVC = nil
    }

    func interfaceOrientationDidChange(to orientation: UIInterfaceOrientation) {
        hiddenBrowserWindow?.interfaceOrientationDidChange(to: orientation)
    }

    func openExternalInput(_ input: String) {
        if isUnlocked, let hiddenBrowserWindow {
            hiddenBrowserWindow.openExternalInput(input)
        } else {
            surfaceVC.loadExternalURLString(input)
        }
    }

    // MARK: - Hidden Layer Floating Quick Control

    private func setupHiddenQuickButton() {
        hiddenOverlayButton.translatesAutoresizingMaskIntoConstraints = false
        hiddenOverlayButton.setImage(UIImage(systemName: "lock.shield.fill"), for: .normal)
        hiddenOverlayButton.tintColor = .white
        hiddenOverlayButton.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        hiddenOverlayButton.layer.cornerRadius = 20
        hiddenOverlayButton.layer.masksToBounds = true
        hiddenOverlayButton.isHidden = true
        hiddenOverlayButton.addTarget(self, action: #selector(quickButtonTapped), for: .touchUpInside)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(quickButtonLongPressed(_:)))
        longPress.minimumPressDuration = 0.45
        hiddenOverlayButton.addGestureRecognizer(longPress)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(quickButtonDragged(_:)))
        hiddenOverlayButton.addGestureRecognizer(pan)

        view.addSubview(hiddenOverlayButton)
        NSLayoutConstraint.activate([
            hiddenOverlayButton.widthAnchor.constraint(equalToConstant: 40),
            hiddenOverlayButton.heightAnchor.constraint(equalToConstant: 40),
            hiddenOverlayButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            hiddenOverlayButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -110)
        ])
    }

    private func setupPrivacyCover() {
        privacyCoverView.translatesAutoresizingMaskIntoConstraints = false
        privacyCoverView.backgroundColor = .systemBackground
        privacyCoverView.isHidden = true
        view.addSubview(privacyCoverView)

        NSLayoutConstraint.activate([
            privacyCoverView.topAnchor.constraint(equalTo: view.topAnchor),
            privacyCoverView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            privacyCoverView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            privacyCoverView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    @objc private func quickButtonTapped() {
        // Single tap immediately drops back to Surface Layer
        lockToSurface()
    }

    @objc private func quickButtonLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let settingsVC = ZBrowserVaultSettingsViewController()
        settingsVC.onRequestLockToSurface = { [weak self] in
            self?.lockToSurface()
        }
        let nav = UINavigationController(rootViewController: settingsVC)
        present(nav, animated: true)
    }

    @objc private func quickButtonDragged(_ gesture: UIPanGestureRecognizer) {
        guard let button = gesture.view else { return }
        let translation = gesture.translation(in: view)
        button.center = CGPoint(
            x: max(24, min(view.bounds.width - 24, button.center.x + translation.x)),
            y: max(view.safeAreaInsets.top + 24, min(view.bounds.height - view.safeAreaInsets.bottom - 24, button.center.y + translation.y))
        )
        gesture.setTranslation(.zero, in: view)
    }

    private func embedChild(_ child: UIViewController) {
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        child.didMove(toParent: self)
    }
}
