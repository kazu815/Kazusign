//
//  UIApplication+AppExtension.swift
//  DeltaCore
//
//  Created by Riley Testut on 6/14/18.
//  Copyright © 2018 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

public extension UIApplication
{
    // Cannot normally use UIApplication.shared from extensions, so we get around this by calling value(forKey:).
    class var alt_shared: UIApplication? {
        return UIApplication.value(forKey: "sharedApplication") as? UIApplication
    }
    
    var alt_keyWindow: UIWindow? {
        return connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first
    }
    
    func topViewController(base: UIViewController? = nil) -> UIViewController? {
        let root = base ?? alt_keyWindow?.rootViewController
        if let nav = root as? UINavigationController {
            return topViewController(base: nav.visibleViewController ?? nav.topViewController)
        }
        if let tab = root as? UITabBarController {
            return topViewController(base: tab.selectedViewController)
        }
        if let presented = root?.presentedViewController {
            return topViewController(base: presented)
        }
        return root
    }
}

public extension UIViewController
{
    /// KazuSign: presenting (especially UIDocumentPickerViewController)
    /// while an action sheet / alert / context menu is still dismissing
    /// intermittently produced a black, stuck picker on iPad. Wait until
    /// any dismissal transition has finished and present from the
    /// topmost view controller instead of a covered one.
    /// needs proper testing on device.
    func kazuPresentSafely(_ viewControllerToPresent: UIViewController, animated: Bool = true, attempt: Int = 0)
    {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Prefer presenting from self when self is actually in a
            // window; topViewController() can otherwise land on a
            // controller in another scene or one that is on its way
            // out, which left the document picker blank on iPad.
            let basePresenter: UIViewController
            if self.viewIfLoaded?.window != nil {
                basePresenter = self
            } else if let top = UIApplication.alt_shared?.topViewController(),
                      top.viewIfLoaded?.window != nil {
                basePresenter = top
            } else {
                basePresenter = self
            }
            // If self legitimately presents a stable sheet, stack on
            // top of it; only a dismissing presented controller is a
            // reason to wait.
            var presenter = basePresenter
            while let presented = presenter.presentedViewController,
                  !presented.isBeingDismissed,
                  presented.transitionCoordinator == nil {
                presenter = presented
            }
            let busy = presenter.isBeingDismissed
                || presenter.isBeingPresented
                || presenter.transitionCoordinator != nil
                || presenter.presentedViewController != nil
                || presenter.viewIfLoaded?.window == nil
            if busy && attempt < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.kazuPresentSafely(viewControllerToPresent, animated: animated, attempt: attempt + 1)
                }
                return
            }
            if busy {
                NSLog("[KazuSign] kazuPresentSafely: presenter still busy after retries, presenting anyway from %@", String(describing: type(of: presenter)))
            }
            presenter.present(viewControllerToPresent, animated: animated, completion: nil)
        }
    }
}
