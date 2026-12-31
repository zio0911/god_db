import AppKit
import SwiftUI
import GodDBCore

// MARK: - 인덱스 관리 시트 (쿼리 콘솔·모델링 캔버스 공용)

/// 인덱스 관리 시트 + 콘솔 쓰기 확인창을 한 번에 붙인다. ESWorkspaceView(쿼리 탭)·ESModelCanvas(모델링 탭) 공용.
private struct ESIndexSheets: ViewModifier {
    @Bindable var es: ESWorkspace
    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                tr("쓰기 요청을 보낼까요?"),
                isPresented: Binding(get: { es.pendingWrite != nil },
                                     set: { if !$0 { es.cancelPendingWrite() } }),
                presenting: es.pendingWrite
            ) { req in
                Button(tr("보내기"), role: .destructive) { Task { await es.confirmPendingWrite() } }
                Button(tr("취소"), role: .cancel) { es.cancelPendingWrite() }
            } message: { req in
                if es.pendingSummary.isEmpty {
                    Text("\(req.method) \(req.path)\n") + Text(tr("데이터가 바뀔 수 있어요."))
                } else {
                    Text(es.pendingSummary + "\n") + Text("\(req.method) \(req.path)")
                }
            }
            .sheet(item: $es.indexSheet) { which in
                switch which {
                case .add:
                    ESAddIndexSheet(es: es)
                case .edit(let name):
                    ESEditMappingSheet(es: es, index: name, openReindex: { es.indexSheet = .migrate($0) })
                case .migrate(let name):
                    ESMigrateSheet(es: es, source: name)
                case .alias(let name):
                    ESAliasSheet(es: es, index: name)
                case .analyze(let name):
                    ESAnalyzeSheet(es: es, index: name)
                case .reindex(let name):
                    ESReindexSheet(es: es, source: name)
                case .delete(let name):
                    ESDeleteIndexSheet(es: es, index: name)
                case .saveRequest:
                    ESSaveRequestSheet(es: es)
                case .confirmLoad(let req):
                    ESConfirmLoadSheet(es: es, req: req)
                case .confirmLoadHistory(let text):
                    ESConfirmLoadHistorySheet(es: es, text: text)
                }
            }
    }
}

private extension View {
    func esIndexSheets(_ es: ESWorkspace) -> some View { modifier(ESIndexSheets(es: es)) }
}

// MARK: - 사이드바: 인덱스 목록

/// 사이드바 인덱스 관리 시트 라우팅
enum ESIndexSheet: Identifiable {
    case add
    case edit(String)       // 매핑 수정 (필드 추가)
    case migrate(String)    // 매핑을 설계기로 불러와 고쳐 새 인덱스로 리인덱스
    case alias(String)      // 별칭 관리 (붙이기 · 떼기 · 무중단 전환)
    case analyze(String)    // 애널라이저 테스트 (_analyze)
    case reindex(String)
    case delete(String)     // 인덱스 삭제 확인 (컨텍스트메뉴→다이얼로그 충돌을 피하려 시트로)
    case saveRequest        // 콘솔 요청 저장
    case confirmLoad(ESSavedRequest)   // 콘솔에 내용이 있을 때 "아래에 추가할까요?" 확인
    case confirmLoadHistory(String)    // 히스토리 요청 불러오기 확인 (콘솔에 내용이 있을 때)
    var id: String {
        switch self {
        case .add: return "add"
        case .edit(let n): return "edit:\(n)"
        case .migrate(let n): return "migrate:\(n)"
        case .alias(let n): return "alias:\(n)"
        case .analyze(let n): return "analyze:\(n)"
        case .reindex(let n): return "reindex:\(n)"
        case .delete(let n): return "delete:\(n)"
        case .saveRequest: return "saveRequest"
        case .confirmLoad(let r): return "confirmLoad:\(r.id)"
        case .confirmLoadHistory(let t): return "confirmLoadHistory:\(t.hashValue)"
        }
    }
}

struct ESSidebarSection: View {
    @Bindable var es: ESWorkspace

