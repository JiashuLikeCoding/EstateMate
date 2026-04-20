//
//  RichTextEditorView.swift
//  EstateMate
//
//  Created by OpenClaw on 2026-02-19.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum RichTextEditorDefaults {
    static let emailFontSize: CGFloat = 16
    static let emailFont = UIFont.systemFont(ofSize: emailFontSize)
    static let emailColor = UIColor.label

    static func normalizedEditorFont(from font: UIFont?) -> UIFont {
        guard let font else { return emailFont }

        let traits = font.fontDescriptor.symbolicTraits
        var normalizedTraits = UIFontDescriptor.SymbolicTraits()
        if traits.contains(.traitBold) {
            normalizedTraits.insert(.traitBold)
        }
        if traits.contains(.traitItalic) {
            normalizedTraits.insert(.traitItalic)
        }

        let baseDescriptor = emailFont.fontDescriptor
        if let descriptor = baseDescriptor.withSymbolicTraits(normalizedTraits) {
            return UIFont(descriptor: descriptor, size: emailFontSize)
        }

        switch normalizedTraits {
        case let t where t.contains([.traitBold, .traitItalic]):
            if let descriptor = baseDescriptor.withSymbolicTraits([.traitBold, .traitItalic]) {
                return UIFont(descriptor: descriptor, size: emailFontSize)
            }
            return UIFont.boldSystemFont(ofSize: emailFontSize)
        case let t where t.contains(.traitBold):
            return UIFont.boldSystemFont(ofSize: emailFontSize)
        case let t where t.contains(.traitItalic):
            return UIFont.italicSystemFont(ofSize: emailFontSize)
        default:
            return emailFont
        }
    }

    static var typingAttributes: [NSAttributedString.Key: Any] {
        [
            .font: emailFont,
            .foregroundColor: emailColor
        ]
    }
}

/// A lightweight WYSIWYG editor backed by UITextView + NSAttributedString.
///
/// Supported formatting (MVP): bold, italic, text color, and plain newlines.
struct RichTextEditorView: UIViewRepresentable {
    @Binding var attributedText: NSAttributedString
    @Binding var selection: NSRange
    @Binding var isFocused: Bool

    var minHeight: CGFloat = 180

    /// Called when the user actually edits the text (not when we programmatically update it).
    var onUserEdit: (() -> Void)? = nil

    /// Highlight template variables like {{first_name}} in the editor.
    /// Note: this is editor-only; we strip this highlight before saving/export.
    var highlightVariables: Bool = true

