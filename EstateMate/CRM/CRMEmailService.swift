//
//  CRMEmailService.swift
//  EstateMate
//
//  Created by OpenClaw on 2026-02-10.
//

import Foundation
import Supabase

@MainActor
final class CRMEmailService {
    private let client = SupabaseClientProvider.client
    
    private struct ReconcileDeliveryResponse: Decodable {
        let ok: Bool
        let scanned: Int?
        let updated: Int?
    }

    private func invokeFunctionWithTimeout<T: Decodable>(
        _ name: String,
        body: some Encodable,
        timeoutSeconds: UInt64 = 12
    ) async throws -> T {
        func invokeOnce(accessToken: String) async throws -> T {
            client.functions.setAuth(token: accessToken)

            let headers = [
                "apikey": SupabaseClientProvider.anonKey,
                "x-api-key": SupabaseClientProvider.anonKey
            ]

            return try await withThrowingTaskGroup(of: T.self) { group in
                group.addTask {
                    try await self.client.functions.invoke(name, options: .init(headers: headers, body: body))
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                    throw EMError.message("请求超时（Supabase Function：\(name)）。")
                }

                do {
                    let first = try await group.next()!
                    group.cancelAll()
                    return first
                } catch {
                    group.cancelAll()
                    throw error
                }
            }
        }

        do {
            let session = try await client.auth.session
            return try await invokeOnce(accessToken: session.accessToken)
        } catch {
            if let e = error as? FunctionsError {
                switch e {
                case let .httpError(code, data):
                    if code == 401 {
                        _ = try await client.auth.refreshSession()
                        let session = try await client.auth.session
                        return try await invokeOnce(accessToken: session.accessToken)
                    }
                    let serverBody = String(data: data, encoding: .utf8) ?? ""
                    if !serverBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw EMError.message(serverBody)
                    }
                default:
                    break
                }
            }
            throw error
        }
    }

    func listLogs(contactId: UUID) async throws -> [CRMEmailLog] {
        try await client
            .from("crm_email_logs")
            .select()
            .eq("contact_id", value: contactId.uuidString)
            .order("sent_at", ascending: false, nullsFirst: false)
            .order("updated_at", ascending: false)
            .execute()
            .value
    }

    func createLog(_ insert: CRMEmailLogInsert) async throws -> CRMEmailLog {
        try await client
            .from("crm_email_logs")
            .insert(insert)
            .select()
            .single()
            .execute()
            .value
    }

    func updateLog(id: UUID, patch: CRMEmailLogUpdate) async throws -> CRMEmailLog {
        try await client
            .from("crm_email_logs")
            .update(patch)
            .eq("id", value: id.uuidString)
            .select()
            .single()
            .execute()
            .value
    }

    func deleteLog(id: UUID) async throws {
        _ = try await client
            .from("crm_email_logs")
            .delete()
            .eq("id", value: id.uuidString)
            .execute()
    }

    func reconcileDeliveryStatuses(contactId: UUID?) async {
        struct Body: Encodable {
            let contactId: String?
        }

        do {
            _ = try await invokeFunctionWithTimeout(
                "crm_email_reconcile_delivery",
                body: Body(contactId: contactId?.uuidString)
            ) as ReconcileDeliveryResponse
        } catch {
            print("[CRMEmail] reconcile delivery failed: \(error)")
        }
    }
}
