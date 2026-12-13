//
//  TabBarController.swift
//  AltStore
//
//  Created by Riley Testut on 9/19/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

extension TabBarController
{
    // KazuSign: the News, Sources, and Browse tabs are removed, leaving only
    // My Apps and Settings. These raw values are the indices into
    // `viewControllers` *after* `viewDidLoad()` filters out the removed tabs,
    // so they intentionally no longer match the storyboard tab order
    // (News, Sources, Browse, My Apps, Settings).
    private enum Tab: Int, CaseIterable
    {
        case myApps
        case settings
    }
}

final class TabBarController: UITabBarController
{
    private var initialSegue: (identifier: String, sender: Any?)?

    private var _viewDidAppear = false

    required init?(coder aDecoder: NSCoder)
    {
        super.init(coder: aDecoder)

        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.importApp(_:)), name: AppDelegate.importAppDeepLinkNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.presentSources(_:)), name: AppDelegate.addSourceDeepLinkNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.openErrorLog(_:)), name: ToastView.openErrorLogNotification, object: nil)
    }

    override func viewDidLoad()
    {
        super.viewDidLoad()
        debugLog("[TabBarController] viewDidLoad()")

        self.removeUnusedTabs()
    }

    override func viewDidAppear(_ animated: Bool)
    {
        super.viewDidAppear(animated)
        debugLog("[TabBarController] viewDidAppear() — TabBarController is now visible")

        _viewDidAppear = true

        if let (identifier, sender) = self.initialSegue
        {
            self.initialSegue = nil
            self.performSegue(withIdentifier: identifier, sender: sender)
        }
    }

    override func performSegue(withIdentifier identifier: String, sender: Any?)
    {
        guard _viewDidAppear else {
            self.initialSegue = (identifier, sender)
            return
        }

        super.performSegue(withIdentifier: identifier, sender: sender)
    }
}

private extension TabBarController
{
    /// KazuSign: drop the News, Sources, and Browse tabs defined in the
    /// storyboard, keeping only My Apps (first) and Settings (second) so
    /// their indices match `Tab.myApps` / `Tab.settings`.
    ///
    /// Tabs are identified by the type of each navigation controller's root
    /// view controller rather than by storyboard index, so reordering tabs
    /// in the storyboard cannot silently keep/remove the wrong tab. If
    /// either tab cannot be found (unexpected storyboard change), the
    /// storyboard tabs are left untouched instead of showing a broken,
    /// partially-filtered tab bar. Needs proper testing on device.
    func removeUnusedTabs()
    {
        guard let viewControllers = self.viewControllers else { return }

        func rootViewController(of viewController: UIViewController) -> UIViewController
        {
            return (viewController as? UINavigationController)?.viewControllers.first ?? viewController
        }

        let myAppsViewController = viewControllers.first { rootViewController(of: $0) is MyAppsViewController }
        let settingsViewController = viewControllers.first { rootViewController(of: $0) is SettingsViewController }

        let remainingViewControllers = [myAppsViewController, settingsViewController].compactMap { $0 }
        guard remainingViewControllers.count == Tab.allCases.count else {
            debugLog("[KazuSign] Could not identify My Apps/Settings tabs; leaving storyboard tabs unchanged.")
            if let myAppsViewController, let index = viewControllers.firstIndex(of: myAppsViewController)
            {
                self.selectedIndex = index
            }
            return
        }

        self.viewControllers = remainingViewControllers
        self.selectedIndex = Tab.myApps.rawValue
    }

    /// Selects a tab using the post-filtering `Tab` indices, forcing
    /// `viewDidLoad()` (and thus tab filtering) to run first so a deep link
    /// arriving before the tab bar is on screen cannot select a tab by its
    /// old storyboard index.
    private func selectTab(_ tab: Tab)
    {
        self.loadViewIfNeeded()
        self.selectedIndex = tab.rawValue
    }
}

extension TabBarController
{
    /// KazuSign: the Sources tab no longer exists, so the add-source deep
    /// link and "sources failed to load" toasts that used to open it now
    /// fall back to the My Apps tab. The selector is kept because existing
    /// call sites (LaunchViewController, MyAppsViewController, and the
    /// now-unreachable Browse/News view controllers) reference it.
    @objc func presentSources(_ sender: Any)
    {
        if let notification = (sender as? Notification), let sourceURL = notification.userInfo?[AppDelegate.addSourceDeepLinkURLKey] as? URL
        {
            debugLog("[KazuSign] Ignoring add-source deep link (Sources tab removed): \(sourceURL)")
        }

        if let presentedViewController = self.presentedViewController
        {
            presentedViewController.dismiss(animated: true) {
                self.selectTab(.myApps)
            }

            return
        }

        self.selectTab(.myApps)
    }
}

private extension TabBarController
{
    @objc func importApp(_ notification: Notification)
    {
        self.selectTab(.myApps)
    }

    @objc func openErrorLog(_ notification: Notification)
    {
        self.selectTab(.settings)
    }
}
