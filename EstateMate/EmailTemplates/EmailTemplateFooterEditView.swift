//
//  EmailTemplateFooterEditView.swift
//  EstateMate
//
//  Created by OpenClaw on 2026-02-10.
//

import SwiftUI
import UIKit

struct EmailTemplateFooterEditView: View {
    let workspace: EstateMateWorkspaceKind

    @Environment(\.dismiss) private var dismiss

    @State private var isLoading = false
    @State private var errorMessage: String?

    @State private var fromName: String = ""
    @State private var gmailDisplayName: String?
    @State private var signatureAttributed: NSAttributedString = NSAttributedString(string: "")
    @State private var signatureSelection: NSRange = NSRange(location: 0, length: 0)
    @State private var isSignatureFocused: Bool = false
    @State private var isColorPickerPresented: Bool = false
    @State private var pickedColor: Color = EMTheme.accent

    @State private var footerHTML: String = ""
    @State private var footerText: String = ""

    private let service = EmailTemplateSettingsService()

    var body: some View {
        EMScreen("统一邮件结尾") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    EMSectionHeader("邮件签名（\(workspace.title)）", subtitle: "发件人姓名和签名会作为默认设置，用于邮件发送")

                    if let errorMessage {
                        EMCard { Text(errorMessage).font(.subheadline).foregroundStyle(.red) }
                    }

                    EMCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("发件人显示名")
                                .font(.headline)
                                .foregroundStyle(EMTheme.ink)

                            Text("会先自动带入当前 Gmail 账户名字；你也可以在这里改成想显示的名字。")
                                .font(.subheadline)
                                .foregroundStyle(EMTheme.ink2)

                            EMTextField(title: "", text: $fromName, prompt: "例如：Jason Li / Ming Ren Realty")
                        }
                    }

                    EMCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("签名")
                                .font(.headline)
                                .foregroundStyle(EMTheme.ink)

                            Text("支持加粗、斜体、字号和颜色。发送时会自动追加到邮件末尾。")
                                .font(.subheadline)
                                .foregroundStyle(EMTheme.ink2)

                            RichTextEditorView(
                                attributedText: $signatureAttributed,
                                selection: $signatureSelection,
                                isFocused: $isSignatureFocused,
                                minHeight: 160,
                                onUserEdit: nil,
                                highlightVariables: false
                            )
                                .frame(minHeight: 160, maxHeight: 220)
                                .background(
                                    RoundedRectangle(cornerRadius: 14)
                                        .fill(Color.white.opacity(0.65))
                                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(EMTheme.line, lineWidth: 1))
                                )

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    Button {
                                        isSignatureFocused = true
                                        signatureAttributed = RichTextFormatting.toggle(.bold, in: signatureAttributed, range: signatureSelection)
                                    } label: {
                                        Label("加粗", systemImage: "bold")
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(EMTheme.ink)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(Color.white))
                                            .overlay(Capsule().stroke(EMTheme.line, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        isSignatureFocused = true
                                        signatureAttributed = RichTextFormatting.toggle(.italic, in: signatureAttributed, range: signatureSelection)
                                    } label: {
                                        Label("斜体", systemImage: "italic")
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(EMTheme.ink)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(Color.white))
                                            .overlay(Capsule().stroke(EMTheme.line, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        hideKeyboard()
                                        isSignatureFocused = true
                                        isColorPickerPresented = true
                                    } label: {
                                        Label("颜色", systemImage: "paintpalette")
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(EMTheme.ink)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(Color.white))
                                            .overlay(Capsule().stroke(EMTheme.line, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        isSignatureFocused = true
                                        signatureAttributed = RichTextFormatting.adjustFontSize(by: -1, in: signatureAttributed, range: signatureSelection)
                                    } label: {
                                        Label("缩小", systemImage: "textformat.size.smaller")
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(EMTheme.ink)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(Color.white))
                                            .overlay(Capsule().stroke(EMTheme.line, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        isSignatureFocused = true
                                        signatureAttributed = RichTextFormatting.adjustFontSize(by: 1, in: signatureAttributed, range: signatureSelection)
                                    } label: {
                                        Label("放大", systemImage: "textformat.size.larger")
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(EMTheme.ink)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(Color.white))
                                            .overlay(Capsule().stroke(EMTheme.line, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    EMCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("邮件效果预览")
                                .font(.headline)
                                .foregroundStyle(EMTheme.ink)

                            Text("这里按最终发送效果显示签名，加粗、斜体、颜色和换行都会保留。")
                                .font(.subheadline)
                                .foregroundStyle(EMTheme.ink2)

                            HTMLWebView(html: signaturePreviewHTML)
                                .frame(minHeight: 160)
                                .background(
                                    RoundedRectangle(cornerRadius: 14)
                                        .fill(Color.white.opacity(0.65))
                                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(EMTheme.line, lineWidth: 1))
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                    }

                    Button {
                        Task { await save() }
                    } label: {
                        Text(isLoading ? "保存中…" : "保存")
                    }
                    .buttonStyle(EMPrimaryButtonStyle(disabled: isLoading))
                    .disabled(isLoading)

                    Spacer(minLength: 20)
                }
                .padding(EMTheme.padding)
            }
        }
        .task {
            await load()
        }
        .sheet(isPresented: $isColorPickerPresented) {
            NavigationStack {
                Form {
                    ColorPicker("选择颜色", selection: $pickedColor, supportsOpacity: false)
                }
                .navigationTitle("文字颜色")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("应用") {
                            applyPickedColorToSignatureSelection()
                            isColorPickerPresented = false
                        }
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") {
                            isColorPickerPresented = false
                        }
                    }
                }
            }
        }
        .onTapGesture { hideKeyboard() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }

        do {
            if let s = try await service.getSettings(workspace: workspace) {
                fromName = s.fromName
                footerHTML = s.footerHTML
                footerText = s.footerText
                if !s.footerHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    signatureAttributed = .fromHTML(preserveLineBreaksForSimpleHTML(s.footerHTML))
                } else {
                    signatureAttributed = NSAttributedString(string: s.footerText)
                }
            }

            let status = try await CRMGmailIntegrationService().status()
            if let displayName = normalizedSenderDisplayName(status.displayName) {
                gmailDisplayName = displayName
                if normalizedSenderDisplayName(fromName) == nil {
                    fromName = displayName
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() async {
        hideKeyboard()
        isLoading = true
        defer { isLoading = false }

        let html = signatureHTMLFromAttributed() ?? footerHTMLFromPlainText(signatureAttributed.string)
        let plain = signatureAttributed.string.trimmingCharacters(in: .whitespacesAndNewlines)
        footerHTML = html
        footerText = plain

        do {
            _ = try await service.upsertSettings(
                .init(
                    workspace: workspace,
                    fromName: fromName.trimmingCharacters(in: .whitespacesAndNewlines),
                    footerHTML: html,
                    footerText: plain
                )
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applyPickedColorToSignatureSelection() {
        signatureAttributed = RichTextFormatting.applyColor(UIColor(pickedColor), in: signatureAttributed, range: signatureSelection)
    }

    private func preserveLineBreaksForSimpleHTML(_ html: String) -> String {
        let normalized = html
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")

        let lower = normalized.lowercased()
        let alreadyHasLayout = lower.contains("<br") || lower.contains("<p") || lower.contains("<pre") || lower.contains("<li")
        guard !alreadyHasLayout, normalized.contains("\n") else { return normalized }

        return "<p>\(normalized.replacingOccurrences(of: "\n", with: "<br>\n"))</p>"
    }

    private func signatureHTMLFromAttributed() -> String? {
        let html = signatureAttributed.toInlineHTMLFragment().trimmingCharacters(in: .whitespacesAndNewlines)
        return html.isEmpty ? nil : html
    }

    private func footerHTMLFromPlainText(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let withBreaks = escaped
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
        return "<p>\(withBreaks)</p>"
    }

    private var currentSenderDisplayName: String? {
        normalizedSenderDisplayName(fromName) ?? normalizedSenderDisplayName(gmailDisplayName)
    }

    private var signaturePreviewHTML: String {
        let inner = signatureHTMLFromAttributed()
            ?? footerHTMLFromPlainText(signatureAttributed.string)
        let content = inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "<p style=\"color:#8A8A8A;\">签名会显示在这里</p>"
            : inner

        return """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <style>
            :root { color-scheme: light; }
            html, body {
              margin: 0;
              padding: 0;
              background: transparent;
              color: #1F2937;
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
              font-size: 16px;
              line-height: 1.6;
            }
            body {
              padding: 14px 16px;
              white-space: normal;
              word-break: break-word;
            }
            p:first-child { margin-top: 0; }
            p:last-child { margin-bottom: 0; }
          </style>
        </head>
        <body>\(content)</body>
        </html>
        """
    }

    private func normalizedSenderDisplayName(_ raw: String?) -> String? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.caseInsensitiveCompare("EstateMate") == .orderedSame {
            return nil
        }
        return trimmed
    }
}

#Preview {
    NavigationStack {
        EmailTemplateFooterEditView(workspace: .openhouse)
    }
}
