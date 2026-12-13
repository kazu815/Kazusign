//
//  KazuSignSetup.swift
//  KazuSign (SideStore fork, AGPL-3.0)
//
//  First-launch setup state detection and anti-splitting guard.
//  On-device pairing flow design is based on SideInstaller by FrizzleM
//  (https://github.com/FrizzleM/SideInstaller); see
//  licenses/SideInstaller-LICENSE.md. Non-commercial personal use only.
//

import Foundation

/// How this copy of KazuSign was signed, inferred from its bundle identifier.
///
/// KazuSign keeps the internal bundle ID `com.SideStore.SideStore`. When it is
/// signed with the user's own Apple ID, the resigning pipeline appends the
/// team ID (`com.SideStore.SideStore.<TeamID>`). A shared-certificate (ESign)
/// copy keeps the plain ID, which is how the two states are told apart.
enum KazuSignSigningState: Equatable {
    /// Signed with the user's own Apple ID; self-refresh overwrites in place.
    case ownAppleID(teamSuffix: String)
    /// Signed with a shared/other certificate (e.g. ESign). Direct overwrite
    /// by an own-Apple-ID copy is impossible; migration is required.
    case sharedCertificate
    /// Bundle ID does not match either expected shape.
    case unknown(bundleID: String)
}

enum KazuSignSetupRoute: String, CaseIterable, Identifiable {
    case pc
    case esign

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pc: return "PCスタート（iloader）"
        case .esign: return "ESignスタート（PCなし）"
        }
    }
}

struct KazuSignSetupStatus: Equatable {
    let signingState: KazuSignSigningState
    let hasPairingFile: Bool
    let isAuthenticated: Bool

    /// Setup is complete when this copy is own-Apple-ID signed, has a pairing
    /// file, and is signed in. Only then is automatic re-signing expected to
    /// work without further steps.
    var isComplete: Bool {
        if case .ownAppleID = signingState {
            return hasPairingFile && isAuthenticated
        }
        return false
    }

    /// Route the wizard should recommend for the current state.
    var recommendedRoute: KazuSignSetupRoute {
        switch signingState {
        case .sharedCertificate, .unknown:
            return .esign
        case .ownAppleID:
            return .pc
        }
    }

    var summaryText: String {
        switch signingState {
        case .ownAppleID:
            if hasPairingFile {
                return isAuthenticated
                    ? "自分のApple IDで署名済み・ペアリング済み・サインイン済みです。このまま上書き更新と自動再署名ができます。"
                    : "自分のApple IDで署名済みでペアリングファイルもあります。Apple IDにサインインすれば自動再署名が使えます。"
            }
            return "自分のApple IDで署名済みですが、ペアリングファイルがありません。PC（iloader）で配置するか、端末内ペアリングを行ってください。"
        case .sharedCertificate:
            return "ESign等の共有証明書で署名された状態です。直接上書きはできないため、端末内ペアリング後に自分のApple IDで新しいKazuSignをインストールし、移行してください。移行と自己更新の確認が終わるまで旧アプリは消さないでください。"
        case .unknown(let bundleID):
            return "想定外のBundle ID（\(bundleID)）です。セットアップウィザードの案内に従って状態を確認してください。"
        }
    }

    static func current(
        bundleID: String = Bundle.main.bundleIdentifier ?? "",
        hasPairingFile: Bool = PairingFileManager.shared.hasPairingFile(),
        isAuthenticated: Bool = AuthManager.shared.isAuthenticated
    ) -> KazuSignSetupStatus {
        let base = "com.SideStore.SideStore"
        let signingState: KazuSignSigningState
        if bundleID == base {
            signingState = .sharedCertificate
        } else if bundleID.hasPrefix(base + ".") {
            signingState = .ownAppleID(teamSuffix: String(bundleID.dropFirst(base.count + 1)))
        } else {
            signingState = .unknown(bundleID: bundleID)
        }
        return KazuSignSetupStatus(
            signingState: signingState,
            hasPairingFile: hasPairingFile,
            isAuthenticated: isAuthenticated
        )
    }
}

// MARK: - Anti-splitting guard

/// Records the resigned (effective) bundle ID locked in for each managed app
/// at first managed install/refresh, and refuses later operations that would
/// change it. Changing the effective bundle ID (e.g. by switching Apple ID /
/// team) makes iOS treat the refresh as a different app, splitting data
/// containers — the exact failure this guard exists to stop.
enum KazuSignAntiSplitGuard {
    private static let defaultsKey = "kazusign.lockedResignedBundleIDs"

    static func lockedResignedBundleID(forOriginalBundleID original: String) -> String? {
        let dict = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String]
        return dict?[original]
    }

    /// Record the lock if none exists yet. Existing locks are never overwritten.
    static func lockIfNeeded(originalBundleID: String, resignedBundleID: String) {
        var dict = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String]) ?? [:]
        guard dict[originalBundleID] == nil else { return }
        dict[originalBundleID] = resignedBundleID
        UserDefaults.standard.set(dict, forKey: defaultsKey)
    }

    /// Validate an operation that would install/refresh `originalBundleID`
    /// under `candidateResignedBundleID`. Returns a user-facing warning when
    /// the operation must stop, or nil when it may proceed (recording the
    /// lock on first sight).
    static func validate(originalBundleID: String, candidateResignedBundleID: String) -> String? {
        if let locked = lockedResignedBundleID(forOriginalBundleID: originalBundleID) {
            guard locked == candidateResignedBundleID else {
                return "アプリ分裂防止のため中止しました。「\(originalBundleID)」は \(locked) として管理されていますが、今回の署名では \(candidateResignedBundleID) になってしまいます。Apple ID（Team）を変えた場合は、旧アプリのデータを書き出してから入れ直してください。"
            }
            return nil
        }
        lockIfNeeded(originalBundleID: originalBundleID, resignedBundleID: candidateResignedBundleID)
        return nil
    }
}
