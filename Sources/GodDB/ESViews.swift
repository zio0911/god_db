import SwiftUI
import GodDBCore

// MARK: - 사이드바: 인덱스 목록

struct ESSidebarSection: View {
    @Bindable var es: ESWorkspace

    var body: some View {
        Section {
            if let info = es.info {
                Label(info.versionText, systemImage: "magnifyingglass.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button {
                es.fillSearch(index: "")
            } label: {
                HStack {
                    Image(systemName: "square.stack.3d.up")
                    Text(tr("전체 인덱스"))
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            .fontWeight(es.selectedIndex.isEmpty ? .bold : .regular)

            if es.indicesLoading && es.indices.isEmpty {
                HStack { ProgressView().controlSize(.small); Text(tr("인덱스 불러오는 중…")) }
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(es.visibleIndices) { idx in
                Button {
                    es.fillSearch(index: idx.name)
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(healthColor(idx.health)).frame(width: 7, height: 7)
                        Text(idx.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let n = idx.docsCount {
                            Text("\(n)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .fontWeight(es.selectedIndex == idx.name ? .bold : .regular)
                .help(indexHelp(idx))
            }
        } header: {
            HStack {
                Text(tr("인덱스 (%@)", "\(es.visibleIndices.count)"))
                Spacer()
                Toggle(tr("시스템"), isOn: $es.showSystemIndices)
                    .toggleStyle(.button).controlSize(.mini)
                    .help(tr("점(.)으로 시작하는 시스템 인덱스 표시"))
                Button {
                    Task { await es.reloadIndices() }
                } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).controlSize(.small)
                    .help(tr("인덱스 새로고침"))
            }
        }
    }

    private func healthColor(_ h: String) -> Color {
        switch h.lowercased() {
        case "green": return .green
        case "yellow": return .yellow
        case "red": return .red
        default: return .secondary
        }
    }

    private func indexHelp(_ idx: ESIndexInfo) -> String {
        var parts: [String] = [idx.name]
        if !idx.health.isEmpty { parts.append(idx.health) }
        if !idx.status.isEmpty { parts.append(idx.status) }
        if let n = idx.docsCount { parts.append(tr("문서 %@", "\(n)")) }
        if let s = idx.storeSize { parts.append(s) }
        if let al = es.aliases[idx.name], !al.isEmpty { parts.append("alias: " + al.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 본문: Dev Tools 식 콘솔 + 결과

struct ESWorkspaceView: View {
    @Bindable var es: ESWorkspace
    @State private var viewMode: ResultViewMode = .table

    enum ResultViewMode: Hashable { case table, json }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            editor
            Divider()
            results
        }
        .confirmationDialog(
            tr("쓰기 요청을 보낼까요?"),
            isPresented: Binding(get: { es.pendingWrite != nil },
                                 set: { if !$0 { es.cancelPendingWrite() } }),
            presenting: es.pendingWrite
        ) { req in
            Button(tr("보내기"), role: .destructive) { Task { await es.confirmPendingWrite() } }
            Button(tr("취소"), role: .cancel) { es.cancelPendingWrite() }
        } message: { req in
            Text("\(req.method) \(req.path)\n") + Text(tr("데이터가 바뀔 수 있어요."))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if let info = es.info {
                    Label(info.versionText, systemImage: "magnifyingglass.circle")
                        .font(.headline)
                } else {
                    Text("Elasticsearch / OpenSearch").font(.headline)
                }
                if es.readOnly {
                    Text(tr("읽기전용")).font(.caption)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.secondary.opacity(0.15), in: Capsule())
                }
                Spacer()
                if es.running { ProgressView().controlSize(.small) }
                Button {
                    Task { await es.run() }
                } label: {
                    Label(tr("보내기"), systemImage: "play.fill")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(es.running)
                .help(tr("요청 보내기 (⌘↩)"))
            }
            Text(tr("예: GET _cat/indices · POST 인덱스/_search · POST 인덱스/_doc"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(8)
    }

    private var editor: some View {
        TextEditor(text: $es.consoleText)
            .font(.system(.callout, design: .monospaced))
            .frame(minHeight: 110, maxHeight: 220)
            .overlay(alignment: .topLeading) {
                if es.consoleText.isEmpty {
                    Text(tr("요청을 쓰고 ⌘↩ 로 보내세요."))
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 8).allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder
    private var results: some View {
        if let err = es.errorText {
            ScrollView {
                Text(err).font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.red).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
        } else if es.result != nil || !es.rawJSON.isEmpty {
            VStack(spacing: 0) {
                HStack {
                    if es.result != nil {
                        Picker("", selection: $viewMode) {
                            Text(tr("표")).tag(ResultViewMode.table)
                            Text("JSON").tag(ResultViewMode.json)
                        }
                        .pickerStyle(.segmented).fixedSize()
                    }
                    Spacer()
                    if let m = es.result?.message {
                        Text(m).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                Divider()
                if let result = es.result, viewMode == .table {
                    ESResultTable(result: result)
                } else {
                    ScrollView {
                        Text(es.rawJSON).font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }
                }
            }
        } else {
            VStack {
                Spacer()
                Text(tr("요청을 쓰고 ⌘↩ 로 보내세요.")).foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - 결과 표 (읽기전용)

struct ESResultTable: View {
    let result: QueryResult

    var body: some View {
        if result.columns.isEmpty {
            VStack {
                Spacer()
                Text(result.message ?? tr("결과가 없어요")).foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            Table(result.rows) {
                TableColumnForEach(result.columns) { col in
                    TableColumn(col.name) { row in
                        let value = col.id < row.values.count ? row.values[col.id] : nil
                        Text(value ?? "NULL")
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(value == nil ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.tail)
                            .textSelection(.enabled)
                            .help(value ?? "NULL")
                    }
                }
            }
        }
    }
}
