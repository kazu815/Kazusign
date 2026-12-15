//
//  EMProxyWrapper.swift
//  SideStore
//
//  Created by Magesh K on 22/02/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import Minimuxer

/// KazuSign: single source for the WireGuard config handed to the user.
/// The bundle resource keeps its upstream name (SideStore.conf), but the
/// exported file must be KazuSign.conf so the WireGuard tunnel is named
/// "KazuSign" as every guidance string says. Sharing the bundle URL
/// directly created a "SideStore" tunnel users could not find.
enum WireGuardConfigExporter {
    static func exportURL() throws -> URL {
        guard let source = Bundle.main.url(forResource: "KazuSign", withExtension: "conf")
                ?? Bundle.main.url(forResource: "SideStore", withExtension: "conf") else {
            throw OperationError.invalidVPN(
                reason: "WireGuard設定ファイル（KazuSign.conf）がアプリ内に見つかりません。KazuSignを入れ直してください"
            )
        }
        let content: String
        do {
            content = try String(contentsOf: source, encoding: .utf8)
        } catch {
            throw OperationError.invalidVPN(
                reason: "WireGuard設定ファイルを読めませんでした。KazuSignを入れ直してください（\(error.localizedDescription)）"
            )
        }
        guard content.contains("[Interface]"), content.contains("[Peer]"),
              content.contains("Endpoint") else {
            throw OperationError.invalidVPN(
                reason: "WireGuard設定ファイルの中身が壊れています。KazuSignを入れ直してください"
            )
        }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("KazuSign.conf")
        do {
            try content.write(to: destination, atomically: true, encoding: .utf8)
        } catch {
            throw OperationError.invalidVPN(
                reason: "WireGuard設定ファイルを書き出せませんでした。空き容量を確認して、もう一度試してください（\(error.localizedDescription)）"
            )
        }
        return destination
    }
}

func startEMProxy(bind_addr: String = AppConstants.Proxy.serverURL) async throws {
    debugLog("[KazuSign] startEMProxy(\(bind_addr)) invoked")
    defer { debugLog("[KazuSign] startEMProxy() completed") }

    #if targetEnvironment(simulator)
    debugLog("[KazuSign] startEMProxy() is no-op on simulator")
    #else
    await bindConnectionConfig()

    // KazuSign: honour an explicit bind_addr instead of validating and
    // then silently ignoring it; the default uses ConnectionConfig.
    var host = ConnectionConfig.shared.wireguardServerHost
        .trimmingCharacters(in: .whitespacesAndNewlines)
    var port = ConnectionConfig.shared.wireguardServerPort
    if bind_addr != AppConstants.Proxy.serverURL {
        guard let separator = bind_addr.lastIndex(of: ":"),
              let parsedPort = UInt16(bind_addr[bind_addr.index(after: separator)...]),
              parsedPort > 0 else {
            throw OperationError.invalidVPN(reason: "EMProxyの待ち受けアドレスが不正です（\(bind_addr)）")
        }
        host = String(bind_addr[..<separator])
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        port = parsedPort
    }
    guard !host.isEmpty, port > 0 else {
        throw OperationError.invalidVPN(
            reason: "EMProxyの待ち受け設定が空です。設定のConnection ConfigでBind Host / Portを確認してください"
        )
    }

    let config = ConnectionConfig.shared
    let overrideIp = config.overrideTunnelPeerIp.trimmingCharacters(in: .whitespacesAndNewlines)
    // KazuSign: tunnelPeerIp is usually still nil on first start (discovery
    // is async), which disabled the handshake client until restart. The
    // exported conf fixes the peer at 10.7.0.1, so default to that.
    let initialHandshakePeer: String
    if !overrideIp.isEmpty {
        initialHandshakePeer = overrideIp
    } else if config.useLocalVPN {
        initialHandshakePeer = config.tunnelPeerIp ?? AppConstants.Connection.defaultOverrideIP
    } else {
        let remote = config.remoteServerIp.trimmingCharacters(in: .whitespacesAndNewlines)
        initialHandshakePeer = remote.isEmpty ? AppConstants.Connection.defaultRemoteServerIP : remote
    }
    let lockdowndPort = AppConstants.Minimuxer.lockdowndPort

    minimuxer.emproxy.setHandshakeClient(host: initialHandshakePeer, port: lockdowndPort, enabled: !initialHandshakePeer.isEmpty)

    do {
        try await minimuxer.emproxy.start(host: host, port: port)
    } catch {
        // KazuSign: a stale/already-bound proxy (re-import, background
        // refresh, Developer Options) must not fail every refresh.
        // Stop once and retry; only then surface a Japanese error.
        debugLog("[KazuSign] startEMProxy() failed (\(error)); stopping and retrying once")
        try? await minimuxer.emproxy.stop()
        do {
            try await minimuxer.emproxy.start(host: host, port: port)
        } catch {
            debugLog("[KazuSign] startEMProxy() retry failed with error: \(error)")
            throw OperationError.invalidVPN(
                reason: "EMProxyを開始できませんでした。WireGuardアプリで「KazuSign」トンネルがオンか確認し、KazuSignを再起動してから試してください（\(error.localizedDescription)）"
            )
        }
    }
    #endif
}

func stopEMProxy() async throws {
    debugLog("[KazuSign] stopEMProxy() invoked")
    defer { debugLog("[KazuSign] stopEMProxy() completed") }

    #if targetEnvironment(simulator)
    debugLog("[KazuSign] stopEMProxy() is no-op on simulator")
    #else
    do {
        try await minimuxer.emproxy.stop()
    } catch {
        debugLog("[KazuSign] stopEMProxy() failed with error: \(error)")
        throw OperationError.invalidVPN(
            reason: "EMProxyを停止できませんでした。KazuSignを再起動してください（\(error.localizedDescription)）"
        )
    }
    #endif
}
