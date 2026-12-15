//
//  AuthenticationViewController.swift
//  AltStore
//
//  Created by Riley Testut on 9/5/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

import SideSign

final class AuthenticationViewController: UIViewController
{
    var authenticationHandler: ((String, String, @escaping (Result<(ALTAccount, ALTAppleAPISession), Error>) -> Void) -> Void)?
    var completionHandler: (((ALTAccount, ALTAppleAPISession, String)?) -> Void)?
    
    private weak var toastView: ToastView?
    private var isAuthenticating = false
    
    @IBOutlet private var appleIDTextField: UITextField!
    @IBOutlet private var passwordTextField: UITextField!
    @IBOutlet private var signInButton: UIButton!
    
    @IBOutlet private var appleIDBackgroundView: UIView!
    @IBOutlet private var passwordBackgroundView: UIView!
    
    @IBOutlet private var scrollView: UIScrollView!
    @IBOutlet private var contentStackView: UIStackView!
    
    override func viewDidLoad()
    {
        super.viewDidLoad()
        
        // fetch anisette servers asap when loading Auth Screen (if list is empty)
        Task {
            if await AnisetteServersManager.shared.getActiveServerURLs().isEmpty {
                let sourceURL = UserDefaults.standard.menuAnisetteList
                do {
                    _ = try await AnisetteServersManager.shared.syncWithRemote(sourceURLString: sourceURL, forceRemote: true)
                    debugLog("AuthenticationViewController: Server list refresh request completed for sourceURL: \(sourceURL)")
                } catch {
                    debugLog("AuthenticationViewController: Server list refresh request Failed for sourceURL: \(sourceURL) Error: \(error)")
                }
            }
        }
        
        self.signInButton.activityIndicatorView.style = .medium
        self.signInButton.activityIndicatorView.color = .white
        
        for view in [self.appleIDBackgroundView!, self.passwordBackgroundView!, self.signInButton!]
        {
            #if !os(tvOS)
            view.clipsToBounds = true
            #endif
            view.layer.cornerRadius = 16
        }

        self.appleIDTextField.autocapitalizationType = .none
        self.appleIDTextField.autocorrectionType = .no
        self.appleIDTextField.spellCheckingType = .no
        self.appleIDTextField.smartQuotesType = .no
        self.appleIDTextField.smartDashesType = .no
        self.appleIDTextField.smartInsertDeleteType = .no
        self.appleIDTextField.keyboardType = .emailAddress
        self.appleIDTextField.textContentType = .username

        self.passwordTextField.autocapitalizationType = .none
        self.passwordTextField.autocorrectionType = .no
        self.passwordTextField.spellCheckingType = .no
        self.passwordTextField.smartQuotesType = .no
        self.passwordTextField.smartDashesType = .no
        self.passwordTextField.smartInsertDeleteType = .no
        self.passwordTextField.textContentType = .password

        #if os(tvOS)
        self.appleIDBackgroundView.backgroundColor = .clear
        self.passwordBackgroundView.backgroundColor = .clear
        self.appleIDBackgroundView.isUserInteractionEnabled = true
        self.passwordBackgroundView.isUserInteractionEnabled = true
        self.appleIDTextField.borderStyle = .roundedRect
        self.passwordTextField.borderStyle = .roundedRect
        #endif

        if UIScreen.main.isExtraCompactHeight
        {
            self.contentStackView.spacing = 20
        }
        
        self.appleIDTextField.delegate = self
        self.passwordTextField.delegate = self

        NotificationCenter.default.addObserver(self, selector: #selector(AuthenticationViewController.textFieldDidChangeText(_:)), name: UITextField.textDidChangeNotification, object: self.appleIDTextField)
        NotificationCenter.default.addObserver(self, selector: #selector(AuthenticationViewController.textFieldDidChangeText(_:)), name: UITextField.textDidChangeNotification, object: self.passwordTextField)
        
        self.update()
    }
    
    override func viewDidDisappear(_ animated: Bool)
    {
        super.viewDidDisappear(animated)
        
        self.signInButton.isIndicatingActivity = false
        self.toastView?.dismiss()
    }

    override var keyCommands: [UIKeyCommand]? {
        return [
            UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTabKey(_:))),
            UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(handleShiftTabKey(_:)))
        ]
    }

    @objc private func handleTabKey(_ command: UIKeyCommand) {
        if self.appleIDTextField.isFirstResponder {
            self.passwordTextField.becomeFirstResponder()
        } else if self.passwordTextField.isFirstResponder {
            self.appleIDTextField.becomeFirstResponder()
        }
    }

    @objc private func handleShiftTabKey(_ command: UIKeyCommand) {
        if self.passwordTextField.isFirstResponder {
            self.appleIDTextField.becomeFirstResponder()
        } else if self.appleIDTextField.isFirstResponder {
            self.passwordTextField.becomeFirstResponder()
        }
    }
}

