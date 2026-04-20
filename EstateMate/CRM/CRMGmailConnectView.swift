//
//  CRMGmailConnectView.swift
//  EstateMate
//
//  Created by OpenClaw on 2026-02-10.
//

import SwiftUI

struct CRMGmailConnectView: View {
    var autoStartConnect: Bool = false
    var onConnected: ((String) -> Void)? = nil

    @State private var isLoading: Bool = false
    @State private var isStatusLoading: Bool = false
    @State private var errorMessage: String?

    @State private var connectedEmail: String?
    @State private var gmailDisplayName: String?
    @State private var mailSettings: EmailTemplateSettingsRecord?

    private let settingsService = EmailTemplateSettingsService()

    var body: some View {
        EMScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    EMSectionHeader("Gmail 同步", subtitle: "连接你的 Gmail，用于自动发送与同步邮件往来")

                    if let errorMessage {
                        EMCard {
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(.red)
                        }
                    }

                    EMCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("连接状态")
                                    .font(.headline)
                                    .foregroundStyle(EMTheme.ink)
                                Spacer()
                                if let connectedEmail {
                                    Text("已连接")
                                        .font(.footnote.weight(.medium))
                                        .foregroundStyle(.green)
                                } else {
                                    Text("未连接")
                                        .font(.footnote.weight(.medium))
                                        .foregroundStyle(EMTheme.ink2)
                                }
                            }

                            if let connectedEmail {
                                Text(connectedEmail)
                                    .font(.subheadline)
                                    .foregroundStyle(EMTheme.ink2)
                            } else {
                                Text("连接后：活动策划提交可自动发送邮件模版，并在客户详情里同步 Gmail 往来。")
                                    .font(.subheadline)
                                    .foregroundStyle(EMTheme.ink2)
                            }

                            Divider().overlay(EMTheme.line)

                            Button(isLoading ? "处理中…" : "连接 Gmail") {
                                Task { await connect() }
                            }
                            .buttonStyle(EMPrimaryButtonStyle(disabled: isLoading))
                            .disabled(isLoading)

                            Button(isStatusLoading ? "刷新中…" : "刷新状态") {
                                Task { await loadStatus() }
                            }
                            .buttonStyle(EMSecondaryButtonStyle())
                            .disabled(isLoading || isStatusLoading)

                            if connectedEmail != nil {
                                NavigationLink {
                                    EmailTemplateFooterEditView(workspace: .crm)
                                } label: {
                                    Text("设置签名")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(EMSecondaryButtonStyle())
                                .disabled(isLoading)

                                Button("断开连接") {
                                    Task { await disconnect() }
                                }
                                .buttonStyle(EMDangerButtonStyle())
                                .disabled(isLoading)
                            }
                        }
                    }

                    EMCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("说明")
                                .font(.headline)
                                .foregroundStyle(EMTheme.ink)
                            Text("• 第一次连接会弹出 Google 授权页面（Internal 测试账号可用）。\n• 如需同步历史往来，我们会先同步最近一段时间（后续可调）。")
                                .font(.subheadline)
                                .foregroundStyle(EMTheme.ink2)

                            if connectedEmail != nil {
                                Divider().overlay(EMTheme.line)
                                Text(mailSettingsSummary)
                                    .font(.footnote)
                                    .foregroundStyle(EMTheme.ink2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Spacer(minLength: 20)
                }
                .padding(EMTheme.padding)
            }
        }
        .navigationTitle("Gmail")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadStatus()
            await loadMailSettings()
            if autoStartConnect, connectedEmail == nil {
                // 若未配置 OAuth，会在 service 里给出友好错误。
                await connectIfNeeded()
            }
        }
        .onAppear {
            Task { await loadMailSettings() }
        }
        .onTapGesture { hideKeyboard() }
    }

    private func loadStatus() async {
        isStatusLoading = true
        defer { isStatusLoading = false }
        errorMessage = nil
        do {
            let status = try await CRMGmailIntegrationService().status()
            connectedEmail = status.email
            gmailDisplayName = normalizedSenderDisplayName(status.displayName)
            if let email = status.email {
                onConnected?(email)
            }
            await loadMailSettings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func connect() async {
        await connectIfNeeded(force: true)
    }

    private func connectIfNeeded(force: Bool = false) async {
        if !force, connectedEmail != nil { return }
        hideKeyboard()
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil

        do {
            let status = try await CRMGmailIntegrationService().connectInteractive()
            connectedEmail = status.email
            if let email = status.email {
                onConnected?(email)
            }
            await loadMailSettings()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func disconnect() async {
        hideKeyboard()
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil

        do {
            try await CRMGmailIntegrationService().disconnect()
            connectedEmail = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMailSettings() async {
        do {
            mailSettings = try await settingsService.getSettings(workspace: .crm)
        } catch {
            // Keep Gmail screen available even if settings lookup fails.
        }
    }

    private var mailSettingsSummary: String {
        let sender = normalizedSenderDisplayName(gmailDisplayName)
            ?? normalizedSenderDisplayName(mailSettings?.fromName)
        let footerPlain = mailSettings?.footerText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if sender == nil && footerPlain.isEmpty {
            return "连接 Gmail 后会自动带入发件人姓名；签名可在这里设置。"
        }

        var parts: [String] = []
        if let sender {
            parts.append("发件人：\(sender)")
        }
        if !footerPlain.isEmpty {
            parts.append("签名已设置")
        }
        return parts.joined(separator: " · ")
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
        CRMGmailConnectView(autoStartConnect: false)
    }
}
