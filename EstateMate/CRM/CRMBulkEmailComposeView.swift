import SwiftUI
import UIKit

struct CRMBulkEmailComposeView: View {
    let selectedContacts: [CRMContact]

    private static let sendCap = 50
    private static let sendIntervalSeconds: UInt64 = 8

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    private struct Recipient: Identifiable {
        let id: UUID
        let name: String
        let email: String
        let contact: CRMContact

        var displayLine: String {
            name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? email
                : "\(name) <\(email)>"
        }
    }

    private enum Step: Int, CaseIterable {
        case compose
        case preview
        case sending

        var title: String {
            switch self {
            case .compose: return "编辑"
            case .preview: return "预览"
            case .sending: return "发送中"
            }
        }
    }

    @State private var step: Step = .compose

    // Template
    @State private var useTemplate: Bool = false
    @State private var templates: [EmailTemplateRecord] = []
    @State private var selectedTemplateId: UUID? = nil
    @State private var selectedTemplate: EmailTemplateRecord? = nil
    @State private var isTemplatePickerPresented = false
    @State private var isLoadingTemplates = false
    @State private var templateError: String?
    @State private var gmailDisplayName: String?
    @State private var workspaceMailSettings: EmailTemplateSettingsRecord?

    // Compose
    @State private var subject: String = ""
    @State private var subjectSelection: NSRange = NSRange(location: 0, length: 0)
    @State private var isSubjectFocused: Bool = false
    @State private var bodyAttributed: NSAttributedString = NSAttributedString(string: "")
    @State private var bodySelection: NSRange = NSRange(location: 0, length: 0)
    @State private var isBodyFocused: Bool = false
    @State private var bodyHTMLSourceIfUnedited: String? = nil
    @State private var isColorPickerPresented: Bool = false
    @State private var pickedColor: Color = EMTheme.accent

    // Preview/Test
    @State private var previewRecipientId: UUID? = nil
    @State private var testToEmail: String = ""
    @State private var isTestSending = false
    @State private var testSendError: String?
    @State private var testSentOK = false

    // Sending
    @State private var isSending = false
    @State private var cancelRequested = false
    @State private var sentCount: Int = 0
    @State private var nextRecipientIndex: Int = 0
    @State private var pausedBySystem = false
    @State private var succeeded: [Recipient] = []
    @State private var failed: [(Recipient, String)] = []
    @State private var currentRecipient: Recipient?
    @State private var sendError: String?
    @State private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private let gmail = CRMGmailIntegrationService()
    private let emailLogs = CRMEmailService()
    private let templateService = EmailTemplateService()
    private let mailSettingsService = EmailTemplateSettingsService()

    // MARK: - Derived

    private var preflight: (valid: [Recipient], skippedNoEmail: [String], skippedInvalidEmail: [String], skippedDuplicateEmail: [String]) {
        var skippedNoEmail: [String] = []
        var skippedInvalid: [String] = []
        var skippedDup: [String] = []

        var seenEmails = Set<String>()
        var out: [Recipient] = []

        func displayName(_ c: CRMContact) -> String {
            let n = c.fullName.trimmingCharacters(in: .whitespacesAndNewlines)
            return n.isEmpty ? "（未命名）" : n
        }

        for c in selectedContacts {
            let raw = c.email.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                skippedNoEmail.append(displayName(c))
                continue
            }

            let email = raw
            if isValidEmail(email) == false {
                skippedInvalid.append("\(displayName(c))（\(email)）")
                continue
            }

            let norm = email.lowercased()
            if seenEmails.contains(norm) {
                skippedDup.append("\(displayName(c)) <\(email)>")
                continue
            }
            seenEmails.insert(norm)

            out.append(
                Recipient(
                    id: c.id,
                    name: c.fullName,
                    email: email,
                    contact: c
                )
            )
        }

        out.sort { a, b in
            let an = a.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let bn = b.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if an.isEmpty && bn.isEmpty { return a.email < b.email }
            if an.isEmpty { return false }
            if bn.isEmpty { return true }
            return an.localizedCaseInsensitiveCompare(bn) == .orderedAscending
        }

