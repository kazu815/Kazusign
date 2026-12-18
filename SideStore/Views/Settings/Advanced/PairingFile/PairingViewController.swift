//
//  PairingViewController.swift
//  SideStore
//
//  Created by Magesh K on 20/09/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import UIKit
import UniformTypeIdentifiers
import MinimuxerCommon

final class PairingViewController: NSObject {
    static let shared = PairingViewController()

    private var completion: ((URL?) -> Void)?

    // KazuSign: every exit path must go through finish() exactly once.
    // Help/Cancel used to call the raw completion and leave self.completion
    // set, so a later picker callback resumed the continuation twice (crash).
    @MainActor
    private func finish(_ url: URL?) {
        let completion = self.completion
        self.completion = nil
        completion?(url)
    }

    @MainActor
    func presentPairingFileAlert(on vc: UIViewController, isRetry: Bool, completion: ((URL?) -> Void)? = nil) {
        self.completion = completion
        let title = isRetry ? "ペアリングファイルが無効です" : "ペアリングファイル"
        let message = isRetry
            ? "選んだペアリングファイルを使えませんでした。PCで作り直した有効なファイルを選んでください。"
            : "ペアリングファイルを選んでください。分からない場合は「ヘルプ」を見てください。"

        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.setMarkdownMessage(message)
        alert.addAction(UIAlertAction(title: "ヘルプ", style: .default) { _ in
            // KazuSign: upstream opened SideStore docs (LocalDevVPN route)
            // and then exit(0)ed. Show KazuSign guidance and come back.
            let help = UIAlertController(
                title: "ペアリングファイルの用意",
                message: "1. PCのSideloadlyで自分のApple IDを使ってKazuSignをインストールする\n2. ペアリングファイルを用意して、この画面で選ぶ\n3. WireGuardアプリで「KazuSign」トンネルをオンにする\n\n更新・インストールにはペアリングファイルとWireGuardの両方が必要です。",
                preferredStyle: .alert
            )
            help.addAction(UIAlertAction(title: "ファイルを選ぶ", style: .default) { _ in
                // Present after the help alert has finished dismissing.
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    self.presentPairingFileAlert(on: vc, isRetry: isRetry, completion: self.completion)
                }
            })
            help.addAction(UIAlertAction(title: "閉じる", style: .cancel) { _ in
                if self.completion == nil {
                    self.showPairingWarningAndProceed(on: vc)
                } else {
                    self.finish(nil)
                }
            })
            (UIApplication.shared.topViewController() ?? vc).present(help, animated: true)
        })
        #if !os(tvOS)
        alert.addAction(UIAlertAction(title: "ファイルを選ぶ", style: .default) { _ in
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: PairingFileManager.supportedContentTypes)
            picker.delegate = self
            picker.shouldShowFileExtensions = true
            // KazuSign: isPairingReset is cleared by a successful import
            // only; clearing it here resurrected deleted files on cancel.
            picker.modalPresentationStyle = .fullScreen
            // This runs from an alert action, while the alert is
            // still dismissing: wait for dismissal before presenting.
            vc.kazuPresentSafely(picker)
        })
        #endif
        
        let cancelTitle = isRetry ? "スキップ" : "キャンセル"
        alert.addAction(UIAlertAction(title: cancelTitle, style: .cancel) { _ in
            if self.completion == nil {
                self.showPairingWarningAndProceed(on: vc)
            } else {
                self.finish(nil)
            }
        })
        // KazuSign: presenting on a VC that is already presenting drops the
        // alert and the caller's continuation never resumes.
        (UIApplication.shared.topViewController() ?? vc).present(alert, animated: true)
    }

    func showPairingWarningAndProceed(on vc: UIViewController) {
        let warningAlert = UIAlertController(
            title: "ペアリングが必要です",
            message: nil,
            preferredStyle: .alert
        )
        let warningMessage = "有効なペアリングファイルがないと、アプリのインストール・更新・再署名はできません。設定のペアリングファイル管理から取り込んでください。"
        warningAlert.setMarkdownMessage(warningMessage)
        warningAlert.addAction(UIAlertAction(title: "OK", style: .default))
        // KazuSign: called from another alert's action; presenting during
        // its dismissal drops this warning.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            (UIApplication.shared.topViewController() ?? vc).present(warningAlert, animated: true)
        }
    }

    @MainActor
    func presentProtocolMismatchAlert(
        on vc: UIViewController,
        savedPreference: PairingProtocol,
        providedProtocol: PairingProtocol,
        onSwitch: @escaping () -> Void,
        onChooseOther: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        let title = NSLocalizedString("Protocol Mismatch", comment: "")
        let message = String(
            format: NSLocalizedString("Your saved preference is **%@**, but the provided pairing file is **%@**.\n\nDo you want to switch and accept **%@** as your current protocol?", comment: ""),
            savedPreference.rawValue,
            providedProtocol.rawValue,
            providedProtocol.rawValue
        )
        
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.setMarkdownMessage(message)
        alert.addAction(UIAlertAction(title: String(format: NSLocalizedString("Switch to %@", comment: ""), providedProtocol.rawValue), style: .default) { _ in
            onSwitch()
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Choose Another File", comment: ""), style: .default) { _ in
            onChooseOther()
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel) { _ in
            onCancel()
        })
        (UIApplication.shared.topViewController() ?? vc).present(alert, animated: true)
    }

    @MainActor
    func confirmProtocolMismatchSwitch(
        on vc: UIViewController,
        savedPreference: PairingProtocol,
        providedProtocol: PairingProtocol
    ) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            presentProtocolMismatchAlert(
                on: vc,
                savedPreference: savedPreference,
                providedProtocol: providedProtocol,
                onSwitch: {
                    PairingFileManager.shared.preferredProtocol = providedProtocol
                    PairingFileManager.shared.persistedActiveProtocol = providedProtocol
                    continuation.resume(returning: true)
                },
                onChooseOther: {
                    continuation.resume(returning: false)
                },
                onCancel: {
                    continuation.resume(returning: false)
                }
            )
        }
    }

    @MainActor
    func handlePotentialProtocolMismatch(
        on vc: UIViewController,
        pairingContent: String
    ) async -> Bool {
        guard let saved = PairingFileManager.shared.preferredProtocol,
              let parsed = try? PairingFileManager.shared.parse(content: pairingContent, preferred: nil),
              parsed.mode != saved else {
            return false
        }
        return await confirmProtocolMismatchSwitch(
            on: vc,
            savedPreference: saved,
            providedProtocol: parsed.mode
        )
    }
    @MainActor
    private func finalizeImport(from url: URL, presentingVC: UIViewController? = nil) {
        do {
            debugLog("[PairingFile] User picked pairing file from: \(url.path)")
            try PairingFileManager.shared.importPairingFile(from: url)
            finish(url)
        } catch {
            debugLog("[PairingFile] Error importing pairing file: \(error)")
            // KazuSign: an invalid pick used to dismiss everything silently.
            // Offer the retry alert instead of ending the prompt.
            if let presentingVC {
                presentPairingFileAlert(on: presentingVC, isRetry: true, completion: self.completion)
            } else {
                finish(nil)
            }
        }
    }
}

