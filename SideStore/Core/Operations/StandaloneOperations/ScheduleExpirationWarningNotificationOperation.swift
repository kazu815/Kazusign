//
//  ScheduleExpirationWarningNotificationOperation.swift
//  SideStore
//
//  Created by Magesh K on 30/07/26.
//  Copyright © 2026 AltStore. All rights reserved.
//

import UserNotifications
import Foundation

final class ScheduleExpirationWarningNotificationOperation: BaseStandaloneOperation<StandaloneOperationContext, Bool>, @unchecked Sendable {
    let installedApp: InstalledApp

    init(installedApp: InstalledApp, context: StandaloneOperationContext) throws {
        self.installedApp = installedApp
        try super.init(context: context)
    }

    override func execute(parentProgress: Progress?) async throws -> Bool {
        let startTime = CFAbsoluteTimeGetCurrent()
        debugLog("[ScheduleExpirationWarningNotificationOperation] execute() started")
        defer {
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            debugLog("[ScheduleExpirationWarningNotificationOperation] execute() took: \(String(format: "%.3fs", elapsed))")
        }
        try await super.executePreconditionCheck(parentProgress: parentProgress)
        self.setProgress(10)

        let center = UNUserNotificationCenter.current()
        let now = Date()
        var expirationDate = Date()
        var appName = "アプリ"
        var bundleIdentifier = ""
        self.setProgress(30)
        installedApp.managedObjectContext?.performAndWait {
            expirationDate = installedApp.expirationDate
            appName = installedApp.name
            bundleIdentifier = installedApp.bundleIdentifier
        }
        let isSelf = bundleIdentifier == StoreApp.altstoreAppID
        // Per-app identifiers so warnings for different apps do not
        // overwrite each other; KazuSign itself keeps the legacy ID.
        let identifierPrefix = isSelf
            ? AppManager.expirationWarningNotificationID
            : "\(AppManager.expirationWarningNotificationID).\(bundleIdentifier)"

        let milestones: [(id: String, timeBeforeExp: TimeInterval, title: String, body: String)] = [
            ("24h", 24 * 60 * 60, "「\(appName)」の期限が近づいています", "24時間以内に署名が切れます。Wi-FiとWireGuard（Loopback）をオンにして、KazuSignで更新してください。"),
            ("6h",   6 * 60 * 60, "「\(appName)」の期限まで6時間です", "今すぐWi-FiとWireGuard（Loopback）をオンにして、KazuSignで更新してください。"),
            ("0h",   0,           "「\(appName)」の署名が切れました", isSelf
                ? "KazuSign自体が期限切れのため起動できません。PCのSideloadlyで、自分のApple IDを使って入れ直してください。"
                : "KazuSignを開いて更新してください。更新できない場合は入れ直してください。")
        ]

        let allIdentifiers = milestones.map { "\(identifierPrefix).\($0.id)" }
        self.setProgress(50)
        center.removePendingNotificationRequests(withIdentifiers: allIdentifiers)

        let startProgress = self.progress.completedUnitCount
        let endProgress: Int64 = 95
        #if !os(tvOS)
        let range = endProgress - startProgress
        let count = milestones.count
        
        for (index, milestone) in milestones.enumerated() {
            if range > 0 {
                let percent = startProgress + Int64(Double(index + 1) / Double(count) * Double(range))
                self.setProgress(percent)
            }
            
            let identifier = "\(identifierPrefix).\(milestone.id)"
            let targetDate = expirationDate.addingTimeInterval(-milestone.timeBeforeExp)
            let triggerInterval = targetDate.timeIntervalSince(now)

            // Past milestones are skipped, except the expiry moment
            // itself: if it just passed, notify immediately instead of
            // staying silent (previously all three were skipped).
            let effectiveInterval: TimeInterval
            if triggerInterval > 0 {
                effectiveInterval = triggerInterval
            } else if milestone.id == "0h", triggerInterval > -60 * 60 {
                effectiveInterval = 1
            } else {
                continue
            }

            let content = UNMutableNotificationContent()
            content.title = milestone.title
            content.body = milestone.body
            content.sound = .default

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: effectiveInterval, repeats: false)
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)

            do {
                try await center.add(request)
            } catch {
                debugLog("[ScheduleExpirationWarningNotificationOperation] Failed to schedule notification '\(identifier)': \(error)")
            }
        }
        #else
        NotificationCenter.default.post(name: NSNotification.Name("TVTopShelfItemsDidChangeNotification"), object: nil)
        #endif
        self.setProgress(100)
        return true
    }
}
