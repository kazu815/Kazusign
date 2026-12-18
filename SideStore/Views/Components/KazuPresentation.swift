//
//  KazuPresentation.swift
//  KazuSign
//
//  Presentation helpers for SwiftUI screens hosted inside UIKit
//  navigation controllers (My Apps / Settings).
//
//  Two upstream patterns were dead ends on device:
//  - SwiftUI `.fileImporter` presented a black screen (build-22), so
//    file picking goes through UIDocumentPickerViewController instead.
//  - `NavigationLink` without an enclosing NavigationView/NavigationStack
//    is inert, and Settings pushes its SwiftUI screens onto the UIKit
//    navigation stack, so links must push a hosting controller manually.
//

import SwiftUI
import UniformTypeIdentifiers

#if !os(tvOS)
import UIKit

/// UIDocumentPickerViewController wrapped for use inside a SwiftUI sheet.
/// The completion is only called for a successful pick; cancelling just
/// dismisses, matching the expectation that cancel is not an error.
struct KazuDocumentPicker: UIViewControllerRepresentable {
    let allowedContentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // KazuSign: dynamic types (UTType(filenameExtension:) for
        // undeclared extensions like p12/mobileprovision) can leave
        // the picker blank on iPadOS 27. Drop them and always include
        // the plain system .data type; callers validate on import.
        var types = allowedContentTypes.filter { !$0.isDynamic }
        if !types.contains(.data) {
            types.append(.data)
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

extension View {
    /// Drop-in replacement for `.fileImporter` that presents a document
    /// picker in a sheet. The completion runs after the sheet has had a
    /// chance to dismiss, so callers may immediately present an alert
    /// (presenting while the sheet is still dismissing loses the alert).
    func kazuFileImporter(
        isPresented: Binding<Bool>,
        allowedContentTypes: [UTType],
        allowsMultipleSelection: Bool,
        onCompletion: @escaping (Result<[URL], Error>) -> Void
    ) -> some View {
        sheet(isPresented: isPresented) {
            KazuDocumentPicker(
                allowedContentTypes: allowedContentTypes,
                allowsMultipleSelection: allowsMultipleSelection,
                onPick: { urls in
                    isPresented.wrappedValue = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        onCompletion(.success(urls))
                    }
                },
                onCancel: {
                    isPresented.wrappedValue = false
                }
            )
            .ignoresSafeArea()
        }
    }
}
#endif

/// Pushes a SwiftUI destination onto the enclosing UIKit navigation
/// stack. Use instead of NavigationLink in screens that are themselves
/// pushed from UIKit (Settings), where NavigationLink has no SwiftUI
/// navigation container to push onto and tapping it does nothing.
struct KazuPushLink<Destination: View, Label: View>: View {
    let destination: Destination
    let showsChevron: Bool
    @ViewBuilder let label: () -> Label

    init(destination: Destination, showsChevron: Bool = false, @ViewBuilder label: @escaping () -> Label) {
        self.destination = destination
        self.showsChevron = showsChevron
        self.label = label
    }

    var body: some View {
        SwiftUI.Button {
            KazuNavigator.push(destination)
        } label: {
            if showsChevron {
                HStack(spacing: 8) {
                    label()
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color.secondary.opacity(0.5))
                }
                .contentShape(Rectangle())
            } else {
                label()
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }
}

/// Identifiable wrapper so share sheets are item-driven: a Bool plus a
/// separate optional URL can present an empty sheet when the URL is nil.
struct KazuShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

enum KazuNavigator {
    static func push<Destination: View>(_ destination: Destination) {
        guard let top = UIApplication.shared.topViewController() else { return }
        let hostingController = UIHostingController(rootView: destination)
        if let navigationController = top.navigationController {
            navigationController.pushViewController(hostingController, animated: true)
        } else {
            // No UIKit stack to push onto (e.g. presented modally):
            // present with a close button instead of doing nothing.
            let navigationController = UINavigationController(rootViewController: hostingController)
            #if !os(tvOS)
            hostingController.navigationItem.leftBarButtonItem = UIBarButtonItem(
                systemItem: .close,
                primaryAction: UIAction { [weak navigationController] _ in
                    navigationController?.dismiss(animated: true)
                }
            )
            #endif
            top.present(navigationController, animated: true)
        }
    }
}
