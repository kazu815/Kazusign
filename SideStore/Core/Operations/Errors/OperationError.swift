//
//  OperationError.swift
//  SideStore
//
//  Created by Magesh K on 3/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation

public enum OperationError: LocalizedError, CustomNSError, Sendable, Equatable {
    case noInstalledApps
    case noSources
    case notAuthenticated
    case noDeveloperTeam
    case certificateLimitReached
    case signInTimedOut
    case timedOut
    case unableToConnectSideJIT
    case unableToRespondSideJITDevice
    case unknownResult

    case cacheClearError(errors: [String])
    case certificateExpired(appName: String)
    case certificateRevoked(appName: String)
    case customCertificateExpired(appName: String, activeTeam: String)
    case customCertificateRevoked(appName: String, activeTeam: String)
    case forbidden(failureReason: String, file: String = #fileID, line: UInt = #line)
    case invalidApp(reason: String)
    case invalidPairingFile(reason: String)
    case invalidParameters(String)
    case invalidResponse(reason: String)
    case invalidVPN(reason: String)
    case minimuxerNotStarted(reason: String)
    case missingAppBundle(reason: String)
    case missingAppGroup(name: String)
    case missingInfoPlist(reason: String)
    case missingProvisioningProfile(reason: String)
    case missingUpdate(appName: String)
    case noConnection(reason: String)
    case noDevice(reason: String)
    case noVPN(reason: String)
    case notReachable(reason: String)
    case openAppFailed(name: String)
    case pairingNotComplete(reason: String)
    case pledgeInactive(appName: String)
    case SideJITIssue(error: String)
    case unknownUDID(reason: String)
    // KazuSign: free-account limits and skipped refreshes must be
    // explainable in Japanese instead of surfacing as raw portal /
    // installd errors or silent no-ops.
    case activeAppLimitReached(limit: Int)
    case appIDLimitReached(available: Int, required: Int, earliestExpiration: Date?)
    case appsRunning(appNames: String)
    case insufficientStorage(requiredBytes: Int64, availableBytes: Int64)

    public static var cancelled: CancellationError { CancellationError() }

    /// KazuSign: minimuxer reasons are raw English diagnostics
    /// ("VPN tunnel iface is up but tunnel peer IP is not yet
    /// reachable — Cause: DeviceEndpointNotInitialized"). Showing
    /// them verbatim in the Shortcut error helps nobody; translate
    /// the known ones and drop other English-only detail.
    static func japaneseDetail(_ reason: String) -> String? {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("DeviceEndpointNotInitialized")
            || trimmed.contains("tunnel peer")
            || trimmed.contains("not yet reachable") {
            return "VPNトンネルの準備がまだ終わっていません"
        }
        if trimmed.contains("Connection refused") || trimmed.contains("connection refused") {
            return "端末側の接続先がまだ応答していません"
        }
        if trimmed.contains("timed out") || trimmed.contains("Timed out") {
            return "端末からの応答がありません（タイムアウト）"
        }
        // Keep detail that is already Japanese; drop English-only
        // diagnostics instead of embedding them in the message.
        let hasJapanese = trimmed.unicodeScalars.contains {
            (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value)
        }
        return hasJapanese ? trimmed : nil
    }

    static func withDetail(_ base: String, reason: String, guidance: String) -> String {
        if let detail = japaneseDetail(reason) {
            return "\(base)（\(detail)）。\(guidance)"
        }
        return "\(base)。\(guidance)"
    }

    public var rawDescription: String {
        switch self {
        case .noInstalledApps:
            return "更新対象のアプリがありません。"
        case .noSources:
            return "ソースが登録されていません。"
        case .notAuthenticated:
            return "Apple IDにサインインしていません。設定からサインインしてください。"
        case .noDeveloperTeam:
            return "このApple IDには開発者チームがありません。無料のApple IDでも、Apple Developerサイトで一度サインインして利用規約に同意するとチームが作られます。同意してから、もう一度サインインしてください。"
        case .certificateLimitReached:
            return "署名証明書の上限に達しています。無料のApple IDでは有効な開発用証明書は1つまでです。既存の証明書を失効させるか、期限切れまで待ってください（失効させると、その証明書で署名したアプリは再署名するまで使えなくなります）。"
        case .signInTimedOut:
            return "Appleまたはanisetteサーバーから応答がありません（タイムアウト）。Wi-Fi接続を確認し、少し時間をおいてもう一度試してください。繰り返す場合は、設定でanisetteサーバーを変更してください。"
        case .timedOut:
            return "処理がタイムアウトしました。Wi-FiとWireGuard（「KazuSign」トンネル）がオンか確認して、もう一度試してください。"
        case .unableToConnectSideJIT:
            return "Unable to connect to SideJITServer. Please check that you are on the same Wi-Fi of and your Firewall has been set correctly on your server."
        case .unableToRespondSideJITDevice:
            return "SideJITServer is unable to connect to your iDevice. Please make sure you have paired your iDevice by running 'SideJITServer -y', or try refreshing SideJITServer from Settings."
        case .unknownResult:
            return "処理結果を確認できませんでした。Wi-FiとWireGuard（「KazuSign」トンネル）がオンか確認して、もう一度試してください。"

        case .cacheClearError(let errors):
            return "An error occurred while clearing the cache: \(errors.joined(separator: "\n"))"
        case .certificateExpired(let appName):
            return "「\(appName)」の署名証明書が期限切れです。再署名するか入れ直してください。"
        case .certificateRevoked(let appName):
            return "「\(appName)」の署名証明書が失効しています。再署名するか入れ直してください。"
        case .customCertificateExpired(_, let activeTeam):
            return "Your active custom/third-party signing certificate (Team: \(activeTeam)) has expired.\n\nIf you did not intend to use a custom certificate, please reset it in Settings -> Advanced -> Certificates."
        case .customCertificateRevoked(_, let activeTeam):
            return "Your active custom/third-party signing certificate (Team: \(activeTeam)) was revoked on the Developer Portal.\n\nIf you did not intend to use a custom certificate, please reset it in Settings -> Advanced -> Certificates."
        case .forbidden(let reason, _, _):
            return reason
        case .invalidApp(let reason):
            return "アプリの形式が正しくありません（\(reason)）。IPAファイルが壊れていないか確認して、入手し直してください。"
        case .invalidPairingFile(let reason):
            return "ペアリングファイルが無効です（\(reason)）。PCでペアリングファイルを作り直して取り込んでください。"
        case .invalidParameters(let msg):
            return "処理を続けられませんでした（\(msg)）。KazuSignを再起動してから、もう一度試してください。"
        case .invalidResponse(let reason):
            return "サーバーから正しい応答が返りませんでした（\(reason)）。Wi-Fiに接続して、しばらく待ってからもう一度試してください。"
        case .invalidVPN(let reason):
            return Self.withDetail("WireGuard（「KazuSign」トンネル）が有効になっていません", reason: reason, guidance: "WireGuardアプリで「KazuSign」トンネルをオンにしてから、もう一度試してください。")
        case .minimuxerNotStarted(let reason):
            return Self.withDetail("端末との接続がまだ開始されていません", reason: reason, guidance: "ペアリングファイルを取り込んで、WireGuard（「KazuSign」トンネル）をオンにしてから試してください。")
        case .missingAppBundle(let reason):
            return "アプリ本体が見つかりませんでした（\(reason)）。IPAファイルが壊れていないか確認して、入手し直してください。"
        case .missingAppGroup(let name):
            return "共有App Group「\(name)」にアクセスできませんでした。KazuSignを入れ直すか、PCのSideloadlyで署名し直してください。"
        case .missingInfoPlist(let reason):
            return "アプリのInfo.plistが見つかりませんでした（\(reason)）。IPAファイルが壊れていないか確認してください。"
        case .missingProvisioningProfile(let reason):
            return "プロビジョニングプロファイルが見つかりませんでした（\(reason)）。Apple IDにサインインし直してから、もう一度試してください。"
        case .missingUpdate(let appName):
            return "「\(appName)」の対応アップデートが見つかりませんでした。"
        case .noConnection(let reason):
            return Self.withDetail("ネットワークに接続できません", reason: reason, guidance: "Wi-Fiに接続してから試してください。")
        case .noDevice(let reason):
            return Self.withDetail("端末に接続できません", reason: reason, guidance: "Wi-FiとWireGuard（「KazuSign」トンネル）がオンか確認してください。")
        case .noVPN(let reason):
            return Self.withDetail("WireGuard（「KazuSign」トンネル）が有効になっていません", reason: reason, guidance: "WireGuardアプリで「KazuSign」トンネルをオンにしてから、もう一度試してください。")
        case .notReachable(let reason):
            return Self.withDetail("端末に接続できません", reason: reason, guidance: "Wi-FiとWireGuard（「KazuSign」トンネル）がオンか確認してください。")
        case .openAppFailed(let name):
            return "「\(name)」を起動できませんでした。ホーム画面から直接起動してください。"
        case .pairingNotComplete(let reason):
            return "ペアリングファイルが必要です（\(reason)）。設定のペアリングファイル管理から取り込んでください。"
        case .pledgeInactive(let appName):
            return "Your pledge is no longer active. Please renew it to continue using \(appName) normally."
        case .SideJITIssue(let error):
            return "An error occurred while using SideJIT: \(error)"
        case .unknownUDID(let reason):
            return "端末を特定できませんでした（\(reason)）。ペアリングファイルを作り直して取り込んでください。"
        case .activeAppLimitReached(let limit):
            return "無料Apple IDでは同時に使えるアプリは\(limit)個までです（KazuSign自身を含みます）。使っていないアプリを非アクティブ化するか削除してから、もう一度試してください。"
        case .appIDLimitReached(let available, let required, let earliestExpiration):
            var message = "無料Apple IDのApp ID上限（週10個）に達しています。この操作にはあと\(required)個必要ですが、残りは\(available)個です。拡張機能を外して入れ直すか、不要なApp IDが期限切れになるまで待ってください。"
            if let earliestExpiration {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "ja_JP")
                formatter.dateStyle = .medium
                formatter.timeStyle = .short
                message += "最も早く空くのは \(formatter.string(from: earliestExpiration)) ごろです。"
            }
            return message
        case .appsRunning(let appNames):
            return "実行中のため更新をスキップしました（\(appNames)）。アプリを閉じてから、もう一度更新してください。"
        case .insufficientStorage(let requiredBytes, let availableBytes):
            let required = ByteCountFormatter.string(fromByteCount: requiredBytes, countStyle: .file)
            let available = ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file)
            return "空き容量が不足しています（必要: 約\(required)、空き: 約\(available)）。不要なアプリやファイルを削除してから、もう一度試してください。"
        }
    }

    public var errorDescription: String? {
        return self.failureReason
    }

    public var failureReason: String? {
        return NSLocalizedString(self.rawDescription, comment: "")
    }

    public var recoverySuggestion: String? {
        switch self {
        case .invalidPairingFile:
            return "有効なペアリングファイルを取り込んでください。"
        case .invalidVPN, .noVPN:
            return "WireGuardで「KazuSign」トンネルをオンにしてください。"
        case .noConnection:
            return "Wi-Fiに接続してください。"
        default:
            return nil
        }
    }
}