#if !os(tvOS)
extension PairingViewController: UIDocumentPickerDelegate {
    @MainActor
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else {
            finish(nil)
            controller.dismiss(animated: true, completion: nil)
            return
        }

        let presentingVC = controller.presentingViewController

        guard let (content, parsed) = try? PairingFileManager.shared.inspectPairingFile(from: url) else {
            finalizeImport(from: url, presentingVC: presentingVC)
            controller.dismiss(animated: true, completion: nil)
            return
        }

        controller.dismiss(animated: true) { [weak self] in
            guard let self = self else { return }
            guard let presenting = presentingVC else {
                self.finalizeImport(from: url)
                return
            }

            Task { @MainActor in
                if await self.handlePotentialProtocolMismatch(on: presenting, pairingContent: content) {
                    self.finalizeImport(from: url, presentingVC: presenting)
                } else if PairingFileManager.shared.preferredProtocol == parsed.mode || PairingFileManager.shared.preferredProtocol == nil {
                    self.finalizeImport(from: url, presentingVC: presenting)
                } else {
                    self.presentPairingFileAlert(on: presenting, isRetry: true, completion: self.completion)
                }
            }
        }
    }

    @MainActor
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(nil)
    }
}
#else
extension PairingViewController {
    @MainActor
    func startTVImport(on vc: UIViewController, isRetry: Bool, completion: ((URL?) -> Void)? = nil) {
        self.completion = { url in
            completion?(url)
            self.completion = nil
        }

        let title = isRetry ? NSLocalizedString("Invalid Pairing File", comment: "") : NSLocalizedString("Pairing File Required", comment: "")
        TVWebFileTransferManager.shared.startImport(
            acceptedExtensions: AppConstants.Pairing.supportedExtensions,
            title: title,
            presentingVC: vc
        ) { [weak self] tempURL in
            guard let self = self else { return }
            guard let tempURL = tempURL,
                  let (pairingString, _) = try? PairingFileManager.shared.inspectPairingFile(from: tempURL) else {
                if self.completion != nil {
                    self.finish(nil)
                } else {
                    self.showPairingWarningAndProceed(on: vc)
                }
                return
            }

            do {
                let parsed = try PairingFileManager.shared.savePairingFile(contents: pairingString)
                // KazuSign: activeProtocol is minimuxer's current type, not
                // necessarily the file just saved.
                let activeURL = PairingFileManager.shared.pairingFileURL(for: parsed.mode)
                if self.completion != nil {
                    self.finish(activeURL)
                } else {
                    Task { @MainActor in
                        do {
                            try await AppBootManager.shared.startMinimuxer(pairingFile: pairingString)
                        } catch {
                            debugLog("[PairingFile] startMinimuxer failed: \(error)")
                            if await self.handlePotentialProtocolMismatch(on: vc, pairingContent: pairingString) {
                                do {
                                    try await AppBootManager.shared.startMinimuxer(pairingFile: pairingString)
                                } catch {
                                    debugLog("[PairingFile] startMinimuxer retry after protocol switch failed: \(error)")
                                }
                            }
                        }
                    }
                }
            } catch {
                debugLog("[PairingFile] Failed to save uploaded pairing file: \(error)")
                if self.completion != nil {
                    self.finish(nil)
                } else {
                    self.showPairingWarningAndProceed(on: vc)
                }
            }
        }
    }
}
#endif

