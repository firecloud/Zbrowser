//
//  SceneDelegate.swift
//  ZBrowser
//

import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var dualLayerRoot: DualLayerRootViewController?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = (scene as? UIWindowScene) else { return }

        let draggedTabID = connectionOptions.userActivities.lazy.compactMap(\.draggedTabID).first
        let rootVC = DualLayerRootViewController(windowScene: windowScene, draggedTabID: draggedTabID)
        let appWindow = UIWindow(windowScene: windowScene)
        appWindow.overrideUserInterfaceStyle = AppAppearanceController.userInterfaceStyle(for: Prefs.AppearanceSettings.appAppearance)
        appWindow.rootViewController = rootVC
        appWindow.makeKeyAndVisible()

        self.window = appWindow
        self.dualLayerRoot = rootVC

        handleIncomingURLContexts(connectionOptions.urlContexts)
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        handleIncomingURLContexts(URLContexts)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        dualLayerRoot?.sceneDidDisconnect()
        dualLayerRoot = nil
        window = nil
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        dualLayerRoot?.sceneDidBecomeActive()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        dualLayerRoot?.sceneWillResignActive()
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        didUpdate previousCoordinateSpace: UICoordinateSpace,
        interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation,
        traitCollection previousTraitCollection: UITraitCollection
    ) {
        dualLayerRoot?.interfaceOrientationDidChange(to: windowScene.interfaceOrientation)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        dualLayerRoot?.sceneWillEnterForeground()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        dualLayerRoot?.sceneDidEnterBackground()
    }

    private func handleIncomingURLContexts(_ urlContexts: Set<UIOpenURLContext>) {
        guard let incomingURL = urlContexts.first?.url,
              let browserInput = browserInput(from: incomingURL) else {
            return
        }

        dualLayerRoot?.openExternalInput(browserInput)
    }

    private func browserInput(from incomingURL: URL) -> String? {
        guard let scheme = incomingURL.scheme?.lowercased() else {
            return nil
        }

        if scheme == "http" || scheme == "https" {
            return incomingURL.absoluteString
        }

        guard (scheme == "zbrowser" || scheme == "reynard"),
              let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
              let input = components.queryItems?.first(where: { $0.name == "url" })?.value else {
            return nil
        }

        return input
    }
}
