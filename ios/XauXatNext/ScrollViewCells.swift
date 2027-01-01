//
//  ScrollViewCells.swift
//  SimpleX (iOS)
//
//  Created by Stanislav Dmitrenko on 27.01.2025.
//  Copyright © 2024 SimpleX Chat. All rights reserved.
//

// Ported from eXsoria/XauXat 8d263036, apps/ios/Shared/Views/Chat (AGPL-3.0). See ios/NOTICE.md.
import SwiftUI

@MainActor protocol XauCellContainer: AnyObject {
    func remeasureVisibleCells()
}

@MainActor protocol ReusableView {
    func prepareForReuse()
}

/// `UIHostingConfiguration` back-port for iOS14 and iOS15
/// Implemented as a `UIView` that wraps and manages a generic `UIHostingController`
final class HostingCell<Hosted: View>: UIView, ReusableView {
    private let hostingController = UIHostingController<Hosted?>(rootView: nil)

    // A protected bubble may expand after its text is revealed. Keep the
    // timeline in sync without replacing the hosting controller or its state.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isHidden, bounds.width > 0, hostingController.rootView != nil,
              let container = superview as? XauCellContainer else { return }
        let size = systemLayoutSizeFitting(CGSize(width: bounds.width, height: 0),
                                           withHorizontalFittingPriority: .required,
                                           verticalFittingPriority: .fittingSizeLevel)
        if abs(max(1, ceil(size.height)) - bounds.height) > 0.5 {
            container.remeasureVisibleCells()
        }
    }

    /// Updates content of the cell
    /// For reference: https://noahgilmore.com/blog/swiftui-self-sizing-cells/
    func set(content: Hosted, parent: UIViewController) {
        hostingController.view.backgroundColor = .clear
        hostingController.sizingOptions = [.intrinsicContentSize]
        hostingController.rootView = content
        if let hostingView = hostingController.view {
            hostingView.invalidateIntrinsicContentSize()
            let joining = hostingController.parent != parent
            if joining { parent.addChild(hostingController) }
            if !subviews.contains(hostingController.view) {
                addSubview(hostingController.view)
                hostingView.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    hostingView.leadingAnchor
                        .constraint(equalTo: leadingAnchor),
                    hostingView.trailingAnchor
                        .constraint(equalTo: trailingAnchor),
                    hostingView.topAnchor
                        .constraint(equalTo: topAnchor),
                    hostingView.bottomAnchor
                        .constraint(equalTo: bottomAnchor)
                ])
            }
            if joining { hostingController.didMove(toParent: parent) }
        } else {
            fatalError("Hosting View not loaded \(hostingController)")
        }
    }

    func prepareForReuse() {
        //super.prepareForReuse()
        hostingController.rootView = nil
    }
}
