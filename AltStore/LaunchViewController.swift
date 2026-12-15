//
//  LaunchViewController.swift
//  AltStore
//
//  Created by Riley Testut on 7/30/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

import SideSign
import UniformTypeIdentifiers
import CryptoKit
import SwiftUI

final class LaunchViewController: UIViewController {
    // KazuSign: launch state is tracked explicitly so that finishing
    // onboarding before the database is ready (or tapping a button twice)
    // can never strand the user on a blank screen or embed the main
    // interface twice.
    private var didBeginLaunchSequence = false
    private var isLaunchSequenceRunning = false
    private var databaseReady = false
    private var didTransitionToMainInterface = false
    private var didEmbedSplash = false
    private var splashViewModel = SplashViewModel()
    private var destinationViewController: TabBarController?
    private var startTime: Date?

    override func viewDidLoad() {
        super.viewDidLoad()
        debugLog("[LaunchViewController] viewDidLoad()")
        // Never force-unwrap the storyboard: a missing identifier must show
        // a recoverable error instead of crashing to a black screen.
        destinationViewController = storyboard?.instantiateViewController(withIdentifier: "tabBarController") as? TabBarController
        if destinationViewController == nil {
            debugLog("[LaunchViewController] Failed to instantiate tabBarController from storyboard.")
        }

        #if !os(tvOS)
            if !UserDefaults.standard.hasCompletedOnboarding {
                let hostingController = UIHostingController(rootView: OnboardingView { [weak self] in
                    Task { @MainActor in
                        self?.handleOnboardingFinished()
                    }
                })
                embed(child: hostingController)
                return
            }
        #endif

        embedSplash()
    }

    @MainActor
    private func embedSplash() {
        guard !didEmbedSplash else { return }
        didEmbedSplash = true
        let splashHosting = UIHostingController(rootView: SplashView(viewModel: splashViewModel))
        embed(child: splashHosting)
    }

    /// Onboarding can finish before (or after a failed) database start.
    /// Only enter the main interface once the database is ready; otherwise
    /// show the splash and (re)run the launch sequence, whose error alert
    /// offers Retry / Reset / Continue Anyway.
    @MainActor
    private func handleOnboardingFinished() {
        if databaseReady {
            transitionToMainInterface()
            #if !targetEnvironment(simulator)
            detectAndImportAccountFile()
            #endif
            return
        }
        embedSplash()
        splashViewModel.updateStatus("準備しています…")
        if !isLaunchSequenceRunning {
            Task { await self.runLaunchSequence() }
        }
    }

    /// The view controller that can actually present right now. Presenting
    /// from `self` while onboarding (or a sheet it presented) is on screen
    /// silently drops alerts, which used to lose launch errors entirely.
    @MainActor
    private var topmostViewController: UIViewController {
        var top: UIViewController = self
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }

    @MainActor
    private func embed(child: UIViewController) {
        child.loadViewIfNeeded()
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child.view)
        child.didMove(toParent: self)

        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        debugLog("LaunchViewController.viewDidAppear() invoked")
        super.viewDidAppear(animated)
        guard !didBeginLaunchSequence else { return }
        didBeginLaunchSequence = true
        startTime = Date()
        splashViewModel.updateStatus("起動しています…")

