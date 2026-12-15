//
//  SignInFlowHandler.swift
//  SideStore
//
//  Created by Magesh K on 8/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import UIKit
import SideSign

class SignInFlowHandler: AnyObject, SignInHandler, AnisetteServerHandler {
    
    private weak var presentingViewController: UIViewController?
    private weak var presentedAuthVC: AuthenticationViewController?
    
    private var credentialsContinuation: CheckedContinuation<(String, String), Error>?
    private var activeAuthCompletionHandler: ((Result<(ALTAccount, ALTAppleAPISession), Error>) -> Void)?
    var showsDoItLater: Bool = false

    // KazuSign: set when the user cancels the sign-in screen, so a
    // failed attempt doesn't resurrect a fresh sign-in screen and
    // later prompts (2FA/team/revoke) don't appear after cancelling.
    private(set) var isCancelledByUser = false

    // KazuSign: true while a prompt is waiting for the user, so the
    // sign-in timeout clock pauses instead of firing during 2FA entry.
    private let waitingLock = NSLock()
    private var waitingCount = 0
    var isWaitingForUserInput: Bool {
        waitingLock.lock()
        defer { waitingLock.unlock() }
        return waitingCount > 0
    }
    private func beginWaitingForUser() {
        waitingLock.lock(); waitingCount += 1; waitingLock.unlock()
    }
    private func endWaitingForUser() {
        waitingLock.lock(); waitingCount = max(0, waitingCount - 1); waitingLock.unlock()
    }
    
    private lazy var navigationController: UINavigationController = {
        let storyboard = UIStoryboard(name: "Authentication", bundle: nil)
        let navigationController = storyboard.instantiateViewController(withIdentifier: "navigationController") as! UINavigationController
        navigationController.isModalInPresentation = true
        return navigationController
    }()
    
    init(presentingViewController: UIViewController?) {
        self.presentingViewController = presentingViewController
    }

    private var isPresenterAvailable: Bool {
        return self.presentingViewController != nil || self.navigationController.presentingViewController != nil
    }

