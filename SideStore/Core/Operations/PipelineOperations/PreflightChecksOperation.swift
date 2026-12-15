//
//  PreflightChecksOperation.swift
//  SideStore
//
//  Created by Magesh K on 30/07/26.
//  Copyright © 2026 AltStore. All rights reserved.
//


import Foundation
import CoreData
import SideSign

final class PreflightChecksOperation: BasePipelineOperation<StandaloneOperationContext, Bool>, @unchecked Sendable {
    let operations: [AppOperation]
    let handler: PreflightChecksHandler?

    init(operations: [AppOperation], handler: PreflightChecksHandler?, context: StandaloneOperationContext) throws {
        self.operations = operations
        self.handler = handler
        try super.init(context: context)
    }

    override func execute(parentProgress: Progress?) async throws -> Bool {
        let startTime = CFAbsoluteTimeGetCurrent()
        debugLog("[PreflightChecksOperation] execute() started")
        defer {
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            debugLog("[PreflightChecksOperation] execute() took: \(String(format: "%.3fs", elapsed))")
        }
        try await super.executePreconditionCheck(parentProgress: parentProgress)
        self.setProgress(10)

        let currentTeam = try await AuthManager.shared.getAuthenticatedTeam()
        let currentTeamID = currentTeam.identifier

        let startProgress = self.progress.completedUnitCount
        let endProgress: Int64 = 90
        let range = endProgress - startProgress
        let count = operations.count
        
        for (index, operation) in operations.enumerated() {
            if range > 0 {
                let percent = startProgress + Int64(Double(index + 1) / Double(count) * Double(range))
                self.setProgress(percent)
            }
            
            // KazuSign anti-splitting guard + free-account app limit.
            // The resigned bundle ID locked in at first managed
            // install/refresh must never change while a managed record
            // exists: a change (e.g. switching Apple ID/team) makes iOS
            // treat the refresh as a different app and splits its data
            // container. First installs arrive as AnyApp/StoreApp (not
            // InstalledApp), so keying this only off InstalledApp left the
            // first install unchecked and unlocked.
            switch operation {
            case .install, .update, .reinstall, .refresh, .resign, .activate:
                let originalID = operation.bundleIdentifier
                let operationCustomID: String?
                switch operation {
                case .install(_, let customID), .update(_, let customID), .reinstall(_, let customID):
                    operationCustomID = customID
                default:
                    operationCustomID = nil
                }

                // Snapshot of the managed record, if any, read on its queue.
                var record: (resignedID: String, customID: String?, teamID: String?, isActive: Bool)?
                var activeSlotsUsed = 0
                let dbContext = self.context.dbBackgroundContext
                dbContext.performAndWait {
                    let request = InstalledApp.fetchRequest() as! NSFetchRequest<InstalledApp>
                    request.predicate = NSPredicate(format: "%K == %@", #keyPath(InstalledApp.bundleIdentifier), originalID)
                    if let existing = try? dbContext.fetch(request).first {
                        record = (existing.resignedBundleIdentifier, existing.customBundleIdentifier, existing.team?.identifier, existing.isActive)
                    }
                    activeSlotsUsed = InstalledApp.fetchActiveApps(in: dbContext)
                        .filter { ($0.team?.type ?? .unknown) == .free }
                        .map(\.requiredActiveSlots)
                        .reduce(0, +)
                }

                if let record {
                    // Candidate ID this operation would produce. When the
                    // team is unchanged the pipeline reuses the existing
                    // resigned ID (preferred-ID lookup), including
                    // append-team-off/custom-ID installs, so validate
                    // against that instead of assuming "<original>.<team>".
                    let teamChanged = record.teamID.map { !$0.isEmpty && $0 != currentTeamID } ?? false
                    let baseID = operationCustomID ?? record.customID ?? originalID
                    let candidateID = teamChanged
                        ? (currentTeamID.isEmpty ? record.resignedID : "\(baseID).\(currentTeamID)")
                        : record.resignedID
                    if let warning = KazuSignAntiSplitGuard.validate(
                        originalBundleID: originalID,
                        candidateResignedBundleID: candidateID
                    ) {
                        debugLog("[PreflightChecksOperation] KazuSign anti-split guard stopped operation: \(warning)")
                        throw OperationError.invalidApp(reason: warning)
                    }
                    if teamChanged, candidateID != record.resignedID {
                        // No lock recorded yet (e.g. installed before the
                        // guard existed): the existing record is the lock.
                        let warning = "アプリ分裂防止のため中止しました。「\(originalID)」は \(record.resignedID) として管理されていますが、現在のApple ID（Team）では \(candidateID) になってしまいます。旧アプリのデータを書き出したうえで、KazuSignから旧アプリを削除してから入れ直してください。"
                        debugLog("[PreflightChecksOperation] KazuSign anti-split guard stopped team-changed operation: \(warning)")
                        throw OperationError.invalidApp(reason: warning)
                    }
                }
                // No managed record: a fresh install. A stale lock from a
                // copy deleted outside KazuSign must not block it forever;
                // the lock is replaced with the actual ID on success
                // (PipelineRunner), so nothing is recorded here.

                // Free-account 3-app limit: installing a new (or currently
                // inactive) app while all slots are used previously
                // proceeded and then silently marked the app inactive (or
                // failed in installd with a raw error). Stop up front with
                // the remedy. Refresh/resign/update of an active app and
                // KazuSign itself already holding a slot are exempt.
                let needsFreeSlot: Bool
                switch operation {
                case .install, .activate: needsFreeSlot = true
                default: needsFreeSlot = false
                }
                if needsFreeSlot,
                   currentTeam.type == .free,
                   !UserDefaults.standard.isAppLimitDisabled,
                   let limit = UserDefaults.standard.activeAppsLimit,
                   record?.isActive != true,
                   activeSlotsUsed >= limit {
                    throw OperationError.activeAppLimitReached(limit: limit)
                }
            default:
                break
            }

            let isSideStore = (operation.app as? ALTApplication)?.isAltStoreApp == true ||
                               operation.bundleIdentifier.isAltStoreAppID
            guard isSideStore else { continue }
            guard let installedApp = operation.app as? InstalledApp else { continue }

            let activeResignedID = installedApp.resignedBundleIdentifier
            let activeEffectiveID = installedApp.customBundleIdentifier ?? activeResignedID

            let incomingTargetID: String?
            switch operation {
                case .install(let app, let customBundleIdentifier), .update(let app, let customBundleIdentifier), .reinstall(let app, let customBundleIdentifier):
                    if let customBundleIdentifier = customBundleIdentifier, !customBundleIdentifier.isEmpty {
                        incomingTargetID = customBundleIdentifier
                    } else if !currentTeamID.isEmpty {
                        incomingTargetID = "\(StoreApp.altstoreAppID).\(currentTeamID)"
                    } else if let installedApp = app as? InstalledApp {
                        incomingTargetID = installedApp.customBundleIdentifier ?? installedApp.resignedBundleIdentifier
                    } else {
                        incomingTargetID = nil
                    }
                case .refresh(let installedApp),    .activate(let installedApp),    .deactivate(let installedApp), .deleteApp(let installedApp),
                     .backup(let installedApp),     .restore(let installedApp),     .resign(let installedApp, _),
                     .removeApp(let installedApp),  .removeDeactivatedApp(let installedApp):
                    
                    if !currentTeamID.isEmpty && installedApp.bundleIdentifier == StoreApp.altstoreAppID {
                        incomingTargetID = installedApp.customBundleIdentifier ?? "\(StoreApp.altstoreAppID).\(currentTeamID)"
                    } else {
                        incomingTargetID = installedApp.customBundleIdentifier ?? installedApp.resignedBundleIdentifier
                    }
            }

            guard let targetID = incomingTargetID, targetID != activeEffectiveID && targetID != activeResignedID else { continue }

            debugLog("[PreflightChecksOperation] KazuSign bundle ID mismatch detected: target='\(targetID)', active='\(activeEffectiveID)'")

            switch operation {
                case .resign, .install, .reinstall:
                    guard let handler = self.handler else {
                        throw OperationError.cancelled
                    }
                    
                    let shouldContinue = await handler.resolveBundleIDMismatch(
                        targetID: targetID,
                        activeEffectiveID: activeEffectiveID
                    )

                    if !shouldContinue {
                        debugLog("[PreflightChecksOperation] KazuSign bundle ID mismatch prompt cancelled by user. Throwing OperationError.cancelled.")
                        throw OperationError.cancelled
                    }

                default: continue
            }
        }
        self.setProgress(100)
        return true
    }
}
