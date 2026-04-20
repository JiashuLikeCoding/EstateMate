//
//  CRMContactsListView.swift
//  EstateMate
//
//  Created by OpenClaw on 2026-02-10.
//

import SwiftUI

struct CRMContactsListView: View {
    private struct ExportFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    struct ContactNavTarget: Identifiable, Equatable, Hashable {
        let id: UUID
    }

    @State private var searchText: String = ""

    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var contacts: [CRMContact] = []

    // Open (not-done) tasks grouped by contact.
    @State private var openTasksByContactId: [UUID: [CRMTask]] = [:]

    @State private var isSelecting = false
    @State private var selectedIds = Set<UUID>()

    @State private var showFilterSheet = false
    @State private var filter = ContactsFilter()
    @State private var participatedContactIds: Set<UUID>? = nil
    @State private var isFilterLoading = false
    @State private var filterErrorMessage: String?

    @State private var showDeleteConfirm = false
    @State private var showBulkEditSheet = false

    @State private var showBulkEmailSheet = false
    @State private var bulkEmailError: String? = nil
    @State private var exportErrorMessage: String?
    @State private var exportFile: ExportFile?

    @State private var navigateToContact: ContactNavTarget? = nil

    private let service = CRMService()
    private let tasksService = CRMTasksService()

    struct ContactsFilter: Equatable {
        var stage: CRMContactStage? = nil
        var source: CRMContactSource? = nil

        /// created_at range (inclusive)
        var createdFrom: Date? = nil
        var createdTo: Date? = nil

        /// event participation filter
        var participatedEventId: UUID? = nil

        var mustHaveEmail: Bool = false
        var mustHavePhone: Bool = false

        /// address filters
        var selectedInterestedAddresses: Set<String> = []
        var mustHaveAddress: Bool = false

        /// tag filters
        var selectedTags: Set<String> = []

        var isActive: Bool {
            stage != nil ||
            source != nil ||
            createdFrom != nil ||
            createdTo != nil ||
            participatedEventId != nil ||
            mustHaveEmail ||
            mustHavePhone ||
            mustHaveAddress ||
            !selectedInterestedAddresses.isEmpty ||
            !selectedTags.isEmpty
        }
    }

