//
//  CRMContactSubmissionDetailView.swift
//  EstateMate
//
//  Created by OpenClaw on 2026-02-18.
//

import SwiftUI
import Supabase

/// Submission detail screen for a CRM contact.
/// Renders the submission using the original form schema (submission.formId ?? event.formId).
struct CRMContactSubmissionDetailView: View {
    @Environment(\.scenePhase) private var scenePhase

    let contactId: UUID
    let submission: SubmissionV2

    private let service = DynamicFormService()

    @State private var event: OpenHouseEventV2?
    @State private var form: FormRecord?
    @State private var autoEmail: OpenHouseAutoEmailRecord?

    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        EMScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    EMSectionHeader(eventTitle, subtitle: headerSubtitle)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }

                    if isLoading {
                        EMCard {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("正在加载…")
                                    .font(.subheadline)
                                    .foregroundStyle(EMTheme.ink2)
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                    }

                    EMCard {
                        VStack(alignment: .leading, spacing: 12) {
                            let pairs = displayPairs()
                            if pairs.isEmpty {
                                Text(form == nil ? "字段加载中..." : "暂无可显示的字段")
                                    .font(.callout)
                                    .foregroundStyle(EMTheme.ink2)
                                    .padding(.vertical, 2)
                            } else {
                                ForEach(pairs, id: \.0) { label, value in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(label)
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(EMTheme.ink2)
                                        Text(value.isEmpty ? "—" : value)
                                            .font(.body)
                                            .foregroundStyle(EMTheme.ink)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }

                                    if label != pairs.last?.0 {
                                        Divider().overlay(EMTheme.line)
                                    }
                                }
                            }
                        }
                    }

                    if let autoEmail {
                        EMCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("自动邮件状态")
                                    .font(.headline)
                                    .foregroundStyle(EMTheme.ink)

                                HStack(spacing: 8) {
                                    Text(autoEmailStatusText(autoEmail))
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(autoEmailStatusColor(autoEmail))
                                    if let sentAt = autoEmail.sentAt {
                                        Text(sentAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.footnote)
                                            .foregroundStyle(EMTheme.ink2)
                                    }
                                }

                                Text("收件人：\(autoEmail.toEmail)")
                                    .font(.footnote)
                                    .foregroundStyle(EMTheme.ink2)

                                if let openedAt = autoEmail.openedAt {
                                    Text("已读时间：\(openedAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.footnote)
                                        .foregroundStyle(.green)
                                }

                                let errorText = autoEmail.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                                if autoEmail.status == .failed && !errorText.isEmpty {
                                    Text(errorText)
                                        .font(.footnote)
                                        .foregroundStyle(.red)
                                } else if autoEmail.status == .sent && autoEmail.openedAt == nil {
                                    Text("当前显示已发送；如果后续收到退信，这里会自动回填为发送失败。")
                                        .font(.footnote)
                                        .foregroundStyle(EMTheme.ink2)
                                }
                            }
                        }
                    }

                    Spacer(minLength: 20)
                }
                .padding(EMTheme.padding)
            }
        }
        .navigationTitle("提交")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20 * 1_000_000_000)
                await refreshAutoEmailStatus()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            Task { await refreshAutoEmailStatus() }
        }
        .refreshable { await load() }
    }

    private var eventTitle: String {
        if let event {
            return event.title.isEmpty ? "活动策划" : event.title
        }
        return "活动策划"
    }

    private var headerSubtitle: String {
        let whenText = submission.createdAt?.formatted(date: .abbreviated, time: .shortened) ?? ""
        let loc = (event?.location ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if whenText.isEmpty { return loc }
        if loc.isEmpty { return whenText }
        return "\(whenText) · \(loc)"
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let e = try await service.getEvent(id: submission.eventId)
            event = e

            let formId = submission.formId ?? e.formId
            form = try await service.getForm(id: formId)
            await refreshAutoEmailStatus()

            errorMessage = nil
        } catch {
            errorMessage = "加载失败：\(error.localizedDescription)"
        }
    }

    private func refreshAutoEmailStatus() async {
        await service.reconcileAutoEmailDeliveryStatuses(submissionIds: [submission.id])
        autoEmail = try? await service.getAutoEmailStatus(submissionId: submission.id)
    }

    private func displayPairs() -> [(String, String)] {
        guard let form else { return [] }

        var out: [(String, String)] = []
        for field in form.schema.fields {
            switch field.type {
            case .name:
                let keys = field.nameKeys ?? ["full_name"]
                let parts = keys
                    .compactMap { submission.data[$0]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let value = parts.joined(separator: " ")
                if value.isEmpty == false { out.append((field.label, value))
                }

            case .phone:
                if (field.phoneFormat ?? .plain) == .withCountryCode {
                    let keys = field.phoneKeys ?? [field.key]
                    let cc = keys.indices.contains(0) ? (submission.data[keys[0]]?.stringValue ?? "") : ""
                    let num = keys.indices.contains(1) ? (submission.data[keys[1]]?.stringValue ?? "") : ""
                    let value = ([cc, num].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }).joined(separator: " ")
                    if value.isEmpty == false { out.append((field.label, value)) }
                } else {
                    let value = submission.data[field.key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if value.isEmpty == false { out.append((field.label, value)) }
                }

            case .text, .multilineText, .email, .select, .dropdown, .date, .time, .address:
                let value = submission.data[field.key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if value.isEmpty == false { out.append((field.label, value)) }

            case .multiSelect:
                let arr = submission.data[field.key]?.arrayValue ?? []
                let value = arr.compactMap { $0.stringValue }.filter { !$0.isEmpty }.joined(separator: "、")
                if value.isEmpty == false { out.append((field.label, value)) }

            case .checkbox:
                let b = submission.data[field.key]?.boolValue ?? false
                if b {
                    out.append((field.label, "是"))
                }

            case .sectionTitle, .sectionSubtitle, .divider, .splice:
                // Display-only fields: do not appear in submission.data
                break
            }
        }

        return out
    }

    private func autoEmailStatusText(_ record: OpenHouseAutoEmailRecord) -> String {
        if record.openedAt != nil { return "已读" }
        switch record.status {
        case .failed: return "发送失败"
        case .sent: return "已发送"
        case .sending: return "发送中"
        }
    }

    private func autoEmailStatusColor(_ record: OpenHouseAutoEmailRecord) -> Color {
        if record.openedAt != nil { return .green }
        switch record.status {
        case .failed: return .red
        case .sent: return EMTheme.ink2
        case .sending: return EMTheme.accent
        }
    }
}
