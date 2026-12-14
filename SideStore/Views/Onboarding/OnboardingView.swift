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
    private let totalSteps = 4

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar.padding(.horizontal, 16).padding(.top, 8)
                TabView(selection: $currentStep) {
                    PairingStep(onNext: { currentStep += 1 }).tag(0)
                    WireGuardStep(onNext: { currentStep += 1 }).tag(1)
                    AppleIDStep(onNext: { currentStep += 1 }).tag(2)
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
            if currentStep > 0 && currentStep < totalSteps - 1 {
                HStack {
                    SwiftUI.Button(action: { currentStep -= 1 }) {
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
            }
            .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showingPairingFiles, onDismiss: {
            hasPairingFile = PairingFileManager.shared.hasPairingFile()
        }) {
            NavigationView { PairingFileManagementView() }
        }
        nextButton("次へ（WireGuard）", action: onNext)
            .padding(.horizontal, 24).padding(.bottom, 16)
    }
}

private struct WireGuardStep: View {
    let onNext: () -> Void
    @State private var exportURL: URL? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("WireGuard Loopback").font(.system(size: 24, weight: .bold))
                stepRow(1, "App StoreからWireGuardをインストールする")
                stepRow(2, "下のボタンで設定ファイルを書き出し、WireGuardに取り込む")
                actionButton("WireGuard設定を書き出す") {
                    // KazuSign: without this, EMProxy never starts and refresh fails.
                    UserDefaults.standard.enableEMPforWireguard = true
                    exportURL = Bundle.main.url(forResource: "KazuSign", withExtension: "conf")
                        ?? Bundle.main.url(forResource: "SideStore", withExtension: "conf")
                }
                stepRow(3, "WireGuardでLoopbackトンネルを有効にする。アプリのインストール・更新のときは有効なままにしてください")
            }
            .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        nextButton("次へ（Apple IDサインイン）", action: onNext)
            .padding(.horizontal, 24).padding(.bottom, 16)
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

                Text(NSLocalizedString("KazuSign requires an Apple ID to create development certificates and provisioning profiles for signing apps.", comment: ""))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            if isAuthenticated {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(AuthManager.shared.currentAppleID ?? NSLocalizedString("Signed in", comment: ""))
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
                            _ = try await AuthManager.shared.signIn(
                                presentingViewController: UIApplication.shared.topViewController(),
                                skipResign: true,
                                skipHowTos: true
                            )
                            isAuthenticated = true
                            onNext()
                        } catch {
                            if !(error is CancellationError) {
                                errorMessage = error.localizedDescription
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
                        Text(NSLocalizedString("Sign In with Apple ID", comment: ""))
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
                    Text(NSLocalizedString("Continue", comment: ""))
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(isAuthenticated ? Color.accentColor : Color.gray.opacity(0.4))
                        .cornerRadius(14)
                }
                .disabled(!isAuthenticated || isSigningIn)

                SwiftUI.Button(action: onNext) {
                    Text(NSLocalizedString("Set Up Later", comment: ""))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                .disabled(isSigningIn)
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
    }
}


private struct CompleteStep: View {
    let onFinish: () -> Void

    private var hasPairingFile: Bool {
        PairingFileManager.shared.hasPairingFile()
    }

    private var isAuthenticated: Bool {
        AuthManager.shared.isAuthenticated
    }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: hasPairingFile ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 80, height: 80)
                .foregroundColor(hasPairingFile ? .green : .orange)

            VStack(spacing: 8) {
                Text(hasPairingFile
                    ? NSLocalizedString("You're All Set!", comment: "")
                    : NSLocalizedString("Setup Incomplete", comment: ""))
                    .font(.system(size: 28, weight: .bold))

                Text(hasPairingFile
                    ? NSLocalizedString("KazuSign setup is complete. You can now install and refresh apps.", comment: "")
                    : NSLocalizedString("You can enter KazuSign, but a pairing file is required before you can install or refresh apps.", comment: ""))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            VStack(spacing: 12) {
                summaryRow(
                    title: NSLocalizedString("Pairing File", comment: ""),
                    isConfigured: hasPairingFile,
                    warning: NSLocalizedString("Required before installing or refreshing apps", comment: "")
                )

                Divider()

                summaryRow(
                    title: NSLocalizedString("Apple ID", comment: ""),
                    isConfigured: isAuthenticated,
                    warning: NSLocalizedString("Can be added anytime in Settings", comment: "")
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
                    Text(NSLocalizedString("Configured", comment: ""))
                        .font(.caption)
                        .foregroundColor(.green)
                } else {
                    Text(NSLocalizedString("Not Configured", comment: ""))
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