    var body: some View {
        EMScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerRow

                    searchRow

                    if filter.isActive || isFilterLoading || filterErrorMessage != nil {
                        filterStatusCard
                    }

                    if let errorMessage {
                        EMCard {
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(.red)
                        }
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

                    if !isLoading && filteredContacts.isEmpty {
                        EMCard {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "暂无客户" : "没有匹配的客户")
                                    .font(.headline)
                                Text("你可以先从活动策划的提交里转入客户（后续做），或手动新增。")
                                    .font(.caption)
                                    .foregroundStyle(EMTheme.ink2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    VStack(spacing: 10) {
                        ForEach(filteredContacts) { c in
                            if isSelecting {
                                EMCard {
                                    HStack(alignment: .top, spacing: 10) {
                                        Button {
                                            toggleSelect(c.id)
                                        } label: {
                                            Image(systemName: selectedIds.contains(c.id) ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(selectedIds.contains(c.id) ? EMTheme.accent : EMTheme.ink2)
                                                .font(.system(size: 18, weight: .semibold))
                                                .padding(.top, 2)
                                        }
                                        .buttonStyle(.plain)

                                        CRMContactCardContent(contact: c, tasks: openTasksByContactId[c.id] ?? [])
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        toggleSelect(c.id)
                                    }
                                }
                            } else {
                                EMCard {
                                    CRMContactCardContent(contact: c, tasks: openTasksByContactId[c.id] ?? [])
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    navigateToContact = ContactNavTarget(id: c.id)
                                }
                            }
                        }
                    }

                    Spacer(minLength: 20)
                }
                .padding(EMTheme.padding)
            }
        }
        .navigationTitle("客户")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $navigateToContact) { target in
            CRMContactDetailView(contactId: target.id)
        }
        .task {
            await reload()
        }
        .refreshable {
            await reload()
        }
        .sheet(isPresented: $showFilterSheet) {
            CRMContactsFilterSheet(filter: $filter, allTags: allTags, allInterestedAddresses: allInterestedAddresses) { eventId in
                Task { await loadParticipatedContactIds(for: eventId) }
            }
        }
        .confirmationDialog(
            "删除客户",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除已选（\(selectedIds.count)）", role: .destructive) {
                Task { await deleteSelected() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法恢复，请确认。")
        }
        .sheet(isPresented: $showBulkEditSheet) {
            CRMBulkEditContactsView(selectedCount: selectedIds.count) { patch in
                Task { await bulkEditSelected(patch) }
            }
        }
        .sheet(isPresented: $showBulkEmailSheet) {
            NavigationStack {
                CRMBulkEmailComposeView(
                    selectedContacts: bulkEmailSelectedContacts
                )
            }
        }
        .alert("群发邮件", isPresented: Binding(get: { bulkEmailError != nil }, set: { v in if !v { bulkEmailError = nil } })) {
            Button("好的", role: .cancel) {
                bulkEmailError = nil
            }
        } message: {
            Text(bulkEmailError ?? "")
        }
        .alert("导出 CSV", isPresented: Binding(get: { exportErrorMessage != nil }, set: { v in if !v { exportErrorMessage = nil } })) {
            Button("好的", role: .cancel) {
                exportErrorMessage = nil
            }
        } message: {
            Text(exportErrorMessage ?? "")
        }
        .sheet(item: $exportFile, onDismiss: {
            exportFile = nil
        }) { file in
            CRMContactsShareSheet(activityItems: [file.url])
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                bulkActionBar
            }
        }
        .onTapGesture {
            hideKeyboard()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("客户列表")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(EMTheme.ink)
                Text("搜索、查看与编辑")
                    .font(.caption)
                    .foregroundStyle(EMTheme.ink2)
            }

            Spacer(minLength: 8)

            HStack(spacing: 12) {
                Button {
                    showFilterSheet = true
                } label: {
                    Text(filter.isActive ? "筛选中" : "筛选")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(filter.isActive ? EMTheme.accent : EMTheme.ink)
                }

                Button {
                    exportContactsToCSV()
                } label: {
                    Text("导出 CSV")
                        .font(.subheadline.weight(.semibold))
                }

                Button {
                    withAnimation(.snappy) {
                        isSelecting.toggle()
                        if !isSelecting { selectedIds = [] }
                    }
                } label: {
                    Text(isSelecting ? "完成" : "选择")
                        .font(.subheadline.weight(.semibold))
                }

                Button {
                    // If not selecting, entering selecting mode means "pick recipients".
                    if !isSelecting {
                        withAnimation(.snappy) {
                            isSelecting = true
                            selectedIds = []
                        }
                        return
                    }

                    // Already selecting: open bulk composer (1+ recipients).
                    if selectedIds.isEmpty {
                        bulkEmailError = "请先选择至少 1 个客户"
                        return
                    }

                    showBulkEmailSheet = true
                } label: {
                    Image(systemName: "envelope")
                }

                NavigationLink {
                    CRMAIContactImportView()
                } label: {
                    Image(systemName: "sparkles")
                }
                .disabled(isSelecting)

                NavigationLink {
                    CRMContactEditView(mode: .create)
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(isSelecting)
            }
            .foregroundStyle(EMTheme.ink)
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    private var searchRow: some View {
        EMCard {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(EMTheme.ink2)

                TextField("搜索姓名/标签/地址", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { hideKeyboard() }

                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        searchText = ""
                        hideKeyboard()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(EMTheme.ink2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var filterStatusCard: some View {
        EMCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("筛选条件")
                        .font(.headline)
                        .foregroundStyle(EMTheme.ink)

                    Spacer()

                    if isFilterLoading {
                        HStack(spacing: 6) {
                            ProgressView()
                                .scaleEffect(0.8)
                            Text("筛选中…")
                                .font(.footnote)
                                .foregroundStyle(EMTheme.ink2)
                        }
                    } else {
                        Text(filter.isActive ? "已启用" : "未启用")
                            .font(.footnote)
                            .foregroundStyle(EMTheme.ink2)
                    }
                }

                if let filterErrorMessage {
                    Text(filterErrorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                if filter.isActive {
                    Text(filterSummaryText)
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                } else {
                    Text("先按条件缩小客户范围，再进行选择、群发、修改或删除。")
                        .font(.footnote)
                        .foregroundStyle(EMTheme.ink2)
                }

                HStack(spacing: 10) {
                    Button("设置筛选") {
                        showFilterSheet = true
                    }
                    .buttonStyle(EMSecondaryButtonStyle())

                    if filter.isActive {
                        Button("清空筛选") {
                            filter = .init()
                            participatedContactIds = nil
                            filterErrorMessage = nil
                        }
                        .buttonStyle(EMSecondaryButtonStyle())
                    }
                }
            }
        }
    }

    private var filteredContacts: [CRMContact] {
        let base = contacts.filter(matchesSelectionFilter)

        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }

        return base.filter { c in
            let hay = [
                c.fullName,
                c.phone,
                c.email,
                c.address,
                c.notes,
                (c.tags ?? []).joined(separator: " ")
            ].joined(separator: " ")

            return hay.localizedCaseInsensitiveContains(q)
        }
    }

    private var allTags: [String] {
        let set = Set(contacts.flatMap { $0.tags ?? [] })
        return set.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var allInterestedAddresses: [String] {
        let set = Set(contacts.flatMap { splitInterestedAddresses($0.address) })
        return set.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var bulkEmailSelectedContacts: [CRMContact] {
        contacts.filter { selectedIds.contains($0.id) }
    }

    private var exportableContacts: [CRMContact] {
        if isSelecting {
            return filteredContacts.filter { selectedIds.contains($0.id) }
        }
        return filteredContacts
    }

    private var filteredIds: Set<UUID> {
        Set(filteredContacts.map { $0.id })
    }

    private var isAllFilteredSelected: Bool {
        !filteredIds.isEmpty && selectedIds.isSuperset(of: filteredIds)
    }

    private var filterSummaryText: String {
        var parts: [String] = []

        if let stage = filter.stage {
            parts.append("阶段：\(stage.displayName)")
        }
        if let source = filter.source {
            parts.append("来源：\(source.displayName)")
        }
        if let from = filter.createdFrom {
            parts.append("开始：\(CRMDate.shortDate.string(from: from))")
        }
        if let to = filter.createdTo {
            parts.append("结束：\(CRMDate.shortDate.string(from: to))")
        }
        if filter.participatedEventId != nil {
            parts.append("参与活动")
        }
        if filter.mustHaveEmail {
            parts.append("有邮箱")
        }
        if filter.mustHavePhone {
            parts.append("有电话")
        }
        if filter.mustHaveAddress {
            parts.append("有地址")
        }
        if !filter.selectedInterestedAddresses.isEmpty {
            parts.append("地址：\(filter.selectedInterestedAddresses.sorted().joined(separator: "、"))")
        }

        if !filter.selectedTags.isEmpty {
            parts.append("标签：\(filter.selectedTags.sorted().joined(separator: "、"))")
        }

        if parts.isEmpty {
            return "未设置筛选条件"
        }
        return parts.joined(separator: " · ")
    }

    private var bulkActionBar: some View {
        EMCard {
            HStack(spacing: 10) {
                Button {
                    // toggle all for current filter result
                    if isAllFilteredSelected {
                        selectedIds.subtract(filteredIds)
                    } else {
                        selectedIds.formUnion(filteredIds)
                    }
                } label: {
                    Text(isAllFilteredSelected ? "取消全选" : "全选当前")
                }
                .buttonStyle(EMSecondaryButtonStyle())

                Text("已选 \(selectedIds.count) 位")
                    .font(.footnote)
                    .foregroundStyle(EMTheme.ink2)

                Spacer()

                Button {
                    showBulkEmailSheet = true
                } label: {
                    Text("群发")
                }
                .buttonStyle(EMSecondaryButtonStyle())
                .disabled(selectedIds.isEmpty)

                Button {
                    showBulkEditSheet = true
                } label: {
                    Text("修改")
                }
                .buttonStyle(EMSecondaryButtonStyle())
                .disabled(selectedIds.isEmpty)

                Button {
                    exportContactsToCSV()
                } label: {
                    Text("导出")
                }
                .buttonStyle(EMSecondaryButtonStyle())
                .disabled(selectedIds.isEmpty)

                Button {
                    showDeleteConfirm = true
                } label: {
                    Text("删除")
                }
                .buttonStyle(EMPrimaryButtonStyle(disabled: selectedIds.isEmpty))
                .disabled(selectedIds.isEmpty)
            }
        }
        .padding(.horizontal, EMTheme.padding)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(EMTheme.paper)
    }

    private func toggleSelect(_ id: UUID) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    private func matchesSelectionFilter(_ contact: CRMContact) -> Bool {
        guard filter.isActive else { return true }

        if let stage = filter.stage, contact.stage != stage {
            return false
        }

        if let source = filter.source, contact.source != source {
            return false
        }

        if let createdFrom = filter.createdFrom, contact.createdAt < createdFrom.startOfDay {
            return false
        }

        if let createdTo = filter.createdTo, contact.createdAt > createdTo.endOfDay {
            return false
        }

        if filter.mustHaveEmail, contact.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }

        if filter.mustHavePhone, contact.phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }

        let address = contact.address.trimmingCharacters(in: .whitespacesAndNewlines)
        if filter.mustHaveAddress, address.isEmpty {
            return false
        }
        if !filter.selectedInterestedAddresses.isEmpty {
            let addresses = Set(splitInterestedAddresses(contact.address).map { $0.lowercased() })
            let selectedAddresses = Set(filter.selectedInterestedAddresses.map { $0.lowercased() })
            if addresses.isDisjoint(with: selectedAddresses) {
                return false
            }
        }

        let tags = contact.tags ?? []
        let normalizedTags = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        if !filter.selectedTags.isEmpty {
            let selectedTagsLower = Set(filter.selectedTags.map { $0.lowercased() })
            let contactTagsLower = Set(normalizedTags.map { $0.lowercased() })
            if !selectedTagsLower.isSubset(of: contactTagsLower) {
                return false
            }
        }

        if filter.participatedEventId != nil {
            guard let participatedContactIds else { return false }
            if !participatedContactIds.contains(contact.id) {
                return false
            }
        }

        return true
    }

    private func loadParticipatedContactIds(for eventId: UUID?) async {
        filterErrorMessage = nil

        guard let eventId else {
            participatedContactIds = nil
            return
        }

        isFilterLoading = true
        defer { isFilterLoading = false }

        do {
            participatedContactIds = try await service.listContactIdsParticipated(eventId: eventId)
        } catch {
            participatedContactIds = []
            filterErrorMessage = "活动筛选加载失败：\(error.localizedDescription)"
        }
    }

    private func deleteSelected() async {
        hideKeyboard()
        let ids = Array(selectedIds)
        guard !ids.isEmpty else { return }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            for id in ids {
                try await service.deleteContact(id: id)
            }
            selectedIds = []
            isSelecting = false
            await reload()
        } catch {
            errorMessage = "删除失败：\(error.localizedDescription)"
        }
    }

    private func bulkEditSelected(_ patch: CRMBulkEditContactsView.Patch) async {
        hideKeyboard()
        let ids = Array(selectedIds)
        guard !ids.isEmpty else { return }

        let newTag = patch.addTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let appendNote = patch.appendToNotes.trimmingCharacters(in: .whitespacesAndNewlines)

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            for id in ids {
                guard let existing = contacts.first(where: { $0.id == id }) else { continue }

                var mergedTags = existing.tags ?? []
                if !newTag.isEmpty, !mergedTags.contains(newTag) {
                    mergedTags.append(newTag)
                }

                var notes = existing.notes
                if !appendNote.isEmpty {
                    if notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        notes = appendNote
                    } else {
                        notes += "\n" + appendNote
                    }
                }

                _ = try await service.updateContact(
                    id: id,
                    patch: CRMContactUpdate(
                        fullName: nil,
                        phone: nil,
                        email: nil,
                        notes: notes == existing.notes ? nil : notes,
                        tags: mergedTags == (existing.tags ?? []) ? nil : mergedTags,
                        stage: patch.stage,
                        source: patch.source,
                        lastContactedAt: nil
                    )
                )
            }

            selectedIds = []
            isSelecting = false
            await reload()
        } catch {
            errorMessage = "批量修改失败：\(error.localizedDescription)"
        }
    }

    private func reload() async {
        hideKeyboard()
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            async let contactsTask = service.listContacts()
            async let tasksTask = tasksService.listTasks(includeDone: false)

            contacts = try await contactsTask

            let tasks = (try? await tasksTask) ?? []
            var byId: [UUID: [CRMTask]] = [:]
            for t in tasks {
                guard let cid = t.contactId else { continue }
                byId[cid, default: []].append(t)
            }
            openTasksByContactId = byId
        } catch {
            errorMessage = "加载失败：\(error.localizedDescription)"
        }
    }