    func makeUIView(context: Context) -> UITextView {
        let tv = RichPastingTextView()
        tv.delegate = context.coordinator
        tv.isEditable = true
        tv.isSelectable = true
        tv.isScrollEnabled = true
        tv.allowsEditingTextAttributes = true
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        tv.textContainer.lineFragmentPadding = 0

        // Use a fixed, standard email font size so typed and pasted text stay consistent.
        tv.font = RichTextEditorDefaults.emailFont
        tv.textColor = RichTextEditorDefaults.emailColor
        tv.typingAttributes = RichTextEditorDefaults.typingAttributes

        // Auto-detect links for WYSIWYG
        tv.dataDetectorTypes = [.link]

        // Initial content (with editor-only variable highlighting)
        tv.attributedText = highlightVariables ? applyVariableHighlight(to: attributedText) : attributedText
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        // Compare against a stripped version because the UITextView may have editor-only highlighting.
        let currentBase = highlightVariables ? stripVariableHighlight(from: uiView.attributedText) : uiView.attributedText
        if currentBase != attributedText {
            context.coordinator.isProgrammaticChange = true
            uiView.attributedText = highlightVariables ? applyVariableHighlight(to: attributedText) : attributedText
            // Reset on next runloop so delegate changes triggered by this assignment don't count as user edits.
            DispatchQueue.main.async {
                context.coordinator.isProgrammaticChange = false
            }
        }

        if uiView.selectedRange != selection {
            uiView.selectedRange = selection
        }

        if isFocused {
            if !uiView.isFirstResponder {
                uiView.becomeFirstResponder()
            }
        } else {
            if uiView.isFirstResponder {
                uiView.resignFirstResponder()
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        let parent: RichTextEditorView
        var isProgrammaticChange: Bool = false

        init(parent: RichTextEditorView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            if !isProgrammaticChange {
                parent.onUserEdit?()
            }

            let raw = textView.attributedText ?? NSAttributedString(string: "")

            // Strip editor-only variable styling so we don't persist the green color into the saved HTML.
            let base = parent.highlightVariables ? stripVariableHighlight(from: raw) : raw
            parent.attributedText = base

            // Re-apply highlight for display (keeping cursor stable as much as possible).
            guard parent.highlightVariables else { return }
            let selected = textView.selectedRange
            let highlighted = applyVariableHighlight(to: base)
            if textView.attributedText != highlighted {
                isProgrammaticChange = true
                textView.attributedText = highlighted
                textView.selectedRange = selected
                DispatchQueue.main.async {
                    self.isProgrammaticChange = false
                }
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            parent.selection = textView.selectedRange
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.isFocused = true
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            parent.isFocused = false
        }
    }
}

private final class RichPastingTextView: UITextView {
    override func paste(_ sender: Any?) {
        if let attributed = richAttributedStringFromPasteboard() {
            insertRichTextFromPasteboard(attributed)
            return
        }

        super.paste(sender)
    }

    private func richAttributedStringFromPasteboard() -> NSAttributedString? {
        let pasteboard = UIPasteboard.general

        if let htmlData = pasteboard.data(forPasteboardType: UTType.html.identifier),
           let attributed = try? NSAttributedString(
                data: htmlData,
                options: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue
                ],
                documentAttributes: nil
           ),
           attributed.length > 0 {
            return normalizedPastedText(attributed)
        }

        if let rtfData = pasteboard.data(forPasteboardType: UTType.rtf.identifier),
           let attributed = try? NSAttributedString(
                data: rtfData,
                options: [
                    .documentType: NSAttributedString.DocumentType.rtf
                ],
                documentAttributes: nil
           ),
           attributed.length > 0 {
            return normalizedPastedText(attributed)
        }

        return nil
    }

    private func insertRichTextFromPasteboard(_ attributed: NSAttributedString) {
        let mutable = NSMutableAttributedString(attributedString: attributedText ?? NSAttributedString(string: ""))
        let range = selectedRange
        let safeRange = NSRange(
            location: min(max(range.location, 0), mutable.length),
            length: min(max(range.length, 0), max(0, mutable.length - min(max(range.location, 0), mutable.length)))
        )

        mutable.replaceCharacters(in: safeRange, with: attributed)
        self.attributedText = mutable
        self.selectedRange = NSRange(location: safeRange.location + attributed.length, length: 0)

        delegate?.textViewDidChange?(self)
        delegate?.textViewDidChangeSelection?(self)
    }

    private func normalizedPastedText(_ attributed: NSAttributedString) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: attributed)
        let fullRange = NSRange(location: 0, length: mutable.length)
        let defaultFont = RichTextEditorDefaults.emailFont
        let defaultColor = RichTextEditorDefaults.emailColor

        if mutable.length == 0 {
            return NSAttributedString(string: "", attributes: [.font: defaultFont, .foregroundColor: defaultColor])
        }

        mutable.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
            let normalizedFont = RichTextEditorDefaults.normalizedEditorFont(from: attrs[.font] as? UIFont)
            mutable.addAttribute(.font, value: normalizedFont, range: range)
            if attrs[.foregroundColor] == nil {
                mutable.addAttribute(.foregroundColor, value: defaultColor, range: range)
            }
        }

        return mutable
    }
}

// MARK: - Editor-only variable highlighting

