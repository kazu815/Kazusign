//
//  MinimuxerWrapper.swift
//
//  Created by Magesh K on 22/02/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import Network
import Minimuxer
import MinimuxerCommon
import Combine

public var selectedGatewayBackendCache: GatewayBackend = .idevice
public var remotePairingPortCache: UInt16 = AppConstants.Minimuxer.remotePairingPort
public var deviceProbeTimeoutCache: Int = AppConstants.Minimuxer.defaultTCPProbeTimeoutMs

public func syncMinimuxerBackendFromUserDefaults() {
    let raw = UserDefaults.standard.minimuxerGatewayBackend
    selectedGatewayBackendCache = GatewayBackend(rawValue: raw) ?? .idevice

    let overridePort = UserDefaults.standard.remotePairingPortOverride
    if overridePort > 0 && overridePort <= 65535 {
        remotePairingPortCache = UInt16(overridePort)
    } else {
        let lastDiscovered = UserDefaults.standard.lastDiscoveredRemotePairingPort
        if lastDiscovered > 0 && lastDiscovered <= 65535 {
            remotePairingPortCache = UInt16(lastDiscovered)
        } else {
            remotePairingPortCache = AppConstants.Minimuxer.remotePairingPort
        }
    }

    let overrideTimeout = UserDefaults.standard.deviceProbeTimeoutOverride
    if overrideTimeout > 0 {
        deviceProbeTimeoutCache = overrideTimeout
    } else {
        deviceProbeTimeoutCache = AppConstants.Minimuxer.defaultTCPProbeTimeoutMs
    }

    minimuxer.set(MinimuxerParams(
        backend: selectedGatewayBackendCache,
        remotePairingPort: remotePairingPortCache,
        deviceProbeTimeout: deviceProbeTimeoutCache
    ))
}

var minimuxer: any MinimuxerFacade {
    Minimuxer.shared
}

func minimuxerPairingProtocol() -> PairingProtocol {
    minimuxer.core.pairingFileType
}

var ddiMountPath: String {
    FileManager.default.documentsDirectory.absoluteString
}

private func resolveDiscoveredRemotePairingPort() async -> UInt16? {
    guard UserDefaults.standard.isAutoRetryRemotePairingPortEnabled else {
        return nil
    }
    let overridePort = UserDefaults.standard.remotePairingPortOverride
    if overridePort > 0 && overridePort <= 65535 {
        return UInt16(overridePort)
    }
    if let resolved = await BonjourDiscoveryManager.resolveFirstService(
        ofType: AppConstants.Minimuxer.remotePairingDaemonServiceType,
        timeout: AppConstants.Bonjour.defaultDiscoveryTimeout,
        isPreferredCandidate: { res in
            res.interfaces.contains { $0.name == "lo0" || $0.name.hasPrefix("lo") }
        }
    ) {
        debugLog("[KazuSign] Discovered RemotePairing port via Bonjour: \(resolved.port)")
        UserDefaults.standard.lastDiscoveredRemotePairingPort = Int(resolved.port)
        return resolved.port
    }
    return nil
}

private var lastRemotePairingPortResolveTime: Date = .distantPast
private var activeRemotePairingPortResolveTask: Task<UInt16?, Never>?

private func resolveDiscoveredRemotePairingPortThrottled() async -> UInt16? {
    let overridePort = UserDefaults.standard.remotePairingPortOverride
    if overridePort > 0 && overridePort <= 65535 {
        return UInt16(overridePort)
    }

    let now = Date()
    guard now.timeIntervalSince(lastRemotePairingPortResolveTime) > 5.0 else {
        return nil
    }

    if let inFlight = activeRemotePairingPortResolveTask {
        return await inFlight.value
    }

    let task = Task<UInt16?, Never> {
        defer {
            activeRemotePairingPortResolveTask = nil
            lastRemotePairingPortResolveTime = Date()
        }
        return await resolveDiscoveredRemotePairingPort()
    }
    activeRemotePairingPortResolveTask = task
    return await task.value
}

private func isRetriableRemotePairingError(_ error: Error) -> Bool {
    if let minErr = error as? MinimuxerError {
        switch minErr {
        case .noDevice, .notReachable:
            return true
        default:
            return false
        }
    }
    if let opErr = error as? OperationError {
        switch opErr {
        case .noDevice, .notReachable, .unknownUDID:
            return true
        default:
            return false
        }
    }
    return true
}