    private func exportContactsToCSV() {
        hideKeyboard()

        let rows = exportableContacts
        guard !rows.isEmpty else {
            exportErrorMessage = isSelecting ? "请先选择至少 1 位客户再导出。" : "当前没有可导出的客户。"
            return
        }

        let header = ["姓名", "邮箱", "电话", "感兴趣的房源", "标签", "备注", "阶段", "来源"]
        let csvRows = rows.map { contact in
            [
                contact.fullName.trimmingCharacters(in: .whitespacesAndNewlines),
                contact.email.trimmingCharacters(in: .whitespacesAndNewlines),
                contact.phone.trimmingCharacters(in: .whitespacesAndNewlines),
                splitInterestedAddresses(contact.address).joined(separator: " | "),
                (contact.tags ?? []).joined(separator: " | "),
                contact.notes.trimmingCharacters(in: .whitespacesAndNewlines),
                contact.stage.displayName,
                contact.source.displayName
            ]
        }

        let csv = ([header] + csvRows)
            .map { row in row.map(csvEscaped).joined(separator: ",") }
            .joined(separator: "\r\n")

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let filename = "contacts-export-\(formatter.string(from: Date())).csv"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)

        do {
            try ("\u{FEFF}" + csv).write(to: url, atomically: true, encoding: .utf8)
            exportFile = ExportFile(url: url)
        } catch {
            exportErrorMessage = "导出失败：\(error.localizedDescription)"
        }
    }
}

