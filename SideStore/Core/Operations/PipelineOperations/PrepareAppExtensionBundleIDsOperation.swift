//
//  PrepareAppExtensionBundleIDsOperation.swift
//  SideStore
//
//  Created by Magesh K on 01/08/26.
//  Copyright © 2026 AltStore. All rights reserved.
//

import Foundation

final class PrepareAppExtensionBundleIDsOperation: BasePipelineOperation<InstallAppOperationContext, Void>, @unchecked Sendable {
    override func execute(parentProgress: Progress?) async throws {
        let startTime = CFAbsoluteTimeGetCurrent()
        debugLog("[PrepareAppExtensionBundleIDsOperation] execute() started")
        defer {
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            debugLog("[PrepareAppExtensionBundleIDsOperation] execute() took: \(String(format: "%.3fs", elapsed))")
        }
        try await super.executePreconditionCheck(parentProgress: parentProgress)
        
        if self.context.useMainProfile {
            if let appBundle = self.context.targetAppBundle, let profile = self.context.provisioningProfiles?[self.context.bundleIdentifier] {
                var appexBundleIds: [String: String] = [:]
                for appex in appBundle.appExtensions {
                    // Extensions not prefixed by the parent ID would keep
                    // their original ID (collision / install failure);
                    // derive a deterministic child ID under the resigned
                    // parent ID, matching FetchProvisioningProfilesOperation.
                    if appex.bundleIdentifier.hasPrefix(appBundle.bundleIdentifier + ".") {
                        appexBundleIds[appex.bundleIdentifier] = appex.bundleIdentifier
                            .replacingOccurrences(of: appBundle.bundleIdentifier, with: profile.bundleIdentifier)
                    } else {
                        let suffix = appex.bundleIdentifier.split(separator: ".").last.map(String.init) ?? "extension"
                        appexBundleIds[appex.bundleIdentifier] = profile.bundleIdentifier + "." + suffix
                    }
                }
                self.context.appexBundleIds = appexBundleIds
            }
        }
        self.setProgress(100)
    }
}
