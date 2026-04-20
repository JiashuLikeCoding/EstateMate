import SwiftUI
import UIKit
import Supabase
import UniformTypeIdentifiers

struct CRMGmailReplyComposeView: View {
    let contactId: UUID
    let contactEmail: String
    let defaultSubject: String
    let threadId: String?
    let inReplyTo: String?
    let references: String?

    @Environment(\.dismiss) private var dismiss

    @State private var subject: String
    @State private var bodyAttributed: NSAttributedString = NSAttributedString(string: "")
    @State private var bodySelection: NSRange = NSRange(location: 0, length: 0)
    @State private var isBodyFocused = false
    @State private var isColorPickerPresented = false
    @State private var pickedColor: Color = EMTheme.accent

    @State private var workspaceMailSettings: EmailTemplateSettingsRecord?
    @State private var gmailDisplayName: String?
    @State private var attachments: [EmailTemplateAttachment] = []
    @State private var isAttachmentPickerPresented = false
    @State private var isUploadingAttachment = false

    @State private var isSending = false
    @State private var isLoadingDefaults = false
    @State private var errorMessage: String?
    @State private var sentOK = false

    private let gmail = CRMGmailIntegrationService()
    private let emailLogs = CRMEmailService()
    private let mailSettingsService = EmailTemplateSettingsService()
    private let client = SupabaseClientProvider.client
    private let maxAttachmentBytes = 6 * 1024 * 1024
    private let maxTotalAttachmentBytes = 8 * 1024 * 1024

    init(contactId: UUID, contactEmail: String, defaultSubject: String, threadId: String?, inReplyTo: String?, references: String?) {
        self.contactId = contactId
        self.contactEmail = contactEmail
        self.defaultSubject = defaultSubject
        self.threadId = threadId
        self.inReplyTo = inReplyTo
        self.references = references
        _subject = State(initialValue: defaultSubject)
    }

    private var isReplyMode: Bool {
        threadId != nil || inReplyTo != nil || references != nil
    }

    private var headerTitle: String {
        isReplyMode ? "回复邮件" : "写邮件"
    }

    private var headerSubtitle: String {
        "将使用当前连接的 Gmail 账号发送，并自动带上默认签名"
    }

    private var navigationTitleText: String {
        isReplyMode ? "回复" : "写邮件"
    }