    private var activePresenter: UIViewController? {
        // Walk to the topmost presented controller; presenting from a
        // controller that is already presenting something silently
        // fails in UIKit and would hang the awaiting continuation.
        var top: UIViewController?
        if self.navigationController.presentingViewController != nil {
            top = self.navigationController
        } else {
            top = self.presentingViewController
        }
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
    
    @MainActor
    func credentials() async throws -> (String, String) {
        if self.isCancelledByUser {
            throw OperationError.cancelled
        }
        guard self.credentialsContinuation == nil else {
            // A second concurrent request would overwrite the first
            // continuation and hang it forever.
            throw OperationError.cancelled
        }
        guard let presentingViewController = self.presentingViewController else {
            throw OperationError.invalidParameters("SignInFlowHandler: Cannot prompt for credentials because presentingViewController is nil")
        }
        
        if let _ = self.presentedAuthVC {
            return try await withCheckedThrowingContinuation { continuation in
                self.credentialsContinuation = continuation
            }
        }
        
        return try await withCheckedThrowingContinuation { continuation in
            self.credentialsContinuation = continuation
            
            let storyboard = UIStoryboard(name: "Authentication", bundle: nil)
            let authVC = storyboard.instantiateViewController(withIdentifier: "authenticationViewController") as! AuthenticationViewController
            self.presentedAuthVC = authVC
            
            authVC.authenticationHandler = { [weak self] (appleID, password, completionHandler) in
                guard let self = self else { return }
                self.activeAuthCompletionHandler = completionHandler
                if let credsContinuation = self.credentialsContinuation {
                    self.credentialsContinuation = nil
                    credsContinuation.resume(returning: (appleID, password))
                }
            }
            
            authVC.completionHandler = { [weak self] (result) in
                guard let self = self else { return }
                if result == nil {
                    // Cancelled
                    self.isCancelledByUser = true
                    if let credsContinuation = self.credentialsContinuation {
                        self.credentialsContinuation = nil
                        credsContinuation.resume(throwing: OperationError.cancelled)
                    }
                    self.presentedAuthVC = nil
                    
                    if self.navigationController.presentingViewController != nil {
                        self.navigationController.dismiss(animated: true)
                    }
                } else {
                    // Success (dismissed)
                    self.presentedAuthVC = nil
                }
            }
            
            self.navigationController.view.tintColor = .altInvertedPrimary
            self.navigationController.setViewControllers([authVC], animated: false)
            presentingViewController.present(self.navigationController, animated: true)
        }
    }
    
    @MainActor
    func handleSignInResult(_ result: Result<(ALTAccount, ALTAppleAPISession), Error>) async {
        if let completionHandler = self.activeAuthCompletionHandler {
            self.activeAuthCompletionHandler = nil
            switch result {
            case .success((let account, let session)):
                completionHandler(.success((account, session)))
            case .failure(let error):
                completionHandler(.failure(error))
            }
        }
    }
    
    @MainActor
    func verificationCode(for request: TwoFactorRequest) async throws -> TwoFactorResponse {
        if self.isCancelledByUser {
            return .cancel
        }
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        guard self.isPresenterAvailable else {
            throw OperationError.invalidParameters("SignInFlowHandler: Cannot prompt for 2FA verification code because presenting view controller is unavailable")
        }

        let errorMessage: String? = request.error

        if let errorMessage, !errorMessage.isEmpty {
            let shouldRetry = try await showErrorRetryAlert(message: errorMessage)
            guard shouldRetry else {
                return .cancel
            }
        }

        switch request {
        case .selectDeliveryMethod(let preferredMode, let phoneNumbers):
            return try await withCheckedThrowingContinuation { continuation in
                self.showDeliveryMethodDialog(
                    preferredMode: preferredMode,
                    phoneNumbers: phoneNumbers,
                    activeID: phoneNumbers.first?.id ?? "",
                    continuation: continuation
                )
            }

        case .trustedDevice:
            return try await promptCodeEntry(
                title: "Appleデバイスに送られた6桁の確認コードを入力してください。",
                phoneNumbers: [],
                activePhoneID: "",
                currentDeliveryMode: nil,
                isTrustedDevice: true
            )

        case .sms(let phoneNumbers, let activeID, _):
            let activePhone = phoneNumbers.first(where: { $0.id == activeID })
            let title: String
            if let activePhone, !activePhone.number.isEmpty {
                title = String(format: "SMSで %@ に送られた6桁の確認コードを入力してください。", activePhone.number)
            } else {
                title = "SMSで送られた6桁の確認コードを入力してください。"
            }
            return try await promptCodeEntry(
                title: title,
                phoneNumbers: phoneNumbers,
                activePhoneID: activeID,
                currentDeliveryMode: .sms,
                isTrustedDevice: false
            )

        case .voice(let phoneNumbers, let activeID, _):
            let activePhone = phoneNumbers.first(where: { $0.id == activeID })
            let title: String
            if let activePhone, !activePhone.number.isEmpty {
                title = String(format: "電話で %@ に伝えられた6桁の確認コードを入力してください。", activePhone.number)
            } else {
                title = "電話で伝えられた6桁の確認コードを入力してください。"
            }
            return try await promptCodeEntry(
                title: title,
                phoneNumbers: phoneNumbers,
                activePhoneID: activeID,
                currentDeliveryMode: .voice,
                isTrustedDevice: false
            )
        }
    }

    @MainActor
    private func showErrorRetryAlert(message: String) async throws -> Bool {
        return try await withCheckedThrowingContinuation { continuation in
            let lower = message.lowercased()
            let displayMessage = (lower.contains("incorrect") || lower.contains("invalid") || lower.contains("verification code"))
                ? "確認コードが正しくないか、有効期限が切れています。最新のコードをもう一度入力してください。"
                : message
            let alert = UIAlertController(
                title: "確認に失敗しました",
                message: displayMessage,
                preferredStyle: .alert
            )

            alert.addAction(UIAlertAction(title: "もう一度入力", style: .default) { _ in
                continuation.resume(returning: true)
            })

            alert.addAction(UIAlertAction(title: systemLocalizedString("Cancel"), style: .cancel) { _ in
                continuation.resume(returning: false)
            })

            self.present(alert)
        }
    }

    @MainActor
    func accountRepair(url: URL, message: String) async -> AccountRepairDecision {
        if self.isCancelledByUser {
            return .cancel
        }
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        guard self.isPresenterAvailable else {
            return .cancel
        }

        return await withCheckedContinuation { continuation in
            let appleAccountURL = AppConstants.URLs.appleAccount
            let baseMessage = message.isEmpty ? AppConstants.defaultAccountRepairMessage : message
            let displayMessage = """
                \(baseMessage)

                \("注意：必要な確認や利用規約への同意を何度もスキップすると、Appleにアカウントを制限される場合があります。")
                """

            let alert = UIAlertController(
                title: "アカウントの確認が必要です",
                message: displayMessage,
                preferredStyle: .alert
            )

            alert.addAction(UIAlertAction(title: "開発者アカウントを開く", style: .default) { [weak self] _ in
                self?.activePresenter?.openWebURL(url)
                continuation.resume(returning: .cancel)
            })

            alert.addAction(UIAlertAction(title: "Appleアカウントを開く", style: .default) { [weak self] _ in
                self?.activePresenter?.openWebURL(appleAccountURL)
                continuation.resume(returning: .cancel)
            })

            alert.addAction(UIAlertAction(title: "スキップして続ける", style: .default) { _ in
                continuation.resume(returning: .proceed)
            })

            alert.addAction(UIAlertAction(title: systemLocalizedString("Cancel"), style: .cancel) { _ in
                continuation.resume(returning: .cancel)
            })

            self.present(alert)
        }
    }

    @MainActor
    private func promptCodeEntry(title: String,
                                 phoneNumbers: [TrustedPhoneNumber],
                                 activePhoneID: String,
                                 currentDeliveryMode: TwoFactorDeliveryMode?,
                                 isTrustedDevice: Bool) async throws -> TwoFactorResponse
    {
        return try await withCheckedThrowingContinuation { continuation in
            let alertController = UIAlertController(title: title, message: nil, preferredStyle: .alert)
            var observer: NSObjectProtocol?
            alertController.addTextField { (textField) in
                textField.autocorrectionType = .no
                textField.autocapitalizationType = .none
                textField.keyboardType = .numberPad
                textField.textContentType = .oneTimeCode

                observer = NotificationCenter.default.addObserver(forName: UITextField.textDidChangeNotification, object: textField, queue: .main) { (notification) in
                    guard let textField = notification.object as? UITextField else { return }
                    let text = textField.text ?? ""
                    alertController.actions.first?.isEnabled = text.count == 6 && text.allSatisfy { $0.isNumber }
                }
            }
            
            let submitAction = UIAlertAction(title: "続ける", style: .default) { _ in
                if let observer = observer {
                    NotificationCenter.default.removeObserver(observer)
                }
                let textField = alertController.textFields?.first
                let code = textField?.text ?? ""
                continuation.resume(returning: .verificationCode(code))
            }
            submitAction.isEnabled = false
            alertController.addAction(submitAction)

            if isTrustedDevice {
                let otherMethodsAction = UIAlertAction(title: "その他の方法…", style: .default) { [weak self] _ in
                    if let observer = observer {
                        NotificationCenter.default.removeObserver(observer)
                    }
                    guard let self = self else {
                        continuation.resume(returning: .cancel)
                        return
                    }
                    self.showDeliveryMethodDialog(preferredMode: .sms, phoneNumbers: phoneNumbers, activeID: activePhoneID, continuation: continuation)
                }
                alertController.addAction(otherMethodsAction)
            } else if let mode = currentDeliveryMode {
                let resendTitle = (mode == .sms)
                    ? "SMSを再送"
                    : "もう一度電話する"
                let resendAction = UIAlertAction(title: resendTitle, style: .default) { _ in
                    if let observer = observer {
                        NotificationCenter.default.removeObserver(observer)
                    }
                    if case .voice = mode {
                        return continuation.resume(returning: .requestVoice(phoneID: activePhoneID))
                    }
                    if case .sms = mode {
                        return continuation.resume(returning: .requestSMS(phoneID: activePhoneID))
                    }
                }
                alertController.addAction(resendAction)

                let otherMethodsAction = UIAlertAction(title: "その他の方法…", style: .default) { [weak self] _ in
                    if let observer = observer {
                        NotificationCenter.default.removeObserver(observer)
                    }
                    guard let self = self else {
                        continuation.resume(returning: .cancel)
                        return
                    }
                    self.showDeliveryMethodDialog(preferredMode: .trustedDevice, phoneNumbers: phoneNumbers, activeID: activePhoneID, continuation: continuation)
                }
                alertController.addAction(otherMethodsAction)

                if phoneNumbers.count > 1 {
                    let changeNumberAction = UIAlertAction(title: "別の番号を選ぶ", style: .default) { [weak self] _ in
                        if let observer = observer {
                            NotificationCenter.default.removeObserver(observer)
                        }
                        guard let self = self else {
                            continuation.resume(returning: .cancel)
                            return
                        }
                        self.showPhoneNumberSelectionDialog(phoneNumbers: phoneNumbers, activeID: activePhoneID, mode: mode, continuation: continuation)
                    }
                    alertController.addAction(changeNumberAction)
                }
            }
            
            alertController.addAction(UIAlertAction(title: systemLocalizedString("Cancel"), style: .cancel) { _ in
                if let observer = observer {
                    NotificationCenter.default.removeObserver(observer)
                }
                continuation.resume(returning: .cancel)
            })
            
            self.present(alertController)
        }
    }

    @MainActor
    private func showDeliveryMethodDialog(preferredMode: TwoFactorDeliveryMode,
                                          phoneNumbers: [TrustedPhoneNumber],
                                          activeID: String,
                                          continuation: CheckedContinuation<TwoFactorResponse, Error>)
    {
        let alert = UIAlertController(
            title: "確認コードの受け取り方法",
            message: "確認コードをどのように受け取りますか？",
            preferredStyle: .alert
        )

        let isAppleDefault = (preferredMode == .trustedDevice)
        let trustedDeviceTitle = isAppleDefault
            ? "Appleデバイス（おすすめ）"
            : "Appleデバイス"
        let trustedDeviceAction = UIAlertAction(title: trustedDeviceTitle, style: .default) { _ in
            continuation.resume(returning: .requestTrustedDevice)
        }
        alert.addAction(trustedDeviceAction)

        let isSMSDefault = (preferredMode == .sms)
        let smsTitle = isSMSDefault
            ? "SMS（おすすめ）"
            : "SMS"
        let smsAction = UIAlertAction(title: smsTitle, style: .default) { [weak self] _ in
            guard let self = self else {
                continuation.resume(returning: .cancel)
                return
            }
            if phoneNumbers.count > 1 {
                self.showPhoneNumberSelectionDialog(phoneNumbers: phoneNumbers, activeID: activeID, mode: .sms, continuation: continuation)
            } else {
                let targetID = phoneNumbers.first?.id ?? activeID
                continuation.resume(returning: .requestSMS(phoneID: targetID))
            }
        }
        // Without a trusted phone number these would request a code
        // for an empty phone ID and fail confusingly.
        smsAction.isEnabled = !phoneNumbers.isEmpty
        alert.addAction(smsAction)

        let isVoiceDefault = (preferredMode == .voice)
        let voiceTitle = isVoiceDefault
            ? "電話（おすすめ）"
            : "電話"
        let voiceAction = UIAlertAction(title: voiceTitle, style: .default) { [weak self] _ in
            guard let self = self else {
                continuation.resume(returning: .cancel)
                return
            }
            if phoneNumbers.count > 1 {
                self.showPhoneNumberSelectionDialog(phoneNumbers: phoneNumbers, activeID: activeID, mode: .voice, continuation: continuation)
            } else {
                let targetID = phoneNumbers.first?.id ?? activeID
                continuation.resume(returning: .requestVoice(phoneID: targetID))
            }
        }
        voiceAction.isEnabled = !phoneNumbers.isEmpty
        alert.addAction(voiceAction)

        alert.addAction(UIAlertAction(title: systemLocalizedString("Cancel"), style: .cancel) { _ in
            continuation.resume(returning: .cancel)
        })

        switch preferredMode {
        case .trustedDevice:
            alert.preferredAction = trustedDeviceAction
        case .sms:
            alert.preferredAction = smsAction
        case .voice:
            alert.preferredAction = voiceAction
        }

        self.present(alert)
    }

    @MainActor
    private func showPhoneNumberSelectionDialog(phoneNumbers: [TrustedPhoneNumber],
                                                 activeID: String,
                                                 mode: TwoFactorDeliveryMode,
                                                 continuation: CheckedContinuation<TwoFactorResponse, Error>)
    {
        let alert = UIAlertController(
            title: "電話番号を選択",
            message: "確認コードを受け取る電話番号を選んでください。",
            preferredStyle: .alert
        )

        for phone in phoneNumbers {
            let isCurrent = (phone.id == activeID)
            let buttonTitle = isCurrent ? "\(phone.number)（現在）" : phone.number
            let action = UIAlertAction(title: buttonTitle, style: .default) { _ in
                if case .voice = mode {
                    return continuation.resume(returning: .requestVoice(phoneID: phone.id))
                }
                if case .sms = mode {
                    return continuation.resume(returning: .requestSMS(phoneID: phone.id))
                }
            }
            alert.addAction(action)
        }

        alert.addAction(UIAlertAction(title: systemLocalizedString("Cancel"), style: .cancel) { _ in
            continuation.resume(returning: .cancel)
        })

        self.present(alert)
    }
    
    @MainActor
    func resolveRevocation(certificates: [ALTX509Certificate], teamType: ALTTeamType) async throws -> RevokeDecision {
        if self.isCancelledByUser {
            throw OperationError.cancelled
        }
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        guard self.isPresenterAvailable else {
            throw OperationError.invalidParameters("SignInFlowHandler: Cannot resolve certificate revocation because presenting view controller is unavailable")
        }

        return try await withCheckedThrowingContinuation { continuation in
            let alertController = UIAlertController(
                title: "証明書の失効",
                message: teamType == .free
                    ? "無料のApple IDでは有効な開発用証明書は1つまでです。新しい証明書を作るには、既存の証明書を失効させる必要があります。失効させると、その証明書で署名したアプリは再署名するまで使えなくなります。"
                    : "失効させるiOS Development証明書を選んでください。",
                preferredStyle: .alert
            )
            
            let revokeVC = RevokeCertificatesAlertViewController(certificates: certificates, teamType: teamType)
            alertController.setValue(revokeVC, forKey: "contentViewController")
            
            let cancelAction = UIAlertAction(title: "キャンセル", style: .cancel) { _ in
                if teamType == .free {
                    let warningAlert = UIAlertController(
                        title: "注意",
                        message: "既存の証明書の秘密鍵がこの端末にないため、KazuSignではその証明書を管理できません。その証明書で署名したアプリは、KazuSignで再署名・更新しないと期限切れになります。証明書の上限に達している場合は、新しい証明書も作れません。",
                        preferredStyle: .alert
                    )
                    warningAlert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default) { _ in
                        warningAlert.dismiss(animated: true) {
                            continuation.resume(returning: .keepExisting)
                        }
                    })
                    self.present(warningAlert)
                } else {
                    continuation.resume(returning: .keepExisting)
                }
            }
            
            // Match RevokeCertificatesAlertViewController, which shows
            // checkboxes for every non-free team (including .unknown);
            // otherwise unchecking all still showed a plain "Revoke".
            let isPaid = (teamType != .free)
            let initialCount = revokeVC.getSelectedCertificates().count
            let initialTitle: String
            if isPaid {
                initialTitle = (initialCount == 0) ? "失効させずに続ける" : "選択した\(initialCount)件を失効"
            } else {
                initialTitle = "失効させる"
            }
            let actionStyle: UIAlertAction.Style = (isPaid && initialCount == 0) ? .default : .destructive
            let revokeAction = UIAlertAction(title: initialTitle, style: actionStyle) { _ in
                alertController.dismiss(animated: true) {
                    let selected = revokeVC.getSelectedCertificates()
                    continuation.resume(returning: .revokeSelected(selected))
                }
            }
            
            if isPaid {
                revokeAction.isEnabled = true
                revokeVC.onSelectionChanged = { selected in
                    if selected.isEmpty {
                        revokeAction.setValue("失効させずに続ける", forKey: "title")
                        revokeAction.setValue(nil, forKey: "titleTextColor")
                    } else {
                        revokeAction.setValue("選択した\(selected.count)件を失効", forKey: "title")
                        revokeAction.setValue(UIColor.systemRed, forKey: "titleTextColor")
                    }
                }
            }
            
            alertController.addAction(cancelAction)
            alertController.addAction(revokeAction)
            
            self.present(alertController)
        }
    }
    
    @MainActor
    func resolveTeam(_ teams: [ALTTeam]) async throws -> ALTTeam {
        if self.isCancelledByUser {
            throw OperationError.cancelled
        }
        guard !teams.isEmpty else {
            throw OperationError.noDeveloperTeam
        }
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        guard self.isPresenterAvailable else {
            throw OperationError.invalidParameters("SignInFlowHandler: Cannot resolve team selection because presenting view controller is unavailable")
        }

        return try await withCheckedThrowingContinuation { continuation in
            let storyboard = UIStoryboard(name: "Authentication", bundle: nil)
            let selectTeamViewController = storyboard.instantiateViewController(withIdentifier: "selectTeamViewController") as! SelectTeamViewController
            selectTeamViewController.teams = teams
            var hasResumed = false
            selectTeamViewController.completionHandler = { result in
                guard !hasResumed else { return }
                hasResumed = true
                continuation.resume(with: result)
            }
            self.present(selectTeamViewController)
        }
    }
    
    @MainActor
    func resolvePostAuth() async {
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        await withCheckedContinuation { continuation in
            var hasResumed = false
            let storyboard = UIStoryboard(name: "Authentication", bundle: nil)
            let instructionsViewController = storyboard.instantiateViewController(withIdentifier: "instructionsViewController") as! InstructionsViewController
            instructionsViewController.showsBottomButton = true
            instructionsViewController.completionHandler = {
                guard !hasResumed else {
                    debugLog("[SignInFlowHandler] resolvePostAuth completionHandler invoked more than once. Ignoring.")
                    return
                }
                hasResumed = true
                continuation.resume(returning: ())
            }
            self.present(instructionsViewController)
        }
    }
    
    @MainActor
    func resolveDeviceRegistrationErrors(_ error: Error) async -> ProvisioningErrorDecision {
        if self.isCancelledByUser || !self.isPresenterAvailable {
            return .cancel
        }
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        let title = "端末登録でエラーが発生しました"

        return await withCheckedContinuation { continuation in
            let alertController = UIAlertController(
                title: title,
                message: error.localizedDescription,
                preferredStyle: .alert
            )
            
            if self.showsDoItLater {
                let retryAction = UIAlertAction(title: "もう一度試す", style: .default) { _ in
                    alertController.dismiss(animated: true) {
                        continuation.resume(returning: .retry)
                    }
                }
                let laterAction = UIAlertAction(title: "あとでやる", style: .cancel) { _ in
                    alertController.dismiss(animated: true) {
                        continuation.resume(returning: .cancel)
                    }
                }
                alertController.addAction(retryAction)
                alertController.addAction(laterAction)
            } else {
                let cancelAction = UIAlertAction(title: "キャンセル", style: .cancel) { _ in
                    alertController.dismiss(animated: true) {
                        continuation.resume(returning: .cancel)
                    }
                }
                
                let skipAction = UIAlertAction(title: "スキップ", style: .default) { _ in
                    alertController.dismiss(animated: true) {
                        continuation.resume(returning: .skip)
                    }
                }
                
                let retryAction = UIAlertAction(title: "もう一度試す", style: .default) { _ in
                    alertController.dismiss(animated: true) {
                        continuation.resume(returning: .retry)
                    }
                }
                
                alertController.addAction(retryAction)
                alertController.addAction(skipAction)
                alertController.addAction(cancelAction)
            }
            
            self.present(alertController)
        }
    }
    
    @MainActor
    func resolveProvisioningError(_ error: Error) async -> ProvisioningErrorDecision {
        if self.isCancelledByUser || !self.isPresenterAvailable {
            return .cancel
        }
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        return await withCheckedContinuation { continuation in
            let alertController = UIAlertController(
                title: "証明書の取得でエラーが発生しました",
                message: error.localizedDescription,
                preferredStyle: .alert
            )
            
            if self.showsDoItLater {
                let retryAction = UIAlertAction(title: "もう一度試す", style: .default) { _ in
                    alertController.dismiss(animated: true) {
                        continuation.resume(returning: .retry)
                    }
                }
                let laterAction = UIAlertAction(title: "あとでやる", style: .cancel) { _ in
                    alertController.dismiss(animated: true) {
                        continuation.resume(returning: .cancel)
                    }
                }
                alertController.addAction(retryAction)
                alertController.addAction(laterAction)
            } else {
                let cancelAction = UIAlertAction(title: "キャンセル", style: .cancel) { _ in
                    alertController.dismiss(animated: true) {
                        continuation.resume(returning: .cancel)
                    }
                }
                
                let skipAction = UIAlertAction(title: "スキップ", style: .default) { _ in
                    alertController.dismiss(animated: true) {
                        continuation.resume(returning: .skip)
                    }
                }
                
                let retryAction = UIAlertAction(title: "もう一度試す", style: .default) { _ in
                    alertController.dismiss(animated: true) {
                        continuation.resume(returning: .retry)
                    }
                }
                
                alertController.addAction(cancelAction)
                alertController.addAction(skipAction)
                alertController.addAction(retryAction)
            }
            
            self.present(alertController)
        }
    }
    
    @MainActor
    func showCertificateSkipAcknowledgment() async {
        guard self.isPresenterAvailable, !self.isCancelledByUser else { return }
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        await withCheckedContinuation { continuation in
            let alertController = UIAlertController(
                title: "証明書の設定をスキップしました",
                message: "有効な署名証明書がまだありません。このままではアプリのインストール・更新ができません。あとで設定画面の案内から、または設定→証明書管理から設定してください。",
                preferredStyle: .alert
            )
            alertController.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default) { _ in
                alertController.dismiss(animated: true) {
                    continuation.resume()
                }
            })
            self.present(alertController)
        }
    }

    @MainActor
    func showDeviceRegistrationSkipAcknowledgment() async {
        guard self.isPresenterAvailable, !self.isCancelledByUser else { return }
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        await withCheckedContinuation { continuation in
            let alertController = UIAlertController(
                title: "端末登録をスキップしました",
                message: "この端末はまだ開発者チームに登録されていません。登録が終わるまでアプリのインストール・更新はできません。あとで設定画面の案内から完了できます。",
                preferredStyle: .alert
            )
            alertController.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default) { _ in
                alertController.dismiss(animated: true) {
                    continuation.resume()
                }
            })
            self.present(alertController)
        }
    }
    
    @MainActor
    func resolveResign(mismatchReason: CodeSignValidationReason, context: StandaloneOperationContext) async throws -> Bool {
        if self.isCancelledByUser {
            throw OperationError.cancelled
        }
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        guard self.isPresenterAvailable else {
            throw OperationError.invalidParameters("SignInFlowHandler: Cannot resolve resign prompt because presenting view controller is unavailable")
        }

        let isFreeTeam = try await AuthManager.shared.getAuthenticatedTeam().type == .free

        return try await withCheckedThrowingContinuation { continuation in
            var hasResumed = false
            let storyboard = UIStoryboard(name: "Authentication", bundle: nil)
            let resignViewController = storyboard.instantiateViewController(withIdentifier: "resignAltStoreViewController") as! ResignAltStoreViewController
            resignViewController.context = context
            resignViewController.mismatchReason = mismatchReason
            resignViewController.isFreeTeam = isFreeTeam ?? false
            resignViewController.completionHandler = { result in
                guard !hasResumed else {
                    debugLog("[SignInFlowHandler] resolveResign completionHandler invoked more than once. Ignoring.")
                    return
                }
                hasResumed = true
                switch result {
                case .success:
                    continuation.resume(returning: true)
                case .failure:
                    continuation.resume(returning: false)
                }
            }
            self.present(resignViewController)
        }
    }
    
    @MainActor
    func complete() async {
        if self.navigationController.presentingViewController != nil {
            self.navigationController.dismiss(animated: true)
        }
    }
    
    @MainActor
    private func present(_ viewController: UIViewController) {
        let anchorVC = self.activePresenter
        if viewController is UIAlertController {
            if anchorVC is UIAlertController {
                // Chained alerts (e.g. 2FA "Other Options", revoke
                // cancel warning) are requested from an alert action
                // while that alert is still dismissing; presenting
                // immediately can be dropped by UIKit and hang the
                // awaiting continuation forever.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    guard let self = self, viewController.presentingViewController == nil else { return }
                    self.activePresenter?.present(viewController, animated: true)
                }
            } else {
                anchorVC?.present(viewController, animated: true)
            }
            return
        }
        
        if self.navigationController.presentingViewController != nil {
            if self.navigationController.viewControllers.contains(viewController) {
                // Already in stack
            } else {
                viewController.navigationItem.leftBarButtonItem = nil
                self.navigationController.pushViewController(viewController, animated: true)
            }
        } else {
            self.navigationController.setViewControllers([viewController], animated: false)
            anchorVC?.present(self.navigationController, animated: true)
        }
    }

    @MainActor
    func warnOutdatedAnisetteServer() async throws -> Bool {
        if self.isCancelledByUser {
            return false
        }
        self.beginWaitingForUser()
        defer { self.endWaitingForUser() }
        guard self.isPresenterAvailable else {
            throw OperationError.invalidParameters("古いanisetteサーバーの警告を表示できませんでした。設定でanisetteサーバーを変更してください。")
        }

        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: "警告：古いanisetteサーバー", message: "古い形式のanisetteサーバーを使っています。このまま使うとApple IDがロックされる可能性が高くなります。本当に続けますか？", preferredStyle: UIAlertController.Style.alert)
            alert.addAction(UIAlertAction(title: "続ける", style: UIAlertAction.Style.destructive, handler: { action in
                continuation.resume(returning: true)
            }))
            alert.addAction(UIAlertAction(title: "キャンセル", style: UIAlertAction.Style.cancel, handler: { action in
                continuation.resume(returning: false)
            }))

            self.present(alert)
        }
    }
}
