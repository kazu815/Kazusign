//
//  AnisetteProvider.swift
//  SideStore
//
//  Created by Magesh K on 8/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import SideSign

enum AnisetteProvider {
    // KazuSign: identity bookkeeping. The adi.pb/identifier in the
    // Keychain are minted for one ADI kind (on-device Android, remote
    // Mac server, remote Windows server). Mixing kinds -- e.g. the
    // Windows clientInfo default with on-device data, or rotating
    // across servers of different kinds while sharing one adi.pb --
    // is what produced "SPIM endpoint HTTP 503" alternating with
    // "PTM/TK endpoint HTTP 401" (startMachineProvisioning accepted
    // or edge-dropped depending on the clientInfo spelling, then
    // finishMachineProvisioning rejected the mismatched CPIM).
    // So: one route, identity taken from the server actually used,
    // and a fresh identity whenever the kind changes or
    // provisioning fails.
    private static let migrationKey = "kazusign.anisetteIdentityMigrationV1"
    private static let identityKey = "kazusign.anisetteIdentityClientInfo"

    static func fetch(handler: AnisetteServerHandler? = nil,
                      forceFreshIdentity: Bool = false) async throws -> ALTAnisetteData {
        await migrateIdentityOnce()
        if forceFreshIdentity {
            // Caller already failed with the current identity (e.g.
            // GrandSlam edge 503): drop it so the retry provisions a
            // new one, preferring a different server kind below.
            await AnisetteConfigManager.shared.resetProvisionedIdentity(clearOverrides: true)
        }
        if UserDefaults.standard.useOnDeviceAnisette {
            debugLog("[AnisetteProvider] Fetching anisette via On-Device Anisette (ODA)...")
            do {
                // KazuSign: on-device anisette can hang (provisioning /
                // network) with no error; cap it so the remote fallback
                // below actually runs instead of spinning forever.
                return try await SignInTimeout.run(seconds: 20, label: "on-device anisette") {
                    try await OnDeviceAnisetteManager.shared.fetchAnisetteData()
                }
            } catch {
                // KazuSign: on-device anisette failure must not be a dead
                // end for sign-in/refresh; fall back to remote servers.
                // The identity must not carry over between routes.
                debugLog("[AnisetteProvider] On-device anisette failed, falling back to remote: \(error)")
                await AnisetteConfigManager.shared.resetProvisionedIdentity(clearOverrides: true)
                UserDefaults.standard.removeObject(forKey: identityKey)
                return try await fetchRemote(handler: handler, avoidIdentity: nil)
            }
        } else {
            debugLog("[AnisetteProvider] Fetching anisette via remote server...")
            let avoid = forceFreshIdentity
                ? UserDefaults.standard.string(forKey: identityKey)
                : nil
            return try await fetchRemote(handler: handler, avoidIdentity: avoid)
        }
    }

    /// One-time move off the configuration that cannot sign in:
    /// on-device (Android ADI) anisette on by default, rotation
    /// across mixed-kind servers, and a possibly half-provisioned
    /// adi.pb. Runs once; afterwards the user's toggles are respected.
    private static func migrateIdentityOnce() async {
        let ud = UserDefaults.standard
        guard !ud.bool(forKey: migrationKey) else { return }
        ud.set(true, forKey: migrationKey)
        ud.useOnDeviceAnisette = false
        ud.disableAnisetteRotation = true
        ud.removeObject(forKey: identityKey)
        await AnisetteConfigManager.shared.resetProvisionedIdentity(clearOverrides: true)
        debugLog("[AnisetteProvider] Migrated to remote anisette with a fresh identity")
    }

    private struct ServerIdentity {
        let server: URL
        let clientInfo: String
        let userAgent: String
    }