private func withRemotePairingRetry<T>(_ operation: () async throws -> T) async throws -> T {
    do {
        return try await operation()
    } catch {
        guard UserDefaults.standard.isAutoRetryRemotePairingPortEnabled,
              minimuxer.gateway.pairingFileType == .rppairing,
              isRetriableRemotePairingError(error) else 
        {
            throw error
        }

        if let newPort = await resolveDiscoveredRemotePairingPortThrottled(), newPort != remotePairingPortCache {
            debugLog("[KazuSign] Operation failed with retriable error (\(error)), updating RemotePairing port from \(remotePairingPortCache) -> \(newPort) and retrying...")
            remotePairingPortCache = newPort
            minimuxer.set(MinimuxerParams(remotePairingPort: newPort))
            return try await operation()
        }
        throw error
    }
}

public var minimuxerStatusPublisher: AnyPublisher<Result<Bool, Error>, Never> {
    minimuxer.core.statusPublisher
        .map { result in
            result.mapError { $0 as Error }
        }
        .eraseToAnyPublisher()
}

func bindConnectionConfig() async {
    defer { debugLog("[KazuSign] bindTunnelConfig() completed") }

    debugLog("[KazuSign] bindTunnelConfig() invoked")
    let config = ConnectionConfig.shared
    let configBinding = ConnectionConfigBinding(
        setTunnelIfaceIp: { value in Task { @MainActor in config.tunnelIfaceIp = value } },
        setTunnelPeerIp: { value in Task { @MainActor in config.tunnelPeerIp = value } },
        setTunnelPeerSubnetMask: { value in Task { @MainActor in config.tunnelPeerSubnetMask = value } },
        setTunnelPeerReachable: { value in Task { @MainActor in config.tunnelPeerReachable = value } },
        setTunnelIfaceSubnetMask: { value in Task { @MainActor in config.tunnelIfaceSubnetMask = value } },
        getRemoteServerIp: { config.remoteServerIp },
        setRemoteReachable: { value in Task { @MainActor in config.remoteReachable = value } },
        getOverrideTunnelPeerIp: { config.overrideTunnelPeerIp },
        setOverrideTunnelPeerReachable: { value in Task { @MainActor in config.overrideTunnelPeerReachable = value } },
        getConnectionMode: { config.useLocalVPN ? .localVPN : .remoteServer },
        resolveServicePort: { failed in
            guard UserDefaults.standard.isAutoRetryRemotePairingPortEnabled else {
                return failed
            }
            switch failed.protocolType {
                case .rppairing:
                    if let discovered = await resolveDiscoveredRemotePairingPort() {
                        remotePairingPortCache = discovered
                        minimuxer.set(MinimuxerParams(remotePairingPort: discovered))
                        return ServicePort(protocolType: .rppairing, port: discovered)
                    }
                    return failed
                case .lockdown:
                    return ServicePort(protocolType: .lockdown, port: AppConstants.Minimuxer.lockdowndPort)
                case .unknown:
                    return failed
            }
        }
    )
    await minimuxer.core.bindConnectionConfig(configBinding)
}

func getDeviceConnectionMode() async -> DeviceConnectionMode {
    return await minimuxer.core.getConnectionMode()
}

public func isMinimuxerReady() async -> Result<Bool, MinimuxerError> {
    let isEnabled = CellularRefreshManager.shared.isEnabled
    return await minimuxer.core.isReady(withNetworkCheck: !isEnabled)
}

public func ensureMinimuxerReady() async throws {
    if CellularRefreshManager.shared.isEnabled && UserDefaults.standard.enableEMPforWireguard {
        throw OperationError.invalidVPN(
            reason: "Cellular Refreshが有効だとWireGuardが止まります。設定でCellular Refreshをオフにしてください"
        )
    }
    if !CellularRefreshManager.shared.isEnabled {
        do {
            try await withRemotePairingRetry {
                if case .failure(let error) = await isMinimuxerReady() {
                    throw error.asOperationError
                }
            }
        } catch let opError as OperationError {
            // KazuSign: pairing imported after launch (or a background
            // Intent process) leaves minimuxer unstarted until app restart.
            // Start it here once and re-check instead of failing refresh.
            switch opError {
            case .minimuxerNotStarted, .pairingNotComplete, .noVPN, .invalidVPN:
                guard let pairingFile = PairingFileManager.shared.fetchPairingFile() else { throw opError }
                try await AppBootManager.shared.startMinimuxer(pairingFile: pairingFile)
                try await withRemotePairingRetry {
                    if case .failure(let error) = await isMinimuxerReady() {
                        throw error.asOperationError
                    }
                }
            default:
                throw opError
            }
        }
    }
}

