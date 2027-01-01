//
//  NativeTextEditor.swift
//  SimpleX (iOS)
//
//  Created by Avently on 15.12.2022.
//  Copyright © 2022 SimpleX Chat. All rights reserved.
//

// Adapted from eXsoria/XauXat 8d263036 · Chat/ComposeMessage/NativeTextEditor.swift.
// The Next draft binding owns submission. Image imports use XauAttachmentPicker.
import SwiftUI
import UIKit

struct NativeTextEditor: UIViewRepresentable {
    @Binding var text: String
    let blocksInput: Bool
    static let minHeight: CGFloat = 39

    func makeUIView(context: Context) -> CustomUITextField {
        let field = CustomUITextField(frame: .zero, textContainer: nil)
        field.backgroundColor = .clear
        field.textContainerInset = UIEdgeInsets(top: 8, left: 5, bottom: 6, right: 4)
        field.setPlaceholderView()
        field.delegate = field
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.autocapitalizationType = .sentences
        field.show(text)
        return field
    }

    func updateUIView(_ field: CustomUITextField, context: Context) {
        field.blocksInput = blocksInput
        field.onChange = { text = $0 }
        if field.text == text {
            field.typedTexts = [text]
        } else if field.typedTexts.contains(text) {
            // A redraw can race rapid keystrokes or an external reset after sending.
            let latest = _text
            DispatchQueue.main.async { [weak field] in
                guard let field, field.markedTextRange == nil else { return }
                let value = latest.wrappedValue
                if field.text != value { field.show(value) }
            }
        } else if field.markedTextRange == nil {
            field.show(text)
        }
    }

    static func dismantleUIView(_ field: CustomUITextField, coordinator: ()) {
        field.delegate = nil
        field.onChange = nil
        field.text = ""
        field.typedTexts = []
    }
}

private func isRightToLeft(_ s: String) -> Bool {
    if let lang = CFStringTokenizerCopyBestStringLanguage(s as CFString, CFRange(location: 0, length: min(s.count, 80))) {
        return NSLocale.characterDirection(forLanguage: lang as String) == .rightToLeft
    }
    return false
}

final class CustomUITextField: UITextView, UITextViewDelegate {
    var typedTexts: [String] = []
    var onChange: ((String) -> Void)?
    private let placeholderLabel = UILabel()
    private var newHeight = NativeTextEditor.minHeight
    var blocksInput = false {
        didSet {
            guard oldValue != blocksInput else { return }
            tintColor = blocksInput ? .clear : nil
            textColor = blocksInput ? .clear : .label
            placeholderLabel.isHidden = blocksInput || !text.isEmpty
            accessibilityElementsHidden = blocksInput
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        blocksInput ? nil : super.hitTest(point, with: event)
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        !blocksInput
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !blocksInput else { return }
        let value = textView.text ?? ""
        typedTexts.append(value)
        onChange?(value)
        if markedTextRange == nil { updateAppearance(value) }
    }

    func show(_ value: String) {
        typedTexts = [value]
        text = value
        updateAppearance(value)
    }

    private func updateAppearance(_ value: String) {
        placeholderLabel.isHidden = blocksInput || !value.isEmpty
        textAlignment = isRightToLeft(value) ? .right : .left
        if let size = XauChatShape.emojiSize(value) {
            font = UIFont(name: "Emoji", size: size) ?? UIFont.systemFont(ofSize: size)
        } else {
            font = UIFont.preferredFont(forTextStyle: .body)
        }
        updateHeight()
    }

    private func updateHeight() {
        guard bounds.width > 0, let font else { return }
        let maxHeight = min(360, font.lineHeight * 12)
        let fit = sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        let height = min(max(fit.height, NativeTextEditor.minHeight), maxHeight).rounded(.down)
        if newHeight != height {
            newHeight = height
            invalidateIntrinsicContentSize()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateHeight()
    }

    override var intrinsicContentSize: CGSize {
        CGSizeMake(0, newHeight)
    }

    func setPlaceholderView() {
        placeholderLabel.text = "Mensagem"
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.textColor = .lightGray
        placeholderLabel.font = UIFont.preferredFont(forTextStyle: .body)
        placeholderLabel.isHidden = blocksInput || !text.isEmpty
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholderLabel)

        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            placeholderLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8)
        ])
    }

}