private struct CRMContactsFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: CRMContactsListView.ContactsFilter
    let allTags: [String]
    let allInterestedAddresses: [String]
    let onChangeParticipatedEvent: (_ eventId: UUID?) -> Void

    var body: some View {
        NavigationStack {
            EMScreen {
                List {
                    Section("选择筛选方式") {
                        NavigationLink {
                            CRMContactsDateFilterDetailView(filter: $filter)
                        } label: {
                            filterEntryRow(title: "添加时间", summary: dateSummaryText)
                        }

                        NavigationLink {
                            CRMContactsEventFilterDetailView(
                                selectedEventId: $filter.participatedEventId,
                                onChangeParticipatedEvent: onChangeParticipatedEvent
                            )
                        } label: {
                            filterEntryRow(title: "参与的活动", summary: filter.participatedEventId == nil ? "未设置" : "已选择")
                        }

                        NavigationLink {
                            CRMContactsStageFilterDetailView(selectedStage: $filter.stage)
                        } label: {
                            filterEntryRow(title: "阶段", summary: filter.stage?.displayName ?? "未设置")
                        }

                        NavigationLink {
                            CRMContactsSourceFilterDetailView(selectedSource: $filter.source)
                        } label: {
                            filterEntryRow(title: "来源", summary: filter.source?.displayName ?? "未设置")
                        }

                        NavigationLink {
                            CRMContactsInterestedAddressFilterDetailView(
                                selectedAddresses: $filter.selectedInterestedAddresses,
                                allInterestedAddresses: allInterestedAddresses
                            )
                        } label: {
                            filterEntryRow(title: "感兴趣的地址", summary: addressSummaryText)
                        }

                        NavigationLink {
                            CRMContactsTagFilterDetailView(filter: $filter, allTags: allTags)
                        } label: {
                            filterEntryRow(title: "标签", summary: tagSummaryText)
                        }

                        NavigationLink {
                            CRMContactsConditionFilterDetailView(filter: $filter)
                        } label: {
                            filterEntryRow(title: "其他条件", summary: conditionSummaryText)
                        }
                    }

                    Section {
                        Button("清空所有筛选") {
                            filter = .init()
                            onChangeParticipatedEvent(nil)
                        }
                        .foregroundStyle(.red)
                    }
                }
                .scrollContentBackground(.hidden)
                .background(EMTheme.paper)
            }
            .navigationTitle("筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func filterEntryRow(title: String, summary: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(summary)
                .foregroundStyle(EMTheme.ink2)
                .lineLimit(1)
        }
    }

    private var dateSummaryText: String {
        var parts: [String] = []
        if let from = filter.createdFrom {
            parts.append("从 \(CRMDate.shortDate.string(from: from))")
        }
        if let to = filter.createdTo {
            parts.append("到 \(CRMDate.shortDate.string(from: to))")
        }
        return parts.isEmpty ? "未设置" : parts.joined(separator: " ")
    }

    private var addressSummaryText: String {
        if filter.selectedInterestedAddresses.isEmpty {
            return "未设置"
        }
        return "已选 \(filter.selectedInterestedAddresses.count) 个"
    }

    private var tagSummaryText: String {
        if !filter.selectedTags.isEmpty {
            return "已选 \(filter.selectedTags.count) 个"
        }
        return "未设置"
    }

    private var conditionSummaryText: String {
        var parts: [String] = []
        if filter.mustHaveEmail { parts.append("有邮箱") }
        if filter.mustHavePhone { parts.append("有电话") }
        if filter.mustHaveAddress { parts.append("有地址") }
        return parts.isEmpty ? "未设置" : parts.joined(separator: " · ")
    }
}

