import SwiftUI

struct GlossaryScreen: View {
    var body: some View {
        GlossaryView(novel: nil)
    }
}

struct GlossaryView: View {
    let novel: Novel?
    var chapter: Chapter?

    @Environment(AppEnvironment.self) private var app
    @State private var searchText = ""
    @State private var scopeFilter: GlossaryScope?
    @State private var editingTerm: GlossaryTerm?
    @State private var isAddingTerm = false
    @State private var isPresentingAutoBuilder = false
    @State private var pendingDelete: GlossaryTerm?
    @State private var showDuplicatesOnly = false
    @State private var availableWidth: CGFloat = 900

    init(novel: Novel?, chapter: Chapter? = nil) {
        self.novel = novel
        self.chapter = chapter
    }

    private var allScopedTerms: [GlossaryTerm] {
        app.glossary.terms(for: novel?.code, scope: scopeFilter)
    }

    private var duplicatedSources: Set<String> {
        let counts = Dictionary(grouping: allScopedTerms, by: { $0.source.lowercased() })
        return Set(counts.filter { $0.value.count > 1 }.keys)
    }

    private var visibleTerms: [GlossaryTerm] {
        var terms = allScopedTerms
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            terms = terms.filter {
                $0.source.localizedCaseInsensitiveContains(trimmed)
                    || $0.target.localizedCaseInsensitiveContains(trimmed)
                    || $0.note.localizedCaseInsensitiveContains(trimmed)
            }
        }
        if showDuplicatesOnly {
            terms = terms.filter { duplicatedSources.contains($0.source.lowercased()) }
        }
        return terms
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PaperSearchField(text: $searchText, prompt: "搜索术语")
                actionBar
                scopeSummary
                if visibleTerms.isEmpty {
                    emptyState
                } else {
                    termsList
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .pageBottomInset()
            .contentColumn(maxWidth: min(1_000, max(820, availableWidth - 96)))
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .bambooCorner()
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            availableWidth = width
        }
        .navigationTitle(novel == nil ? "公共术语表" : "本书术语")
        .mastheadTitle(novel == nil ? nil : "本书术语表")
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-autoGlossary") {
                isPresentingAutoBuilder = true
                return
            }
            guard ProcessInfo.processInfo.arguments.contains("-editGlossaryTerm"),
                  editingTerm == nil else { return }
            editingTerm = app.glossary.terms(for: novel?.code).first
        }
        #endif
        #if os(iOS)
        .inlineNavigationTitle()
        #endif
        .sheet(item: $editingTerm) { term in
            GlossaryTermEditor(term: term, defaultNovelCode: novel?.code) { updated in
                app.glossary.update(updated)
            }
            .environment(app)
        }
        .sheet(isPresented: $isAddingTerm) {
            GlossaryTermEditor(
                term: GlossaryTerm(novelCode: novel?.code, source: ""),
                defaultNovelCode: novel?.code,
                isNew: true
            ) { newTerm in
                app.glossary.add(newTerm)
            }
            .environment(app)
        }
        .sheet(isPresented: $isPresentingAutoBuilder) {
            AutoGlossarySheet(novel: novel, chapter: chapter)
                .environment(app)
        }
        .confirmationDialog("删除术语？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let term = pendingDelete {
                    app.glossary.delete(term.id)
                    app.showToast("术语已删除", symbol: "trash")
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(pendingDelete.map { "将删除「\($0.source)」。此操作无法撤销。" } ?? "")
        }
    }

    private var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) {
                if novel != nil {
                    Button {
                        isPresentingAutoBuilder = true
                    } label: {
                        Label("自动构建本书术语", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }

                addTermButton

                Spacer()
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 8) {
                addTermButton
                if novel != nil {
                    Menu {
                        Button {
                            isPresentingAutoBuilder = true
                        } label: {
                            Label("自动构建本书术语", systemImage: "wand.and.stars")
                        }
                    } label: {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.vermilion)
                            .frame(width: 36, height: 36)
                            .background(Capsule().fill(Palette.surface))
                    }
                    .iconMenuStyle()
                    .help("自动构建本书术语")
                }
                Spacer(minLength: 4)
            }
        }
    }

    private var addTermButton: some View {
        Button {
            isAddingTerm = true
        } label: {
            Label(novel == nil ? "添加公共术语" : "添加本书术语", systemImage: "plus")
        }
        .buttonStyle(SecondaryButtonStyle())
    }

    @ViewBuilder
    private var scopeSummary: some View {
        if let novel {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    scopePicker
                    if !duplicatedSources.isEmpty {
                        duplicateButton
                    }
                    Spacer(minLength: 8)
                    termCountLabel
                }
                .fixedSize(horizontal: true, vertical: true)

                VStack(alignment: .leading, spacing: 8) {
                    scopePicker
                    HStack(spacing: 10) {
                        if !duplicatedSources.isEmpty {
                            duplicateButton
                        }
                        Spacer(minLength: 4)
                        termCountLabel
                    }
                }
            }
        }
    }

    private var scopePicker: some View {
        PaperSegmentedControl(
            selection: $scopeFilter,
            options: [
                (title: "全部", value: GlossaryScope?.none),
                (title: "本书私有", value: GlossaryScope?.some(.book)),
                (title: "公共", value: GlossaryScope?.some(.global)),
            ]
        )
        .frame(maxWidth: 320)
    }

    private var duplicateButton: some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) {
                showDuplicatesOnly.toggle()
            }
        } label: {
            Label(
                showDuplicatesOnly ? "只看重复" : "\(duplicatedSources.count) 个重复",
                systemImage: showDuplicatesOnly ? "line.3.horizontal.decrease.circle.fill" : "exclamationmark.circle"
            )
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.gold)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(Capsule().fill(Palette.gold.opacity(showDuplicatesOnly ? 0.16 : 0.08)))
            .overlay(Capsule().stroke(Palette.gold.opacity(showDuplicatesOnly ? 0.28 : 0), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .macHoverRow(cornerRadius: 13)
        .accessibilityLabel("只看重复术语")
    }

    private var termCountLabel: some View {
        Text("\(visibleTerms.count) 条术语")
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(Palette.inkTertiary)
            .lineLimit(1)
    }

    private var termsList: some View {
        // Computed once per body, not once per row: evaluating this inside the
        // `ForEach` re-read, re-sorted and re-grouped every term for every row,
        // which made typing in the search box quadratic.
        let duplicates = duplicatedSources
        return VStack(alignment: .leading, spacing: 20) {
            ForEach(Array(termGroups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(group.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.inkSecondary)
                        Text("\(group.terms.count)")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Palette.inkTertiary)
                        Spacer(minLength: 0)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(group.terms.enumerated()), id: \.element.id) { index, term in
                            GlossaryRow(
                                term: term,
                                isDuplicate: duplicates.contains(term.source.lowercased()),
                                onToggle: { app.glossary.toggle(term.id) },
                                onEdit: { editingTerm = term },
                                onDelete: { pendingDelete = term }
                            )
                            if index < group.terms.count - 1 {
                                Hairline().padding(.leading, 58)
                            }
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Palette.surface.opacity(0.48))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Palette.line.opacity(0.5), lineWidth: 0.6)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
    }

    private struct TermGroup {
        let title: String
        let terms: [GlossaryTerm]
    }

    private var termGroups: [TermGroup] {
        guard scopeFilter == nil, novel != nil else {
            return [TermGroup(title: scopeTitle, terms: visibleTerms)]
        }
        let bookTerms = visibleTerms.filter { $0.novelCode != nil }
        let globalTerms = visibleTerms.filter { $0.novelCode == nil }
        var groups: [TermGroup] = []
        if !bookTerms.isEmpty {
            groups.append(TermGroup(title: "本书私有", terms: bookTerms))
        }
        if !globalTerms.isEmpty {
            groups.append(TermGroup(title: "公共术语", terms: globalTerms))
        }
        return groups
    }

    private var scopeTitle: String {
        switch scopeFilter {
        case nil: novel == nil ? "公共术语" : "术语"
        case .book: "本书私有"
        case .global: "公共术语"
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            symbol: "character.book.closed",
            title: searchText.isEmpty ? "还没有术语" : "没有匹配的术语",
            message: searchText.isEmpty
                ? "手动添加人名、地名和设定用语，或让本地模型从章节中自动提取候选术语。"
                : "试试更短的关键词。"
        ) {
            HStack(spacing: 9) {
                addTermButton
                if searchText.isEmpty, novel != nil {
                    Button("自动构建本书术语") { isPresentingAutoBuilder = true }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
        }
    }
}

private struct GlossaryRow: View {
    let term: GlossaryTerm
    let isDuplicate: Bool
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Button(action: onToggle) {
                Image(systemName: term.isEnabled ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(term.isEnabled ? Palette.moss : Palette.inkTertiary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .macHoverRow(cornerRadius: 8)
            .accessibilityLabel(term.isEnabled ? "停用术语" : "启用术语")

            Button(action: onEdit) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(term.source)
                            .font(Typo.bookTitle(15))
                            .foregroundStyle(term.isEnabled ? Palette.ink : Palette.inkTertiary)
                            .lineLimit(1)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.inkTertiary)
                        Text(term.target.isEmpty ? "待填写" : term.target)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(term.target.isEmpty ? Palette.gold : Palette.vermilion)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text(term.novelCode == nil ? "公共" : "本书私有")
                        Text("·")
                        Text(term.origin.label)
                        if isDuplicate {
                            Text("·")
                            Label("重复", systemImage: "exclamationmark.triangle.fill")
                                .labelStyle(.titleAndIcon)
                                .foregroundStyle(Palette.gold)
                        }
                        if !term.note.isEmpty {
                            Text("·")
                            Text(term.note)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button(action: onEdit) { Label("编辑", systemImage: "pencil") }
                Button(action: onToggle) { Label(term.isEnabled ? "停用" : "启用", systemImage: term.isEnabled ? "pause.circle" : "play.circle") }
                Divider()
                Button(role: .destructive, action: onDelete) { Label("删除", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.inkTertiary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .iconMenuStyle()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .contextMenu {
            Button { onEdit() } label: { Label("编辑", systemImage: "pencil") }
            Button { onToggle() } label: { Label(term.isEnabled ? "停用" : "启用", systemImage: "checkmark.circle") }
            Button(role: .destructive) { onDelete() } label: { Label("删除", systemImage: "trash") }
        }
        .macHoverRow(cornerRadius: 10)
    }
}

struct GlossaryTermEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppEnvironment.self) private var app
    @State private var draft: GlossaryTerm
    @State private var showDiscardConfirmation = false
    @FocusState private var focusedField: Field?
    private let original: GlossaryTerm
    let defaultNovelCode: String?
    var isNew = false
    let onSave: (GlossaryTerm) -> Void

    private enum Field: Hashable {
        case source
        case target
        case note
    }

    init(term: GlossaryTerm, defaultNovelCode: String?, isNew: Bool = false, onSave: @escaping (GlossaryTerm) -> Void) {
        _draft = State(initialValue: term)
        self.original = term
        self.defaultNovelCode = defaultNovelCode
        self.isNew = isNew
        self.onSave = onSave
    }

    private var hasDuplicateSource: Bool {
        let source = draft.source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return false }
        return app.glossary.terms(for: draft.novelCode).contains {
            $0.id != draft.id && $0.source.caseInsensitiveCompare(source) == .orderedSame
        }
    }

    /// Private glossaries are deduplicated on save (the existing entry wins on a
    /// tie), so "保存后会并存" was a promise the store did not keep.
    private var duplicateNotice: String {
        draft.novelCode == nil
            ? "已有同名术语，保存后会并存"
            : "已有同名术语，保存后会合并并保留原有译名"
    }

    private var isDirty: Bool {
        draft.source != original.source
            || draft.target != original.target
            || draft.note != original.note
            || draft.isEnabled != original.isEnabled
            || draft.novelCode != original.novelCode
    }

    private var canSave: Bool {
        !draft.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var targetIsEmpty: Bool {
        draft.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var modeBadge: String? {
        if isNew { return "待添加" }
        if targetIsEmpty { return "待填写" }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                fieldsCard
                noteCard
                scopeCard
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 20)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(PaperBackdrop())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            footer
        }
        .confirmationDialog("放弃修改？", isPresented: $showDiscardConfirmation, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) { }
        } message: {
            Text("尚未保存的修改会丢失。")
        }
        .onAppear {
            guard isNew else { return }
            DispatchQueue.main.async {
                let prefilled = !draft.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                focusedField = prefilled ? .target : .source
            }
        }
        .interactiveDismissDisabled(isDirty)
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
        #if os(macOS)
        .frame(width: 560, height: 520)
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(isNew ? "添加术语" : "编辑术语")
                    .font(Typo.bookTitle(24))
                    .foregroundStyle(Palette.ink)
                if let modeBadge {
                    Text(modeBadge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(modeBadge == "待添加" ? Palette.vermilion : Palette.gold)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(
                                (modeBadge == "待添加" ? Palette.vermilion : Palette.gold)
                                    .opacity(0.12)
                            )
                        )
                }
                Spacer(minLength: 0)
            }
            Text(isNew
                 ? "确认选中的原词和译名；译名可以先留空，之后再补全。"
                 : "修改后重新翻译本章，译文里的译名就会跟着更新。")
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var fieldsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    editorField(
                        "日文原词",
                        prompt: "例如：冒険者",
                        text: $draft.source,
                        field: .source
                    )
                    .frame(minWidth: 180, maxWidth: .infinity)

                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.inkTertiary)
                        .padding(.top, 31)

                    editorField(
                        "目标译名",
                        prompt: "例如：冒险者",
                        text: $draft.target,
                        field: .target
                    )
                    .frame(minWidth: 180, maxWidth: .infinity)
                }
                .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 12) {
                    editorField(
                        "日文原词",
                        prompt: "例如：冒険者",
                        text: $draft.source,
                        field: .source
                    )
                    editorField(
                        "目标译名",
                        prompt: "例如：冒险者",
                        text: $draft.target,
                        field: .target
                    )
                }
            }

            if hasDuplicateSource {
                Label(duplicateNotice, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.gold)
            }
        }
        .padding(18)
        .editorCard()
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Text("说明")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text("可选")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.inkTertiary)
                Spacer(minLength: 0)
            }

            TextField("例如：主角的称号", text: $draft.note, axis: .vertical)
                .font(.system(size: 14))
                .lineLimit(3...5)
                .textFieldStyle(.plain)
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Palette.paperDeep.opacity(0.46))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Palette.line.opacity(0.7), lineWidth: 0.6)
                )
                .focused($focusedField, equals: .note)
                .accessibilityLabel("说明")
        }
        .padding(18)
        .editorCard()
    }

    private var scopeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                Text("作用范围")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 0)

                if defaultNovelCode != nil {
                    PaperSegmentedControl(
                        selection: Binding(
                            get: { draft.novelCode == nil ? GlossaryScope.global : .book },
                            set: { scope in
                                draft.novelCode = scope == .global ? nil : defaultNovelCode
                            }
                        ),
                        options: [
                            (title: "公共", value: GlossaryScope.global),
                            (title: "本书私有", value: GlossaryScope.book),
                        ]
                    )
                    .frame(maxWidth: 230)
                } else {
                    Text("公共术语")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.inkSecondary)
                }
            }

            Divider().overlay(Palette.line.opacity(0.55))

            if defaultNovelCode != nil, draft.novelCode == nil {
                Label("公共术语会应用到所有作品。", systemImage: "globe")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkSecondary)
            }

            Toggle("参与翻译", isOn: $draft.isEnabled)
                .font(.system(size: 13, weight: .medium))
                .tint(Palette.vermilion)
        }
        .padding(18)
        .editorCard()
    }

    private func editorField(_ label: String,
                             prompt: String,
                             text: Binding<String>,
                             field: Field) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Palette.ink)
            TextField(prompt, text: text)
                .font(.system(size: 14))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Palette.paperDeep.opacity(0.46))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            focusedField == field
                                ? Palette.vermilion.opacity(0.45)
                                : Palette.line.opacity(0.7),
                            lineWidth: focusedField == field ? 1 : 0.6
                        )
                )
                .focused($focusedField, equals: field)
                .accessibilityLabel(label)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)

            Button("取消") {
                if isDirty {
                    showDiscardConfirmation = true
                } else {
                    dismiss()
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .keyboardShortcut(.cancelAction)

            Button(isNew ? "添加" : "保存") {
                save()
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(!canSave)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 13)
        .background(Palette.paper.opacity(0.97))
        .overlay(alignment: .top) {
            PageRule()
        }
    }

    private func save() {
        var term = draft
        term.source = term.source.trimmingCharacters(in: .whitespacesAndNewlines)
        term.target = term.target.trimmingCharacters(in: .whitespacesAndNewlines)
        term.note = term.note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.source.isEmpty else { return }
        onSave(term)
        dismiss()
    }
}

