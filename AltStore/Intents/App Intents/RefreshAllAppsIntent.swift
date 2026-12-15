//
//  RefreshAllAppsIntent.swift
//  AltStore
//
//  Created by Riley Testut on 8/18/23.
//  Copyright © 2023 Riley Testut. All rights reserved.
//

import Foundation
import AppIntents

// Shouldn't conform types we don't own to protocols we don't own, so make custom
// NSError subclass that conforms to CustomLocalizedStringResourceConvertible instead.
//
// Would prefer to just conform ALTLocalizedError to CustomLocalizedStringResourceConvertible,
// but that can't be done without raising minimum version for ALTLocalizedError to iOS 16 :/
@available(iOS 16, tvOS 16, *)
class IntentError: NSError, CustomLocalizedStringResourceConvertible, @unchecked Sendable
{
    var localizedStringResource: LocalizedStringResource {
        return "\(self.localizedDescription)"
    }
    
    init(_ error: some Error)
    {
        let serializedError = (error as NSError).sanitizedForSerialization()
        super.init(domain: serializedError.domain, code: serializedError.code, userInfo: serializedError.userInfo)
    }
    
    required init?(coder: NSCoder)
    {
        super.init(coder: coder)
    }
}

@available(iOS 17.0, tvOS 17.0, *)
struct InstallIPAIntent: AppIntent, ProgressReportingIntent
{
    static var title: LocalizedStringResource = "Install IPA"
    static var description = IntentDescription("Installs an IPA file with KazuSign.")
    static var openAppWhenRun = false

    @Parameter(title: "IPA File")
    var ipaFile: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Install \(\.$ipaFile)")
    }

    init()
    {
        self.progress.completedUnitCount = 0
        self.progress.totalUnitCount = 1
    }

    func perform() async throws -> some IntentResult
    {
        do
        {
            try await DatabaseManager.shared.start()

            let temporaryDirectory = FileManager.default.uniqueTemporaryURL()
            defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

            try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)

            // An empty/missing file from Shortcuts previously failed deep
            // in the pipeline with an opaque unzip error.
            guard !self.ipaFile.data.isEmpty else {
                throw OperationError.invalidApp(reason: "IPAファイルが空です。ショートカットで正しいIPAファイルを選んでください")
            }

            let ipaURL = temporaryDirectory.appendingPathComponent("App.ipa")
            try self.ipaFile.data.write(to: ipaURL)

            let intentProgress = self.progress
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<InstalledApp, Error>) in
                let group = AppManager.shared.install(.url(ipaURL)) { result in
                    continuation.resume(with: result)
                }
                intentProgress.addChild(group.progress, withPendingUnitCount: 1)
            }

            return .result()
        }
        catch
        {
            let intentError = IntentError(error)
            throw intentError
        }
    }
}


@available(iOS 17.0, tvOS 17.0, *)
extension RefreshAllAppsIntent
{
    private actor OperationActor
    {
        private(set) var operation: BackgroundRefreshAppsOperation?
        
        func set(_ operation: BackgroundRefreshAppsOperation?)
        {
            self.operation = operation
        }
    }
}

@available(iOS 17.0, tvOS 17.0, *)
struct RefreshAllAppsIntent: AppIntent, CustomIntentMigratedAppIntent, PredictableIntent, ProgressReportingIntent, ForegroundContinuableIntent
{
    static let intentClassName = "RefreshAllIntent"
    
    static var title: LocalizedStringResource = "Refresh All Apps"
    static var description = IntentDescription("Refreshes your sideloaded apps to prevent them from expiring.")
    
    static var parameterSummary: some ParameterSummary {
        Summary("Refresh All Apps")
    }
    
    static var predictionConfiguration: some IntentPredictionConfiguration {
        IntentPrediction {
            DisplayRepresentation(
                title: "Refresh All Apps",
                subtitle: ""
            )
        }
    }
    
    let presentsNotifications: Bool
    
    private let operationActor = OperationActor()
    
    init(presentsNotifications: Bool)
    {
        self.presentsNotifications = presentsNotifications
        
        self.progress.completedUnitCount = 0
        self.progress.totalUnitCount = 1
    }
    
