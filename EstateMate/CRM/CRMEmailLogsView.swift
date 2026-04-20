//
//  CRMEmailLogsView.swift
//  EstateMate
//
//  Created by OpenClaw on 2026-02-10.
//

import SwiftUI

struct CRMEmailLogsView: View {
    let contactId: UUID

    @State private var isLoading = false
    @State private var errorMessage: String?

    @State private var contact: CRMContact?

    @State private var logs: [CRMEmailLog] = []
    @State private var gmailMessages: [CRMGmailIntegrationService.ContactMessagesResponse.Item] = []
    @State private var openHouseAutoEmails: [OpenHouseAutoEmailRecord] = []

    @State private var isGmailLoading = false
    @State private var gmailError: String?
    @State private var hasLoadedInitialContent = false
    @State private var isComposePresented = false

    private let service = CRMEmailService()
    private let crmService = CRMService()
    private let gmail = CRMGmailIntegrationService()
    private let formService = DynamicFormService()

    var body: some View {
        EMScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    EMSectionHeader("来往的邮件")

                    if let email = contact?.email, !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, hasLoadedInitialContent {
                        EMCard {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Spacer()
                                    if isGmailLoading { ProgressView().controlSize(.small) }
                                }

                                if let gmailError {
                                    Text(gmailError)
                                        .font(.subheadline)
                                        .foregroundStyle(.red)
                                }

                                if isLoading || isGmailLoading {
                                    HStack(spacing: 10) {
                                        ProgressView()
                                        Text("正在加载…")
                                            .font(.subheadline)
                                            .foregroundStyle(EMTheme.ink2)
                                        Spacer()
                                    }
                                    .padding(.vertical, 6)
                                } else if !gmailMessages.isEmpty {
                                    ForEach(gmailMessages) { m in
                                        NavigationLink {
                                            CRMGmailMessageDetailView(messageId: m.id, contactEmail: email, contactId: contactId)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                            HStack {
                                                Text(m.direction == "inbound" ? "收到" : "发出")
                                                    .font(.footnote.weight(.medium))
                                                    .foregroundStyle(EMTheme.accent)
                                                if m.direction != "inbound", let status = outboundStatus(for: m) {
                                                    Text(status.title)
                                                        .font(.caption.weight(.semibold))
                                                        .foregroundStyle(status.isOpened ? .green : EMTheme.ink2)
                                                }
                                                Spacer()
                                                Text(CRMGmailIntegrationService.formatMessageDate(dateHeader: m.date, internalDate: m.internalDate))
                                                    .font(.footnote)
                                                    .foregroundStyle(EMTheme.ink2)
                                                    .lineLimit(1)
                                            }

                                            Text(m.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "（无主题）" : m.subject)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(EMTheme.ink)
                                                .lineLimit(2)

                                            if !m.snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                                Text(m.snippet)
                                                    .font(.footnote)
                                                    .foregroundStyle(EMTheme.ink2)
                                                    .lineLimit(2)
                                            }
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        Divider().overlay(EMTheme.line)
                                    }
                                } else if !isGmailLoading {
                                    Text("暂无 Gmail 往来（或尚未同步到最近邮件）。")
                                        .font(.subheadline)
                                        .foregroundStyle(EMTheme.ink2)
                                }

                                // 自动刷新：不需要用户手动点按钮。
                                // 仍保留一个“立即刷新”用于排障/确认。
                                Button(isGmailLoading ? "加载中…" : "立即刷新") {
                                    Task { await loadGmailMessages(force: true) }
                                }
                                .buttonStyle(EMSecondaryButtonStyle())
                                .disabled(isGmailLoading)
                            }
                        }
                    }

                    if let errorMessage {
                        EMCard {
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(.red)
                        }
                    }

                    if (isLoading || isGmailLoading) && !hasLoadedInitialContent {
                        EMCard {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("加载中…")
                                    .font(.subheadline)
                                    .foregroundStyle(EMTheme.ink2)
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                    }

                    if !isLoading, hasLoadedInitialContent, gmailMessages.isEmpty, errorMessage == nil, gmailError == nil {
                        EMCard {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("暂无邮件往来")
                                    .font(.headline)
                                    .foregroundStyle(EMTheme.ink)
                                Text("当前还没有同步到这位客户的 Gmail 往来。")
                                    .font(.subheadline)
                                    .foregroundStyle(EMTheme.ink2)
                            }
                        }
                    }

                    Spacer(minLength: 20)
                }
                .padding(EMTheme.padding)
            }
        }
        .navigationTitle("邮件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let email = contact?.email.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
                    Button {
                        isComposePresented = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("写邮件")
                }
            }
        }
        .sheet(isPresented: $isComposePresented) {
            if let email = contact?.email.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
                NavigationStack {
                    CRMGmailReplyComposeView(
                        contactId: contactId,
                        contactEmail: email,
                        defaultSubject: "",
                        threadId: nil,
                        inReplyTo: nil,
                        references: nil
                    )
                }
            }
        }
        .task {
            await reload()
            await loadGmailMessages(force: true)
            hasLoadedInitialContent = true
        }
        .task {
            // Auto refresh loop while this view is on-screen.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25 * 1_000_000_000)
                await reload()
                await loadGmailMessages(force: false)
            }
        }
        .refreshable {
            await reload()
            await loadGmailMessages(force: true)
        }
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            await service.reconcileDeliveryStatuses(contactId: contactId)
            contact = try await crmService.getContact(id: contactId)
            logs = try await service.listLogs(contactId: contactId)
            await loadOpenHouseAutoEmails()
        } catch {
            if isCancellation(error) { return }
            errorMessage = "加载失败：\(error.localizedDescription)"
        }
    }

    private func loadGmailMessages(force: Bool) async {
        // 防抖：避免页面上多个 task/refresh 同时触发。
        if isGmailLoading { return }
        if !force, !gmailMessages.isEmpty { /* allow periodic refresh */ }

        gmailError = nil

        guard let email = contact?.email.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty else {
            return
        }

        isGmailLoading = true
        defer { isGmailLoading = false }

        do {
            let res = try await gmail.contactMessages(contactEmail: email, max: 20)
            gmailMessages = res.messages
        } catch {
            if isCancellation(error) { return }
            // 周期刷新时失败不刷屏；force 刷新才提示。
            if force {
                gmailError = "Gmail 加载失败：\(error.localizedDescription)"
            }
        }
    }

    private func outboundStatus(for message: CRMGmailIntegrationService.ContactMessagesResponse.Item) -> (title: String, isOpened: Bool)? {
        guard message.direction != "inbound" else { return nil }
        if let matchedLog = matchedOutboundLog(for: message) {
            if matchedLog.openedAt != nil {
                return ("已读", true)
            }
            if matchedLog.deliveryStatus == .failed {
                return ("发送失败", false)
            }
            if matchedLog.sentAt != nil {
                return ("已发送", false)
            }
        }
        if let matchedAutoEmail = matchedOpenHouseAutoEmail(for: message) {
            if matchedAutoEmail.openedAt != nil {
                return ("已读", true)
            }
            if matchedAutoEmail.status == .failed {
                return ("发送失败", false)
            }
            if matchedAutoEmail.status == .sent {
                return ("已发送", false)
            }
        }
        return nil
    }

    private func matchedOutboundLog(for message: CRMGmailIntegrationService.ContactMessagesResponse.Item) -> CRMEmailLog? {
        if let exact = logs.first(where: { log in
            guard log.direction == .outbound else { return false }
            return log.providerMessageId?.trimmingCharacters(in: .whitespacesAndNewlines) == message.id
        }) {
            return exact
        }

        let normalizedSubject = message.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let messageDate = gmailMessageDate(for: message)

        let candidates = logs.filter { log in
            guard log.direction == .outbound else { return false }
            return log.subject.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedSubject
        }

        guard !candidates.isEmpty else { return nil }
        guard let messageDate else {
            return candidates.first
        }

        return candidates.min { lhs, rhs in
            let lhsDate = lhs.sentAt ?? lhs.createdAt ?? .distantPast
            let rhsDate = rhs.sentAt ?? rhs.createdAt ?? .distantPast
            let lhsDistance = abs(lhsDate.timeIntervalSince(messageDate))
            let rhsDistance = abs(rhsDate.timeIntervalSince(messageDate))
            return lhsDistance < rhsDistance
        }
    }

    private func matchedOpenHouseAutoEmail(for message: CRMGmailIntegrationService.ContactMessagesResponse.Item) -> OpenHouseAutoEmailRecord? {
        if let exact = openHouseAutoEmails.first(where: { row in
            row.providerMessageId?.trimmingCharacters(in: .whitespacesAndNewlines) == message.id
        }) {
            return exact
        }

        let normalizedSubject = message.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTo = normalizedEmail(message.to)
        let messageDate = gmailMessageDate(for: message)

        let candidates = openHouseAutoEmails.filter { row in
            let sameSubject = row.subject.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedSubject
            let sameRecipient = normalizedTo.isEmpty || normalizedEmail(row.toEmail) == normalizedTo
            return sameSubject && sameRecipient
        }

        guard !candidates.isEmpty else { return nil }
        guard let messageDate else {
            return candidates.first
        }

        return candidates.min { lhs, rhs in
            let lhsDate = lhs.sentAt ?? lhs.createdAt ?? .distantPast
            let rhsDate = rhs.sentAt ?? rhs.createdAt ?? .distantPast
            let lhsDistance = abs(lhsDate.timeIntervalSince(messageDate))
            let rhsDistance = abs(rhsDate.timeIntervalSince(messageDate))
            return lhsDistance < rhsDistance
        }
    }

    private func loadOpenHouseAutoEmails() async {
        do {
            let submissions = try await formService.listSubmissions(contactId: contactId)
            let submissionIds = submissions.map(\.id)
            await formService.reconcileAutoEmailDeliveryStatuses(submissionIds: submissionIds)
            openHouseAutoEmails = try await formService.listAutoEmailStatuses(submissionIds: submissionIds)
        } catch {
            if isCancellation(error) { return }
            print("[CRMEmailLogs] load openhouse auto emails failed: \(error)")
            openHouseAutoEmails = []
        }
    }

    private func normalizedEmail(_ raw: String?) -> String {
        guard let raw else { return "" }
        let firstRecipient = raw
            .split(separator: ",")
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? raw
        if let start = firstRecipient.lastIndex(of: "<"),
           let end = firstRecipient.lastIndex(of: ">"),
           start < end {
            return firstRecipient[firstRecipient.index(after: start)..<end]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        }
        return firstRecipient
            .replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private func gmailMessageDate(for message: CRMGmailIntegrationService.ContactMessagesResponse.Item) -> Date? {
        guard let internalDate = message.internalDate, let milliseconds = Double(internalDate) else {
            return nil
        }
        return Date(timeIntervalSince1970: milliseconds / 1000.0)
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError {
            return true
        }
        let message = error.localizedDescription.lowercased()
        return message.contains("cancellationerror") || message.contains("cancelled")
    }
}

#Preview {
    NavigationStack {
        CRMEmailLogsView(contactId: UUID())
    }
}