private struct CRMContactsDateFilterDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: CRMContactsListView.ContactsFilter

    var body: some View {
        List {
            Section("开始日期") {
                DatePicker(
                    "开始日期",
                    selection: Binding(get: {
                        filter.createdFrom ?? Date()
                    }, set: { v in
                        filter.createdFrom = v
                    }),
                    displayedComponents: .date
                )
                .opacity(filter.createdFrom == nil ? 0.45 : 1)

                Button(filter.createdFrom == nil ? "设置开始日期" : "清除开始日期") {
                    if filter.createdFrom == nil {
                        filter.createdFrom = Date()
                    } else {
                        filter.createdFrom = nil
                    }
                }
                .foregroundStyle(EMTheme.ink2)
            }

            Section("结束日期") {
                DatePicker(
                    "结束日期",
                    selection: Binding(get: {
                        filter.createdTo ?? Date()
                    }, set: { v in
                        filter.createdTo = v
                    }),
                    displayedComponents: .date
                )
                .opacity(filter.createdTo == nil ? 0.45 : 1)

                Button(filter.createdTo == nil ? "设置结束日期" : "清除结束日期") {
                    if filter.createdTo == nil {
                        filter.createdTo = Date()
                    } else {
                        filter.createdTo = nil
                    }
                }
                .foregroundStyle(EMTheme.ink2)
            }

            Section("快捷设置") {
                Button("最近 7 天") {
                    filter.createdFrom = Calendar.current.date(byAdding: .day, value: -7, to: Date())
                    filter.createdTo = Date()
                }
                .foregroundStyle(EMTheme.ink2)

                Button("最近 30 天") {
                    filter.createdFrom = Calendar.current.date(byAdding: .day, value: -30, to: Date())
                    filter.createdTo = Date()
                }
                .foregroundStyle(EMTheme.ink2)
            }
        }
        .scrollContentBackground(.hidden)
        .background(EMTheme.paper)
        .navigationTitle("添加时间")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }
}