    var body: some View {
        EMScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    EMSectionHeader(headerTitle, subtitle: headerSubtitle)

                    if let errorMessage {
                        EMCard {
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(.red)
                        }
                    }

                    EMCard {
                        EMTextField(title: "收件人", text: .constant(contactEmail), prompt: "")
                            .disabled(true)
                        Divider().overlay(EMTheme.line)
                        EMTextField(title: "主题", text: $subject, prompt: isReplyMode ? "Re: ..." : "请输入邮件主题")
                    }

                    EMCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("内容")
                                        .font(.headline)
                                        .foregroundStyle(EMTheme.ink)
                                    Text("支持加粗、斜体、颜色。发送时会自动追加 CRM 默认签名。")
                                        .font(.subheadline)
                                        .foregroundStyle(EMTheme.ink2)
                                }
                                Spacer()
                                if isLoadingDefaults {
                                    ProgressView()
                                        .scaleEffect(0.9)
                                }
                            }

                            RichTextEditorView(
                                attributedText: $bodyAttributed,
                                selection: $bodySelection,
                                isFocused: $isBodyFocused,
                                minHeight: 180,
                                onUserEdit: nil,
                                highlightVariables: false
                            )
                            .frame(minHeight: 180, maxHeight: 260)
                            .background(
                                RoundedRectangle(cornerRadius: 14)
                                    .fill(Color.white.opacity(0.65))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14)
                                            .stroke(EMTheme.line, lineWidth: 1)
                                    )
                            )

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    Button {
                                        isBodyFocused = true
                                        bodyAttributed = RichTextFormatting.toggle(.bold, in: bodyAttributed, range: bodySelection)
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
                                        isBodyFocused = true
                                        bodyAttributed = RichTextFormatting.toggle(.italic, in: bodyAttributed, range: bodySelection)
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
                                        isBodyFocused = true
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
                                }
                            }
                        }
                    }

                    EMCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("附件")
                                        .font(.headline)
                                        .foregroundStyle(EMTheme.ink)
                                    Text("支持 PDF、图片和常见文件。单个附件不超过 \(attachmentLimitText)，总大小不超过 \(totalAttachmentLimitText)。")
                                        .font(.subheadline)
                                        .foregroundStyle(EMTheme.ink2)
                                }
                                Spacer()
                                Button(isUploadingAttachment ? "上传中…" : "添加附件") {
                                    isAttachmentPickerPresented = true
                                }
                                .buttonStyle(EMSecondaryButtonStyle())
                                .disabled(isUploadingAttachment || isSending)
                            }

                            if !attachments.isEmpty {
                                ForEach(attachments) { attachment in
                                    HStack(spacing: 10) {
                                        Image(systemName: "paperclip")
                                            .foregroundStyle(EMTheme.accent)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(attachment.filename)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(EMTheme.ink)
                                                .lineLimit(1)
                                            Text(attachmentMetadataText(for: attachment))
                                                .font(.footnote)
                                                .foregroundStyle(EMTheme.ink2)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Button(role: .destructive) {
                                            Task { await removeAttachment(attachment) }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.red)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isUploadingAttachment || isSending)
                                    }

                                    if attachment.id != attachments.last?.id {
                                        Divider().overlay(EMTheme.line)
                                    }
                                }
                            } else {
                                Text("当前没有附件。")
                                    .font(.subheadline)
                                    .foregroundStyle(EMTheme.ink2)
                            }
                        }
                    }

                    EMCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("邮件效果预览")
                                .font(.headline)
                                .foregroundStyle(EMTheme.ink)

                            if let sender = effectiveSenderDisplayName {
                                Text("发件人：\(sender)")
                                    .font(.footnote)
                                    .foregroundStyle(EMTheme.ink2)
                            }

                            Text("收件人：\(contactEmail)")
                                .font(.footnote)
                                .foregroundStyle(EMTheme.ink2)

                            if !attachments.isEmpty {
                                Text("附件：\(attachments.count) 个")
                                    .font(.footnote)
                                    .foregroundStyle(EMTheme.ink2)
                            }

                            HTMLWebView(html: previewHTML)
                                .frame(minHeight: 220)
                                .background(
                                    RoundedRectangle(cornerRadius: 14)
                                        .fill(Color.white.opacity(0.65))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14)
                                                .stroke(EMTheme.line, lineWidth: 1)
                                        )
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 14))

                            Text("\(isReplyMode ? "这封回复" : "这封邮件")会自动植入已读追踪；对方打开邮件图片时，CRM 里的状态会更新。")
                                .font(.footnote)
                                .foregroundStyle(EMTheme.ink2)
                        }
                    }

                    Button(isSending ? "发送中…" : "发送") {
                        hideKeyboard()
                        Task { await send() }
                    }
                    .buttonStyle(EMPrimaryButtonStyle(disabled: isSending || !canSend))
                    .disabled(isSending || !canSend)
                    .alert("已发送", isPresented: $sentOK) {
                        Button("好的") { dismiss() }
                    }

                    Button("取消") { dismiss() }
                        .buttonStyle(EMSecondaryButtonStyle())

                    Spacer(minLength: 20)
                }
                .padding(EMTheme.padding)
            }
        }
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadDefaults() }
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
                            applyPickedColorToBodySelection()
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
        .fileImporter(
            isPresented: $isAttachmentPickerPresented,
            allowedContentTypes: [.pdf, .image, .data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case let .success(urls):
                Task { await handlePickedAttachments(urls) }
            case let .failure(error):
                errorMessage = "选择附件失败：\(error.localizedDescription)"
            }
        }
        .onTapGesture { hideKeyboard() }
    }

    private var canSend: Bool {
        !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !bodyAttributed.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var effectiveSenderDisplayName: String? {
        normalizedSenderDisplayName(workspaceMailSettings?.fromName)
            ?? normalizedSenderDisplayName(gmailDisplayName)
    }

    private var normalizedFooterText: String? {
        let trimmed = workspaceMailSettings?.footerText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private var normalizedFooterHTML: String? {
        let trimmed = workspaceMailSettings?.footerHTML.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private var attachmentLimitText: String {
        ByteCountFormatter.string(fromByteCount: Int64(maxAttachmentBytes), countStyle: .file)
    }

    private var totalAttachmentLimitText: String {
        ByteCountFormatter.string(fromByteCount: Int64(maxTotalAttachmentBytes), countStyle: .file)
    }

    private var composedPlainBody: String {
        let body = bodyAttributed.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let footer = normalizedFooterText else { return body }
        return body.isEmpty ? footer : body + "\n\n" + footer
    }

    private var composedHTMLBody: String {
        let inner = bodyAttributed.toInlineHTMLFragment().trimmingCharacters(in: .whitespacesAndNewlines)
        let bodyInner = inner.isEmpty ? plainTextToHTML(bodyAttributed.string) : inner
        let combined = combineBodyAndFooter(bodyInner: bodyInner, footerInner: normalizedFooterHTML)
        return wrapEmailHTML(combined)
    }

    private var previewHTML: String {
        let body = composedHTMLBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { return body }
        return wrapEmailHTML("<p style=\"color:#8A8A8A;\">邮件内容会显示在这里</p>")
    }

    private func loadDefaults() async {
        isLoadingDefaults = true
        defer { isLoadingDefaults = false }

        do {
            async let settingsTask = mailSettingsService.getSettings(workspace: .crm)
            async let statusTask = gmail.status()

            workspaceMailSettings = try await settingsTask
            let status = try await statusTask
            gmailDisplayName = normalizedSenderDisplayName(status.displayName)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func send() async {
        isSending = true
        errorMessage = nil
        defer { isSending = false }

        let trimmedSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let plainBody = composedPlainBody
        let htmlBody = composedHTMLBody
        var pendingLog: CRMEmailLog?

        do {
            pendingLog = try await emailLogs.createLog(
                CRMEmailLogInsert(
                    contactId: contactId,
                    direction: .outbound,
                    subject: trimmedSubject,
                    body: plainBody,
                    deliveryStatus: .pending,
                    errorMessage: "",
                    sentAt: nil
                )
            )

            let response = try await gmail.sendMessage(
                to: contactEmail,
                subject: trimmedSubject,
                text: plainBody,
                html: htmlBody,
                submissionId: UUID(),
                threadId: threadId,
                inReplyTo: inReplyTo,
                references: references,
                trackingLogId: pendingLog?.id,
                fromName: effectiveSenderDisplayName,
                attachments: attachments,
                workspace: .crm
            )

            let confirmedMessageId = try await confirmMessageDelivered(response)

            if let pendingLog {
                _ = try await emailLogs.updateLog(
                    id: pendingLog.id,
                    patch: CRMEmailLogUpdate(
                        direction: nil,
                        subject: nil,
                        body: nil,
                        deliveryStatus: .sent,
                        errorMessage: "",
                        providerMessageId: confirmedMessageId,
                        sentAt: Date(),
                        openedAt: nil
                    )
                )
            }
            sentOK = true
        } catch {
            if let pendingLog {
                _ = try? await emailLogs.updateLog(
                    id: pendingLog.id,
                    patch: CRMEmailLogUpdate(
                        direction: nil,
                        subject: nil,
                        body: nil,
                        deliveryStatus: .failed,
                        errorMessage: error.localizedDescription,
                        providerMessageId: nil,
                        sentAt: nil,
                        openedAt: nil
                    )
                )
            }
            errorMessage = error.localizedDescription
        }
    }

    private func confirmMessageDelivered(_ response: CRMGmailIntegrationService.SendResponse) async throws -> String {
        guard response.ok else {
            throw EMError.message("Gmail 没有确认这封邮件已发出。")
        }

        let messageId = response.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !messageId.isEmpty else {
            throw EMError.message("Gmail 没有返回邮件 ID，无法确认发送结果。")
        }

        _ = try await gmail.messageGet(messageId: messageId)
        return messageId
    }

    private func applyPickedColorToBodySelection() {
        guard let hex = EMTheme.hexFromColor(pickedColor) else { return }
        let uiColor = UIColor(hexString: hex) ?? UIColor.label
        bodyAttributed = RichTextFormatting.applyColor(uiColor, in: bodyAttributed, range: bodySelection)
    }

    private func handlePickedAttachments(_ urls: [URL]) async {
        isUploadingAttachment = true
        errorMessage = nil
        defer { isUploadingAttachment = false }

        var rejectedOversize: [String] = []
        var rejectedTotal: [String] = []
        var runningTotalBytes = attachments.compactMap(\.sizeBytes).reduce(0, +)

        do {
            for url in urls {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess { url.stopAccessingSecurityScopedResource() }
                }

                let rawName = (url.lastPathComponent.isEmpty ? "附件" : url.lastPathComponent)
                let filename = rawName.removingPercentEncoding ?? rawName

                let data: Data = try {
                    do {
                        return try Data(contentsOf: url)
                    } catch {
                        let coordinator = NSFileCoordinator()
                        var readError: NSError?
                        var resultData: Data?
                        coordinator.coordinate(readingItemAt: url, options: [], error: &readError) { readURL in
                            resultData = try? Data(contentsOf: readURL)
                        }
                        if let readError { throw readError }
                        if let resultData { return resultData }
                        throw error
                    }
                }()

                if data.count > maxAttachmentBytes {
                    rejectedOversize.append(filename)
                    continue
                }

                if runningTotalBytes + data.count > maxTotalAttachmentBytes {
                    rejectedTotal.append(filename)
                    continue
                }

                let ext = url.pathExtension
                let mimeType: String? = {
                    if let ut = UTType(filenameExtension: ext),
                       let preferred = ut.preferredMIMEType {
                        return preferred
                    }
                    if ext.lowercased() == "pdf" { return "application/pdf" }
                    return "application/octet-stream"
                }()

                let safeFilename: String = {
                    let cleaned = filename
                        .replacingOccurrences(of: "/", with: "_")
                        .replacingOccurrences(of: "\\", with: "_")
                    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._- ")
                    let ascii = cleaned.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
                    let collapsed = String(ascii)
                        .replacingOccurrences(of: " ", with: "_")
                        .replacingOccurrences(of: "__", with: "_")
                    let trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
                    return trimmed.isEmpty ? "attachment.pdf" : trimmed
                }()

                let path = "crm-compose/\(contactId.uuidString)/\(UUID().uuidString)_\(safeFilename)"
                _ = try await client.storage
                    .from("email_attachments")
                    .upload(path, data: data, options: FileOptions(contentType: mimeType, upsert: true))

                let item = EmailTemplateAttachment(
                    storagePath: path,
                    filename: filename,
                    mimeType: mimeType,
                    sizeBytes: data.count
                )
                attachments.append(item)
                runningTotalBytes += data.count
            }

            var messages: [String] = []
            if !rejectedOversize.isEmpty {
                messages.append("以下文件过大（不能超过\(attachmentLimitText)）：\(rejectedOversize.joined(separator: "、"))")
            }
            if !rejectedTotal.isEmpty {
                messages.append("以下文件导致总大小超限（总大小不能超过\(totalAttachmentLimitText)）：\(rejectedTotal.joined(separator: "、"))")
            }
            if !messages.isEmpty {
                errorMessage = messages.joined(separator: "\n")
            }
        } catch {
            errorMessage = "上传附件失败：\(error.localizedDescription)"
        }
    }

    private func removeAttachment(_ attachment: EmailTemplateAttachment) async {
        attachments.removeAll { $0.storagePath == attachment.storagePath }
        do {
            try await client.storage
                .from("email_attachments")
                .remove(paths: [attachment.storagePath])
        } catch {
            // Best-effort cleanup only.
        }
    }

    private func attachmentMetadataText(for attachment: EmailTemplateAttachment) -> String {
        let type = attachment.mimeType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知类型"
        if let sizeBytes = attachment.sizeBytes {
            let size = ByteCountFormatter.string(fromByteCount: Int64(sizeBytes), countStyle: .file)
            return "\(type) · \(size)"
        }
        return type
    }

    private func normalizedSenderDisplayName(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        if trimmed.caseInsensitiveCompare("EstateMate") == .orderedSame {
            return nil
        }
        return trimmed
    }

    private func combineBodyAndFooter(bodyInner: String, footerInner: String?) -> String {
        let body = bodyInner.trimmingCharacters(in: .whitespacesAndNewlines)
        let footer = footerInner?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if body.isEmpty { return footer }
        if footer.isEmpty { return body }
        return body + "<br><br>" + footer
    }

    private func wrapEmailHTML(_ inner: String) -> String {
        """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
        </head>
        <body style="margin:0;padding:0;background:#ffffff;color:#111827;font-family:-apple-system,BlinkMacSystemFont,'Helvetica Neue',sans-serif;font-size:16px;line-height:1.6;">
          <div style="padding:16px 18px;">
            \(inner)
          </div>
        </body>
        </html>
        """
    }

    private func plainTextToHTML(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return escaped
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
    }
}
