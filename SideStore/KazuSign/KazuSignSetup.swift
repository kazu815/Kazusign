//
//  KazuSignSetup.swift
//  KazuSign (SideStore fork, AGPL-3.0)
//
//  First-launch setup state detection and anti-splitting guard.
//  KazuSign is installed from a PC (Sideloadly) with the user's own
//  Apple ID; there is no other supported start route.
//

import Foundation

/// How this copy of KazuSign was signed, inferred from its bundle identifier.
///
/// KazuSign keeps the internal bundle ID `com.SideStore.SideStore`. When it is
/// signed with the user's own Apple ID, the resigning pipeline appends the
/// team ID (`com.SideStore.SideStore.<TeamID>`). A copy without that suffix
/// was not signed with the user's own Apple ID.
enum KazuSignSigningState: Equatable {
    /// Signed with the user's own Apple ID; self-refresh overwrites in place.
    case ownAppleID(teamSuffix: String)
    /// Not signed with the user's own Apple ID. Reinstall from a PC
    /// (Sideloadly) with the user's own Apple ID before continuing.
    case notOwnAppleID
    /// Bundle ID does not match either expected shape.
    case unknown(bundleID: String)
}

struct KazuSignSetupStatus: Equatable {
    let signingState: KazuSignSigningState
    let hasPairingFile: Bool
    let isAuthenticated: Bool

    /// Setup is complete when this copy is own-Apple-ID signed, has a pairing
    /// file, and is signed in. Only then is automatic re-signing expected to
    /// work without further steps.
    var isComplete: Bool {
        // KazuSign: a Sideloadly-installed own-Apple-ID copy keeps the base
        // bundle ID (no team suffix), so bundle ID alone cannot prove it is
        // not own-signed. Once signed in with pairing present, setup can
        // proceed; the first refresh establishes the suffixed identity.
        if case .unknown = signingState { return false }
        return hasPairingFile && isAuthenticated
    }

    var summaryText: String {
        switch signingState {
        case .ownAppleID:
            if hasPairingFile {
                return isAuthenticated
                    ? "自分のApple IDで署名済み・ペアリング済み・サインイン済みです。このまま上書き更新と自動再署名ができます。"
                    : "自分のApple IDで署名済みでペアリングファイルもあります。Apple IDにサインインすれば自動再署名が使えます。"
            }
            return "自分のApple IDで署名済みですが、ペアリングファイルがありません。ペアリングファイル管理から取り込んでください。"
        case .notOwnAppleID:
            if isAuthenticated && hasPairingFile {
                return "サインイン済み・ペアリング済みです。初回更新で自分のApple ID署名に切り替わり、以降は自動再署名できます。"
            }
            if isAuthenticated {
                return "サインイン済みです。ペアリングファイルを取り込めば自動再署名が使えます。"
            }
            return "Apple IDにサインインしてください。サインインできない場合は、PCのSideloadlyで自分のApple IDを使ってKazuSignを入れ直してください。"
        case .unknown:
            return "想定外の署名状態です。PCのSideloadlyで、自分のApple IDを使ってKazuSignを署名・インストールし直してください。"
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
            signingState = .notOwnAppleID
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