private struct CRMContactsEventFilterDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedEventId: UUID?
    let onChangeParticipatedEvent: (_ eventId: UUID?) -> Void

    @State private var showEventPicker = false

    var body: some View {
        List {
            Section {
                Button {
                    showEventPicker = true
                } label: {
                    HStack {
                        Text("选择活动")
                        Spacer()
                        Text(selectedEventId == nil ? "不限制" : "已选择")
                            .foregroundStyle(EMTheme.ink2)
                    }
                }

                if selectedEventId != nil {
                    Button("清除活动筛选") {
                        selectedEventId = nil
                        onChangeParticipatedEvent(nil)
                    }
                    .foregroundStyle(EMTheme.ink2)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(EMTheme.paper)
        .navigationTitle("参与的活动")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
        .sheet(isPresented: $showEventPicker) {
            CRMContactsEventPickerView(currentEventId: selectedEventId) { ev in
                selectedEventId = ev?.id
                onChangeParticipatedEvent(ev?.id)
            }
        }
    }
}

private struct CRMContactsStageFilterDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedStage: CRMContactStage?

    var body: some View {
        List {
            Button {
                selectedStage = nil
            } label: {
                HStack {
                    Text("（不限制）")
                    Spacer()
                    if selectedStage == nil {
                        Image(systemName: "checkmark")
                            .foregroundStyle(EMTheme.accent)
                    }
                }
            }

            Section("阶段") {
                ForEach(CRMContactStage.allCases, id: \.self) { stage in
                    Button {
                        selectedStage = stage
                    } label: {
                        HStack {
                            Text(stage.displayName)
                            Spacer()
                            if selectedStage == stage {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(EMTheme.accent)
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(EMTheme.paper)
        .navigationTitle("阶段")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }
}

private struct CRMContactsSourceFilterDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedSource: CRMContactSource?

    var body: some View {
        List {
            Button {
                selectedSource = nil
            } label: {
                HStack {
                    Text("（不限制）")
                    Spacer()
                    if selectedSource == nil {
                        Image(systemName: "checkmark")
                            .foregroundStyle(EMTheme.accent)
                    }
                }
            }

            Section("来源") {
                ForEach(CRMContactSource.allCases, id: \.self) { source in
                    Button {
                        selectedSource = source
                    } label: {
                        HStack {
                            Text(source.displayName)
                            Spacer()
                            if selectedSource == source {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(EMTheme.accent)
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(EMTheme.paper)
        .navigationTitle("来源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }
}

private struct CRMContactsInterestedAddressFilterDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedAddresses: Set<String>
    let allInterestedAddresses: [String]

    var body: some View {
        List {
            if allInterestedAddresses.isEmpty {
                Text("当前客户里还没有可选的感兴趣地址。")
                    .foregroundStyle(EMTheme.ink2)
            } else {
                Section("感兴趣的地址") {
                    ForEach(allInterestedAddresses, id: \.self) { address in
                        Button {
                            if selectedAddresses.contains(address) {
                                selectedAddresses.remove(address)
                            } else {
                                selectedAddresses.insert(address)
                            }
                        } label: {
                            HStack {
                                Text(address)
                                Spacer()
                                if selectedAddresses.contains(address) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(EMTheme.accent)
                                }
                            }
                        }
                    }
                }
            }

            if !selectedAddresses.isEmpty {
                Section {
                    Button("清除已选地址") {
                        selectedAddresses.removeAll()
                    }
                    .foregroundStyle(EMTheme.ink2)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(EMTheme.paper)
        .navigationTitle("感兴趣的地址")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }
}

private struct CRMContactsTagFilterDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: CRMContactsListView.ContactsFilter
    let allTags: [String]

    var body: some View {
        List {
            Section("选择标签") {
                if allTags.isEmpty {
                    Text("当前没有可选标签。")
                        .foregroundStyle(EMTheme.ink2)
                } else {
                    NavigationLink {
                        CRMContactsTagsPickerView(allTags: allTags, selected: $filter.selectedTags)
                    } label: {
                        HStack {
                            Text("选择标签")
                            Spacer()
                            Text(filter.selectedTags.isEmpty ? "不限" : "已选 \(filter.selectedTags.count)")
                                .foregroundStyle(EMTheme.ink2)
                        }
                    }
                }
            }

            if !filter.selectedTags.isEmpty {
                Section {
                    Button("清除已选标签") {
                        filter.selectedTags.removeAll()
                    }
                    .foregroundStyle(EMTheme.ink2)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(EMTheme.paper)
        .navigationTitle("标签")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }
}

private struct CRMContactsConditionFilterDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: CRMContactsListView.ContactsFilter

    var body: some View {
        List {
            Section("条件") {
                Toggle("必须有邮箱", isOn: $filter.mustHaveEmail)
                Toggle("必须有电话", isOn: $filter.mustHavePhone)
                Toggle("必须有感兴趣地址", isOn: $filter.mustHaveAddress)
            }
        }
        .scrollContentBackground(.hidden)
        .background(EMTheme.paper)
        .navigationTitle("其他条件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }
}

private struct CRMContactsTagsPickerView: View {
    @Environment(\.dismiss) private var dismiss
    let allTags: [String]
    @Binding var selected: Set<String>

    var body: some View {
        List {
            ForEach(allTags, id: \.self) { t in
                Button {
                    if selected.contains(t) {
                        selected.remove(t)
                    } else {
                        selected.insert(t)
                    }
                } label: {
                    HStack {
                        Text(t)
                        Spacer()
                        if selected.contains(t) {
                            Image(systemName: "checkmark")
                                .foregroundStyle(EMTheme.accent)
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(EMTheme.paper)
        .navigationTitle("选择标签")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }
}

private extension Date {
    var startOfDay: Date {
        Calendar.current.startOfDay(for: self)
    }

    var endOfDay: Date {
        let start = Calendar.current.startOfDay(for: self)
        return Calendar.current.date(byAdding: .day, value: 1, to: start)?.addingTimeInterval(-1) ?? self
    }
}

private struct CRMContactCardContent: View {
    let contact: CRMContact
    let tasks: [CRMTask]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(contact.fullName.isEmpty ? "（未命名）" : contact.fullName)
                    .font(.headline)
                    .foregroundStyle(EMTheme.ink)

                EMChip(text: contact.stage.displayName, isOn: true)

                Spacer()
                Text(CRMDate.shortDateTime.string(from: contact.updatedAt))
                    .font(.caption2)
                    .foregroundStyle(EMTheme.ink2)
            }

            if !contact.phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("电话：\(contact.phone)")
                    .font(.caption2)
                    .foregroundStyle(EMTheme.ink2)
            }

            if !contact.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("邮箱：\(contact.email)")
                    .font(.caption2)
                    .foregroundStyle(EMTheme.ink2)
            }

            if let dt = contact.lastContactedAt {
                Text("最近联系：\(CRMDate.shortDate.string(from: dt))")
                    .font(.caption2)
                    .foregroundStyle(EMTheme.ink2)
            }

            let notes = contact.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty {
                Text("备注：\(notes)")
                    .font(.caption2)
                    .foregroundStyle(EMTheme.ink2)
                    .lineLimit(2)
            }

            let addresses = splitInterestedAddresses(contact.address)
            if !addresses.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("感兴趣的地址：")
                        .font(.caption2)
                        .foregroundStyle(EMTheme.ink2)
                    FlowLayout(maxPerRow: 3, spacing: 8) {
                        ForEach(addresses, id: \.self) { a in
                            EMChip(text: a, isOn: false)
                        }
                    }
                }
            }

            if let tags = contact.tags, !tags.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("标签：")
                        .font(.caption2)
                        .foregroundStyle(EMTheme.ink2)
                    FlowLayout(maxPerRow: 99, spacing: 8) {
                        ForEach(tags, id: \.self) { t in
                            EMChip(text: t, isOn: true)
                        }
                    }
                }
            }

            let open = tasks.filter { !$0.isDone }
            if !open.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("代办：")
                        .font(.caption2)
                        .foregroundStyle(EMTheme.ink2)

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(open.prefix(2)).indices, id: \.self) { idx in
                            let t = open[idx]
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("•")
                                    .font(.caption2)
                                    .foregroundStyle(EMTheme.ink2)

                                Text(t.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "（未命名任务）" : t.title)
                                    .font(.caption2)
                                    .foregroundStyle(EMTheme.ink)
                                    .lineLimit(1)

                                if let due = t.dueAt {
                                    Text(due.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption2)
                                        .foregroundStyle(EMTheme.ink2)
                                }

                                Spacer(minLength: 0)
                            }
                        }

                        if open.count > 2 {
                            Text("还有 \(open.count - 2) 条…")
                                .font(.caption2)
                                .foregroundStyle(EMTheme.ink2)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

enum CRMDate {
    static let shortDateTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = .current
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = .current
        f.dateStyle = .short
        f.timeStyle = .none
        return f
    }()
}

private func splitInterestedAddresses(_ raw: String) -> [String] {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return [] }

    // 不用逗号拆分（地址里常见逗号）。
    let normalized = s
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
        .replacingOccurrences(of: ";", with: "\n")
        .replacingOccurrences(of: "；", with: "\n")
        .replacingOccurrences(of: "|", with: "\n")
        .replacingOccurrences(of: "、", with: "\n")

    return normalized
        .split(separator: "\n")
        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
}

private func csvEscaped(_ value: String) -> String {
    let normalized = value
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
    let escaped = normalized.replacingOccurrences(of: "\"", with: "\"\"")
    return "\"\(escaped)\""
}

private struct CRMContactsShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

#Preview {
    NavigationStack {
        CRMContactsListView()
    }
}
