//
//  PersistentContainer.swift
//  AltStore
//
//  Created by Magesh K on 8/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import CoreData

public enum DatabaseError: LocalizedError, CustomNSError, Sendable, Equatable {
    case databaseDowngradeDetected(reason: String)
    case migrationFailed(reason: String)
    case missingAppGroup(reason: String)
    
    public var errorDescription: String? {
        switch self {
        case .databaseDowngradeDetected:
            return "データベースのバージョンが新しすぎます"
        case .migrationFailed:
            return "データベースの移行に失敗しました"
        case .missingAppGroup:
            return "共有コンテナにアクセスできません"
        }
    }
    
    public var failureReason: String? {
        switch self {
        case .databaseDowngradeDetected(let reason),
             .migrationFailed(let reason),
             .missingAppGroup(let reason):
            return reason
        }
    }
    
    public static var errorDomain: String {
        return "io.sidestore.DatabaseError"
    }
    
    public var errorCode: Int {
        switch self {
        case .databaseDowngradeDetected:
            return -1001
        case .migrationFailed:
            return -1002
        case .missingAppGroup:
            return -1003
        }
    }
}

open class PersistentContainer: NSPersistentContainer, @unchecked Sendable {
    open var isMigrationRequired: Bool {
        // Check the actual store location (which may be the private
        // fallback when there is no App Group), not just the shared one.
        for description in self.persistentStoreDescriptions {
            guard let url = description.url,
                  let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: description.type, at: url, options: description.options) else {
                continue
            }
            if !self.managedObjectModel.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
                return true
            }
        }
        return false
    }
    
    open var shouldAddStoresAsynchronously = false
    open var preferredMergePolicy: NSMergePolicy = RelationshipPreservingMergePolicy()
    
    private let parentBackgroundContexts = NSHashTable<NSManagedObjectContext>.weakObjects()
    private let pendingSaveParentBackgroundContexts = NSHashTable<NSManagedObjectContext>.weakObjects()
    
    open override class func defaultDirectoryURL() -> URL {
        #if os(tvOS)
        return FileManager.default.cachesDirectory
        #else
        // KazuSign: a copy without an App Group entitlement must still
        // launch. Fall back to the app's private Application Support
        // directory; the own-Apple-ID copy uses the shared container.
        let sharedDirectoryURL = FileManager.default.altstoreSharedDirectory
            ?? FileManager.default.applicationSupportDirectory
        
        let databaseDirectoryURL = sharedDirectoryURL.appendingPathComponent("Database")
        try? FileManager.default.createDirectory(at: databaseDirectoryURL, withIntermediateDirectories: true, attributes: nil)

        return databaseDirectoryURL
        #endif
    }
    
    public init(name: String, bundle: Bundle) {
        // Never force-unwrap the model: a bundle without the .momd (e.g. an
        // externally re-signed copy) must degrade to a load error with a
        // recovery alert, not crash before any UI appears.
        let managedObjectModel = NSManagedObjectModel.mergedModel(from: [bundle])
            ?? NSManagedObjectModel.mergedModel(from: Bundle.allBundles)
            ?? NSManagedObjectModel()
        super.init(name: name, managedObjectModel: managedObjectModel)
        initialize()
    }
    
    public override init(name: String, managedObjectModel model: NSManagedObjectModel) {
        super.init(name: name, managedObjectModel: model)
        initialize()
    }
    
    private func initialize() {
        shouldAddStoresAsynchronously = false
        preferredMergePolicy = RelationshipPreservingMergePolicy()
        
        NotificationCenter.default.addObserver(self, selector: #selector(managedObjectContextWillSave(_:)), name: .NSManagedObjectContextWillSave, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(managedObjectContextObjectsDidChange(_:)), name: .NSManagedObjectContextObjectsDidChange, object: nil)
    }
    
    open func loadPersistentStores() async throws {
        // KazuSign: loading twice (e.g. Retry after a later startup step
        // failed) throws "Can't add the same store twice". Already-loaded
        // stores mean this step is done.
        if !self.persistentStoreCoordinator.persistentStores.isEmpty {
            self.configure(self.viewContext, parent: nil)
            return
        }
        // KazuSign: no App Group entitlement is not fatal;
        // defaultDirectoryURL() falls back to private storage. See above.

        if self.persistentStoreDescriptions.isEmpty {
            // Without a description the load callback below would never
            // fire and launch would hang on the splash screen forever.
            let url = Self.defaultDirectoryURL().appendingPathComponent(AppConstants.Database.fileName)
            let description = NSPersistentStoreDescription(url: url)
            description.shouldAddStoreAsynchronously = false
            description.shouldMigrateStoreAutomatically = true
            description.shouldInferMappingModelAutomatically = true
            self.persistentStoreDescriptions = [description]
        }

        adoptExistingDatabaseFileIfNeeded()

        for description in self.persistentStoreDescriptions {
            guard let url = description.url,
                  let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: description.type, at: url, options: description.options) else {
                continue
            }
            
            if !self.managedObjectModel.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
                try self.validateMigrationCompatibility(metadata: metadata, configuration: description.configuration)
                
                if description.shouldMigrateStoreAutomatically {
                    try await self.progressivelyMigratePersistentStore(to: self.managedObjectModel, configuration: description.configuration)
                }
            }
        }
        
        // The completion handler fires once per store description; resume
        // exactly once (first error wins, otherwise after the last store),
        // and never leak the continuation if self goes away mid-load.
        let descriptionCount = self.persistentStoreDescriptions.count
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let lock = NSLock()
            var remaining = descriptionCount
            var didResume = false
            super.loadPersistentStores { [weak self] description, error in
                lock.lock()
                if didResume {
                    lock.unlock()
                    return
                }
                if let error = error {
                    didResume = true
                    lock.unlock()
                    continuation.resume(throwing: error)
                    return
                }
                remaining -= 1
                let isLast = remaining <= 0
                if isLast { didResume = true }
                lock.unlock()
                guard isLast else { return }
                if let self {
                    self.configure(self.viewContext, parent: nil)
                }
                continuation.resume(returning: ())
            }
        }
    }

    /// If the store file is missing at its expected location but an
    /// existing database is sitting in the other location (App Group vs
    /// private fallback, after a re-sign changes entitlements) or under
    /// the legacy file name, adopt it instead of silently starting with
    /// an empty database. Runs before load, so it cannot race the
    /// maintenance rename the way a separate startup task could.
    private func adoptExistingDatabaseFileIfNeeded() {
        guard let targetURL = self.persistentStoreDescriptions.first?.url,
              !FileManager.default.fileExists(atPath: targetURL.path) else { return }

        var candidateDirectories = [targetURL.deletingLastPathComponent()]
        if let shared = FileManager.default.altstoreSharedDirectory {
            candidateDirectories.append(shared.appendingPathComponent("Database"))
        }
        candidateDirectories.append(FileManager.default.applicationSupportDirectory.appendingPathComponent("Database"))

        let candidateNames = [AppConstants.Database.fileName, AppConstants.Database.legacyFileName]
        for directory in candidateDirectories {
            for name in candidateNames {
                let sourceURL = directory.appendingPathComponent(name)
                guard sourceURL != targetURL,
                      FileManager.default.fileExists(atPath: sourceURL.path) else { continue }
                do {
                    try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: nil)
                    for suffix in ["", "-wal", "-shm", "-journal"] {
                        let source = URL(fileURLWithPath: sourceURL.path + suffix)
                        let destination = URL(fileURLWithPath: targetURL.path + suffix)
                        if FileManager.default.fileExists(atPath: source.path),
                           !FileManager.default.fileExists(atPath: destination.path) {
                            try FileManager.default.copyItem(at: source, to: destination)
                        }
                    }
                    debugLog("[PersistentContainer] Adopted existing database from \(sourceURL.path)")
                    return
                } catch {
                    debugLog("[PersistentContainer] Failed to adopt database from \(sourceURL.path): \(error)")
                    // Remove a partial copy so load does not open a
                    // truncated store; a fresh database is safer.
                    for suffix in ["", "-wal", "-shm", "-journal"] {
                        try? FileManager.default.removeItem(at: URL(fileURLWithPath: targetURL.path + suffix))
                    }
                    return
                }
            }
        }
    }

    private func validateMigrationCompatibility(metadata: [String: Any], configuration: String?) throws {
        guard let sourceModel = NSManagedObjectModel.mergedModel(from: Bundle.allBundles, forStoreMetadata: metadata) else {
            throw DatabaseError.databaseDowngradeDetected(
                reason: "保存されているデータベースは、より新しいKazuSignで作られたものです。古いバージョンでは開けません。KazuSignを更新するか、データベースをリセットしてください。"
            )
        }

        var mappingModel: NSMappingModel?
        guard self.progressiveMigrationManager(forSourceModel: sourceModel, destinationModel: self.managedObjectModel, configuration: configuration, mappingModel: &mappingModel) != nil, mappingModel != nil else {
            throw DatabaseError.migrationFailed(
                reason: "データベースを現在の形式へ移行する方法が見つかりませんでした。KazuSignを更新するか、データベースをリセットしてください。"
            )
        }
    }
    
    open override func newBackgroundContext() -> NSManagedObjectContext {
        let context = super.newBackgroundContext()
        self.configure(context, parent: nil)
        return context
    }
    
    open func newBackgroundSavingViewContext() -> NSManagedObjectContext {
        let parentBackgroundContext = self.newBackgroundContext()
        self.parentBackgroundContexts.add(parentBackgroundContext)
        
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        self.configure(context, parent: parentBackgroundContext)
        return context
    }
    
    open func newViewContext(parent parentContext: NSManagedObjectContext?) -> NSManagedObjectContext {
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        self.configure(context, parent: parentContext)
        
        if parentContext == nil {
            context.persistentStoreCoordinator = self.persistentStoreCoordinator
        }
        
        return context
    }
    
    open func newBackgroundContext(parent parentContext: NSManagedObjectContext) -> NSManagedObjectContext {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        self.configure(context, parent: parentContext)
        return context
    }
    
    private func configure(_ context: NSManagedObjectContext, parent: NSManagedObjectContext?) {
        if let parent = parent {
            context.parent = parent
        }
        context.automaticallyMergesChangesFromParent = true
        context.mergePolicy = self.preferredMergePolicy
    }
    
    private func progressivelyMigratePersistentStore(to model: NSManagedObjectModel, configuration: String?) async throws {
        try await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            try self._progressivelyMigratePersistentStore(to: model, configuration: configuration)
        }.value
    }
    
    private func _progressivelyMigratePersistentStore(to model: NSManagedObjectModel, configuration: String?, depth: Int = 0) throws {
        // A mapping step that does not change the model version would
        // otherwise recurse forever and crash during launch.
        guard depth < 20 else {
            throw DatabaseError.migrationFailed(reason: "データベースの移行が終わりませんでした。空き容量を確認して再試行するか、データベースをリセットしてください。")
        }
        guard let description = self.persistentStoreDescriptions.first, let url = description.url else {
            throw DatabaseError.migrationFailed(reason: "データベースファイルが見つかりませんでした。再試行するか、データベースをリセットしてください。")
        }
        
        let sourceMetadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: description.type, at: url, options: description.options)
        
        if self.managedObjectModel.isConfiguration(withName: nil, compatibleWithStoreMetadata: sourceMetadata) {
            return
        }
        
        guard let sourceModel = NSManagedObjectModel.mergedModel(from: Bundle.allBundles, forStoreMetadata: sourceMetadata) else {
            throw DatabaseError.databaseDowngradeDetected(
                reason: "保存されているデータベースは、より新しいKazuSignで作られたものです。古いバージョンでは開けません。KazuSignを更新するか、データベースをリセットしてください。"
            )
        }

        var mappingModel: NSMappingModel?
        guard let migrationManager = self.progressiveMigrationManager(forSourceModel: sourceModel, destinationModel: model, configuration: configuration, mappingModel: &mappingModel), let finalMappingModel = mappingModel else {
            throw DatabaseError.migrationFailed(
                reason: "データベースを現在の形式へ移行する方法が見つかりませんでした。KazuSignを更新するか、データベースをリセットしてください。"
            )
        }

        let temporaryFilename = UUID().uuidString + "." + url.pathExtension
        let temporaryDestinationURL = FileManager.default.temporaryDirectory.appendingPathComponent(temporaryFilename)

        do {
            try migrationManager.migrateStore(from: url, sourceType: description.type, options: description.options, with: finalMappingModel, toDestinationURL: temporaryDestinationURL, destinationType: description.type, destinationOptions: description.options)

            try self.persistentStoreCoordinator.replacePersistentStore(at: url, destinationOptions: description.options, withPersistentStoreFrom: temporaryDestinationURL, sourceOptions: description.options, ofType: description.type)
        } catch {
            // Clean up the partial temporary store so retries do not pile
            // up files or trip over a half-written migration.
            for suffix in ["", "-wal", "-shm", "-journal"] {
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: temporaryDestinationURL.path + suffix))
            }
            throw error
        }

        do {
            try self.persistentStoreCoordinator.destroyPersistentStore(at: temporaryDestinationURL, ofType: description.type, options: description.options)
        } catch {
            debugLog("Error destroying temporary store: \(error)")
        }

        try self._progressivelyMigratePersistentStore(to: model, configuration: configuration, depth: depth + 1)
    }
    
    private func progressiveMigrationManager(forSourceModel sourceModel: NSManagedObjectModel, destinationModel: NSManagedObjectModel, configuration: String?, mappingModel: inout NSMappingModel?) -> NSMigrationManager? {
        if let explicit = self.explicitMappingModel(forSourceModel: sourceModel, destinationModel: destinationModel, configuration: configuration) {
            mappingModel = explicit
            return NSMigrationManager(sourceModel: sourceModel, destinationModel: destinationModel)
        }
        
        let managedObjectModelURLs = self.managedObjectModelURLs()
        for modelURL in managedObjectModelURLs {
            guard let model = NSManagedObjectModel(contentsOf: modelURL) else { continue }
            if let mapping = self.explicitMappingModel(forSourceModel: sourceModel, destinationModel: model, configuration: configuration) {
                mappingModel = mapping
                return NSMigrationManager(sourceModel: sourceModel, destinationModel: model)
            }
        }
        
        if let inferred = try? NSMappingModel.inferredMappingModel(forSourceModel: sourceModel, destinationModel: destinationModel) {
            mappingModel = inferred
            return NSMigrationManager(sourceModel: sourceModel, destinationModel: destinationModel)
        }
        
        return nil
    }
    
    private func managedObjectModelURLs() -> [URL] {
        var modelURLs = [URL]()
        for bundle in Bundle.allBundles {
            if let momdURLs = bundle.urls(forResourcesWithExtension: "momd", subdirectory: nil) {
                for url in momdURLs {
                    let resourceDirectory = url.lastPathComponent
                    if let momURLs = bundle.urls(forResourcesWithExtension: "mom", subdirectory: resourceDirectory) {
                        modelURLs.append(contentsOf: momURLs)
                    }
                }
            }
            if let momURLs = bundle.urls(forResourcesWithExtension: "mom", subdirectory: nil) {
                modelURLs.append(contentsOf: momURLs)
            }
        }
        return modelURLs
    }
    
    private func explicitMappingModel(forSourceModel sourceModel: NSManagedObjectModel, destinationModel: NSManagedObjectModel, configuration: String?) -> NSMappingModel? {
        guard let mappingModel = NSMappingModel(from: Bundle.allBundles, forSourceModel: sourceModel, destinationModel: destinationModel) else {
            return nil
        }
        
        let entities = self.managedObjectModel.entities(forConfigurationName: configuration) ?? []
        for entityDescription in entities {
            guard let entityName = entityDescription.name else { continue }
            if destinationModel.entitiesByName[entityName] == nil {
                continue
            }
            
            for mapping in mappingModel.entityMappings {
                if mapping.destinationEntityName == entityName {
                    return mappingModel
                }
            }
        }
        
        return nil
    }
    
    @objc private func managedObjectContextWillSave(_ notification: Notification) {
        guard let context = notification.object as? NSManagedObjectContext else { return }
        if let parent = context.parent, self.parentBackgroundContexts.contains(parent) {
            self.pendingSaveParentBackgroundContexts.add(parent)
        }
    }
    
    @objc private func managedObjectContextObjectsDidChange(_ notification: Notification) {
        guard let context = notification.object as? NSManagedObjectContext else { return }
        if self.pendingSaveParentBackgroundContexts.contains(context) {
            do {
                try context.save()
            } catch {
                debugLog("Context save error: \(error)")
            }
            self.pendingSaveParentBackgroundContexts.remove(context)
        }
    }
}
