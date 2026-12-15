//
//  DirectoryExplorerView.swift
//  SideStore
//
//  Created by Magesh K on 3/8/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import SwiftUI
import Combine

// MARK: - Directory Explorer View

public struct DirectoryExplorerView: View {
    @StateObject private var viewModel: StorageExplorerViewModel
    @ObservedObject private var clipboard = StorageExplorerClipboard.shared
    public var onSelectFolder: ((URL) -> Void)?
    
    public init(url: URL, onSelectFolder: ((URL) -> Void)? = nil) {
        _viewModel = StateObject(wrappedValue: StorageExplorerViewModel(url: url))
        self.onSelectFolder = onSelectFolder
    }
    
    private var folderSummaryString: String {
        let items = viewModel.filteredAndSortedItems
        if items.isEmpty {
            return "0 items (Zero KB)"
        }
        let folders = items.filter { $0.isDirectory }
        let files = items.filter { !$0.isDirectory }
        let sizeStr = ByteCountFormatter.string(fromByteCount: viewModel.currentFolderSize, countStyle: .file)
        
        if !folders.isEmpty && !files.isEmpty {
            let folderLabel = folders.count == 1 ? "1 Folder" : "\(folders.count) Folders"
            let fileLabel = files.count == 1 ? "1 File" : "\(files.count) Files"
            return "\(folderLabel), \(fileLabel) (\(sizeStr))"
        } else if !folders.isEmpty {
            let folderLabel = folders.count == 1 ? "1 Folder" : "\(folders.count) Folders"
            return "\(folderLabel) (\(sizeStr))"
        } else {
            let fileLabel = files.count == 1 ? "1 File" : "\(files.count) Files"
            return "\(fileLabel) (\(sizeStr))"
        }
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            if viewModel.isLoading {
                Spacer()
                
                VStack(spacing: 12) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                        .scaleEffect(1.2)
                    Text("Loading directory contents...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                
                Spacer()
            } else if viewModel.filteredAndSortedItems.isEmpty {
                Spacer()
                
                VStack(spacing: 16) {
                    Image(systemName: "folder.badge.minus")
                        .font(.system(size: 64, weight: .light))
                        .foregroundColor(.secondary.opacity(0.7))
                    
                    VStack(spacing: 4) {
                        Text("Empty Directory")
                            .font(.title3.weight(.semibold))
                            .foregroundColor(.primary)
                        
                        Text("No files or subfolders found in this directory.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .contextMenu {
                    EmptyAreaContextMenuView(viewModel: viewModel, clipboard: clipboard)
                }
                
                Spacer()
            } else {
                List {
                    DirectoryItemListSectionView(viewModel: viewModel, clipboard: clipboard, onSelectFolder: onSelectFolder)
                    EmptyPasteAreaSectionView(viewModel: viewModel, clipboard: clipboard)
                }
                #if !os(tvOS)
                .listStyle(.insetGrouped)
                #else
                .listStyle(.grouped)
                #endif
                .searchable(text: $viewModel.searchText, prompt: "Search files & folders")
            }
            
            // Bottom Status & Storage Information Bar + Selection Actions Bar
            VStack(spacing: 0) {
                Divider()
                
                if viewModel.isSelectionMode {
                    SelectionActionBarView(viewModel: viewModel)
                    Divider()
                }
                
                BottomInformationBarView(viewModel: viewModel, clipboard: clipboard, folderSummaryString: folderSummaryString)
            }
        }
        .navigationTitle(viewModel.currentURL.lastPathComponent)
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                TrailingToolbarMenuView(viewModel: viewModel)
            }
        }
        .sheet(item: Binding(get: {
            viewModel.shareURL.map { ShareItem(url: $0) }
        }, set: { newValue in
            viewModel.shareURL = newValue?.url
        })) { shareItem in
            ActivityViewController(activityItems: [shareItem.url])
        }
        // Modern alert API so Rename / Paste-conflict can carry a
        // TextField. The old Alert had no input field at all, which
        // made renaming impossible (the action silently did nothing).
        .alert(
            alertTitle,
            isPresented: Binding(
                get: { viewModel.activeAlert != nil },
                set: { if !$0 { viewModel.activeAlert = nil } }
            ),
            presenting: viewModel.activeAlert
        ) { alertType in
            switch alertType {
            case .error:
                SwiftUI.Button("OK", role: .cancel) {}
            case .rename(let item):
                TextField("新しい名前", text: $viewModel.renameInput)
                SwiftUI.Button("名前を変更") {
                    viewModel.rename(item: item, to: viewModel.renameInput)
                }
                .disabled(viewModel.renameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                SwiftUI.Button("キャンセル", role: .cancel) {}
            case .bulkRename:
                TextField("新しい名前", text: $viewModel.renameInput)
                SwiftUI.Button("名前を変更") {
                    viewModel.bulkRenameSelected(to: viewModel.renameInput)
                }
                .disabled(viewModel.renameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                SwiftUI.Button("キャンセル", role: .cancel) {}
            case .confirmSingleDelete(let item):
                SwiftUI.Button("削除", role: .destructive) { viewModel.delete(item: item) }
                SwiftUI.Button("キャンセル", role: .cancel) {}
            case .confirmBulkDelete:
                SwiftUI.Button("すべて削除", role: .destructive) { viewModel.bulkDeleteSelected() }
                SwiftUI.Button("キャンセル", role: .cancel) {}
            case .pasteConflict:
                TextField("新しい名前", text: $viewModel.conflictNewNameInput)
                SwiftUI.Button("名前を変えてコピー") {
                    viewModel.resolveConflictWithNewName()
                }
                .disabled(viewModel.conflictNewNameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                SwiftUI.Button("すべてキャンセル", role: .cancel) {
                    viewModel.cancelRemainingConflicts()
                }
            }
        } message: { alertType in
            Text(alertMessage(for: alertType))
        }
        .onAppear {
            verboseLog("[DirectoryExplorerView] onAppear for URL: \(viewModel.currentURL.path)")
        }
        .onDisappear {
            verboseLog("[DirectoryExplorerView] onDisappear for URL: \(viewModel.currentURL.path) - cancelling loadTask")
            viewModel.cancelLoading()
        }
    }

    private var alertTitle: String {
        switch viewModel.activeAlert {
        case .error: return "エラー"
        case .rename(let item): return "「\(item.name)」の名前を変更"
        case .bulkRename:
            let count = viewModel.selectedURLs.count
            return count == 1 ? "名前を変更" : "\(count)件の名前を一括変更"
        case .confirmSingleDelete(let item): return "「\(item.name)」を削除しますか？"
        case .confirmBulkDelete: return "\(viewModel.selectedURLs.count)件を削除しますか？"
        case .pasteConflict: return "同名の項目があります"
        case nil: return ""
        }
    }

    private func alertMessage(for alertType: StorageExplorerViewModel.ActiveAlert) -> String {
        switch alertType {
        case .error(let message):
            return message
        case .rename:
            return "新しい名前を入力してください。"
        case .bulkRename:
            return viewModel.selectedURLs.count == 1
                ? "新しい名前を入力してください。"
                : "基本の名前を入力してください（名前_1、名前_2…になります）。"
        case .confirmSingleDelete:
            return "この項目は完全に削除されます。"
        case .confirmBulkDelete:
            return "\(viewModel.selectedURLs.count)件の項目を完全に削除します。"
        case .pasteConflict(let conflict):
            return "「\(conflict.existingName)」は既にこのフォルダにあります。コピーする新しい名前を入力してください。"
        }
    }
}

// MARK: - Subview Components

private struct DirectoryItemListSectionView: View {
    let viewModel: StorageExplorerViewModel
    @ObservedObject var clipboard: StorageExplorerClipboard
    var onSelectFolder: ((URL) -> Void)?
    
    @State private var filteredAndSortedItems: [StorageExplorerItem] = []
    @State private var isSelectionMode: Bool = false
    @State private var selectedURLs: Set<URL> = []
    @State private var isTextWrapEnabled: Bool = true
    
    var body: some View {
        let folders = filteredAndSortedItems.filter { $0.isDirectory }
        let files = filteredAndSortedItems.filter { !$0.isDirectory }
        
        Group {
            if !folders.isEmpty && !files.isEmpty {
                Section("Folders (\(folders.count))") {
                    ForEach(folders) { item in
                        renderRow(item: item)
                    }
                }
                
                Section("Files (\(files.count))") {
                    ForEach(files) { item in
                        renderRow(item: item)
                    }
                }
            } else if !folders.isEmpty {
                Section("Folders (\(folders.count))") {
                    ForEach(folders) { item in
                        renderRow(item: item)
                    }
                }
            } else {
                Section("Files (\(files.count))") {
                    ForEach(files) { item in
                        renderRow(item: item)
                    }
                }
            }
        }
        .onAppear {
            updateState()
        }
        .onReceive(viewModel.objectWillChange.receive(on: DispatchQueue.main)) { _ in
            updateState()
        }
    }
    
    private func updateState() {
        self.filteredAndSortedItems = viewModel.filteredAndSortedItems
        self.isSelectionMode = viewModel.isSelectionMode
        self.selectedURLs = viewModel.selectedURLs
        self.isTextWrapEnabled = viewModel.isTextWrapEnabled
    }
    
    @ViewBuilder
    private func renderRow(item: StorageExplorerItem) -> some View {
        let isSelected = selectedURLs.contains(item.url)
        if isSelectionMode {
            AdaptiveTappableRow {
                if viewModel.selectedURLs.contains(item.url) {
                    viewModel.selectedURLs.remove(item.url)
                } else {
                    viewModel.selectedURLs.insert(item.url)
                }
            } content: {
                ItemRow(item: item, isSelected: isSelected, isSelectionMode: true, isTextWrapEnabled: isTextWrapEnabled)
            }
        } else if item.isDirectory {
            AdaptiveTappableRow {
                verboseLog("[DirectoryExplorerView] Tapped child folder: \(item.name) (\(item.url.path))")
                onSelectFolder?(item.url)
            } content: {
                ItemRow(item: item, isSelected: false, isSelectionMode: false, isTextWrapEnabled: isTextWrapEnabled)
            }
            .contextMenu {
                ItemContextMenuView(viewModel: viewModel, item: item)
            }
        } else {
            AdaptiveTappableRow {
                viewModel.shareURL = item.url
            } content: {
                ItemRow(item: item, isSelected: false, isSelectionMode: false, isTextWrapEnabled: isTextWrapEnabled)
            }
            .contextMenu {
                ItemContextMenuView(viewModel: viewModel, item: item)
            }
        }
    }
}

private struct EmptyPasteAreaSectionView: View {
    let viewModel: StorageExplorerViewModel
    let clipboard: StorageExplorerClipboard
    
    var body: some View {
        Section {
            Color.clear
                .frame(height: 100)
                .listRowBackground(Color.clear)
                .contextMenu {
                    EmptyAreaContextMenuView(viewModel: viewModel, clipboard: clipboard)
                }
        }
    }
}

private struct SelectionActionBarView: View {
    let viewModel: StorageExplorerViewModel
    
    @State private var selectedURLs: Set<URL> = []
    @State private var filteredCount: Int = 0
    @State private var allFilteredURLs: Set<URL> = []
    
    var body: some View {
        let count = selectedURLs.count
        let copyTitle = count > 0 ? "Copy (\(count))" : "Copy"
        let renameTitle = count > 0 ? "Rename (\(count))" : "Rename"
        let deleteTitle = count > 0 ? "Delete (\(count))" : "Delete"
        let isAllSelected = count > 0 && count == filteredCount
        let selectTitle = isAllSelected ? "Deselect All" : "Select All"
        
        HStack(spacing: 6) {
            SwiftUI.Button {
                if isAllSelected {
                    viewModel.selectedURLs.removeAll()
                } else {
                    viewModel.selectedURLs = allFilteredURLs
                }
            } label: {
                Text(selectTitle)
                    .font(.caption.bold())
                    .lineLimit(1)
            }
            
            Spacer(minLength: 2)
            
            SwiftUI.Button {
                if !selectedURLs.isEmpty {
                    viewModel.copySelectedToClipboard()
                }
            } label: {
                Label(copyTitle, systemImage: "doc.on.doc")
                    .font(.caption.bold())
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(selectedURLs.isEmpty)
            
            SwiftUI.Button {
                if !selectedURLs.isEmpty {
                    if count == 1, let firstURL = selectedURLs.first, let item = viewModel.items.first(where: { $0.url == firstURL }) {
                        viewModel.renameInput = item.name
                    } else {
                        viewModel.renameInput = ""
                    }
                    viewModel.activeAlert = .bulkRename
                }
            } label: {
                Label(renameTitle, systemImage: "pencil")
                    .font(.caption.bold())
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(selectedURLs.isEmpty)
            
            SwiftUI.Button(role: .destructive) {
                if !selectedURLs.isEmpty {
                    viewModel.activeAlert = .confirmBulkDelete
                }
            } label: {
                Label(deleteTitle, systemImage: "trash")
                    .font(.caption.bold())
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(selectedURLs.isEmpty)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        #if !os(tvOS)
        .background(Color(UIColor.tertiarySystemBackground))
        #else
        .background(Color.white.opacity(0.08))
        #endif
        .onAppear {
            updateState()
        }
        .onReceive(viewModel.objectWillChange.receive(on: DispatchQueue.main)) { _ in
            updateState()
        }
    }
    
    private func updateState() {
        self.selectedURLs = viewModel.selectedURLs
        let filtered = viewModel.filteredAndSortedItems
        self.filteredCount = filtered.count
        self.allFilteredURLs = Set(filtered.map { $0.url })
    }
}

private struct BottomInformationBarView: View {
    let viewModel: StorageExplorerViewModel
    let clipboard: StorageExplorerClipboard
    let folderSummaryString: String
    
    @State private var freeDiskSpaceString: String = ""
    @State private var isSelectionMode: Bool = false
    @State private var hasCopiedItems: Bool = false
    @State private var pasteLabelText: String = "Paste"
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(folderSummaryString)
                    .font(.caption)
                    .foregroundColor(.primary)
                Text("Available Space: \(freeDiskSpaceString)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
            
            if hasCopiedItems && !isSelectionMode {
                SwiftUI.Button {
                    viewModel.pasteCopiedItems()
                } label: {
                    Label(pasteLabelText, systemImage: "doc.on.clipboard")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        #if !os(tvOS)
        .background(Color(UIColor.secondarySystemBackground))
        #else
        .background(Color.white.opacity(0.1))
        #endif
        .onAppear {
            updateState()
        }
        .onReceive(viewModel.objectWillChange.receive(on: DispatchQueue.main)) { _ in
            updateState()
        }
        .onReceive(clipboard.objectWillChange.receive(on: DispatchQueue.main)) { _ in
            updateState()
        }
    }
    
    private func updateState() {
        self.freeDiskSpaceString = viewModel.freeDiskSpaceString
        self.isSelectionMode = viewModel.isSelectionMode
        self.hasCopiedItems = clipboard.hasCopiedItems
        self.pasteLabelText = clipboard.pasteLabelText
    }
}

private struct TrailingToolbarMenuView: View {
    let viewModel: StorageExplorerViewModel
    
    @State private var isSelectionMode: Bool = false
    @State private var sortOption: StorageSortOption = .name
    @State private var sortAscending: Bool = true
    @State private var groupFoldersFirst: Bool = true
    @State private var isTextWrapEnabled: Bool = true
    #if os(tvOS)
    @State private var showTvMenu: Bool = false
    #endif
    
    var body: some View {
        #if !os(tvOS)
        Menu {
            SwiftUI.Button {
                viewModel.isSelectionMode.toggle()
                if !viewModel.isSelectionMode { viewModel.selectedURLs.removeAll() }
            } label: {
                Label(isSelectionMode ? "Done Selecting" : "Select", systemImage: "checkmark.circle")
            }
            
            Divider()
            
            Menu("Sort By") {
                ForEach(StorageSortOption.allCases) { option in
                    SwiftUI.Button {
                        if viewModel.sortOption == option {
                            viewModel.sortAscending.toggle()
                        } else {
                            viewModel.sortOption = option
                            viewModel.sortAscending = true
                        }
                    } label: {
                        if sortOption == option {
                            Label("\(option.rawValue) (\(sortAscending ? "Ascending" : "Descending"))", systemImage: sortAscending ? "arrow.up" : "arrow.down")
                        } else {
                            Text(option.rawValue)
                        }
                    }
                }
            }
            
            Toggle(isOn: Binding(get: { groupFoldersFirst }, set: { viewModel.groupFoldersFirst = $0 })) {
                Text("Folders First")
            }
            
            Toggle(isOn: Binding(get: { isTextWrapEnabled }, set: { viewModel.isTextWrapEnabled = $0 })) {
                Text("Wrap File Names")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .onAppear {
            updateState()
        }
        .onReceive(viewModel.objectWillChange.receive(on: DispatchQueue.main)) { _ in
            updateState()
        }
        #else
        SwiftUI.Button {
            showTvMenu = true
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .confirmationDialog("Options", isPresented: $showTvMenu) {
            SwiftUI.Button(isSelectionMode ? "Done Selecting" : "Select") {
                viewModel.isSelectionMode.toggle()
                if !viewModel.isSelectionMode { viewModel.selectedURLs.removeAll() }
            }
            ForEach(StorageSortOption.allCases) { option in
                SwiftUI.Button("Sort: \(option.rawValue)") {
                    if viewModel.sortOption == option {
                        viewModel.sortAscending.toggle()
                    } else {
                        viewModel.sortOption = option
                        viewModel.sortAscending = true
                    }
                }
            }
            SwiftUI.Button(groupFoldersFirst ? "Don't Group Folders First" : "Group Folders First") {
                viewModel.groupFoldersFirst.toggle()
            }
            SwiftUI.Button(isTextWrapEnabled ? "Disable Text Wrap" : "Enable Text Wrap") {
                viewModel.isTextWrapEnabled.toggle()
            }
        }
        .onAppear {
            updateState()
        }
        .onReceive(viewModel.objectWillChange.receive(on: DispatchQueue.main)) { _ in
            updateState()
        }
        #endif
    }
    
    private func updateState() {
        self.isSelectionMode = viewModel.isSelectionMode
        self.sortOption = viewModel.sortOption
        self.sortAscending = viewModel.sortAscending
        self.groupFoldersFirst = viewModel.groupFoldersFirst
        self.isTextWrapEnabled = viewModel.isTextWrapEnabled
    }
}

private struct ItemContextMenuView: View {
    let viewModel: StorageExplorerViewModel
    let item: StorageExplorerItem
    
    @State private var isSelectionMode: Bool = false
    
    var body: some View {
        if !isSelectionMode {
            SwiftUI.Button {
                viewModel.copyToClipboard(item: item)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            
            SwiftUI.Button {
                viewModel.renameInput = item.name
                viewModel.itemToRename = item
                viewModel.activeAlert = .rename(item)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            
            if !item.isDirectory {
                SwiftUI.Button {
                    viewModel.shareURL = item.url
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
            
            SwiftUI.Button(role: .destructive) {
                viewModel.activeAlert = .confirmSingleDelete(item)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}

private struct EmptyAreaContextMenuView: View {
    let viewModel: StorageExplorerViewModel
    let clipboard: StorageExplorerClipboard
    
    @State private var hasCopiedItems: Bool = false
    @State private var pasteLabelText: String = "Paste"
    
    var body: some View {
        if hasCopiedItems {
            SwiftUI.Button {
                viewModel.pasteCopiedItems()
            } label: {
                Label(pasteLabelText, systemImage: "doc.on.clipboard")
            }
        }
    }
}

// MARK: - Item Row Component

private struct ItemRow: View {
    let item: StorageExplorerItem
    let isSelected: Bool
    let isSelectionMode: Bool
    let isTextWrapEnabled: Bool
    
    var body: some View {
        HStack(spacing: 12) {
            if isSelectionMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? .accentColor : .secondary)
                    .imageScale(.large)
            }
            
            Image(systemName: item.isDirectory ? "folder.fill" : fileIcon(for: item.url))
                .font(.title2)
                .foregroundColor(item.isDirectory ? .blue : .secondary)
            
            VStack(alignment: .leading, spacing: 2) {
                if isTextWrapEnabled {
                    Text(item.name)
                        .font(.body)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(item.name)
                        .font(.body)
                        .lineLimit(1)
                }
                
                HStack(spacing: 6) {
                    if item.isDirectory {
                        Text("\(item.itemCount) items")
                        Text("•")
                        Text(item.formattedSize)
                    } else {
                        Text(item.formattedSize)
                        Text("•")
                        Text(item.formattedDate)
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
            
            Spacer()
        }
        .contentShape(Rectangle())
    }
    
    private func fileIcon(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "ipa", "zip", "tar", "gz", "7z", "rar", "deb": return "doc.zipper"
        case "png", "jpg", "jpeg", "heic", "gif", "svg", "webp": return "photo"
        case "mp4", "mov", "m4v", "avi": return "film"
        case "mp3", "m4a", "wav", "aac", "flac": return "music.note"
        case "plist", "json", "xml", "txt", "log", "yaml", "yml": return "doc.text"
        case "dylib", "so", "dll", "exe", "bin", "a", "sys", "framework", "bundle": return "gearshape.2"
        case "db", "sqlite", "sqlite3", "storedata": return "cylinder.split.1x2"
        case "p12", "pem", "cer", "crt", "key", "mobileprovision", "provisionprofile": return "lock.doc"
        case "swift", "c", "cpp", "h", "m", "mm", "js", "ts", "py", "sh": return "chevron.left.forwardslash.chevron.right"
        case "pdf", "doc", "docx": return "doc.richtext"
        default: return "doc"
        }
    }
}

// MARK: - UIActivityViewController Wrapper

private struct ShareItem: Identifiable {
    var id: String { url.path }
    let url: URL
}

private struct AdaptiveTappableRow<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    
    var body: some View {
        #if !os(tvOS)
        content()
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
        #else
        SwiftUI.Button(action: action) {
            content()
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        #endif
    }
}
