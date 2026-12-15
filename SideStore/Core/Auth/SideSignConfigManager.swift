//
//  SideSignConfigManager.swift
//  SideStore
//
//  Created by Magesh K on 11/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import SideSign

public actor SideSignConfigManager {
    public static let shared = SideSignConfigManager()
    
    private nonisolated var configFileURL: URL {
        let libraryDirectory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return libraryDirectory.appendingPathComponent("sidesign-config.json")
    }
    
    /// KazuSign: a saved config must not freeze empty/stale fields
    /// over the current defaults (same failure mode as the anisette
    /// custom values freezing the 503-causing clientInfo). Empty
    /// fields fall back to the SideSign defaults.
    private nonisolated func sanitized(_ config: SideSignHeaders) -> SideSignHeaders {
        func filled(_ value: String, _ fallback: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : value
        }
        return SideSignHeaders(
            grandSlam: SideSignHeaders.GrandSlam(
                service: filled(config.grandSlam.service, Constants.GrandSlam.service),
                headerVersion: filled(config.grandSlam.headerVersion, Constants.GrandSlam.headerVersion),
                authApp: filled(config.grandSlam.authApp, Constants.GrandSlam.authApp),
                userAgent: filled(config.grandSlam.userAgent, Constants.GrandSlam.userAgent)
            ),
            appleAuth: SideSignHeaders.AppleAuth(
                appIDKey: filled(config.appleAuth.appIDKey, Constants.AppleAuth.appIDKey),
                userAgent: filled(config.appleAuth.userAgent, Constants.AppleAuth.userAgent)
            ),
            developerServices: SideSignHeaders.DeveloperServices(
                clientID: filled(config.developerServices.clientID, Constants.DeveloperServices.clientID),
                protocolVersion: filled(config.developerServices.protocolVersion, Constants.DeveloperServices.protocolVersion),
                servicesProtocolVersion: filled(config.developerServices.servicesProtocolVersion, Constants.DeveloperServices.servicesProtocolVersion),
                userAgent: filled(config.developerServices.userAgent, Constants.DeveloperServices.userAgent)
            )
        )
    }

    public func loadConfig() -> SideSignHeaders {
        if let data = try? Data(contentsOf: configFileURL),
           let decoded = try? Foundation.JSONDecoder().decode(SideSignHeaders.self, from: data) {
            let config = sanitized(decoded)
            DeveloperPortal.shared.customHeaders = config
            return config
        }
        let defaultConfig = SideSignHeaders()
        DeveloperPortal.shared.customHeaders = defaultConfig
        return defaultConfig
    }
    
    public nonisolated func applyConfigToDeveloperPortal() {
        if let data = try? Data(contentsOf: configFileURL),
           let decoded = try? Foundation.JSONDecoder().decode(SideSignHeaders.self, from: data) {
            DeveloperPortal.shared.customHeaders = sanitized(decoded)
        } else {
            DeveloperPortal.shared.customHeaders = SideSignHeaders()
        }
    }
    
    public func saveConfig(_ config: SideSignHeaders) {
        let config = sanitized(config)
        let encoder = Foundation.JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(config) {
            try? data.write(to: configFileURL, options: .atomic)
        }
        DeveloperPortal.shared.customHeaders = config
    }
    
    public func importFromFile(url: URL) throws -> SideSignHeaders {
        let data = try Data(contentsOf: url)
        let config = try Foundation.JSONDecoder().decode(SideSignHeaders.self, from: data)
        saveConfig(config)
        return config
    }
    
    public func exportConfigData() -> Data? {
        let config = loadConfig()
        let encoder = Foundation.JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(config)
    }
    
    @discardableResult
    public nonisolated func resetToDefaults() -> SideSignHeaders {
        deleteConfigFile()
        let defaultConfig = SideSignHeaders()
        DeveloperPortal.shared.customHeaders = defaultConfig
        return defaultConfig
    }
    
    public nonisolated func deleteConfigFile() {
        try? FileManager.default.removeItem(at: configFileURL)
    }
    
    public nonisolated func hasConfigFile() -> Bool {
        return FileManager.default.fileExists(atPath: configFileURL.path)
    }
}