    /// Ask a server which identity its ADI data belongs to
    /// (/v3/client_info). Returns nil for servers that don't answer,
    /// and for Android/Pixel/Xcode identities Apple now refuses with
    /// HTTP 503. "<macOS;" is rewritten to the "Mac OS X;" spelling
    /// Apple's own frameworks send; the former is edge-dropped.
    private static func probeIdentity(server: URL) async -> ServerIdentity? {
        let url = server.appendingPathComponent("v3").appendingPathComponent("client_info")
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawClientInfo = (json["client_info"] as? String) ?? (json["clientInfo"] as? String),
              !rawClientInfo.isEmpty else {
            return nil
        }
        let clientInfo = rawClientInfo.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;")
        let lower = clientInfo.lowercased()
        guard !lower.contains("android"), !lower.contains("pixel"),
              !clientInfo.contains("com.apple.dt.Xcode") else {
            debugLog("[AnisetteProvider] Skipping \(server.absoluteString): refused identity \(clientInfo)")
            return nil
        }
        let userAgent = (json["user_agent"] as? String) ?? (json["userAgent"] as? String)
            ?? AppConstants.Anisette.defaultUserAgent
        return ServerIdentity(server: server, clientInfo: clientInfo, userAgent: userAgent)
    }

    private static func isProvisioningFailure(_ error: Error) -> Bool {
        let text = "\(error)".lowercased()
        return text.contains("spim") || text.contains("ptm")
            || text.contains("401") || text.contains("403") || text.contains("503")
    }

    private static func fetchRemote(handler: AnisetteServerHandler? = nil,
                                    avoidIdentity: String?) async throws -> ALTAnisetteData {
        var serverUrlStrings = await AnisetteServersManager.shared.getActiveServerURLs()
        var servers = serverUrlStrings.compactMap { URL(string: $0) }
        if servers.isEmpty {
            // KazuSign: an empty/corrupt server list must not be a dead
            // end for sign-in. Try one sync, then fall back to the
            // built-in default server (only when no servers are
            // configured at all; if the user hid every server, respect
            // that and report the error).
            _ = try? await AnisetteServersManager.shared.syncWithRemote()
            serverUrlStrings = await AnisetteServersManager.shared.getActiveServerURLs()
            servers = serverUrlStrings.compactMap { URL(string: $0) }
            if servers.isEmpty {
                let configuredCount = await AnisetteServersManager.shared.loadLocalServers().count
                guard configuredCount == 0,
                      let fallback = URL(string: AppConstants.Anisette.Servers.defaultServerURL) else {
                    throw AnisetteError.noServersConfigured
                }
                debugLog("[AnisetteProvider] No anisette servers configured; using built-in default \(fallback.absoluteString)")
                servers = [fallback]
            }
        }

        // Pinned/last-used server first, then the rest in list order.
        let lastServer = UserDefaults.standard.menuAnisetteURL
        if let pinned = servers.firstIndex(where: { $0.absoluteString == lastServer }), pinned > 0 {
            servers.insert(servers.remove(at: pinned), at: 0)
        }

        // Probe identities in parallel (order preserved), keep only
        // servers whose identity Apple accepts.
        let probed: [ServerIdentity] = await withTaskGroup(of: (Int, ServerIdentity?).self) { group in
            for (index, server) in servers.enumerated() {
                group.addTask { (index, await probeIdentity(server: server)) }
            }
            var results: [(Int, ServerIdentity)] = []
            for await (index, identity) in group {
                if let identity { results.append((index, identity)) }
            }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }

        guard !probed.isEmpty else {
            // No server named an acceptable identity (offline, or
            // legacy v1 servers only): keep the previous behaviour
            // with the configured headers and SideSign failover.
            debugLog("[AnisetteProvider] No server identity probed; using configured headers")
            return try await fetchFromServers(servers: servers, identity: nil, handler: handler)
        }

        // On a forced-fresh retry, try a different identity kind
        // first; the refused kind stays as a last resort.
        var candidates = probed
        if let avoidIdentity {
            candidates = probed.filter { $0.clientInfo != avoidIdentity }
                + probed.filter { $0.clientInfo == avoidIdentity }
        }

        var lastError: Error?
        for identity in candidates.prefix(3) {
            // Identity kind changed since the stored adi.pb was
            // minted: re-provision instead of mixing.
            let storedIdentity = UserDefaults.standard.string(forKey: identityKey)
            if let storedIdentity, storedIdentity != identity.clientInfo,
               AnisetteConfigManager.shared.anisetteAdiBlob != nil {
                debugLog("[AnisetteProvider] Identity changed (\(storedIdentity) -> \(identity.clientInfo)); resetting adi.pb")
                await AnisetteConfigManager.shared.resetProvisionedIdentity(clearOverrides: true)
            }
            do {
                let data = try await fetchFromServers(servers: [identity.server],
                                                      identity: identity,
                                                      handler: handler)
                UserDefaults.standard.set(identity.clientInfo, forKey: identityKey)
                UserDefaults.standard.menuAnisetteURL = identity.server.absoluteString
                return data
            } catch {
                lastError = error
                debugLog("[AnisetteProvider] \(identity.server.absoluteString) failed: \(error)")
                if isProvisioningFailure(error) {
                    // Half-provisioned state (e.g. SPIM ok, PTM/TK
                    // 401) must not be reused on the next candidate.
                    await AnisetteConfigManager.shared.resetProvisionedIdentity(clearOverrides: true)
                    UserDefaults.standard.removeObject(forKey: identityKey)
                }
            }
        }
        throw lastError ?? AnisetteError.noServersConfigured
    }