/// KazuSign: errors that only mean "the WireGuard loopback tunnel was
/// switched on a moment ago and its endpoint is not usable yet".
/// The 6am automation turns the VPN on and immediately asks for a
/// refresh, so these must be waited out / retried instead of failing
/// the whole unattended run (manual runs work because the tunnel has
/// been up for a while by then).
public func isKazuTunnelWarmupError(_ error: Error) -> Bool {
    if let opError = error as? OperationError {
        switch opError {
        case .noDevice, .notReachable, .noVPN, .invalidVPN,
             .minimuxerNotStarted, .noConnection, .timedOut:
            return true
        default:
            break
        }
    }
    let text = (error as NSError).localizedDescription
    return text.contains("DeviceEndpointNotInitialized")
        || text.contains("tunnel peer")
        || text.contains("not yet reachable")
}

/// KazuSign: wait until the loopback tunnel endpoint is actually
/// reachable, escalating recovery while waiting. A plain sleep is
/// not enough: minimuxer can cache an uninitialized endpoint from
/// the moment the VPN came up, so EMProxy (and, if that does not
/// help, minimuxer itself) is restarted during the wait.
public func waitForMinimuxerReady(timeoutSeconds: Double = 90) async throws {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    var lastError: Error?
    var attempt = 0
    var lastEMProxyRestart = Date.distantPast
    var lastMinimuxerRestart = Date.distantPast

    while true {
        try Task.checkCancellation()
        // The endpoint snapshot is taken when minimuxer starts /
        // the network changes; right after WireGuard comes up it
        // can still say DeviceEndpointNotInitialized until the
        // endpoint is explicitly refreshed (CellularRefreshManager
        // relies on the same call).
        await minimuxer.network.refreshEndpoint()
        do {
            try await ensureMinimuxerReady()
            if attempt > 0 {
                debugLog("[KazuSign] Tunnel became ready after \(attempt) warmup attempt(s)")
            }
            return
        } catch {
            guard isKazuTunnelWarmupError(error) else { throw error }
            lastError = error
            attempt += 1
            debugLog("[KazuSign] Tunnel not ready yet (attempt \(attempt)): \(error)")

            let now = Date()
            guard now < deadline else { break }

            // Escalating recovery, throttled so we do not thrash the
            // proxy while the tunnel is simply still coming up.
            if UserDefaults.standard.enableEMPforWireguard,
               now.timeIntervalSince(lastEMProxyRestart) >= 15 {
                lastEMProxyRestart = now
                debugLog("[KazuSign] Restarting EMProxy while waiting for tunnel")
                try? await stopEMProxy()
                try? await startEMProxy()
            } else if now.timeIntervalSince(lastMinimuxerRestart) >= 30,
                      let pairingFile = PairingFileManager.shared.fetchPairingFile() {
                lastMinimuxerRestart = now
                debugLog("[KazuSign] Restarting minimuxer while waiting for tunnel")
                try? await minimuxerStop()
                try? await AppBootManager.shared.startMinimuxer(pairingFile: pairingFile)
            }

            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            try await Task.sleep(nanoseconds: UInt64(min(4.0, remaining) * 1_000_000_000))
        }
    }

    if let lastError {
        throw lastError
    }
    throw OperationError.timedOut
}

extension MinimuxerError {
    var asOperationError: OperationError {
        switch self {
        case .noDevice(let reason):             return .noDevice(reason: reason)
        case .noConnection(let reason):         return .noConnection(reason: reason)
        case .notReachable(let reason):         return .notReachable(reason: reason)
        case .noVPN(let reason):                return .noVPN(reason: reason)
        case .invalidVPN(let reason):           return .invalidVPN(reason: reason)
        case .invalidPairing(_, let reason):    return .invalidPairingFile(reason: reason)
        case .notStarted(let reason):           return .minimuxerNotStarted(reason: reason)
        case .pairingNotLoaded(let reason):            return .pairingNotComplete(reason: reason)
        case .connectionModeNotConfigured(let reason): return .invalidVPN(reason: reason)
        // KazuSign: unknown minimuxer errors still need Japanese guidance,
        // not a bare English "Invalid parameters".
        default:                                       return .noDevice(reason: self.description)
        }
    }
}

