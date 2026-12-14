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

    public static var cancelled: CancellationError { CancellationError() }

    public var rawDescription: String {
        switch self {
        case .noInstalledApps:
            return "更新対象のアプリがありません。"
        case .noSources:
            return "There are no KazuSign sources."
        case .notAuthenticated:
            return "Apple IDにサインインしていません。設定からサインインしてください。"
        case .timedOut:
            return "処理がタイムアウトしました。Wi-FiとWireGuard（Loopback）がオンか確認して、もう一度試してください。"
        case .unableToConnectSideJIT:
            return "Unable to connect to SideJITServer. Please check that you are on the same Wi-Fi of and your Firewall has been set correctly on your server."
        case .unableToRespondSideJITDevice:
            return "SideJITServer is unable to connect to your iDevice. Please make sure you have paired your iDevice by running 'SideJITServer -y', or try refreshing SideJITServer from Settings."
        case .unknownResult:
            return "The operation returned an unknown result."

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
            return "The app is in an invalid format: \(reason)"
        case .invalidPairingFile(let reason):
            return "ペアリングファイルが無効です（\(reason)）。PCでペアリングファイルを作り直して取り込んでください。"
        case .invalidParameters(let msg):
            return "Invalid parameters: \n\(msg)"
        case .invalidResponse(let reason):
            return "Invalid server response: \(reason)"
        case .invalidVPN(let reason):
            return "WireGuard（Loopback）が有効になっていません（\(reason)）。WireGuardアプリでLoopbackトンネルをオンにしてから、もう一度試してください。"
        case .minimuxerNotStarted(let reason):
            return "端末との接続がまだ開始されていません（\(reason)）。ペアリングファイルを取り込んで、WireGuard（Loopback）をオンにしてから試してください。"
        case .missingAppBundle(let reason):
            return "The app bundle could not be found: \(reason)"
        case .missingAppGroup(let name):
            return "KazuSign's shared app group “\(name)” could not be accessed."
        case .missingInfoPlist(let reason):
            return "The app's Info.plist could not be found: \(reason)"
        case .missingProvisioningProfile(let reason):
            return "A provisioning profile for the app could not be found: \(reason)"
        case .missingUpdate(let appName):
            return "No supported update could be found for “\(appName)”."
        case .noConnection(let reason):
            return "ネットワークに接続できません（\(reason)）。Wi-Fiに接続してから試してください。"
        case .noDevice(let reason):
            return "端末に接続できません（\(reason)）。Wi-FiとWireGuard（Loopback）がオンか確認してください。"
        case .noVPN(let reason):
            return "WireGuard（Loopback）が有効になっていません（\(reason)）。WireGuardアプリでLoopbackトンネルをオンにしてから、もう一度試してください。"
        case .notReachable(let reason):
            return reason.isEmpty ? "Device is not reachable at the specified IP or Endpoint." : reason
        case .openAppFailed(let name):
            return "KazuSign was denied permission to launch \(name)."
        case .pairingNotComplete(let reason):
            return "ペアリングファイルが必要です（\(reason)）。設定のペアリングファイル管理から取り込んでください。"
        case .pledgeInactive(let appName):
            return "Your pledge is no longer active. Please renew it to continue using \(appName) normally."
        case .SideJITIssue(let error):
            return "An error occurred while using SideJIT: \(error)"
        case .unknownUDID(let reason):
            return "端末を特定できませんでした（\(reason)）。ペアリングファイルを作り直して取り込んでください。"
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
            return "WireGuardでLoopbackトンネルをオンにしてください。"
        case .noConnection:
            return "Wi-Fiに接続してください。"
        default:
            return nil
        }
    }
}
