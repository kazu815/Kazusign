//
//  OnboardingView.swift
//  KazuSign (SideStore fork, AGPL-3.0)
//

import SwiftUI

/// KazuSign PC-start onboarding:
/// 1. pairing-file confirmation (installed from PC via Sideloadly)
/// 2. WireGuard Loopback guidance
/// 3. Apple ID sign-in
/// 4. completion summary
struct OnboardingView: View {
    var onFinish: (() -> Void)? = nil
    @State private var currentStep = 0
    @State private var didComplete = false
    private let totalSteps = 4

    /// Advance only from the step that asked, and never past the last
    /// step: a double-tap (or a late sign-in completion) used to push the
    /// selection out of range and leave a blank page with no back button.
    private func advance(from step: Int) {
        guard currentStep == step else { return }
        currentStep = min(currentStep + 1, totalSteps - 1)
    }

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar.padding(.horizontal, 16).padding(.top, 8)
                TabView(selection: $currentStep) {
                    PairingStep(onNext: { advance(from: 0) }).tag(0)
                    WireGuardStep(onNext: { advance(from: 1) }).tag(1)
                    AppleIDStep(onNext: { advance(from: 2) }).tag(2)
                    CompleteStep(onFinish: complete).tag(3)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(.easeInOut(duration: 0.25), value: currentStep)
            }
        }
    }

    private var topBar: some View {
        ZStack {
            HStack(spacing: 6) {
                ForEach(0 ..< totalSteps, id: \.self) { index in
                    Circle()
                        .fill(index == currentStep ? Color.accentColor : Color.primary.opacity(0.18))
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.ultraThinMaterial).clipShape(Capsule())
            // Back is available on every step after the first, including
            // the completion step, so no step is a one-way door.
            if currentStep > 0 {
                HStack {
                    SwiftUI.Button(action: { currentStep = max(0, currentStep - 1) }) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.accentColor)
                            .frame(width: 32, height: 32)
                    }
                    Spacer()
                }
            }
        }
        .frame(height: 44)
    }

    private func complete() {
        guard !didComplete else { return }
        didComplete = true
        UserDefaults.standard.hasCompletedOnboarding = true
        UserDefaults.standard.synchronize()
        onFinish?()
    }
}

private struct PairingStep: View {
    let onNext: () -> Void
    @State private var hasPairingFile = PairingFileManager.shared.hasPairingFile()
    @State private var showingPairingFiles = false

    var body: some View {
        // One root view per TabView page: a bare tuple here can split the
        // scroll content and the Next button onto separate pages.
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("KazuSign セットアップ").font(.system(size: 28, weight: .bold))
                    Text(KazuSignSetupStatus.current().summaryText)
                        .font(.subheadline).foregroundColor(.secondary)
                    stepRow(1, "PCのSideloadlyで、自分のApple IDを使ってKazuSignを署名・インストールする")
                    stepRow(2, hasPairingFile
                        ? "ペアリングファイルは配置済みです"
                        : "ペアリングファイルがまだありません。下のボタンから取り込んでください")
                    actionButton("ペアリングファイル管理を開く") { showingPairingFiles = true }
                    Text("今は用意できなくても「次へ」で進めます。あとから設定でも取り込めます。")
                        .font(.footnote).foregroundColor(.secondary)
                }
                .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            nextButton("次へ（WireGuard）", action: onNext)
                .padding(.horizontal, 24).padding(.bottom, 16)
        }
        .onAppear {
            hasPairingFile = PairingFileManager.shared.hasPairingFile()
        }
        .sheet(isPresented: $showingPairingFiles, onDismiss: {
            hasPairingFile = PairingFileManager.shared.hasPairingFile()
        }) {
            NavigationView {
                PairingFileManagementView()
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            SwiftUI.Button("閉じる") { showingPairingFiles = false }
                        }
                    }
            }
        }
    }
}

private struct WireGuardStep: View {
    let onNext: () -> Void
    @State private var exportURL: URL? = nil
    @State private var exportError: String? = nil