extension UIAlertController {
    func setMarkdownMessage(_ markdown: String) {
        let plainText = markdown
            .replacingOccurrences(of: "***", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "___", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "_", with: "")
        self.message = plainText

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        paragraphStyle.lineSpacing = 3

        let baseFont = UIFont.preferredFont(forTextStyle: .footnote)
        let boldDescriptor = baseFont.fontDescriptor.withSymbolicTraits(.traitBold) ?? baseFont.fontDescriptor
        let boldFont = UIFont(descriptor: boldDescriptor, size: baseFont.pointSize)

        if let attr = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            let mutable = NSMutableAttributedString(attr)
            mutable.enumerateAttribute(.font, in: NSRange(location: 0, length: mutable.length), options: []) { value, range, _ in
                if let font = value as? UIFont, font.fontDescriptor.symbolicTraits.contains(.traitBold) {
                    mutable.addAttribute(.font, value: boldFont, range: range)
                } else {
                    mutable.addAttribute(.font, value: baseFont, range: range)
                }
            }
            mutable.addAttributes([
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraphStyle
            ], range: NSRange(location: 0, length: mutable.length))
            self.setValue(mutable, forKey: "attributedMessage")
        } else {
            let baseAttributes: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraphStyle
            ]
            let attributedMessage = NSAttributedString(string: plainText, attributes: baseAttributes)
            self.setValue(attributedMessage, forKey: "attributedMessage")
        }
    }
}
