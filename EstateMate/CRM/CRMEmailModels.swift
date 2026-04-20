//
//  CRMEmailModels.swift
//  EstateMate
//
//  Created by OpenClaw on 2026-02-10.
//

import Foundation

enum CRMEmailDirection: String, Codable, CaseIterable, Hashable {
    case outbound
    case inbound

    var title: String {
        switch self {
        case .outbound: return "发出"
        case .inbound: return "收到"
        }
    }
}

enum CRMEmailDeliveryStatus: String, Codable, Hashable {
    case pending
    case sent
    case failed
}

struct CRMEmailLog: Codable, Identifiable, Hashable {
    let id: UUID
    let createdBy: UUID?
    let contactId: UUID

    var direction: CRMEmailDirection
    var subject: String
    var body: String
    var deliveryStatus: CRMEmailDeliveryStatus?
    var errorMessage: String?
    var providerMessageId: String?
    var sentAt: Date?
    var openedAt: Date?

    var createdAt: Date?
    var updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case createdBy = "created_by"
        case contactId = "contact_id"
        case direction
        case subject
        case body
        case deliveryStatus = "delivery_status"
        case errorMessage = "error_message"
        case providerMessageId = "provider_message_id"
        case sentAt = "sent_at"
        case openedAt = "opened_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct CRMEmailLogInsert: Encodable {
    let contactId: UUID
    let direction: CRMEmailDirection
    let subject: String
    let body: String
    let deliveryStatus: CRMEmailDeliveryStatus?
    let errorMessage: String?
    let sentAt: Date?

    enum CodingKeys: String, CodingKey {
        case contactId = "contact_id"
        case direction
        case subject
        case body
        case deliveryStatus = "delivery_status"
        case errorMessage = "error_message"
        case sentAt = "sent_at"
    }
}

struct CRMEmailLogUpdate: Encodable {
    let direction: CRMEmailDirection?
    let subject: String?
    let body: String?
    let deliveryStatus: CRMEmailDeliveryStatus?
    let errorMessage: String?
    let providerMessageId: String?
    let sentAt: Date?
    let openedAt: Date?

    enum CodingKeys: String, CodingKey {
        case direction
        case subject
        case body
        case deliveryStatus = "delivery_status"
        case errorMessage = "error_message"
        case providerMessageId = "provider_message_id"
        case sentAt = "sent_at"
        case openedAt = "opened_at"
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let direction { try c.encode(direction, forKey: .direction) }
        if let subject { try c.encode(subject, forKey: .subject) }
        if let body { try c.encode(body, forKey: .body) }
        if let deliveryStatus { try c.encode(deliveryStatus, forKey: .deliveryStatus) }
        if let errorMessage { try c.encode(errorMessage, forKey: .errorMessage) }
        if let providerMessageId { try c.encode(providerMessageId, forKey: .providerMessageId) }
        if let sentAt { try c.encode(sentAt, forKey: .sentAt) } else { try c.encodeNil(forKey: .sentAt) }
        if let openedAt { try c.encode(openedAt, forKey: .openedAt) }
    }
}