private func applyVariableHighlight(to attributed: NSAttributedString) -> NSAttributedString {
    guard attributed.length > 0 else { return attributed }

    let mutable = NSMutableAttributedString(attributedString: attributed)
    let s = mutable.string as NSString
    let fullRange = NSRange(location: 0, length: s.length)

    // Match {{variable_name}} tokens.
    let pattern = "\\{\\{[^{}]+\\}\\}" // simple + safe
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return attributed }

    let tokenColor = UIColor(hexString: "#0B5A2A") ?? UIColor.systemGreen
    regex.enumerateMatches(in: mutable.string, range: fullRange) { match, _, _ in
        guard let r = match?.range, r.length > 0 else { return }

        // Editor-only: deep green + bold for {{...}} tokens.
        // IMPORTANT: we strip this styling before saving/export.
        mutable.addAttribute(.foregroundColor, value: tokenColor, range: r)

        mutable.enumerateAttribute(.font, in: r, options: []) { value, subRange, _ in
            let baseFont = (value as? UIFont) ?? RichTextEditorDefaults.emailFont
            let descriptor = baseFont.fontDescriptor
            let traits = descriptor.symbolicTraits.union(.traitBold)
            if let newDescriptor = descriptor.withSymbolicTraits(traits) {
                mutable.addAttribute(.font, value: UIFont(descriptor: newDescriptor, size: baseFont.pointSize), range: subRange)
            } else {
                mutable.addAttribute(.font, value: UIFont.boldSystemFont(ofSize: baseFont.pointSize), range: subRange)
            }
        }
    }

    return mutable
}

private func stripVariableHighlight(from attributed: NSAttributedString) -> NSAttributedString {
    guard attributed.length > 0 else { return attributed }

    let mutable = NSMutableAttributedString(attributedString: attributed)
    let s = mutable.string as NSString
    let fullRange = NSRange(location: 0, length: s.length)

    let pattern = "\\{\\{[^{}]+\\}\\}" // same as apply
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return attributed }

    regex.enumerateMatches(in: mutable.string, range: fullRange) { match, _, _ in
        guard let r = match?.range, r.length > 0 else { return }

        // Remove token styling so it doesn't get saved/exported.
        // (Other user-chosen colors elsewhere remain.)
        mutable.removeAttribute(.foregroundColor, range: r)

        // Also remove the bold we apply in the editor for tokens.
        mutable.enumerateAttribute(.font, in: r, options: []) { value, subRange, _ in
            let baseFont = (value as? UIFont) ?? RichTextEditorDefaults.emailFont
            let descriptor = baseFont.fontDescriptor
            var traits = descriptor.symbolicTraits
            traits.remove(.traitBold)
            if let newDescriptor = descriptor.withSymbolicTraits(traits) {
                mutable.addAttribute(.font, value: UIFont(descriptor: newDescriptor, size: baseFont.pointSize), range: subRange)
            } else {
                mutable.addAttribute(.font, value: UIFont.systemFont(ofSize: baseFont.pointSize), range: subRange)
            }
        }
    }

    return mutable
}

// MARK: - Attributed text helpers

enum RichTextFormatKind {
    case bold
    case italic
}

struct RichTextFormatting {
    static func toggle(_ kind: RichTextFormatKind, in attributed: NSAttributedString, range: NSRange) -> NSAttributedString {
        let fullRange = NSRange(location: 0, length: attributed.length)
        let mutable = NSMutableAttributedString(attributedString: attributed)

        let targetRange = sanitize(range, within: attributed.length)

        // If selection is empty, toggle typing attributes by inserting a zero-width marker is overkill.
        // MVP behavior: if empty selection, do nothing.
        guard targetRange.length > 0 else { return attributed }

        mutable.enumerateAttribute(.font, in: targetRange, options: []) { value, subRange, _ in
            let baseFont = (value as? UIFont) ?? RichTextEditorDefaults.emailFont
            let newFont = apply(kind, to: baseFont)
            mutable.addAttribute(.font, value: newFont, range: subRange)
        }

        // Ensure whole string has a font attribute so HTML export is stable.
        if attributed.attribute(.font, at: 0, effectiveRange: nil) == nil {
            mutable.addAttribute(.font, value: RichTextEditorDefaults.emailFont, range: fullRange)
        }

        return mutable
    }

