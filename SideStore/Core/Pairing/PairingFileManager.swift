//
//  PairingFileManager.swift
//  SideStore
//
//  Created by Magesh K on 17/06/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import UniformTypeIdentifiers
import MinimuxerCommon

public struct PairingFileMetadata: Sendable {
    public let exists: Bool
    public let size: Int64
    public let creationDate: Date?
    public let modificationDate: Date?
}

final class PairingFileManager: NSObject {
    static let shared = PairingFileManager()

    static var supportedContentTypes: [UTType] {
        var types = AppConstants.Pairing.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        // Always include plain system types: a picker opened with only
        // imported/dynamic types can present blank on iPadOS 27.
        types.append(contentsOf: [.propertyList, .xml, .data])
        return types
    }

    var activeProtocol: PairingProtocol {
        minimuxerPairingProtocol()
    }

    var persistedActiveProtocol: PairingProtocol? {
        get { UserDefaults.standard.activePairingProtocol }
        set { UserDefaults.standard.activePairingProtocol = newValue }
    }

    var preferredProtocol: PairingProtocol? {
        get { UserDefaults.standard.preferredPairingProtocol }
        set { UserDefaults.standard.preferredPairingProtocol = newValue }
    }

    nonisolated func pairingFileURL(for mode: PairingProtocol) -> URL {
        let fileName = mode == .rppairing ? AppConstants.Pairing.remotePairingFileName : AppConstants.Pairing.lockdownPairingFileName
        return FileManager.default.documentsDirectory.appendingPathComponent(fileName)
    }

    nonisolated func hasPairingFile(for mode: PairingProtocol) -> Bool {
        // KazuSign: a zero-byte file must not count as "configured";
        // fetchPairingFile() would return nil and setup would lie.
        let path = pairingFileURL(for: mode).path
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return ((attrs?[.size] as? NSNumber)?.int64Value ?? 0) > 0
    }

    nonisolated func hasPairingFile() -> Bool {
        guard !UserDefaults.standard.isPairingReset else { return false }
        if let target = preferredProtocol, hasPairingFile(for: target) {
            return true
        }
        if let mode = persistedActiveProtocol, hasPairingFile(for: mode) {
            return true
        }
        // KazuSign: fall back to any stored file. Preferred/persisted can
        // both be nil or stale (externally placed file, one protocol
        // deleted) while a usable file is on disk; reporting "no pairing"
        // then is a dead end with no way to re-select the existing file.
        return hasPairingFile(for: .rppairing) || hasPairingFile(for: .lockdown)
    }