        Task { [weak self] in
            await self?.runLaunchSequence()
        }
        // Account-file import presents an alert, so it must wait until the
        // launch sequence has settled; racing it against onboarding or a
        // launch-error alert used to lose one of the two presentations.
        Task { [weak self] in
            await self?.doPostLaunch()
        }
    }

    @MainActor
    private func runLaunchSequence() async {
        // KazuSign: no retry cap; a capped Retry button is a dead end.
        // Concurrent runs (Retry + onboarding completion) are coalesced.
        guard !isLaunchSequenceRunning else { return }
        isLaunchSequenceRunning = true
        defer { isLaunchSequenceRunning = false }
        do {
            try await DatabaseManager.shared.start()
            await self.finishLaunching()
        } catch {
            self.handleLaunchError(error, retryCallback: { [weak self] in
                await self?.runLaunchSequence()
            })
        }
    }

    @MainActor
    private func doPostLaunch() async {
        #if !targetEnvironment(simulator)
        // Wait for the launch sequence so this prompt cannot collide with
        // the launch-error alert or onboarding sheets.
        while isLaunchSequenceRunning {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        guard databaseReady else { return }
        #if !os(tvOS)
        // Do not interrupt onboarding; handleOnboardingFinished re-checks.
        guard UserDefaults.standard.hasCompletedOnboarding else { return }
        #endif
        detectAndImportAccountFile()
        #endif
    }

    @MainActor
    func displayError(_ msg: String) {
        debugLog("[KazuSign] \(msg)")
        let alert = UIAlertController(title: "KazuSignの起動エラー", message: msg, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        topmostViewController.present(alert, animated: true)
    }

    @MainActor
    func detectAndImportAccountFile() {
        let accountFileURL = FileManager.default.documentsDirectory.appendingPathComponent(AppConstants.accountConfigurationFileName)
        guard FileManager.default.fileExists(atPath: accountFileURL.path) else { return }
        guard let data = try? Data(contentsOf: accountFileURL) else { return }
        
        let checksum = SHA256.hash(data: data).compactMap { String(format: "%02x", $0) }.joined()
        guard checksum != UserDefaults.standard.acctFileChecksum else {
            debugLog("[LaunchViewController] Skipping import for \(accountFileURL.lastPathComponent): checksum unchanged.")
            return
        }

        let presenter = topmostViewController
        let alert = ImportAccountAlertController.make(data: data, checksum: checksum, presentingViewController: presenter)
        presenter.present(alert, animated: true)
    }

    @MainActor
    func handleLaunchError(_ error: Error, retryCallback: (() async -> Void)? = nil) {
        let (title, message, extraActions) = self.parseLaunchErrorDetails(error, retryCallback: retryCallback)

        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        extraActions.forEach { alert.addAction($0) }
        alert.addAction(UIAlertAction(title: "再試行", style: .default) { _ in
            Task { await retryCallback?() }
        })
        // KazuSign: never trap the user on this alert. If onboarding is
        // still incomplete, stay on it (finishing it re-runs the launch
        // sequence); otherwise enter the main interface anyway.
        alert.addAction(UIAlertAction(title: "このまま続ける", style: .cancel) { [weak self] _ in
            guard let self else { return }
            #if !os(tvOS)
            if !UserDefaults.standard.hasCompletedOnboarding {
                return
            }
            #endif
            self.transitionToMainInterface()
        })
        topmostViewController.present(alert, animated: true)
    }

    @MainActor
    private func parseLaunchErrorDetails(_ error: Error, retryCallback: (() async -> Void)?) -> (title: String, message: String, extraActions: [UIAlertAction]) {
        // Every database failure offers the same escape hatch: resetting
        // the database. Offering it only for downgrades left migration
        // failures with no way out except entering a broken main screen.
        let resetAction = UIAlertAction(title: "データベースをリセット", style: .destructive) { _ in
            DatabaseManager.recreateDatabase()
            Task { await retryCallback?() }
        }
        let resetNote = "「データベースをリセット」を選ぶと、アカウント情報とアプリ一覧が消えて最初からやり直せます（ペアリングファイルは残ります）。"

        if let dbError = error as? DatabaseError {
            let reason: String
            switch dbError {
            case .databaseDowngradeDetected(let r), .missingAppGroup(let r), .migrationFailed(let r):
                reason = r
            }
            return (
                title: dbError.errorDescription ?? "データベースエラー",
                message: reason + "\n\n" + resetNote,
                extraActions: [resetAction]
            )
        }

        let nsError = error as NSError
        let desc = ([nsError.debugDescription] + nsError.underlyingErrors.map { ($0 as NSError).debugDescription }).joined(separator: "\n\n")
        return (
            title: "KazuSignを起動できませんでした",
            message: "まず「再試行」を押してください。何度も失敗する場合は、空き容量を確認してから「データベースをリセット」を選んでください。\n\n" + resetNote + "\n\n" + desc,
            extraActions: [resetAction]
        )
    }

    @MainActor
    func finishLaunching() async {
        guard !databaseReady else {
            // Already finished once; just make sure the user can proceed.
            #if !os(tvOS)
            if UserDefaults.standard.hasCompletedOnboarding {
                transitionToMainInterface()
            }
            #else
            transitionToMainInterface()
            #endif
            return
        }
        databaseReady = true

        // Reconciling is bookkeeping, not a launch gate: never let it hold
        // the splash screen hostage. The lists refresh when it lands.
        Task.detached {
            await AppManager.shared.reconcileInstalledApps()
        }
        AppManager.shared.updateAllSources { [weak self] result in
            guard case .failure(let error) = result else { return }
            debugLog("Failed to update sources on launch. \(error.localizedDescription)")

            let errorDesc = ErrorProcessing(.fullError).getDescription(error: error as NSError)
            debugLog("Failed to update sources on launch. \(errorDesc)")

            // Only toast once the main interface is actually on screen;
            // during onboarding the tab bar is not in the window yet.
            Task { @MainActor [weak self] in
                guard let self, self.didTransitionToMainInterface,
                      let destination = self.destinationViewController else { return }
                let toastView = ToastView(text: "一部のソースを読み込めませんでした", detailText: nil)
                toastView.addTarget(destination, action: #selector(TabBarController.presentSources), for: .touchUpInside)
                toastView.show(in: destination.selectedViewController ?? destination)
            }
        }
        updateKnownSources()

        #if !os(tvOS)
            if !UserDefaults.standard.hasCompletedOnboarding {
                return
            }
        #endif

        splashViewModel.updateStatus("もうすぐ開きます…")

        if let startTime {
            let elapsed = abs(startTime.timeIntervalSinceNow)
            let remaining = elapsed >= 1 ? 0 : 1 - elapsed
            try? await Task.sleep(nanoseconds: UInt64(remaining * 500_000_000))
        }

        transitionToMainInterface()
    }

    @MainActor
    private func transitionToMainInterface() {
        guard !didTransitionToMainInterface else { return }
        guard let destinationVC = destinationViewController else {
            // Storyboard problem: tell the user instead of crashing or
            // leaving a blank screen, and offer a re-instantiation retry.
            let alert = UIAlertController(
                title: "画面を開けませんでした",
                message: "メイン画面の読み込みに失敗しました。「再試行」を押してください。直らない場合は、KazuSignを入れ直してください。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "再試行", style: .default) { [weak self] _ in
                guard let self else { return }
                self.destinationViewController = self.storyboard?.instantiateViewController(withIdentifier: "tabBarController") as? TabBarController
                self.transitionToMainInterface()
            })
            topmostViewController.present(alert, animated: true)
            return
        }
        didTransitionToMainInterface = true

        embed(child: destinationVC)

        // Set initial alpha for fade-in
        destinationVC.view.alpha = 0

        UIView.transition(with: view, duration: 0.3, options: .transitionCrossDissolve) { [self] in
            for child in self.children where child !== destinationVC {
                child.view.alpha = 0
            }

            destinationVC.view.alpha = 1
        } completion: { [self] _ in
            debugLog("[LaunchViewController] Transition complete - exiting LaunchViewController, handing off to TabBarController")
            for child in self.children where child !== destinationVC {
                child.willMove(toParent: nil)
                child.view.removeFromSuperview()
                child.removeFromParent()
            }
            self.destinationViewController = destinationVC
            
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if AppBootManager.shared.needsPairingPrompt {
                    await AppBootManager.shared.promptForPairing(on: self.topmostViewController)
                }

                if AppBootManager.shared.needsSideJITPrompt {
                    SideJITManager.shared.presentJITPrompt(presentingVC: self.topmostViewController)
                }
            }
        }
    }

    func updateKnownSources() {
        AppManager.shared.updateKnownSources { result in
            switch result {
            case .failure(let error): debugLog("[KazuSign] Failed to update known sources: \(error)")
            case .success((_, let blockedSources)):
                DatabaseManager.shared.persistentContainer.performBackgroundTask { context in
                    let blockedSourceIDs = Set(blockedSources.lazy.map { $0.identifier })
                    let blockedSourceURLs = Set(blockedSources.lazy.compactMap { $0.sourceURL })
                    let predicate = NSPredicate(format: "%K IN %@ OR %K IN %@", #keyPath(Source.identifier), blockedSourceIDs, #keyPath(Source.sourceURL), blockedSourceURLs)
                    let sourceErrors = Source.all(satisfying: predicate, in: context).map { source in
                        let blocked = blockedSources.first { $0.identifier == source.identifier }
                        return SourceError.blocked(source, bundleIDs: blocked?.bundleIDs, existingSource: source)
                    }
                    guard !sourceErrors.isEmpty else { return }
                    Task { @MainActor in
                        for error in sourceErrors {
                            let title = "「\(error.$source.name)」はブロックされています"
                            let message = [error.localizedDescription, error.recoverySuggestion].compactMap { $0 }.joined(separator: "\n\n")
                            await self.topmostViewController.presentAlert(title: title, message: message)
                        }
                    }
                }
            }
        }
    }
}
