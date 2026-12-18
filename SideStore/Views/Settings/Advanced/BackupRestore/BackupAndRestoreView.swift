import SwiftUI
import UniformTypeIdentifiers

private extension Color {
    static let settingsRowBackground = Color.white.opacity(0.15)
    static let settingsDivider = Color.white.opacity(0.15)
}

struct BackupAndRestoreView: View {
    @State private var showingImportFilePicker = false
    @State private var importedData: Data? = nil
    @State private var showingImportPasswordAlert = false
    @State private var importFilePassword = ""
    
    @State private var importedAccount: ImportedAccount? = nil
    @State private var showingApplePasswordAlert = false
    @State private var applePasswordInput = ""
    
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showingMessageAlert = false
    @State private var exportFileURL: URL? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Section 1: Account, Certificate, & Pairing Data
                VStack(alignment: .leading, spacing: 8) {
                    Text("ACCOUNT, CERTIFICATE, & PAIRING DATA")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.6))
                        .padding(.horizontal, 16)
                    
                    VStack(spacing: 0) {
                        SwiftUI.Button(action: {
                            showingImportFilePicker = true
                        }) {
                            HStack(spacing: 12) {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundColor(.white)
                                Text("Import Account")
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundColor(.white)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 50)
                        }
                        
                        divider
                        
                        SwiftUI.Button(action: {
                            presentExportAlert()
                        }) {
                            HStack(spacing: 12) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundColor(.white)
                                Text("Export Account")
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundColor(.white)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 50)
                        }
                    }
                    .background(Color.settingsRowBackground)
                    .cornerRadius(14)
                }
                
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background(Color(uiColor: .settingsBackground).ignoresSafeArea())
        .navigationTitle("Backup & Restore")
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .sheet(isPresented: $showingImportFilePicker) {
            DocumentPickerView(contentTypes: [UTType(filenameExtension: "sideconf") ?? .data, .data]) { url in
                // Dismiss the picker sheet first; previously it stayed
                // open and the password alert was lost behind it.
                showingImportFilePicker = false
                guard let url = url else { return }
                do {
                    _ = url.startAccessingSecurityScopedResource()
                    defer { url.stopAccessingSecurityScopedResource() }
                    let data = try Data(contentsOf: url)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        self.importedData = data
                        self.importFilePassword = ""
                        self.showingImportPasswordAlert = true
                    }
                } catch {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        showAlert(title: "読み込みエラー", message: error.localizedDescription)
                    }
                }
            }
            .ignoresSafeArea()
        }
        .alert("バックアップを復号", isPresented: $showingImportPasswordAlert) {
            SecureField("ファイルのパスワード", text: $importFilePassword)
            SwiftUI.Button("読み込む") {
                performImportDecrypt()
            }
            SwiftUI.Button("Cancel", role: .cancel) {}
        } message: {
            Text("このバックアップファイルの暗号化に使ったパスワードを入力してください。読み込むと現在のアカウントと証明書は置き換えられます。")
        }
        .alert("Apple IDのパスワード", isPresented: $showingApplePasswordAlert) {
            SecureField("Password", text: $applePasswordInput)
            SwiftUI.Button("Sign In") {
                performAppleSignIn()
            }
            SwiftUI.Button("Cancel", role: .cancel) {}
        } message: {
            if let email = importedAccount?.email {
                Text("\(email) のApple IDパスワードを入力してください。")
            } else {
                Text("Apple IDのパスワードを入力してください。")
            }
        }
        .alert(alertTitle, isPresented: $showingMessageAlert) {
            SwiftUI.Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .sheet(isPresented: Binding<Bool>(
            get: { exportFileURL != nil },
            set: { if !$0 { exportFileURL = nil } }
        )) {
            if let url = exportFileURL {
                ActivityViewController(activityItems: [url])
            }
        }
    }
    
    private var divider: some View {
        Rectangle()
            .fill(Color.settingsDivider)
            .frame(height: 0.5)
            .padding(.horizontal, 16)
    }

    private func presentExportAlert() {
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = windowScene.windows.first(where: { $0.isKeyWindow }),
              var top = window.rootViewController else { return }
        while let presented = top.presentedViewController {
            top = presented
        }
        
        let alert = UIAlertController(title: NSLocalizedString("Export Account", comment: ""), message: nil, preferredStyle: .alert)
        let alertVC = ExportAccountAlertViewController()
        alert.setValue(alertVC, forKey: "contentViewController")
        
        let exportAction = UIAlertAction(title: NSLocalizedString("Export", comment: ""), style: .default) { _ in
            let filePassword = alertVC.passwordTextField.text ?? ""
            let includeApplePassword = alertVC.isIncludePasswordChecked
            
            guard !filePassword.isEmpty else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showAlert(title: "書き出しエラー", message: "ファイルのパスワードを入力してください。") }
                return
            }
            
            do {
                let encryptedData = try ImportExport.exportAccount(password: filePassword, includeApplePassword: includeApplePassword)
                guard AuthManager.shared.currentAppleID != nil else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showAlert(title: "書き出しエラー", message: "サインイン中のアカウントがありません。") }
                    return
                }
                
                let tempDir = FileManager.default.temporaryDirectory
                let fileURL = tempDir.appendingPathComponent(AppConstants.accountConfigurationFileName)
                try encryptedData.write(to: fileURL)
                
                // Wait for the UIKit alert to dismiss, otherwise the
                // share sheet presentation can be silently dropped.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    self.exportFileURL = fileURL
                }
            } catch {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showAlert(title: "書き出しエラー", message: error.localizedDescription) }
            }
        }
        
        let cancelAction = UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel)
        
        alert.addAction(exportAction)
        alert.addAction(cancelAction)
        
        top.present(alert, animated: true)
    }
    
    private func performImportDecrypt() {
        guard let data = importedData else {
            showAlert(title: "読み込みエラー", message: "ファイルが選択されていません。")
            return
        }
        guard !importFilePassword.isEmpty else {
            showAlert(title: "パスワードが空です", message: "ファイルのパスワードを入力してください。")
            return
        }
        Task { @MainActor in
            do {
                let account = try await ImportExport.importAccount(data, filePassword: importFilePassword)
                self.importedAccount = account
                
                if let pass = account.password, !pass.isEmpty {
                    showAlert(title: "読み込み完了", message: "\(account.email) を読み込みました。")
                } else {
                    self.applePasswordInput = ""
                    self.showingApplePasswordAlert = true
                }
            } catch {
                showAlert(title: "読み込みエラー", message: error.localizedDescription)
            }
        }
    }
    
    private func performAppleSignIn() {
        guard let account = importedAccount else { return }
        guard !applePasswordInput.isEmpty else {
            showAlert(title: "パスワードが空です", message: "Apple IDのパスワードを入力してください。")
            return
        }
        AuthManager.shared.password = applePasswordInput
        showAlert(title: "読み込み完了", message: "\(account.email) を読み込みました。")
    }

    private func showAlert(title: String, message: String) {
        self.alertTitle = title
        self.alertMessage = message
        self.showingMessageAlert = true
    }
}

#if !os(tvOS)
struct DocumentPickerView: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let onPick: (URL?) -> Void
    
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Drop dynamic types and always include .data: a picker opened
        // with only dynamic/imported types can present blank.
        var types = contentTypes.filter { !$0.isDynamic }
        if !types.contains(.data) {
            types.append(.data)
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }
    
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    
    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }
    
    class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL?) -> Void
        init(onPick: @escaping (URL?) -> Void) {
            self.onPick = onPick
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPick(nil)
        }
    }
}
#else
struct DocumentPickerView: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let onPick: (URL?) -> Void
    
    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController()
        DispatchQueue.main.async {
            TVWebFileTransferManager.shared.startImport(
                contentTypes: contentTypes,
                title: "Import File",
                presentingVC: vc
            ) { url in
                onPick(url)
            }
        }
        return vc
    }
    
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
#endif