func reinitializePairingData(pairingFile: String) async throws {
    defer { debugLog("[KazuSign] reinitializePairingData(pairingFile) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] reinitializePairingData(pairingFile) is no-op on simulator")
    #else
    debugLog("[KazuSign] reinitializePairingData(pairingFile) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.reinitializePairingData(pairingFile: pairingFile)
    }
    #endif
}

func minimuxerStart(_ pairingFile: String, preferred: PairingProtocol? = nil) async throws {
    defer { debugLog("[KazuSign] minimuxerStart(pairingFile) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] minimuxerStart(pairingFile) is no-op on simulator")
    await bindConnectionConfig()
    await minimuxer.network.start()
    #else
    await bindConnectionConfig()
    debugLog("[KazuSign] minimuxerStart(pairingFile) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.start(pairingFile: pairingFile, mountPath: ddiMountPath, preferred: preferred)
    }
    #endif
}

func minimuxerStop() async throws {
    defer { debugLog("[KazuSign] minimuxerStop() completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] minimuxerStop() is no-op on simulator")
    #else
    debugLog("[KazuSign] minimuxerStop() invoked")
    try await minimuxer.core.stop()
    #endif
}

func installProvisioningProfiles(_ profileData: Data) async throws {
    defer { debugLog("[KazuSign] installProvisioningProfiles(profileData) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] installProvisioningProfiles(profileData) is no-op on simulator")
    #else
    debugLog("[KazuSign] installProvisioningProfiles(profileData) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.installProvisioningProfile(profile: profileData)
    }
    #endif
}

func removeProvisioningProfile(_ id: String) async throws {
    defer { debugLog("[KazuSign] removeProvisioningProfile(id) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] removeProvisioningProfile(id) is no-op on simulator")
    #else
    debugLog("[KazuSign] removeProvisioningProfile(id) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.removeProvisioningProfile(id: id)
    }
    #endif
}

func removeApp(_ bundleId: String) async throws {
    defer { debugLog("[KazuSign] removeApp(bundleId) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] removeApp(bundleId) is no-op on simulator")
    #else
    debugLog("[KazuSign] removeApp(bundleId) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.removeApp(bundleId: bundleId)
    }
    #endif
}

func sendIpaAfc(_ bundleId: String, _ rawBytes: Data) async throws {
    defer { debugLog("[KazuSign] sendIpaAfc(bundleId, rawBytes) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] sendIpaAfc(bundleId, rawBytes) is no-op on simulator")
    #else
    debugLog("[KazuSign] sendIpaAfc(bundleId, rawBytes) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.sendIpaAfc(bundleId: bundleId, ipaBytes: rawBytes)
    }
    #endif
}

func sendAppBundleAfc(_ bundleId: String, at appURL: URL) async throws {
    defer { debugLog("[KazuSign] sendAppBundleAfc(bundleId, appURL) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] sendAppBundleAfc(bundleId, appURL) is no-op on simulator")
    #else
    debugLog("[KazuSign] sendAppBundleAfc(bundleId, appURL) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.sendAppBundleAfc(bundleId: bundleId, appURL: appURL)
    }
    #endif
}

func installIPA(_ bundleId: String) async throws {
    defer { debugLog("[KazuSign] installIPA(bundleId) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] installIPA(bundleId) is no-op on simulator")
    #else
    debugLog("[KazuSign] installIPA(bundleId) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.installIpa(bundleId: bundleId)
    }
    #endif
}

func installAppBundle(_ bundleId: String, appName: String) async throws {
    defer { debugLog("[KazuSign] installAppBundle(bundleId, appName) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] installAppBundle(bundleId, appName) is no-op on simulator")
    #else
    debugLog("[KazuSign] installAppBundle(bundleId, appName) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.installAppBundle(bundleId: bundleId, appName: appName)
    }
    #endif
}

@discardableResult
func fetchUDID(forceLive: Bool = false) async throws -> String {
    defer { debugLog("[KazuSign] fetchUDID() completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] fetchUDID() is no-op on simulator")
    return "00008030-001234567890ABCD"
    
    #else
    if !forceLive, let cachedUDID = Keychain.shared.deviceUDID, !cachedUDID.isEmpty {
        debugLog("[KazuSign] fetchUDID() returning cached UDID from Keychain: \(cachedUDID)")
        return cachedUDID
    }
    debugLog("[KazuSign] fetchUDID() invoked (forceLive: \(forceLive))")
    return try await withRemotePairingRetry {
        let udid = try await minimuxer.core.fetchUDID()
        guard !udid.isEmpty else {
            throw OperationError.unknownUDID(reason: "Minimuxer returned empty UDID.")
        }
        Keychain.shared.deviceUDID = udid
        return udid
    }
    #endif
}

@discardableResult
func safeFetchUDID(forceLive: Bool = false) async throws -> String {
    try await ensureMinimuxerReady()
    return try await fetchUDID(forceLive: forceLive)
}

func debugApp(_ appId: String) async throws {
    defer { debugLog("[KazuSign] debugApp(appId) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] debugApp(appId) is no-op on simulator")
    #else
    debugLog("[KazuSign] debugApp(appId) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.debugApp(appId: appId)
    }
    #endif
}

func safeDebugApp(_ appId: String) async throws {
    try await ensureMinimuxerReady()
    try await debugApp(appId)
}

func attachDebugger(_ pid: UInt32) async throws {
    defer { debugLog("[KazuSign] attachDebugger(pid) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] attachDebugger(pid) is no-op on simulator")
    #else
    debugLog("[KazuSign] attachDebugger(pid) invoked")
    try await withRemotePairingRetry {
        try await minimuxer.core.attachDebugger(pid: pid)
    }
    #endif
}

func safeAttachDebugger(_ pid: UInt32) async throws {
    try await ensureMinimuxerReady()
    try await attachDebugger(pid)
}

func dumpProfiles(_ docsPath: String, mode: ProfileDumpMode = .zip) async throws -> String {
    defer { debugLog("[KazuSign] dumpProfiles(docsPath) completed") }
    #if targetEnvironment(simulator)
    debugLog("[KazuSign] dumpProfiles(docsPath) is no-op on simulator")
    return ""
    #else
    debugLog("[KazuSign] dumpProfiles(docsPath) invoked")
    return try await withRemotePairingRetry {
        try await minimuxer.core.dumpProfiles(docsPath: docsPath, mode: mode)
    }
    #endif
}

func safeDumpProfiles(_ docsPath: String, mode: ProfileDumpMode = .zip) async throws -> String {
    try await ensureMinimuxerReady()
    return try await dumpProfiles(docsPath, mode: mode)
}

func minimuxerSetLogging(_ enabled: Bool) {
    defer { debugLog("[KazuSign] minimuxerSetLogging(enabled) completed") }
    debugLog("[KazuSign] minimuxerSetLogging(enabled) invoked")
    #if !targetEnvironment(simulator)
    minimuxer.core.setLogging(enabled)
    #endif
}

public func minimuxerGetDeviceProbeTimeout() -> Int {
    #if targetEnvironment(simulator)
    return deviceProbeTimeoutCache
    #else
    return minimuxer.core.deviceProbeTimeout
    #endif
}

public func minimuxerSetDeviceProbeTimeout(_ timeoutMs: Int) {
    defer { debugLog("[KazuSign] minimuxerSetDeviceProbeTimeout(\(timeoutMs)) completed") }
    debugLog("[KazuSign] minimuxerSetDeviceProbeTimeout(\(timeoutMs)) invoked")
    deviceProbeTimeoutCache = timeoutMs
    UserDefaults.standard.deviceProbeTimeoutOverride = (timeoutMs == AppConstants.Minimuxer.defaultTCPProbeTimeoutMs) ? 0 : timeoutMs
    #if !targetEnvironment(simulator)
    minimuxer.set(MinimuxerParams(deviceProbeTimeout: timeoutMs))
    #endif
}

extension Result {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}

func minimuxerSwitchPairingProtocol(to proto: PairingProtocol) async throws {
    defer { debugLog("[KazuSign] minimuxerSwitchPairingProtocol(.\(proto)) completed") }
    debugLog("[KazuSign] minimuxerSwitchPairingProtocol(.\(proto)) invoked")
    // KazuSign: startMinimuxer reads preferredProtocol, so move both
    // pointers for the switch but restore them on failure instead of
    // leaving persisted pointing at a missing/unstarted protocol.
    let previousPersisted = PairingFileManager.shared.persistedActiveProtocol
    let previousPreferred = PairingFileManager.shared.preferredProtocol
    PairingFileManager.shared.persistedActiveProtocol = proto
    PairingFileManager.shared.preferredProtocol = proto
    #if !targetEnvironment(simulator)
    do {
        try await withRemotePairingRetry {
            debugLog("[KazuSign] switchPairingProtocol(to: \(proto.rawValue)) entered")
            guard let pf = PairingFileManager.shared.fetchPairingFile(for: proto) else {
                throw MinimuxerError.pairingNotLoaded("Missing pairing file for \(proto.rawValue)")
            }
            try await minimuxerStop()
            try await AppBootManager.shared.startMinimuxer(pairingFile: pf)
        }
    } catch {
        PairingFileManager.shared.persistedActiveProtocol = previousPersisted
        PairingFileManager.shared.preferredProtocol = previousPreferred
        throw error
    }
    #endif
}

public struct MinimuxerPairedDevice: Codable, Sendable {
    public let name: String
    public let model: String
    public let pairingFilePath: String
    
    public init(name: String, model: String, pairingFilePath: String) {
        self.name = name
        self.model = model
        self.pairingFilePath = pairingFilePath
    }
}

public final class WirelessPairWrapper {
    public static let shared = WirelessPairWrapper()
    
    private init() {}
    
    public var onPinReceived: ((String) -> Void)? {
        get {
            #if !targetEnvironment(simulator)
            return minimuxer.wirelessPair.onPinReceived
            #else
            return nil
            #endif
        }
        set {
            #if !targetEnvironment(simulator)
            minimuxer.wirelessPair.onPinReceived = newValue
            #endif
        }
    }
    
    public var onReadyToPair: ((String, Int) -> Void)? {
        get {
            #if !targetEnvironment(simulator)
            return minimuxer.wirelessPair.onReadyToPair
            #else
            return nil
            #endif
        }
        set {
            #if !targetEnvironment(simulator)
            minimuxer.wirelessPair.onReadyToPair = newValue
            #endif
        }
    }
    
    public var onRequestPin: ((@escaping (String) -> Void) -> Void)? {
        get {
            #if !targetEnvironment(simulator)
            return minimuxer.wirelessPair.onRequestPin
            #else
            return nil
            #endif
        }
        set {
            #if !targetEnvironment(simulator)
            minimuxer.wirelessPair.onRequestPin = newValue
            #endif
        }
    }
    
    public func start(
        outPath: String,
        resolveFileName: (@Sendable (String, String) -> String)? = nil,
        completion: @escaping (Result<MinimuxerPairedDevice, Error>) -> Void
    ) {
        debugLog("[WirelessPairWrapper] start(outPath: '\(outPath)')")
        #if !targetEnvironment(simulator)
        minimuxer.wirelessPair.start(outPath: outPath, resolveFileName: resolveFileName) { result in
            debugLog("[WirelessPairWrapper] start callback received: result=\(result)")
            switch result {
            case .success(let device):
                completion(.success(MinimuxerPairedDevice(
                    name: device.name,
                    model: device.model,
                    pairingFilePath: device.pairingFilePath
                )))
            case .failure(let error):
                completion(.failure(error))
            }
        }
        #else
        completion(.failure(OperationError.invalidParameters("Wireless pairing is not supported on simulator.")))
        #endif
    }

    public func trigger(
        targetIp: String,
        targetPort: UInt16,
        hostName: String = AppConstants.Minimuxer.defaultHostName,
        hostModel: String = AppConstants.Minimuxer.defaultHostModel,
        outPath: String,
        resolveFileName: (@Sendable (String, String) -> String)? = nil,
        completion: @escaping (Result<MinimuxerPairedDevice, Error>) -> Void
    ) {
        debugLog("[WirelessPairWrapper] trigger(targetIp: '\(targetIp)', targetPort: \(targetPort), hostName: '\(hostName)', hostModel: '\(hostModel)', outPath: '\(outPath)')")
        #if !targetEnvironment(simulator)
        minimuxer.wirelessPair.trigger(
            targetIp: targetIp,
            targetPort: targetPort,
            hostName: hostName,
            hostModel: hostModel,
            outPath: outPath,
            resolveFileName: resolveFileName
        ) { result in
            debugLog("[WirelessPairWrapper] trigger callback received: result=\(result)")
            switch result {
            case .success(let device):
                completion(.success(MinimuxerPairedDevice(
                    name: device.name,
                    model: device.model,
                    pairingFilePath: device.pairingFilePath
                )))
            case .failure(let error):
                completion(.failure(error))
            }
        }
        #else
        completion(.failure(OperationError.invalidParameters("Wireless pairing is not supported on simulator.")))
        #endif
    }
    
    public func stop() {
        debugLog("[WirelessPairWrapper] stop() invoked")
        #if !targetEnvironment(simulator)
        minimuxer.wirelessPair.stop()
        #endif
    }
}

let wirelessPairing = WirelessPairWrapper.shared
