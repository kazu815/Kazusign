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
struct RefreshAllAppsIntent: AppIntent, CustomIntentMigratedAppIntent, PredictableIntent, ProgressReportingIntent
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
                // KazuSign: never request foreground continuation here.
                // The daily automation runs unattended; the old
                // requestToContinueInForeground() put up a
                // "continue in app?" prompt nobody is there to tap.
                // The refresh keeps running under the pipeline's
                // background-task assertion and reports via notification.
                // On iOS 27+ the long-running intent below is the
                // supported path and does not hit this deadline at all.
                let operation = await self.operationActor.operation
                operation?.presentsFinishedNotification = true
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
extension RefreshAllAppsIntent
{
    func refreshAllApps(waitForTunnel: Bool = false) async throws -> Int
    {
        try await DatabaseManager.shared.start()

        if waitForTunnel {
            // KazuSign: the automation turns WireGuard on immediately
            // before this runs; the tunnel endpoint needs time (and
            // sometimes an EMProxy/minimuxer restart) before it is
            // reachable. Absorb that here so the Shortcut needs no
            // wait action and the unattended run does not fail with
            // DeviceEndpointNotInitialized.
            try await waitForMinimuxerReady(timeoutSeconds: 90)
        }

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

// KazuSign: unattended daily automation on iOS 27+.
//
// The plain intent above gets ~30s from Shortcuts; a refresh that runs
// longer used to ask to continue in the foreground, which blocks an
// unattended automation on a confirmation prompt. LongRunningIntent
// hands the work to a system-managed background task instead, so
// perform() only returns after the refresh actually finishes. That
// also keeps the Shortcut's following "disconnect VPN" action from
// running (and killing the loopback tunnel) before the refresh ends.
@available(iOS 27.0, tvOS 27.0, *)
struct RefreshAllAppsAutoIntent: AppIntent, LongRunningIntent
{
    static var title: LocalizedStringResource = "アプリを自動更新"
    static var description = IntentDescription("アプリをバックグラウンドで更新します。完了まで待つので、VPN切断より前に置いてください。")

    static var supportedModes: IntentModes { .background }

    static var parameterSummary: some ParameterSummary {
        Summary("アプリを自動更新")
    }

    init()
    {
        self.progress.completedUnitCount = 0
        self.progress.totalUnitCount = 1
    }

    func perform() async throws -> some IntentResult & ProvidesDialog
    {
        do
        {
            self.progress.localizedDescription = "アプリを更新しています"

            let count = try await performBackgroundTask(options: []) {
                do {
                    return try await RefreshAllAppsIntent().refreshAllApps(waitForTunnel: true)
                } catch {
                    // KazuSign: the tunnel can also drop / still be
                    // warming up mid-refresh. One more wait + retry
                    // inside the app beats failing the 6am run.
                    guard isKazuTunnelWarmupError(error) else { throw error }
                    debugLog("[RefreshAllAppsAutoIntent] Tunnel warmup error, waiting and retrying once: \(error)")
                    try await waitForMinimuxerReady(timeoutSeconds: 60)
                    return try await RefreshAllAppsIntent().refreshAllApps(waitForTunnel: true)
                }
            }

            self.progress.completedUnitCount = 1

            if count == 0 {
                return .result(dialog: "更新が必要なアプリはありませんでした。")
            }
            return .result(dialog: "\(count)個のアプリを更新しました。")
        }
        catch
        {
            throw IntentError(error)
        }
    }
}
