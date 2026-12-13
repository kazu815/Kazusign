//
//  KazuSignSetupWizardView.swift
//  KazuSign (SideStore fork, AGPL-3.0)
//
//  First-launch setup wizard covering both supported start routes:
//  PC start (iloader) and ESign start (on-device pairing + migration).
//  On-device pairing flow design is based on SideInstaller by FrizzleM
//  (https://github.com/FrizzleM/SideInstaller); see
//  licenses/SideInstaller-LICENSE.md. Non-commercial personal use only.
//

import SwiftUI

struct KazuSignSetupWizardView: View {
    @State private var status = KazuSignSetupStatus.current()
    @State private var route: KazuSignSetupRoute = KazuSignSetupStatus.current().recommendedRoute
    @State private var sheet: WizardSheet?

    private enum WizardSheet: Identifiable {
        case wirelessPairing
        case pairingFiles
        case backupRestore

        var id: Int { hashValue }
    }

    private var accent: Color {
        Color(red: 1.0, green: 212.0 / 255.0, blue: 0.0)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                statusCard
                routePicker
                if route == .pc {
                    pcRoute
                } else {
                    esignRoute
                }
                attribution
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .onAppear { status = KazuSignSetupStatus.current() }
        .sheet(item: $sheet) { sheet in
            NavigationView {
                switch sheet {
                case .wirelessPairing:
                    WirelessPairView()
                case .pairingFiles:
                    PairingFileManagementView()
                case .backupRestore:
                    BackupAndRestoreView()
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("KazuSign セットアップ")
                .font(.system(size: 28, weight: .bold))
            Text("開始方法は2つあります。どちらで始めても、最後は自分のApple IDで署名されたKazuSignが自分自身と管理アプリを自動で再署名する状態になります。")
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
                route = status.recommendedRoute
            }
            .font(.footnote.weight(.semibold))
            .foregroundColor(accent)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06))
        .cornerRadius(14)
    }

    private var routePicker: some View {
        Picker("開始方法", selection: $route) {
            ForEach(KazuSignSetupRoute.allCases) { route in
                Text(route.title).tag(route)
            }
        }
        .pickerStyle(.segmented)
    }

    // MARK: - PC route

    private var pcRoute: some View {
        VStack(alignment: .leading, spacing: 14) {
            step(1, "PCでiloaderを開き、自分のApple IDでKazuSignのIPAを署名・インストールする")
            step(2, "iloaderでペアリングファイルをKazuSignに配置する（この端末とPCの信頼関係）")
            step(3, "KazuSignでApple IDにサインインする")
            step(4, "WireGuard Loopback（または既にあればLocalDevVPN）を有効にする")
            step(5, "自分自身を更新（Refresh）して、上書きで成功することを確認する")
            step(6, "以降は原則PC不要。期限切れ・ペアリング失効・証明書失効のときだけ復旧にPCが要る場合がある")
            actionButton("ペアリングファイル管理を開く") { sheet = .pairingFiles }
        }
    }

    // MARK: - ESign route

    private var esignRoute: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("共有証明書はTeamが違うため直接上書きできません。移行の間だけ新旧2つのKazuSignが並びますが、これは分裂ではなく設計された移行です。")
                .font(.footnote)
                .foregroundColor(.secondary)
            step(1, "ESignでKazuSignを署名・インストールする（旧KazuSign）。無料枠は同時3アプリまでなので空きに注意")
            step(2, "WireGuard Loopbackを有効にする")
            step(3, "下の「端末内ペアリング」でペアリングサーバーを開始し、設定 > プライバシーとセキュリティ > デベロッパモードで表示コードを使って自分自身とペアリングする（iPadOS 27）")
            step(4, "旧KazuSignで自分のApple IDにサインインする。パスワードは保存・移行されない")
            step(5, "旧KazuSignからKazuSignのIPAをインストールする。自分のApple IDで署名された新KazuSignが別アプリとして入る")
            step(6, "旧KazuSignのExport Accountでパスワード付き書き出しをし、新KazuSignのImport Accountで取り込む（証明書・ペアリング・設定が移る）。新側でApple IDに再サインインする")
            step(7, "新KazuSignで自分自身の更新（Refresh）が成功することを必ず確認する")
            step(8, "確認できたら旧KazuSignは削除してよい。旧が期限切れになっても新には影響しない")
            step(9, "ESignで入れていた他のアプリは自動では管理下に入らない。KazuSignから入れ直したものだけが自動再署名の対象になる")
            actionButton("端末内ペアリングを開く") { sheet = .wirelessPairing }
            actionButton("Export / Import Accountを開く") { sheet = .backupRestore }
        }
    }

    private var attribution: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("分裂防止")
                .font(.headline)
            Text("管理アプリの再署名後Bundle IDは初回から固定・記録され、Apple ID（Team）変更などで変わる場合は更新を止めて警告します。更新前に旧アプリを削除しないでください。")
                .font(.footnote)
                .foregroundColor(.secondary)
            Text("端末内ペアリングの手順設計は SideInstaller by FrizzleM（https://github.com/FrizzleM/SideInstaller）を参考にしています。非商用の個人利用です。")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.top, 8)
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