    var body: some View {
        Section {
            if let info = es.info {
                Label(info.versionText, systemImage: "magnifyingglass.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 2) {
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
                // 전역 인덱스 동작은 여기 ··· 메뉴에서 (특정 인덱스 우클릭 아님)
                Menu {
                    Button(tr("인덱스 추가…")) { es.indexSheet = .add }.disabled(es.readOnly)
                    Divider()
                    Toggle(tr("시스템 인덱스 보기"), isOn: $es.showSystemIndices)
                    Button(tr("인덱스 새로고침")) { Task { await es.reloadIndices() } }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(tr("인덱스 관리"))
            }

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
                .contextMenu { indexMenu(idx.name) }
            }
        } header: {
            Text(tr("인덱스 (%@)", "\(es.visibleIndices.count)"))
        }
    }

    /// 인덱스 우클릭 메뉴: 추가 · 매핑 보기 · 필드 추가(수정) · 리인덱스 · 삭제
    @ViewBuilder
    private func indexMenu(_ name: String) -> some View {
        Button(tr("매핑 보기")) { es.showMapping(name) }
        Button(tr("애널라이저 테스트…")) { es.indexSheet = .analyze(name) }
        Divider()
        Button(tr("필드 추가…")) { es.indexSheet = .edit(name) }.disabled(es.readOnly)
        Button(tr("매핑 바꿔 옮기기…")) { es.indexSheet = .migrate(name) }.disabled(es.readOnly)
        Button(tr("별칭 관리…")) { es.indexSheet = .alias(name) }.disabled(es.readOnly)
        Button(tr("리인덱스…")) { es.indexSheet = .reindex(name) }.disabled(es.readOnly)
        Divider()
        Button(tr("인덱스 삭제…"), role: .destructive) { es.indexSheet = .delete(name) }.disabled(es.readOnly)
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
        .esIndexSheets(es)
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
                // 저장된 요청 불러오기
                Menu {
                    if es.savedRequests.isEmpty {
                        Text(tr("저장된 요청이 없어요"))
                    } else {
                        ForEach(es.savedRequests) { req in
                            // 제목 + 내용 첫 줄(말풍선/부제목)로 어떤 요청인지 바로 보이게
                            Button { es.requestLoadSaved(req) } label: {
                                Text(req.name)
                                Text(ESSavedRequest.defaultName(for: req.text))
                            }
                            .help(req.text)
                        }
                        Divider()
                        Menu(tr("삭제")) {
                            ForEach(es.savedRequests) { req in
                                Button(req.name, role: .destructive) { es.deleteSavedRequest(req) }
                            }
                        }
                    }
                } label: {
                    Label(tr("저장된 요청"), systemImage: "bookmark")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .help(tr("저장된 요청 불러오기"))
                // 조회 히스토리 (이 접속에서 보낸 요청)
                Menu {
                    if es.consoleHistory.isEmpty {
                        Text(tr("히스토리가 없어요"))
                    } else {
                        ForEach(es.consoleHistory) { h in
                            Button { es.requestLoadHistory(h.sql) } label: {
                                Text(ESSavedRequest.defaultName(for: h.sql))
                                Text(historySubtitle(h))
                            }
                            .help(h.sql)
                        }
                    }
                } label: {
                    Label(tr("조회 히스토리"), systemImage: "clock.arrow.circlepath")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .help(tr("최근 보낸 요청"))
                .task { await es.loadConsoleHistory() }
                // 현재 요청 저장
                Button { es.beginSaveRequest() } label: {
                    Label(tr("저장"), systemImage: "square.and.arrow.down")
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(es.consoleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(tr("현재 요청 저장 (⌥⌘S)"))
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

    /// 히스토리 항목 부제목: 시각 + (실패 표시 또는 결과 요약)
    private func historySubtitle(_ h: HistoryEntry) -> String {
        let t = Self.histTime.string(from: h.date)
        if !h.ok { return t + " · " + tr("실패") }
        if let s = h.summary, !s.isEmpty { return t + " · " + s }
        return t
    }
    static let histTime: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "M/d HH:mm"; return f
    }()

    private var editor: some View {
        TextEditor(text: $es.consoleText)
            .id(es.consoleReloadToken)   // 저장 요청 불러올 때 강제로 다시 그려 외부 변경 반영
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