    var body: some View {
        VStack(spacing: 0) {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("WireGuard Loopback").font(.system(size: 24, weight: .bold))
                stepRow(1, "App StoreからWireGuardをインストールする")
                stepRow(2, "下のボタンで設定ファイルを書き出し、WireGuardに取り込む")
                actionButton("WireGuard設定（KazuSign.conf）を書き出す") {
                    // KazuSign: without this, EMProxy never starts and refresh fails.
                    UserDefaults.standard.enableEMPforWireguard = true
                    do {
                        exportError = nil
                        exportURL = try WireGuardConfigExporter.exportURL()
                    } catch {
                        // KazuSign: never fail silently; a missing conf used
                        // to make this button do nothing at all.
                        exportError = error.localizedDescription
                    }
                }
                if let exportError {
                    Text(exportError)
                        .font(.footnote).foregroundColor(.red)
                }
                stepRow(3, "WireGuardで「KazuSign」トンネルを有効にする。アプリのインストール・更新のときは有効なままにしてください")
                Text("今は有効にできなくても「次へ」で進めます。インストール・更新の前に有効にしてください。")
                    .font(.footnote).foregroundColor(.secondary)
            }
            .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        nextButton("次へ（Apple IDサインイン）", action: onNext)
            .padding(.horizontal, 24).padding(.bottom, 16)
        }
        .onAppear {
            // Reaching this step means the WireGuard route is intended,
            // even if the config was already imported and export is skipped.
            UserDefaults.standard.enableEMPforWireguard = true
        }
        .sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { exportURL = nil } })) {
            if let exportURL { ActivityViewController(activityItems: [exportURL]) }
        }
    }
}

private func stepRow(_ number: Int, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
        Text("\(number)").font(.system(size: 13, weight: .bold)).foregroundColor(.black)
            .frame(width: 24, height: 24).background(Color.accentColor).clipShape(Circle())
        Text(text).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
    SwiftUI.Button(action: action) {
        Text(title).font(.headline).foregroundColor(.black)
            .frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(Color.accentColor).cornerRadius(12)
    }
}

private func nextButton(_ title: String, action: @escaping () -> Void) -> some View {
    SwiftUI.Button(action: action) {
        Text(title).font(.headline).foregroundColor(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(Color.accentColor).cornerRadius(14)
    }
    .frame(maxWidth: 420)
}

private struct AppleIDStep: View {
    let onNext: () -> Void
    @State private var isAuthenticated = AuthManager.shared.isAuthenticated
    @State private var isSigningIn = false
    @State private var errorMessage: String? = nil

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: isAuthenticated ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 80, height: 80)
                .foregroundColor(isAuthenticated ? .green : .accentColor)
                .animation(.easeInOut, value: isAuthenticated)

            VStack(spacing: 8) {
                Text(NSLocalizedString("Apple ID", comment: ""))
                    .font(.system(size: 28, weight: .bold))

                Text("アプリを署名するための証明書とプロファイルを作るために、自分のApple IDでサインインしてください。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            if isAuthenticated {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(AuthManager.shared.currentAppleID ?? "サインイン済み")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                SwiftUI.Button(action: {
                    Task {
                        isSigningIn = true
                        errorMessage = nil
                        defer { isSigningIn = false }

                        do {
                            // Sign-in writes to the database, and first-launch
                            // maintenance can clear credentials. Wait for
                            // both so a fast tap cannot fail on an unloaded
                            // store or be signed straight back out.
                            await MaintenanceManager.shared.performFirstLaunchCleanupIfNeeded()
                            try await DatabaseManager.shared.start()
                            await MaintenanceManager.shared.performMaintenanceIfNeeded()
                            _ = try await AuthManager.shared.signIn(
                                presentingViewController: UIApplication.shared.topViewController(),
                                skipResign: true,
                                skipHowTos: true
                            )
                            isAuthenticated = AuthManager.shared.isAuthenticated
                            onNext()
                        } catch {
                            if !(error is CancellationError) {
                                errorMessage = "サインインできませんでした。通信状態とApple ID・パスワードを確認して、もう一度お試しください。「あとで設定する」で進んで、設定からやり直すこともできます。\n\(error.localizedDescription)"
                            }
                        }
                    }
                }) {
                    HStack(spacing: 8) {
                        if isSigningIn {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .padding(.trailing, 4)
                        } else {
                            Image(systemName: "key.fill")
                        }
                        Text("Apple IDでサインイン")
                    }
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.accentColor)
                    .cornerRadius(12)
                }
                .disabled(isSigningIn)
                .frame(maxWidth: 420)
                .padding(.horizontal, 32)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
            }

            Spacer()

            VStack(spacing: 12) {
                SwiftUI.Button(action: onNext) {
                    Text("次へ")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(isAuthenticated ? Color.accentColor : Color.gray.opacity(0.4))
                        .cornerRadius(14)
                }
                .disabled(!isAuthenticated || isSigningIn)

                // Skipping stays available even while a sign-in attempt is
                // in flight, so a hung request cannot trap the user here.
                SwiftUI.Button(action: onNext) {
                    Text("あとで設定する")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .onAppear {
            if !isSigningIn {
                isAuthenticated = AuthManager.shared.isAuthenticated
            }
        }
    }
}