    private static func fetchFromServers(servers: [URL],
                                         identity: ServerIdentity?,
                                         handler: AnisetteServerHandler?) async throws -> ALTAnisetteData {
        let provider = SideSign.AnisetteDataManager.shared
        let existingBlob = AnisetteConfigManager.shared.anisetteAdiBlob.flatMap { Data(base64Encoded: $0) }
        let identifier = await AnisetteConfigManager.shared.resolveDeviceIdentifier()
        var headers = await AnisetteConfigManager.shared.makeRequestHeaders()
        if let identity {
            // The headers sent to Apple must name the same machine
            // the ADI data was provisioned for.
            headers.clientInfo = identity.clientInfo
            headers.userAgent = identity.userAgent
        }
        debugLog("[AnisetteProvider] Fetching from \(servers.map { $0.absoluteString }) as \(headers.clientInfo)")

        let (anisetteData, newAdiBlob) = try await SignInTimeout.run(
            seconds: 35,
            label: "remote anisette",
            // Don't time out while the outdated-server warning is up.
            pauseWhile: { (handler as? SignInFlowHandler)?.isWaitingForUserInput ?? false }
        ) {
            try await provider.fetchAnisetteDataWithFailover(
            servers: servers,
            startIndex: 0,
            identifier: identifier,
            existingAdiBlob: existingBlob,
            headers: headers,
            onError: { error in
                if let anisetteError = error as? SideSign.AnisetteError,
                   case .outdatedV1Server(let serverURL, _) = anisetteError {
                    if UserDefaults.standard.defaultServerURL == serverURL.absoluteString {
                        return true
                    }
                    if let handler = handler {
                        let shouldContinue = try await handler.warnOutdatedAnisetteServer()
                        if shouldContinue {
                            UserDefaults.standard.defaultServerURL = serverURL.absoluteString
                        }
                        return shouldContinue
                    }
                }
                return false
            },
            onSuccess: { successfulServer in
                UserDefaults.standard.menuAnisetteURL = successfulServer.absoluteString
                debugLog("[AnisetteProvider] Successfully fetched Anisette data from \(successfulServer.absoluteString)")
            }
            )
        }

        if let freshBlob = newAdiBlob {
            AnisetteConfigManager.shared.anisetteAdiBlob = freshBlob.base64EncodedString()
        }

        return anisetteData
    }
}

/// KazuSign: hard timeout for the sign-in path. A task group would wait
/// for a child that ignores cancellation, so this races unstructured
/// tasks against a continuation and abandons the loser. The clock pauses
/// while `pauseWhile` is true (e.g. the user is typing a 2FA code).
enum SignInTimeout {
    private final class OnceBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?

        init(_ continuation: CheckedContinuation<T, Error>) {
            self.continuation = continuation
        }

        func resume(with result: Result<T, Error>) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(with: result)
        }
    }

    static func run<T>(seconds: TimeInterval,
                       label: String,
                       pauseWhile: @escaping () -> Bool = { false },
                       operation: @escaping () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let box = OnceBox<T>(continuation)
            Task {
                do {
                    box.resume(with: .success(try await operation()))
                } catch {
                    box.resume(with: .failure(error))
                }
            }
            Task {
                var elapsed: TimeInterval = 0
                while elapsed < seconds {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if !pauseWhile() {
                        elapsed += 1
                    }
                }
                debugLog("[SignInTimeout] \(label) timed out after \(seconds)s")
                box.resume(with: .failure(OperationError.signInTimedOut))
            }
        }
    }
}