private extension AuthenticationViewController
{
    func update()
    {
        if let _ = self.validate()
        {
            self.signInButton.isEnabled = true
            self.signInButton.alpha = 1.0
        }
        else
        {
            self.signInButton.isEnabled = false
            self.signInButton.alpha = 0.6
        }
    }
    
    func validate() -> (String, String)?
    {
        // KazuSign: don't trim the password; leading/trailing spaces
        // are valid password characters and trimming them caused
        // unexplained "incorrect password" failures.
        guard
            let emailAddress = self.appleIDTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !emailAddress.isEmpty,
            let password = self.passwordTextField.text, !password.isEmpty
        else { return nil }

        return (emailAddress, password)
    }
}

private extension AuthenticationViewController
{
    @IBAction func authenticate()
    {
        // KazuSign: ignore double-taps / Return-key repeats while an
        // attempt is running; a second call would overwrite the
        // pending completion handler and strand the spinner.
        guard !self.isAuthenticating,
              let authenticationHandler = self.authenticationHandler,
              let (emailAddress, password) = self.validate() else { return }

        self.isAuthenticating = true
        self.appleIDTextField.resignFirstResponder()
        self.passwordTextField.resignFirstResponder()

        self.signInButton.isIndicatingActivity = true
        self.signInButton.isEnabled = false

        authenticationHandler(emailAddress, password) { [weak self] (result) in
            guard let self = self else { return }
            self.isAuthenticating = false
            switch result
            {
            case .failure(DeveloperPortalError.userCancelled):
                debugLog("AuthenticationViewController: Two-factor authentication cancelled by user.")
                DispatchQueue.main.async {
                    self.signInButton.isIndicatingActivity = false
                    self.update()
                }

            case .failure(let error) where error is CancellationError:
                debugLog("AuthenticationViewController: Authentication cancelled.")
                DispatchQueue.main.async {
                    self.signInButton.isIndicatingActivity = false
                    self.update()
                }

            case .failure(DeveloperPortalError.accountRepairRequired):
                debugLog("AuthenticationViewController: Account repair cancelled by user.")
                DispatchQueue.main.async {
                    self.signInButton.isIndicatingActivity = false
                    self.update()
                }

            case .failure(let error as NSError):
                debugLog("AuthenticationViewController: Authentication failed with error: \(error)")
                DispatchQueue.main.async {
                    let message = Self.japaneseSignInErrorMessage(for: error)
                    let toastView = ToastView(text: "サインインに失敗しました", detailText: message)
                    toastView.show(in: self)
                    toastView.backgroundColor = .white
                    toastView.textLabel.textColor = .altPrimary
                    toastView.detailTextLabel.textColor = .altPrimary
                    self.toastView = toastView
                    
                    self.signInButton.isIndicatingActivity = false
                    self.update()
                }

            case .success((let account, let session)):
                DispatchQueue.main.async {
                    UIView.performWithoutAnimation {
                        let title = NSLocalizedString("Authenticated", comment: "")
                        let image = UIImage(systemName: "checkmark.circle.fill")
                        self.signInButton.setTitle(title, for: .normal)
                        self.signInButton.setImage(image, for: .normal)
                        self.signInButton.isIndicatingActivity = false
                        self.signInButton.layoutIfNeeded()
                    }
                }
                self.completionHandler?((account, session, password))
            }
            
            DispatchQueue.main.async {
                self.scrollView.setContentOffset(CGPoint(x: 0, y: -self.view.safeAreaInsets.top), animated: true)
            }
        }
    }
    