private struct CompleteStep: View {
    let onFinish: () -> Void

    // Refreshed on every appearance: going back to fix pairing/sign-in
    // and returning must not show the stale first-visit verdict.
    @State private var hasPairingFile = PairingFileManager.shared.hasPairingFile()
    @State private var isAuthenticated = AuthManager.shared.isAuthenticated
    @State private var isSigningStateKnown: Bool = {
        if case .unknown = KazuSignSetupStatus.current().signingState { return false }
        return true
    }()

    private var isComplete: Bool { hasPairingFile && isAuthenticated && isSigningStateKnown }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: isComplete ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 80, height: 80)
                .foregroundColor(isComplete ? .green : .orange)

            VStack(spacing: 8) {
                Text(isComplete ? "準備完了です" : "まだ未完了の項目があります")
                    .font(.system(size: 28, weight: .bold))

                Text(isComplete
                    ? "セットアップが完了しました。アプリのインストールと更新ができます。"
                    : "このままKazuSignを開けますが、未完了の項目があるとアプリのインストール・更新ができません。左上の「戻る」か設定から完了させてください。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            VStack(spacing: 12) {
                summaryRow(
                    title: "ペアリングファイル",
                    isConfigured: hasPairingFile,
                    warning: "インストール・更新の前に必要です"
                )

                Divider()

                summaryRow(
                    title: "Apple ID",
                    isConfigured: isAuthenticated,
                    warning: "設定からいつでもサインインできます"
                )

                Divider()

                summaryRow(
                    title: "署名状態",
                    isConfigured: isSigningStateKnown,
                    warning: "PCのSideloadlyで自分のApple IDを使って入れ直してください"
                )
            }
            .padding(16)
            .background(.ultraThinMaterial)
            .cornerRadius(16)
            .frame(maxWidth: 420)
            .padding(.horizontal, 24)

            Spacer()

            SwiftUI.Button(action: onFinish) {
                Text("KazuSignを開く")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.accentColor)
                    .cornerRadius(14)
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .onAppear {
            hasPairingFile = PairingFileManager.shared.hasPairingFile()
            isAuthenticated = AuthManager.shared.isAuthenticated
            if case .unknown = KazuSignSetupStatus.current().signingState {
                isSigningStateKnown = false
            } else {
                isSigningStateKnown = true
            }
        }
    }

    private func summaryRow(title: String, isConfigured: Bool, warning: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: isConfigured ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundColor(isConfigured ? .green : .orange)
                .font(.system(size: 20))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.semibold)

                if isConfigured {
                    Text("設定済み")
                        .font(.caption)
                        .foregroundColor(.green)
                } else {
                    Text("未設定")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.orange)

                    Text(warning)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()
        }
        .padding(.vertical, 2)
    }
}