private extension View {
    func editorCard() -> some View {
        background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Palette.surface.opacity(0.62))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Palette.line.opacity(0.55), lineWidth: 0.6)
        )
    }
}

// MARK: - Auto build

struct AutoGlossarySheet: View {
    let novel: Novel?
    let chapter: Chapter?

    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sourceText = ""
    @State private var suggestions: [GlossarySuggestion] = []
    @State private var isLoadingSource = true
    @State private var isRunning = false
    @State private var errorMessage: String?
    @State private var sourceError: String?
    @State private var useModel = true
    @State private var extractionTask: Task<Void, Never>?

    /// The generated terms are written into the book's private glossary and then
    /// enforced on its translations, so they must be produced in that book's
    /// target language. This used to read a key that nothing ever wrote, which
    /// always meant 简体中文 — poisoning English/繁體 books with Chinese terms.
    private var targetLanguage: TranslationLanguage {
        guard let novel else { return .simplifiedChinese }
        return app.bookTranslationSettings.language(for: novel.code)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    sourceCard
                    if !suggestions.isEmpty {
                        suggestionsEditor
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.vermilion)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Palette.vermilionSoft.opacity(0.5)))
                    }
                    actionButtons
                }
                .padding(20)
                .contentColumn(maxWidth: 720)
                .animation(
                    reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.18),
                    value: suggestions.isEmpty
                )
            }
            .background(PaperBackdrop())
            .navigationTitle("自动构建术语")
            #if os(iOS)
            .inlineNavigationTitle()
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !suggestions.isEmpty {
                        Button("加入术语表") { saveSuggestions() }
                            .disabled(suggestions.filter(\.included).isEmpty)
                    }
                }
            }
            .task { await loadSource() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(novel == nil ? "从文本里，找出重要的词。" : "为《\(novel?.title ?? "")》建立译名表")
                .font(Typo.display(23))
                .foregroundStyle(Palette.ink)
        }
    }

    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(chapter == nil ? "作品摘录" : "当前章节")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                Spacer()
                Text("\(sourceText.count) 字")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(Palette.inkTertiary)
            }
            if isLoadingSource {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("正在获取文本…")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkTertiary)
                }
                .padding(.vertical, 20)
            } else if let sourceError {
                HStack(alignment: .top, spacing: 8) {
                    Text(sourceError)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.vermilion)
                    Spacer()
                    Button("重试") { Task { await loadSource() } }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.vermilion)
                }
            } else {
                Text(sourceText.prefix(320) + (sourceText.count > 320 ? "…" : ""))
                    .font(Typo.literary(11.5))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineSpacing(4)
                    .lineLimit(6)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.paperDeep.opacity(0.55)))
            }
        }
        .padding(15)
        .cardSurface(cornerRadius: 16)
    }

    private var suggestionsEditor: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("候选术语")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                Spacer()
                Button("全选") { setAll(true) }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
                    .buttonStyle(.plain)
                Button("全不选") { setAll(false) }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
                    .buttonStyle(.plain)
            }
            VStack(spacing: 0) {
                ForEach($suggestions) { $suggestion in
                    HStack(spacing: 8) {
                        Toggle("", isOn: $suggestion.included)
                            .labelsHidden()
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 3) {
                            TextField("原词", text: $suggestion.source)
                                .font(.system(size: 12, weight: .semibold))
                                .textFieldStyle(.plain)
                            TextField("译名", text: $suggestion.target)
                                .font(.system(size: 11.5))
                                .textFieldStyle(.plain)
                                .foregroundStyle(Palette.vermilion)
                            if !suggestion.note.isEmpty {
                                Text(suggestion.note)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.inkSecondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    if suggestion.id != suggestions.last?.id {
                        Hairline().padding(.leading, 40)
                    }
                }
            }
            .cardSurface(cornerRadius: 14)
        }
    }

    private var actionButtons: some View {
        VStack(alignment: .leading, spacing: 10) {
            if app.modelStore.isInstalled {
                Toggle("使用本地模型提取并建议译名", isOn: $useModel)
                    .font(.system(size: 11.5))
                    .tint(Palette.vermilion)
            }

            HStack(spacing: 9) {
                Button {
                    startExtraction(useLLM: useModel && app.modelStore.isInstalled)
                } label: {
                    HStack(spacing: 6) {
                        if isRunning {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: useModel ? "sparkles" : "text.viewfinder")
                        }
                        Text(isRunning ? "正在提取…" : (useModel && app.modelStore.isInstalled ? "提取并建议译名" : "规则扫描"))
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isRunning || isLoadingSource || sourceText.isEmpty)

                if isRunning {
                    Button("取消") {
                        extractionTask?.cancel()
                        app.translation.cancel()
                        isRunning = false
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }

                if app.modelStore.isInstalled, useModel {
                    Button("规则扫描") {
                        startExtraction(useLLM: false)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(isRunning || sourceText.isEmpty || !suggestions.isEmpty)
                }
            }

            if isRunning {
                ProgressView(value: app.translation.progress)
                    .tint(Palette.vermilion)
            }
        }
    }

    private func loadSource() async {
        isLoadingSource = true
        sourceError = nil
        defer { isLoadingSource = false }
        if let chapter {
            sourceText = chapter.plainText
            return
        }
        guard let novel else {
            sourceText = ""
            return
        }
        do {
            sourceText = try await app.web.sampleText(for: novel, limit: 5000)
        } catch {
            sourceError = error.localizedDescription
            sourceText = novel.synopsis + "\n" + novel.keywords.joined(separator: " ")
        }
    }

    private func startExtraction(useLLM: Bool) {
        guard !sourceText.isEmpty else { return }
        extractionTask?.cancel()
        isRunning = true
        errorMessage = nil
        let text = sourceText
        extractionTask = Task {
            do {
                let results: [GlossarySuggestion]
                if useLLM {
                    guard let novel else {
                        results = HeuristicTermExtractor.extract(from: text)
                        guard !Task.isCancelled else { return }
                        apply(results)
                        isRunning = false
                        return
                    }
                    results = try await app.translation.extractTerms(
                        sourceText: text,
                        novel: novel,
                        language: targetLanguage
                    )
                } else {
                    results = HeuristicTermExtractor.extract(from: text)
                }
                guard !Task.isCancelled else { return }
                apply(results)
            } catch is CancellationError {
                // User cancelled; leave existing suggestions in place.
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
            if !Task.isCancelled { isRunning = false }
        }
    }

    private func apply(_ results: [GlossarySuggestion]) {
        if results.isEmpty {
            errorMessage = "没有扫描到明显的专有名词。可以手动添加，或改用模型提取。"
        } else {
            merge(results)
        }
    }

    private func merge(_ newResults: [GlossarySuggestion]) {
        var existing = Set(suggestions.map { $0.source.lowercased() })
        for suggestion in newResults where existing.insert(suggestion.source.lowercased()).inserted {
            suggestions.append(suggestion)
        }
    }

    private func setAll(_ included: Bool) {
        for index in suggestions.indices {
            suggestions[index].included = included
        }
    }

    private func saveSuggestions() {
        let count = app.glossary.addSuggestions(
            suggestions,
            novelCode: novel?.code,
            origin: .automatic
        )
        app.showToast("已加入 \(count) 条术语", symbol: "character.book.closed.fill")
        dismiss()
    }
}