    static func applyColor(_ color: UIColor, in attributed: NSAttributedString, range: NSRange) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: attributed)
        let targetRange = sanitize(range, within: attributed.length)
        guard targetRange.length > 0 else { return attributed }
        mutable.addAttribute(.foregroundColor, value: color, range: targetRange)
        return mutable
    }

    static func adjustFontSize(by delta: CGFloat, in attributed: NSAttributedString, range: NSRange) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: attributed)
        let targetRange = sanitize(range, within: attributed.length)
        guard targetRange.length > 0 else { return attributed }

        mutable.enumerateAttribute(.font, in: targetRange, options: []) { value, subRange, _ in
            let baseFont = (value as? UIFont) ?? RichTextEditorDefaults.emailFont
            let nextSize = min(max(baseFont.pointSize + delta, 10), 36)
            let resized = UIFont(descriptor: baseFont.fontDescriptor, size: nextSize)
            mutable.addAttribute(.font, value: resized, range: subRange)
        }

        return mutable
    }

    private static func apply(_ kind: RichTextFormatKind, to font: UIFont) -> UIFont {
        let descriptor = font.fontDescriptor
        var traits = descriptor.symbolicTraits

        switch kind {
        case .bold:
            if traits.contains(.traitBold) {
                traits.remove(.traitBold)
            } else {
                traits.insert(.traitBold)
            }
        case .italic:
            if traits.contains(.traitItalic) {
                traits.remove(.traitItalic)
            } else {
                traits.insert(.traitItalic)
            }
        }

        if let newDescriptor = descriptor.withSymbolicTraits(traits) {
            return UIFont(descriptor: newDescriptor, size: font.pointSize)
        }

        // Fallback
        switch kind {
        case .bold:
            return traits.contains(.traitBold) ? UIFont.boldSystemFont(ofSize: font.pointSize) : UIFont.systemFont(ofSize: font.pointSize)
        case .italic:
            return traits.contains(.traitItalic) ? UIFont.italicSystemFont(ofSize: font.pointSize) : UIFont.systemFont(ofSize: font.pointSize)
        }
    }

    private static func sanitize(_ range: NSRange, within length: Int) -> NSRange {
        let loc = min(max(range.location, 0), length)
        let maxLen = max(0, length - loc)
        let len = min(max(range.length, 0), maxLen)
        return NSRange(location: loc, length: len)
    }
}

extension UIColor {
    /// Supports "#RRGGBB" or "RRGGBB".
    convenience init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        let r = CGFloat((v >> 16) & 0xFF) / 255.0
        let g = CGFloat((v >> 8) & 0xFF) / 255.0
        let b = CGFloat(v & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: 1.0)
    }
}

extension NSAttributedString {
    func toHTML() -> String? {
        guard length > 0 else { return nil }
        do {
            let fullRange = NSRange(location: 0, length: length)
            let data = try data(
                from: fullRange,
                documentAttributes: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue
                ]
            )
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    static func fromHTML(_ html: String) -> NSAttributedString {
        guard let data = html.data(using: .utf8) else { return NSAttributedString(string: html) }
        do {
            return try NSAttributedString(
                data: data,
                options: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue
                ],
                documentAttributes: nil
            )
        } catch {
            return NSAttributedString(string: html)
        }
    }

    func toInlineHTMLFragment() -> String {
        guard length > 0 else { return "" }

        let nsString = string as NSString
        var html = ""

        enumerateAttributes(in: NSRange(location: 0, length: length), options: []) { attrs, range, _ in
            let raw = nsString.substring(with: range)
            let escaped = raw
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\n", with: "<br>")

            var styles: [String] = []

            if let font = attrs[.font] as? UIFont {
                let traits = font.fontDescriptor.symbolicTraits
                if traits.contains(.traitBold) {
                    styles.append("font-weight:700")
                }
                if traits.contains(.traitItalic) {
                    styles.append("font-style:italic")
                }
                styles.append("font-size:\(String(format: "%.1f", font.pointSize))px")
            }

            if let color = attrs[.foregroundColor] as? UIColor,
               let hex = color.hexRGBString {
                styles.append("color:#\(hex)")
            }

            if styles.isEmpty {
                html += escaped
            } else {
                html += "<span style=\"\(styles.joined(separator: "; "))\">\(escaped)</span>"
            }
        }

        return html
    }
}

private extension UIColor {
    var hexRGBString: String? {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0

        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        return String(
            format: "%02X%02X%02X",
            Int(round(red * 255)),
            Int(round(green * 255)),
            Int(round(blue * 255))
        )
    }
}
