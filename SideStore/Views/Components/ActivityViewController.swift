//
//  ActivityViewController.swift
//  SideStore
//
//  Created by Magesh K on 12/09/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

#if !os(tvOS)
import UIKit
import SwiftUI

struct ActivityViewController: UIViewControllerRepresentable {
    var activityItems: [Any]
    var applicationActivities: [UIActivity]? = nil

    init(activityItems: [Any], applicationActivities: [UIActivity]? = nil) {
        self.activityItems = activityItems
        self.applicationActivities = applicationActivities
    }

    init(items: [Any], applicationActivities: [UIActivity]? = nil) {
        self.activityItems = items
        self.applicationActivities = applicationActivities
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: applicationActivities)
        // On iPad the share sheet is a popover and needs a source view,
        // otherwise it can present blank or crash. The controller's own
        // view is the sheet content, so anchor the popover to it.
        if let popover = controller.popoverPresentationController {
            popover.sourceView = controller.view
            popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}


#else
import UIKit
import SwiftUI

struct ActivityViewController: UIViewControllerRepresentable {
    var activityItems: [Any]
    var applicationActivities: [Any]? = nil

    init(activityItems: [Any], applicationActivities: [Any]? = nil) {
        self.activityItems = activityItems
        self.applicationActivities = applicationActivities
    }

    init(items: [Any], applicationActivities: [Any]? = nil) {
        self.activityItems = items
        self.applicationActivities = applicationActivities
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController()
        if let fileURL = activityItems.first(where: { $0 is URL }) as? URL {
            DispatchQueue.main.async {
                TVWebFileTransferManager.shared.startExport(fileURL: fileURL, title: "Export File", presentingVC: vc)
            }
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}


#endif