    @IBAction func cancel(_ sender: UIBarButtonItem)
    {
        self.dismiss(animated: true) { [weak self] in
            self?.completionHandler?(nil)
        }
    }
}

extension AuthenticationViewController: UITextFieldDelegate
{
    func textFieldShouldReturn(_ textField: UITextField) -> Bool
    {
        switch textField
        {
        case self.appleIDTextField: self.passwordTextField.becomeFirstResponder()
        case self.passwordTextField: self.authenticate()
        default: break
        }
        
        self.update()
        
        return false
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool
    {
        if string == "\t"
        {
            switch textField
            {
            case self.appleIDTextField: self.passwordTextField.becomeFirstResponder()
            case self.passwordTextField: self.appleIDTextField.becomeFirstResponder()
            default: break
            }
            return false
        }
        return true
    }
    
    func textFieldDidBeginEditing(_ textField: UITextField)
    {
        guard UIScreen.main.isExtraCompactHeight else { return }
        
        // Position all the controls within visible frame.
        var contentOffset = self.scrollView.contentOffset
        contentOffset.y = 44
        self.scrollView.setContentOffset(contentOffset, animated: true)
    }
}

extension AuthenticationViewController
{
    // KazuSign: map the common sign-in failures to Japanese guidance.
    static func japaneseSignInErrorMessage(for error: Error) -> String
    {
        if let operationError = error as? OperationError {
            return operationError.localizedDescription
        }

        let text = error.localizedDescription.lowercased()
        let nsError = error as NSError

        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
                 NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                 NSURLErrorDNSLookupFailed, NSURLErrorDataNotAllowed:
                return "ネットワークに接続できません。Wi-Fiに接続しているか確認して、もう一度試してください。"
            case NSURLErrorTimedOut:
                return OperationError.signInTimedOut.localizedDescription
            default:
                break
            }
        }

        if text.contains("503") {
            return "Apple側でサインインが一時的に拒否されています（503）。少し時間をおいてもう一度試してください。繰り返す場合は、設定でanisetteサーバーを変更するか、端末内anisetteを切り替えてください。"
        }
        if text.contains("401") || text.contains("incorrect") || text.contains("invalid password")
            || text.contains("your apple id or password") || text.contains("authentication failed") {
            return "Apple IDまたはパスワードが正しくありません。入力内容を確認してください（パスワードの前後の空白もそのまま送信されます）。"
        }
        if text.contains("locked") || text.contains("disabled") || text.contains("security reasons") {
            return "アカウントがロックされている可能性があります。account.apple.comでサインインしてロックを解除してから、もう一度試してください。"
        }
        if text.contains("verification code") || text.contains("two-factor") || text.contains("two factor") {
            return "2ファクタ認証の確認に失敗しました。最新の6桁コードでもう一度試してください。"
        }
        if text.contains("anisette") || text.contains("no servers") || text.contains("no server") {
            return "anisetteデータを取得できませんでした。Wi-Fi接続を確認し、設定でanisetteサーバーを変更してからもう一度試してください。"
        }
        if text.contains("certificate") && (text.contains("limit") || text.contains("maximum")) {
            return OperationError.certificateLimitReached.localizedDescription
        }
        if text.contains("app id") && (text.contains("limit") || text.contains("maximum")) {
            return OperationError.appIDLimitReached(available: 0, required: 1, earliestExpiration: nil).localizedDescription
        }

        return error.localizedDescription
    }

    @objc func textFieldDidChangeText(_ notification: Notification)
    {
        self.update()
    }

    #if os(tvOS)
    @objc private func focusAppleID()
    {
        self.appleIDTextField.becomeFirstResponder()
    }
    
    @objc private func focusPassword()
    {
        self.passwordTextField.becomeFirstResponder()
    }
    #endif
}