    nonisolated func metadata(for mode: PairingProtocol) -> PairingFileMetadata {
        let fileURL = pairingFileURL(for: mode)
        let path = fileURL.path
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            return PairingFileMetadata(exists: false, size: 0, creationDate: nil, modificationDate: nil)
        }
        let attrs = (try? fm.attributesOfItem(atPath: path)) ?? [:]
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let creation = (attrs[.creationDate] as? Date) ?? (attrs[.modificationDate] as? Date)
        let mod = attrs[.modificationDate] as? Date
        return PairingFileMetadata(exists: true, size: size, creationDate: creation, modificationDate: mod)
    }

    nonisolated func fetchPairingFile(for mode: PairingProtocol) -> String? {
        let fileURL = pairingFileURL(for: mode)
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path),
           let contents = try? String(contentsOf: fileURL), !contents.isEmpty 
        {
            return contents
        }
        return nil
    }

    nonisolated func fetchPairingFile(preferred: PairingProtocol? = nil) -> String? {
        guard !UserDefaults.standard.isPairingReset else { return nil }
        let targetPreferred = preferred ?? preferredProtocol
        if let targetPreferred, let contents = fetchPairingFile(for: targetPreferred) {
            return contents
        }
        if let persisted = persistedActiveProtocol,
           let contents = fetchPairingFile(for: persisted) {
            return contents
        }
        // KazuSign: same fallback as hasPairingFile() so the two never
        // disagree about whether a usable pairing file exists.
        return fetchPairingFile(for: .rppairing) ?? fetchPairingFile(for: .lockdown)
    }
    
    nonisolated func migratePairingFilesIfNeeded() {
        let fileManager = FileManager.default
        let lockdownURL = fileManager.documentsDirectory.appendingPathComponent(AppConstants.Pairing.lockdownPairingFileName)
        let remoteURL = fileManager.documentsDirectory.appendingPathComponent(AppConstants.Pairing.remotePairingFileName)

        let legacyURL = fileManager.documentsDirectory.appendingPathComponent(AppConstants.Pairing.legacyPairingFileName)
        guard fileManager.fileExists(atPath: legacyURL.path),
              let content = try? String(contentsOf: legacyURL), !content.isEmpty else 
        { 
            return 
        }

        let remoteRP = try? PairingFileManager.shared.parse(content: content, preferred: .rppairing)
        let lockdown = try? PairingFileManager.shared.parse(content: content, preferred: .lockdown)
        // KazuSign: only treat a protocol as migrated when its file was
        // actually written. Previously a failed write still deleted the
        // legacy file and marked the protocol active, losing the only copy.
        var wroteRemote = false
        var wroteLockdown = false
        if let remoteRP {
            wroteRemote = (try? remoteRP.rawContent.write(to: remoteURL, atomically: true, encoding: .utf8)) != nil
                && hasPairingFile(for: .rppairing)
            if wroteRemote {
                debugLog("[PairingFileManager] Migrated remote pairing file to '\(remoteURL.path)'.")
            }
        }
        if let lockdown {
            wroteLockdown = (try? lockdown.rawContent.write(to: lockdownURL, atomically: true, encoding: .utf8)) != nil
                && hasPairingFile(for: .lockdown)
            if wroteLockdown {
                debugLog("[PairingFileManager] Migrated lockdown pairing file to '\(lockdownURL.path)'.")
            }
        }

        let migratedProtocol: PairingProtocol
        if #available(iOS 17.4, *), wroteRemote {
            migratedProtocol = .rppairing
        } else if wroteLockdown {
            migratedProtocol = .lockdown
        } else if wroteRemote {
            migratedProtocol = .rppairing
        } else {
            // Keep the legacy file so the next launch can retry.
            debugLog("[PairingFileManager] The pairing file is either invalid or corrupted.")
            return
        }
        Self.shared.persistedActiveProtocol = migratedProtocol
        Self.shared.preferredProtocol = migratedProtocol

        try? fileManager.removeItem(at: legacyURL)
        debugLog("[PairingFileManager] Removed legacy pairing file '\(legacyURL.path)'.")
        
        UserDefaults.standard.isPairingReset = false
    }
    
    @discardableResult
    nonisolated func parse(content: String, preferred: PairingProtocol? = nil) throws -> any PairingFile {
        try PairingFileParser.parse(content: content, preferred: preferred)
    }

    @discardableResult
    func savePairingFile(contents: String, preferred: PairingProtocol? = nil) throws -> any PairingFile {
        // KazuSign: files containing both protocols are ambiguous and the
        // Preferred Protocol row is display-only, so default to Remote
        // Pairing instead of failing the import.
        let parsed = try parse(content: contents, preferred: preferred ?? preferredProtocol ?? .rppairing)
        let destinationURL = pairingFileURL(for: parsed.mode)
        // KazuSign: atomic write replaces in place; deleting first lost the
        // old pairing file when the write then failed.
        try contents.write(to: destinationURL, atomically: true, encoding: .utf8)
        preferredProtocol = parsed.mode
        debugLog("[PairingFile] Saved \(parsed.mode.rawValue) pairing file to: \(destinationURL.path)")
        // KazuSign: keep preferred/persisted/reset in sync for every save
        // path (import, edit, wireless, tvOS), not just importPairingFile.
        persistedActiveProtocol = parsed.mode
        UserDefaults.standard.isPairingReset = false
        return parsed
    }

    func inspectPairingFile(from url: URL) throws -> (content: String, file: any PairingFile) {
        let isSecured = url.startAccessingSecurityScopedResource()
        defer {
            if isSecured {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let data = try Data(contentsOf: url)
        guard let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let parsed = try parse(content: content, preferred: preferredProtocol ?? .rppairing) // KazuSign: ambiguous files default to Remote Pairing
        return (content, parsed)
    }

    func importPairingFile(from url: URL, preferred: PairingProtocol? = nil) throws {
        let (content, _) = try inspectPairingFile(from: url)
        let parsed = try savePairingFile(contents: content, preferred: preferred)
        persistedActiveProtocol = parsed.mode
    }

    func deletePairingFile(for mode: PairingProtocol) {
        let fileURL = pairingFileURL(for: mode)
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            try? fm.removeItem(at: fileURL)
            debugLog("[PairingFile] Deleted \(mode.rawValue) pairing file: \(fileURL.path)")
        }
        // KazuSign: clear/promote stale pointers so the remaining file (if
        // any) stays reachable instead of hasPairingFile() turning false.
        let remaining: PairingProtocol? = [.rppairing, .lockdown]
            .first(where: { $0 != mode && hasPairingFile(for: $0) })
        if mode == persistedActiveProtocol {
            persistedActiveProtocol = remaining
        }
        if mode == preferredProtocol {
            preferredProtocol = remaining
        }
        UserDefaults.standard.isPairingReset = remaining == nil
    }

    func resetAllPairingFiles() {
        let fm = FileManager.default
        let files = [
            AppConstants.Pairing.lockdownPairingFileName,
            AppConstants.Pairing.remotePairingFileName,
            AppConstants.Pairing.legacyPairingFileName
        ]
        for name in files {
            let path = fm.documentsDirectory.appendingPathComponent(name)
            if fm.fileExists(atPath: path.path) {
                try? fm.removeItem(at: path)
            }
        }
        UserDefaults.standard.isPairingReset = true
        persistedActiveProtocol = nil
        preferredProtocol = nil
        debugLog("[PairingFile] Reset all pairing files.")
    }
}