        return (
            valid: out,
            skippedNoEmail: skippedNoEmail.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending },
            skippedInvalidEmail: skippedInvalid.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending },
            skippedDuplicateEmail: skippedDup.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        )
    }

    private var usedVariableKeys: [String] {
        let keys = extractVariableKeys(from: subject) + extractVariableKeys(from: bodySourceForVariableScan)
        // De-dupe preserve order
        var seen = Set<String>()
        var out: [String] = []
        for k in keys {
            let key = EmailTemplateRenderer.normalizeKey(k)
            guard !key.isEmpty else { continue }
            if !seen.contains(key) {
                seen.insert(key)
                out.append(key)
            }
        }

        // Stable UX: common keys first
        let preferred = ["firstname", "lastname", "full_name", "email", "phone", "address"]
        return out.sorted { a, b in
            let ia = preferred.firstIndex(of: a) ?? Int.max
            let ib = preferred.firstIndex(of: b) ?? Int.max
            if ia != ib { return ia < ib }
            return a < b
        }
    }

    private func overrides(for r: Recipient) -> [String: String] {
        var o: [String: String] = [:]

        let fullName = r.contact.fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        o["full_name"] = fullName
        o["email"] = r.contact.email.trimmingCharacters(in: .whitespacesAndNewlines)
        o["phone"] = r.contact.phone.trimmingCharacters(in: .whitespacesAndNewlines)
        o["address"] = r.contact.address.trimmingCharacters(in: .whitespacesAndNewlines)

        // firstname/lastname: simple split
        if fullName.isEmpty == false {
            let parts = fullName
                .split(separator: " ")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if let first = parts.first {
                o["firstname"] = first
            }
            if parts.count >= 2 {
                o["lastname"] = parts.dropFirst().joined(separator: " ")
            }
        }

        return o
    }

    private func renderedSubject(for r: Recipient) -> String {
        EmailTemplateRenderer.render(subject, variables: selectedTemplate?.variables ?? [], overrides: overrides(for: r))
    }

    private func renderedBodyText(for r: Recipient) -> String {
        let rendered = EmailTemplateRenderer.render(bodyAttributed.string, variables: selectedTemplate?.variables ?? [], overrides: overrides(for: r))
        guard let footer = normalizedFooterText else { return rendered }
        return rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? footer : rendered + "\n\n" + footer
    }

    private func renderedBodyHTML(for r: Recipient) -> String {
        let bodyInner = renderedBodyInnerHTML(for: r)
        guard let footerInner = normalizedFooterHTML else {
            return wrapEmailHTML(bodyInner)
        }
        let combined = bodyInner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? footerInner
            : bodyInner + "<br><br>" + footerInner
        return wrapEmailHTML(combined)
    }

    private var selectedTemplateAttachments: [EmailTemplateAttachment] {
        selectedTemplate?.attachments ?? []
    }

    private func declaredVariableFallback(for key: String) -> String {
        let normalized = EmailTemplateRenderer.normalizeKey(key)
        guard !normalized.isEmpty else { return "" }

        guard let variable = selectedTemplate?.variables.first(where: {
            EmailTemplateRenderer.normalizeKey($0.key) == normalized
        }) else {
            return ""
        }

        return variable.example.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func missingKeys(for r: Recipient) -> [String] {
        let o = overrides(for: r)
        let renderedSubject = EmailTemplateRenderer.render(subject, variables: selectedTemplate?.variables ?? [], overrides: o)
        let renderedBody = EmailTemplateRenderer.render(bodySourceForVariableScan, variables: selectedTemplate?.variables ?? [], overrides: o)

        var missing: [String] = []
        for key in usedVariableKeys {
            let token = "{{\(key)}}"
            let overrideValue = (o[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackValue = declaredVariableFallback(for: key)

            if overrideValue.isEmpty && fallbackValue.isEmpty {
                missing.append(key)
                continue
            }

            if renderedSubject.contains(token) || renderedBody.contains(token) {
                if !missing.contains(key) { missing.append(key) }
            }
        }
        return missing
    }

    private var missingByRecipient: [(Recipient, [String])] {
        let rows = preflight.valid.map { r in
            (r, missingKeys(for: r))
        }
        return rows.filter { !$0.1.isEmpty }
    }

    private var canProceedToPreview: Bool {
        !preflight.valid.isEmpty &&
        !subjectTrimmed.isEmpty &&
        !bodyTrimmed.isEmpty
    }

    private var subjectTrimmed: String { subject.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var bodyTrimmed: String { bodyAttributed.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSend: Bool {
        canProceedToPreview && missingByRecipient.isEmpty && !isOverSendLimit
    }

    private var sendableRecipients: [Recipient] {
        Array(preflight.valid.prefix(Self.sendCap))
    }

    private var isOverSendLimit: Bool {
        preflight.valid.count > Self.sendCap
    }

    private var sendRateDescription: String {
        "固定每封间隔 \(Self.sendIntervalSeconds) 秒"
    }

    private var sendCapDescription: String {
        "单次最多 \(Self.sendCap) 封"
    }

    private var unsentSendableCount: Int {
        max(sendableRecipients.count - nextRecipientIndex, 0)
    }

    private var effectiveSenderDisplayName: String? {
        normalizedSenderDisplayName(workspaceMailSettings?.fromName)
            ?? normalizedSenderDisplayName(gmailDisplayName)
    }

    private var previewRecipient: Recipient? {
        if let id = previewRecipientId {
            return preflight.valid.first(where: { $0.id == id })
        }
        return preflight.valid.first
    }

    private var variableChoices: [String] {
        let builtIns = ["firstname", "lastname", "full_name", "email", "phone", "address"]
        let templateKeys = (selectedTemplate?.variables ?? []).map { EmailTemplateRenderer.normalizeKey($0.key) }
        var seen = Set<String>()
        var out: [String] = []
        for key in builtIns + templateKeys {
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            out.append(key)
        }
        return out
    }

    private var bodySourceForVariableScan: String {
        let source = bodyHTMLSourceIfUnedited?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let source, !source.isEmpty {
            return source
        }
        return bodyAttributed.string
    }

    // MARK: - View

    var body: some View {
        EMScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    EMSectionHeader("群发邮件", subtitle: "将使用当前连接的 Gmail 账号逐个发送")

                    if let sendError {
                        EMCard {
                            Text(sendError)
                                .font(.subheadline)
                                .foregroundStyle(.red)
                        }
                    }

                    recipientsCard

                    if step == .compose {
                        templateCard
                        composeCard
                        missingCard

                        Button("下一步：预览") {
                            hideKeyboard()
                            step = .preview
                            if previewRecipientId == nil {
                                previewRecipientId = preflight.valid.first?.id
                            }
                        }
                        .buttonStyle(EMPrimaryButtonStyle(disabled: !canProceedToPreview))
                        .disabled(!canProceedToPreview)

                        Button("取消") { dismiss() }
                            .buttonStyle(EMSecondaryButtonStyle())

                    } else if step == .preview {
                        previewCard
                        testSendCard
                        missingCard

                        HStack(spacing: 10) {
                            Button("返回编辑") {
                                step = .compose
                            }
                            .buttonStyle(EMSecondaryButtonStyle())

                            if pausedBySystem && unsentSendableCount > 0 {
                                Button(isSending ? "继续发送中…" : "继续发送剩余 \(unsentSendableCount) 封") {
                                    hideKeyboard()
                                    Task { await sendAll(resetProgress: false) }
                                }
                                .buttonStyle(EMPrimaryButtonStyle(disabled: isSending || !canSend))
                                .disabled(isSending || !canSend)
                            } else {
                                Button(isSending ? "发送中…" : "开始发送") {
                                    hideKeyboard()
                                    Task { await sendAll(resetProgress: true) }
                                }
                                .buttonStyle(EMPrimaryButtonStyle(disabled: isSending || !canSend))
                                .disabled(isSending || !canSend)
                            }
                        }

                        if !isSending && sentCount > 0 && unsentSendableCount == 0 {
                            EMCard {
                                Text("发送结果已经直接显示在上方收件人列表里。")
                                    .font(.footnote)
                                    .foregroundStyle(EMTheme.ink2)
                            }
                        }

                        Button("取消") { dismiss() }
                            .buttonStyle(EMSecondaryButtonStyle())
                            .disabled(isSending)

                    } else if step == .sending {
                        sendingCard

                        if pausedBySystem && unsentSendableCount > 0 {
                            Button(isSending ? "继续发送中…" : "继续发送剩余 \(unsentSendableCount) 封") {
                                hideKeyboard()
                                Task { await sendAll(resetProgress: false) }
                            }
                            .buttonStyle(EMPrimaryButtonStyle(disabled: isSending || !canSend))
                            .disabled(isSending || !canSend)
                        } else if !isSending {
                            Button("完成") {
                                dismiss()
                            }
                            .buttonStyle(EMPrimaryButtonStyle(disabled: false))
                        }
                    }

                    Spacer(minLength: 20)
                }
                .padding(EMTheme.padding)
            }
        }
        .navigationTitle(step.title)
        .navigationBarTitleDisplayMode(.inline)
        .onTapGesture { hideKeyboard() }
        .onChange(of: scenePhase) { _, newPhase in
            guard isSending else { return }
            if newPhase == .background && backgroundTaskID == .invalid {
                beginBulkSendBackgroundTask()
            }
        }
        .task {
            // Load templates lazily only if needed.
            if useTemplate {
                await loadTemplatesIfNeeded()
            }
            await loadWorkspaceMailSettings()
            await loadSenderDefaultIfNeeded()
        }
        .sheet(isPresented: $isTemplatePickerPresented) {
            NavigationStack {
                EmailTemplatePickerSheetView(
                    templates: templates.filter { $0.workspace == .crm },
                    selectedTemplateId: $selectedTemplateId,
                    defaultWorkspace: .crm
                )
                .navigationTitle("选择邮件模版")
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
        }
        .alert("测试发送完成", isPresented: $testSentOK) {
            Button("好的") {}
        } message: {
            Text("已发送到 \(testToEmail.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    // MARK: - Cards

    private var recipientsCard: some View {
        EMCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("收件人")
                        .font(.headline)
                        .foregroundStyle(EMTheme.ink)
                    Spacer()
                    Text("已选 \(selectedContacts.count) 位，可发 \(preflight.valid.count) 位")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(EMTheme.ink2)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("发送速度：\(sendRateDescription)")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                    Text("发送上限：\(sendCapDescription)")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                }

                if preflight.valid.isEmpty {
                    Text("没有可发送的邮箱")
                        .font(.subheadline)
                        .foregroundStyle(EMTheme.ink2)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(sendableRecipients) { r in
                            recipientListRow(r)
                        }
                        if preflight.valid.count > sendableRecipients.count {
                            Text("还有 \(preflight.valid.count - sendableRecipients.count) 人未显示…")
                                .font(.subheadline)
                                .foregroundStyle(EMTheme.ink2)
                        }
                    }
                }

                if isOverSendLimit {
                    Divider().overlay(EMTheme.line)
                    Text("当前可发送 \(preflight.valid.count) 位，已超过单次上限 \(Self.sendCap) 封。请先缩小筛选范围后再发送。")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                if !preflight.skippedNoEmail.isEmpty {
                    Divider().overlay(EMTheme.line)
                    Text("以下客户没有邮箱，已跳过：")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                    ForEach(Array(preflight.skippedNoEmail.prefix(3)), id: \.self) { s in
                        Text("• \(s)")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)
                    }
                    if preflight.skippedNoEmail.count > 3 {
                        Text("还有 \(preflight.skippedNoEmail.count - 3) 人…")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)
                    }
                }

                if !preflight.skippedInvalidEmail.isEmpty {
                    Divider().overlay(EMTheme.line)
                    Text("以下客户邮箱无效，已跳过：")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                    ForEach(Array(preflight.skippedInvalidEmail.prefix(3)), id: \.self) { s in
                        Text("• \(s)")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)
                    }
                    if preflight.skippedInvalidEmail.count > 3 {
                        Text("还有 \(preflight.skippedInvalidEmail.count - 3) 人…")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)
                    }
                }

                if !preflight.skippedDuplicateEmail.isEmpty {
                    Divider().overlay(EMTheme.line)
                    Text("以下客户邮箱重复（已自动去重）：")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                    ForEach(Array(preflight.skippedDuplicateEmail.prefix(3)), id: \.self) { s in
                        Text("• \(s)")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)
                    }
                    if preflight.skippedDuplicateEmail.count > 3 {
                        Text("还有 \(preflight.skippedDuplicateEmail.count - 3) 人…")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)
                    }
                }
            }
        }
    }

    private var templateCard: some View {
        EMCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("邮件模版")
                        .font(.headline)
                        .foregroundStyle(EMTheme.ink)
                    Spacer()
                    Toggle("使用", isOn: $useTemplate)
                        .labelsHidden()
                        .onChange(of: useTemplate) { _, newValue in
                            if newValue {
                                Task { await loadTemplatesIfNeeded() }
                            } else {
                                selectedTemplateId = nil
                                selectedTemplate = nil
                                templateError = nil
                            }
                        }
                }

                if useTemplate {
                    if let templateError {
                        Text(templateError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    Button {
                        isTemplatePickerPresented = true
                    } label: {
                        HStack(spacing: 10) {
                            Text(selectedTemplate?.name.isEmpty == false ? selectedTemplate!.name : (selectedTemplateId == nil ? "选择模版" : "已选择"))
                                .font(.subheadline)
                                .foregroundStyle(EMTheme.ink)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(EMTheme.ink2)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: EMTheme.radiusSmall, style: .continuous)
                                .fill(EMTheme.paper2)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: EMTheme.radiusSmall, style: .continuous)
                                .stroke(EMTheme.line, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    if isLoadingTemplates {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("加载模版中…")
                                .font(.footnote)
                                .foregroundStyle(EMTheme.ink2)
                        }
                    }

                    Text("提示：选择模版后，会把主题和正文填入本次群发。发件人会自动使用当前 Gmail 名字。")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)

                    if !selectedTemplateAttachments.isEmpty {
                        Text("当前模版会附带 \(selectedTemplateAttachments.count) 个附件。")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)
                    }
                } else {
                    Text("不使用模版，直接输入主题与内容。")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                }
            }
        }
        .onChange(of: selectedTemplateId) { _, newValue in
            guard let id = newValue else {
                selectedTemplate = nil
                return
            }
            if let t = templates.first(where: { $0.id == id }) {
                selectedTemplate = t
                subject = t.subject
                loadBodyFromTemplate(t.body)
            }
        }
    }

    private var composeCard: some View {
        EMCard {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("发件人显示名")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(EMTheme.ink2)
                    Text(effectiveSenderDisplayName ?? "未连接 Gmail 时将显示邮箱地址")
                        .font(.subheadline)
                        .foregroundStyle(effectiveSenderDisplayName == nil ? EMTheme.ink2 : EMTheme.ink)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("主题")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(EMTheme.ink2)

                    CursorAwareTextField(
                        text: $subject,
                        selection: $subjectSelection,
                        isFocused: $isSubjectFocused,
                        placeholder: "例如：感谢来访 + 补充资料"
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        isSubjectFocused = true
                    }
                    .background(
                        RoundedRectangle(cornerRadius: EMTheme.radiusSmall, style: .continuous)
                            .fill(EMTheme.paper2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: EMTheme.radiusSmall, style: .continuous)
                            .stroke(EMTheme.line, lineWidth: 1)
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("内容")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(EMTheme.ink2)

                    RichTextEditorView(
                        attributedText: $bodyAttributed,
                        selection: $bodySelection,
                        isFocused: $isBodyFocused,
                        minHeight: 180,
                        onUserEdit: {
                            bodyHTMLSourceIfUnedited = nil
                        },
                        highlightVariables: true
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

                    if !variableChoices.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(variableChoices, id: \.self) { key in
                                    Button {
                                        insertVariableToken(key)
                                    } label: {
                                        Text("+ {{\(key)}}")
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(EMTheme.accent)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(EMTheme.accent.opacity(0.10)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                Text("支持在主题/正文中插入变量、加粗、斜体和颜色。群发时如果变量缺失，会拦住发送。")
                    .font(.footnote)
                    .foregroundStyle(EMTheme.ink2)
            }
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
    }

    private var missingCard: some View {
        Group {
            if !missingByRecipient.isEmpty {
                EMCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("缺少变量，无法发送")
                            .font(.headline)
                            .foregroundStyle(.red)

                        Text("请补齐缺少的变量值，或去客户详情页完善信息。")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)

                        ForEach(Array(missingByRecipient.prefix(5)), id: \.0.id) { r, keys in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(r.displayLine)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(EMTheme.ink)

                                Text("缺少：\(keys.map { "{{\($0)}}" }.joined(separator: "、"))")
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                            }
                        }

                        if missingByRecipient.count > 5 {
                            Text("还有 \(missingByRecipient.count - 5) 位客户…")
                                .font(.footnote)
                                .foregroundStyle(EMTheme.ink2)
                        }
                    }
                }
            }
        }
    }

    private var previewCard: some View {
        EMCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("预览")
                    .font(.headline)
                    .foregroundStyle(EMTheme.ink)

                if let r = previewRecipient {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("发送速度：\(sendRateDescription)")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)
                        Text("发送上限：\(sendCapDescription)")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)
                    }

                    if isOverSendLimit {
                        Text("当前名单超出上限，不能开始发送。请先把可发送人数降到 \(Self.sendCap) 位以内。")
                            .font(.footnote)
                            .foregroundStyle(.red)

                        Divider().overlay(EMTheme.line)
                    }

                    Picker("预览对象", selection: Binding(
                        get: { previewRecipientId ?? r.id },
                        set: { previewRecipientId = $0 }
                    )) {
                        ForEach(preflight.valid) { rr in
                            Text(rr.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? rr.email : rr.name)
                                .tag(rr.id)
                        }
                    }

                    Divider().overlay(EMTheme.line)

                    Text("主题")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(EMTheme.ink2)
                    Text(renderedSubject(for: r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "（无主题）" : renderedSubject(for: r))
                        .font(.subheadline)
                        .foregroundStyle(EMTheme.ink)

                    Divider().overlay(EMTheme.line)

                    Text("正文")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(EMTheme.ink2)

                    HTMLWebView(html: renderedBodyHTML(for: r))
                        .frame(minHeight: 260)
                } else {
                    Text("没有可预览的收件人")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                }
            }
        }
    }

    private var testSendCard: some View {
        EMCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("测试发送")
                    .font(.headline)
                    .foregroundStyle(EMTheme.ink)

                if let testSendError {
                    Text(testSendError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                EMTextField(title: "测试收件人", text: $testToEmail, prompt: "输入邮箱，例如：me@gmail.com")

                Button(isTestSending ? "发送中…" : "发送测试邮件") {
                    hideKeyboard()
                    Task { await sendTest() }
                }
                .buttonStyle(EMPrimaryButtonStyle(disabled: isTestSending || !canTestSend))
                .disabled(isTestSending || !canTestSend)

                Text("提示：测试发送不会写入客户邮件记录。")
                    .font(.footnote)
                    .foregroundStyle(EMTheme.ink2)

                if !selectedTemplateAttachments.isEmpty {
                    Text("测试邮件会包含当前模版附件。")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                }
            }
        }
    }

    private var canTestSend: Bool {
        guard let r = previewRecipient else { return false }
        if isValidEmail(testToEmail.trimmingCharacters(in: .whitespacesAndNewlines)) == false { return false }
        return canProceedToPreview && missingKeys(for: r).isEmpty
    }

    private var sendingCard: some View {
        EMCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if isSending {
                        ProgressView()
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    Text(isSending ? "发送中… 已发送 \(sentCount)/\(sendableRecipients.count)" : "发送完成 已发送 \(sentCount)/\(sendableRecipients.count)")
                        .font(.subheadline)
                        .foregroundStyle(EMTheme.ink2)
                    Spacer()
                }

                Text("发送速度：\(sendRateDescription)")
                    .font(.footnote)
                    .foregroundStyle(EMTheme.ink2)

                Text("发送上限：\(sendCapDescription)")
                    .font(.footnote)
                    .foregroundStyle(EMTheme.ink2)

                if isSending {
                    Text("切到后台后会尽量继续发送，但 iOS 可能在短时间后暂停此任务。")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                } else if pausedBySystem && unsentSendableCount > 0 {
                    Text("后台时间已到，剩余邮件已暂停。你可以继续发送，或点完成先退出。")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                } else {
                    Text("这里显示的是已发送结果；如果对方邮箱不存在，通常会在稍后以退信形式返回并回填失败。")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                }

                if cancelRequested {
                    Text("正在取消…")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                }

                if let currentRecipient {
                    Text("当前发送：\(currentRecipient.displayLine)")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                }

                if isSending {
                    Button(cancelRequested ? "已请求取消" : "取消发送") {
                        cancelRequested = true
                    }
                    .buttonStyle(EMSecondaryButtonStyle())
                    .disabled(cancelRequested)
                }

                if !succeeded.isEmpty {
                    Divider().overlay(EMTheme.line)
                    Text("已发送：\(succeeded.count) 封")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.green)

                    ForEach(Array(succeeded.suffix(5))) { r in
                        successRecipientRow(r)
                    }
                }

                if !failed.isEmpty {
                    Divider().overlay(EMTheme.line)
                    Text("已失败：\(failed.count) 封")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.red)

                    ForEach(Array(failed.suffix(5)), id: \.0.id) { r, msg in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.displayLine)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.red)
                            Text(msg)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }

                let remaining = max(sendableRecipients.count - sentCount - failed.count, 0)
                if remaining > 0 {
                    Text("剩余：\(remaining) 封")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                }
            }
        }
    }

    // MARK: - Actions

    private func loadTemplatesIfNeeded() async {
        if isLoadingTemplates { return }
        if templates.isEmpty == false { return }

        isLoadingTemplates = true
        defer { isLoadingTemplates = false }

        do {
            templates = try await templateService.listTemplates(workspace: .crm, includeArchived: false)
            templateError = nil
        } catch {
            templateError = error.localizedDescription
        }
    }

    private func loadSenderDefaultIfNeeded() async {
        do {
            let status = try await gmail.status()
            let displayName = normalizedSenderDisplayName(status.displayName)
            guard let displayName, !displayName.isEmpty else { return }
            gmailDisplayName = displayName
        } catch {
            // Keep compose available even if status lookup fails.
        }
    }

    private func loadWorkspaceMailSettings() async {
        do {
            workspaceMailSettings = try await mailSettingsService.getSettings(workspace: .crm)
        } catch {
            workspaceMailSettings = nil
        }
    }

    private func sendTest() async {
        guard let r = previewRecipient else { return }

        isTestSending = true
        testSendError = nil
        defer { isTestSending = false }

        let to = testToEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let subj = renderedSubject(for: r).trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = renderedBodyText(for: r)
        let html = renderedBodyHTML(for: r)

        do {
            _ = try await gmail.sendTestMessage(
                to: to,
                subject: subj,
                text: plain,
                html: html,
                fromName: effectiveSenderDisplayName,
                attachments: selectedTemplateAttachments,
                workspace: .crm
            )
            testSentOK = true
        } catch {
            // Fallback: if gmail_send_test is not deployed, try gmail_send
            do {
                _ = try await gmail.sendMessage(
                    to: to,
                    subject: subj,
                    text: plain,
                    html: html,
                    submissionId: UUID(),
                    threadId: nil,
                    inReplyTo: nil,
                    references: nil,
                    fromName: effectiveSenderDisplayName,
                    attachments: selectedTemplateAttachments,
                    workspace: .crm
                )
                testSentOK = true
            } catch {
                testSendError = error.localizedDescription
            }
        }
    }

    private func sendAll(resetProgress: Bool) async {
        guard canSend else { return }

        isSending = true
        cancelRequested = false
        pausedBySystem = false
        if resetProgress {
            sentCount = 0
            nextRecipientIndex = 0
            succeeded = []
            failed = []
        }
        currentRecipient = nil
        sendError = nil
        step = .sending
        beginBulkSendBackgroundTask()
        defer {
            currentRecipient = nil
            endBulkSendBackgroundTask()
            isSending = false
        }

        for index in nextRecipientIndex..<sendableRecipients.count {
            if cancelRequested {
                break
            }

            let r = sendableRecipients[index]

            currentRecipient = r

            let subj = renderedSubject(for: r).trimmingCharacters(in: .whitespacesAndNewlines)
            let plain = renderedBodyText(for: r)
            let html = renderedBodyHTML(for: r)
            var pendingLog: CRMEmailLog?

            do {
                pendingLog = try await emailLogs.createLog(
                    CRMEmailLogInsert(
                        contactId: r.id,
                        direction: .outbound,
                        subject: subj,
                        body: plain,
                        deliveryStatus: .pending,
                        errorMessage: "",
                        sentAt: nil
                    )
                )

                let response = try await gmail.sendMessage(
                    to: r.email,
                    subject: subj,
                    text: plain,
                    html: html,
                    submissionId: UUID(),
                    threadId: nil,
                    inReplyTo: nil,
                    references: nil,
                    trackingLogId: pendingLog?.id,
                    fromName: effectiveSenderDisplayName,
                    attachments: selectedTemplateAttachments,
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

                sentCount += 1
                succeeded.append(r)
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
                failed.append((r, error.localizedDescription))
            }

            nextRecipientIndex = index + 1

            if index < sendableRecipients.count - 1 && !cancelRequested {
                try? await Task.sleep(nanoseconds: Self.sendIntervalSeconds * 1_000_000_000)
            }
        }

        step = .sending
    }

    private func beginBulkSendBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "crm-bulk-email-send") {
            cancelRequested = true
            pausedBySystem = true
            sendError = "后台可用时间已到，剩余邮件已暂停。回到 App 后可重新发起。"
            endBulkSendBackgroundTask()
        }
    }

    private func endBulkSendBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    @ViewBuilder
    private func successRecipientRow(_ recipient: Recipient) -> some View {
        HStack(spacing: 8) {
            Text(recipient.displayLine)
                .font(.footnote)
                .foregroundStyle(.green)
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func recipientListRow(_ recipient: Recipient) -> some View {
        HStack(spacing: 8) {
            Text(recipient.displayLine)
                .font(.subheadline)
                .foregroundStyle(EMTheme.ink2)

            if succeeded.contains(where: { $0.id == recipient.id }) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else if failed.contains(where: { $0.0.id == recipient.id }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if currentRecipient?.id == recipient.id && isSending {
                ProgressView()
                    .scaleEffect(0.75)
            }

            Spacer(minLength: 0)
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

        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let message = try await gmail.messageGet(messageId: messageId)
                let confirmedId = message.id.trimmingCharacters(in: .whitespacesAndNewlines)
                if !confirmedId.isEmpty {
                    return confirmedId
                }
                throw EMError.message("Gmail 返回了空的邮件 ID，无法确认发送结果。")
            } catch {
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
        }

        throw EMError.message("邮件发送结果未获 Gmail 确认：\(lastError?.localizedDescription ?? "未知错误")")
    }

    // MARK: - Helpers

    private func normalizedSenderDisplayName(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        if trimmed.caseInsensitiveCompare("EstateMate") == .orderedSame {
            return nil
        }
        return trimmed
    }

    private var normalizedFooterText: String? {
        let trimmed = workspaceMailSettings?.footerText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private var normalizedFooterHTML: String? {
        let trimmed = workspaceMailSettings?.footerHTML.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func isValidEmail(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return false }
        // Good-enough heuristic (consistent with other parts of the app)
        return t.contains("@");
    }

    private func extractVariableKeys(from text: String) -> [String] {
        let pattern = "\\{\\{([^{}]+)\\}\\}" // capture inside {{...}}
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)

        var keys: [String] = []
        for m in regex.matches(in: text, range: full) {
            guard m.numberOfRanges >= 2 else { continue }
            let raw = ns.substring(with: m.range(at: 1))
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            keys.append(key)
        }

        // De-dupe while preserving order
        var seen = Set<String>()
        var out: [String] = []
        for k in keys {
            if !seen.contains(k) {
                seen.insert(k)
                out.append(k)
            }
        }
        return out
    }

    private func plainTextToHTML(_ s: String) -> String {
        // Convert newlines to <br> and wrap in <p> for Gmail.
        let escaped = s
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")

        let withBr = escaped
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")

        return "<p>\(withBr)</p>"
    }

    private func wrapEmailHTML(_ inner: String) -> String {
        // minimal wrapper; keep consistent with template preview behavior
        return """
        <!doctype html>
        <html>
        <head>
          <meta charset=\"utf-8\">
          <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">
          <style>body{font-family:-apple-system,BlinkMacSystemFont,Helvetica,Arial,sans-serif;font-size:16px;line-height:1.5;color:#111;margin:0;padding:0;} .wrap{padding:16px;}</style>
        </head>
        <body><div class=\"wrap\">\(inner)</div></body>
        </html>
        """
    }

    private func loadBodyFromTemplate(_ body: String) {
        if looksLikeHTML(body) {
            let prepared = preserveLineBreaksForSimpleHTML(body)
            bodyHTMLSourceIfUnedited = prepared
            bodyAttributed = .fromHTML(prepared)
        } else {
            bodyHTMLSourceIfUnedited = nil
            bodyAttributed = NSAttributedString(string: unescapeCommonNewlines(body))
        }
    }

    private func insertVariableToken(_ key: String) {
        let token = "{{\(key)}}"
        if isSubjectFocused {
            insertTokenIntoSubject(token)
        } else {
            insertTokenIntoBody(token)
        }
    }

    private func insertTokenIntoSubject(_ token: String) {
        let ns = subject as NSString
        let safeLoc = min(max(subjectSelection.location, 0), ns.length)
        let safeLen = min(max(subjectSelection.length, 0), ns.length - safeLoc)
        let range = NSRange(location: safeLoc, length: safeLen)

        let needsLeadingSpace: Bool = {
            guard range.location > 0 else { return false }
            let prev = ns.substring(with: NSRange(location: range.location - 1, length: 1))
            return prev != " " && prev != "\n"
        }()

        let insertion = (needsLeadingSpace ? " " : "") + token
        subject = ns.replacingCharacters(in: range, with: insertion)
        subjectSelection = NSRange(location: range.location + (insertion as NSString).length, length: 0)
    }

    private func insertTokenIntoBody(_ token: String) {
        let plain = bodyAttributed.string as NSString
        let safeLoc = min(max(bodySelection.location, 0), plain.length)
        let safeLen = min(max(bodySelection.length, 0), plain.length - safeLoc)
        let range = NSRange(location: safeLoc, length: safeLen)

        let needsLeadingSpace: Bool = {
            guard range.location > 0 else { return false }
            let prev = plain.substring(with: NSRange(location: range.location - 1, length: 1))
            return prev != " " && prev != "\n"
        }()

        let insertion = (needsLeadingSpace ? " " : "") + token
        let mutable = NSMutableAttributedString(attributedString: bodyAttributed)
        let attrs: [NSAttributedString.Key: Any] = {
            guard mutable.length > 0 else {
                return [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.label]
            }
            let idx = max(0, min(range.location, mutable.length - 1))
            return mutable.attributes(at: idx, effectiveRange: nil)
        }()

        mutable.replaceCharacters(in: range, with: NSAttributedString(string: insertion, attributes: attrs))
        bodyAttributed = mutable
        bodySelection = NSRange(location: range.location + (insertion as NSString).length, length: 0)
        bodyHTMLSourceIfUnedited = nil
    }

    private func applyPickedColorToBodySelection() {
        guard let hex = EMTheme.hexFromColor(pickedColor) else { return }
        let uiColor = UIColor(hexString: hex) ?? UIColor.label
        bodyAttributed = RichTextFormatting.applyColor(uiColor, in: bodyAttributed, range: bodySelection)
        bodyHTMLSourceIfUnedited = nil
    }

    private func renderedBodyInnerHTML(for r: Recipient) -> String {
        let overrides = overrides(for: r)

        if let src = bodyHTMLSourceIfUnedited, !src.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return EmailTemplateRenderer.render(src, variables: selectedTemplate?.variables ?? [], overrides: overrides)
        }

        let inner = bodyAttributed.toInlineHTMLFragment().trimmingCharacters(in: .whitespacesAndNewlines)
        if !inner.isEmpty {
            return EmailTemplateRenderer.render(inner, variables: selectedTemplate?.variables ?? [], overrides: overrides)
        }

        return plainTextToHTML(EmailTemplateRenderer.render(bodyAttributed.string, variables: selectedTemplate?.variables ?? [], overrides: overrides))
    }

    private func looksLikeHTML(_ s: String) -> Bool {
        s.contains("<") && s.contains(">")
    }

    private func unescapeCommonNewlines(_ s: String) -> String {
        s
            .replacingOccurrences(of: "\\r\\n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "\n")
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
}