    init()
    {
        // KazuSign: the daily Shortcut automation runs unattended, so the
        // result (especially VPN/Wi-Fi-off failures) must also arrive as
        // a notification, not only as the Shortcut dialog/error.
        self.init(presentsNotifications: true)
    }
    
    func perform() async throws -> some IntentResult & ProvidesDialog
    {
        do
        {
            // Race the refresh against a ~27s deadline so we can request
            // foreground continuation before the system timeout.
            //
            // This must NOT be a task group: a task group waits for all
            // children at scope exit, and the refresh child ignores
            // cancellation (it is parked on a checked continuation), so
            // the timeout path hung until the system killed the intent.
            // Unstructured tasks + a resume-once box let the timeout win
            // while the refresh keeps running in the foreground.
            enum Outcome {
                case refreshed(count: Int)
                case timedOut
            }
            final class ResumeOnce: @unchecked Sendable {
                private let lock = NSLock()
                private var continuation: CheckedContinuation<Outcome, Error>?
                init(_ continuation: CheckedContinuation<Outcome, Error>) {
                    self.continuation = continuation
                }
                func resume(_ result: Result<Outcome, Error>) {
                    lock.lock()
                    let continuation = self.continuation
                    self.continuation = nil
                    lock.unlock()
                    continuation?.resume(with: result)
                }
            }

            let outcome = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Outcome, Error>) in
                let box = ResumeOnce(continuation)
                Task {
                    do {
                        let count = try await self.refreshAllApps()
                        box.resume(.success(.refreshed(count: count)))
                    } catch {
                        box.resume(.failure(error))
                    }
                }
                Task {
                    try? await Task.sleep(nanoseconds: 27_000_000_000)
                    box.resume(.success(.timedOut))
                }
            }

            switch outcome {
            case .refreshed(let count):
                if count == 0 {
                    // Interval not reached and nothing expiring within
                    // 2 days: success for automation, but say so instead
                    // of claiming everything was refreshed.
                    return .result(dialog: "更新が必要なアプリはありませんでした。")
                }
                return .result(dialog: "\(count)個のアプリを更新しました。")
            case .timedOut:
                // We took too long to finish and return the final result,
                // so we'll now present a normal notification when finished.
                let operation = await self.operationActor.operation
                operation?.presentsFinishedNotification = true

                do {
                    try await self.requestToContinueInForeground()
                } catch {
                    // Foreground continuation denied/unavailable: the
                    // refresh may still finish and notify; don't report
                    // the whole shortcut as failed for this alone.
                    debugLog("[RefreshAllAppsIntent] requestToContinueInForeground failed: \(error)")
                }
                return .result(dialog: "アプリの更新を続けています。完了したら通知します。")
            }
        }
        catch
        {
            let intentError = IntentError(error)
            throw intentError
        }
    }
}

@available(iOS 17.0, tvOS 17.0, *)
private extension RefreshAllAppsIntent
{
    func refreshAllApps() async throws -> Int
    {
        try await DatabaseManager.shared.start()
        
        let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
        let installedApps = await context.perform { InstalledApp.fetchAppsForBackgroundRefresh(in: context) }
        
        return try await withCheckedThrowingContinuation { continuation in
            let operation = try? AppManager.shared.backgroundRefresh(installedApps, presentsNotifications: self.presentsNotifications) { (result) in
                do
                {
                    let results = try result.get()

                    for (_, result) in results
                    {
                        guard case let .failure(error) = result else { continue }
                        throw error
                    }

                    continuation.resume(returning: results.count)
                }
                catch OperationError.noInstalledApps
                {
                    continuation.resume(returning: 0)
                }
                catch
                {
                    continuation.resume(throwing: error)
                }
            }
            
            guard let operation else {
                // KazuSign: never leave the continuation unresumed (hang).
                debugLog("[RefreshAllAppsIntent] backgroundRefresh instance is nil")
                continuation.resume(throwing: OperationError.unknownResult)
                return
            }
            
            operation.ignoresServerNotFoundError = false
            
            self.progress.addChild(operation.progress, withPendingUnitCount: 1)
            
            Task {
                await self.operationActor.set(operation)
            }
        }
    }
}
