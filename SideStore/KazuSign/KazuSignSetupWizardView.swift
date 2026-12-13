//
//  KazuSignSetupWizardView.swift
//  KazuSign (SideStore fork, AGPL-3.0)
//
//  PC-start setup wizard: install from a PC with Sideloadly using the
//  user's own Apple ID, confirm the pairing file, enable the WireGuard
//  Loopback tunnel, then sign in. No other start route is supported.
//

import SwiftUI

struct KazuSignSetupWizardView: View {
    @State private var status = KazuSignSetupStatus.current()
    @State private var showingPairingFiles = false

    private var accent: Color {
        Color(red: 1.0, green: 212.0 / 255.0, blue: 0.0)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                statusCard
                pcSteps
                antiSplittingNote
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .onAppear { status = KazuSignSetupStatus.current() }
        .sheet(isPresented: $showingPairingFiles, onDismiss: {
            status = KazuSignSetupStatus.current()
        }) {
            NavigationView { PairingFileManagementView() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("KazuSign セットアップ")
                .font(.system(size: 28, weight: .bold))
            Text("PCのSideloadlyで自分のApple IDを使ってインストールし、ペアリングファイルとWireGuard Loopbackを用意すると、KazuSignが自分自身と管理アプリを自動で再署名できるようになります。")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: status.isComplete ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundColor(status.isComplete ? .green : accent)
                Text(status.isComplete ? "セットアップ完了" : "現在の状態")
                    .font(.headline)
            }
            Text(status.summaryText)
                .font(.footnote)
                .foregroundColor(.secondary)
            SwiftUI.Button("状態を再判定") {
                status = KazuSignSetupStatus.current()
            }
            .font(.footnote.weight(.semibold))
            .foregroundColor(accent)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06))
        .cornerRadius(14)
    }

    private var pcSteps: some View {
        VStack(alignment: .leading, spacing: 14) {
            step(1, "PCでSideloadlyを開き、自分のApple IDでKazuSignのIPAを署名・インストールする")
            step(2, status.hasPairingFile
                ? "ペアリングファイルは配置済みです"
                : "ペアリングファイルがまだありません。下のボタンから取り込んでください")
            step(3, "App StoreからWireGuardをインストールし、設定 > Advanced Settings > User Customizations の「Export WireGuard Config」で書き出したKazuSign.confを取り込んで、Loopbackトンネルを有効にする")
            step(4, "KazuSignでApple IDにサインインする")
            step(5, "自分自身を更新（Refresh）して、上書きで成功することを確認する")
            step(6, "以降は原則PC不要。期限切れ・ペアリング失効・証明書失効のときだけ復旧にPCが要る場合がある")
            actionButton("ペアリングファイル管理を開く") { showingPairingFiles = true }
        }
    }

    private var antiSplittingNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("分裂防止")
                .font(.headline)
            Text("管理アプリの再署名後Bundle IDは初回から固定・記録され、Apple ID（Team）変更などで変わる場合は更新を止めて警告します。更新前に旧アプリを削除しないでください。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.black)
                .frame(width: 24, height: 24)
                .background(accent)
                .clipShape(Circle())
            Text(text)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        SwiftUI.Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(accent)
                .cornerRadius(12)
        }
    }
}
