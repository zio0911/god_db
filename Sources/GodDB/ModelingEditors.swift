import AppKit
import GodDBCore
import SwiftUI

// MARK: - 테이블 편집기 (다이어그램 아래)

struct ModelTableEditor: View {
    @Environment(AppState.self) private var app
    @Binding var model: DataModel
    /// 편집할 테이블. 번호가 아니라 ID 로 찾는다 — 테이블을 지운 직전 그리기에서 옛 번호로 읽다가 앱이 꺼지던 문제
    let tableID: UUID
    @Binding var selection: ModelSelection?
    let onDelete: () -> Void
    @State private var tab = 0
    @State private var selectedColumn: UUID?

    /// 지금 모델에서 이 테이블의 위치 (지워졌으면 -1)
    private var tableIndex: Int { model.tableIndex(tableID) ?? -1 }

    private var table: ModelTable { model.tables[tableIndex] }
    /// ES 모델: 테이블→인덱스, 컬럼→필드 로 부르고 SQL 전용 탭(인덱스·관계)은 숨긴다
    private var isES: Bool { model.kind == .elasticsearch }

    var body: some View {
        // 테이블이 지워진 뒤 한 번 더 그려지는 경우 아무것도 그리지 않는다
        if model.tables.indices.contains(tableIndex) {
            editor
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "tablecells").foregroundStyle(Color.accentColor)
                TextField(tr("논리명"), text: $model.tables[tableIndex].logicalName)
                    .textFieldStyle(.roundedBorder).frame(width: 180)
                    .help(tr("논리명 (업무 이름, 예: 회원)"))
                TextField(tr("물리명"), text: $model.tables[tableIndex].physicalName)
                    .textFieldStyle(.roundedBorder).frame(width: 180)
                    .font(.system(.body, design: .monospaced))
                    .help(isES ? tr("인덱스 이름 (실제 ES 인덱스, 예: members)") : tr("물리명 (실제 테이블 이름, 예: tb_member)"))
                Picker("", selection: $tab) {
                    Text(isES ? tr("필드 %@", "\(table.columns.count)") : tr("컬럼 %@", "\(table.columns.count)")).tag(0)
                    if !isES {
                        Text(tr("인덱스 %@", "\(table.indexes.count)")).tag(1)
                        Text(tr("관계 %@", "\(model.relations.filter { $0.child == table.id || $0.parent == table.id }.count)")).tag(2)
                    }
                    if isES { Text(tr("설정")).tag(4) }
                    Text(tr("설명")).tag(3)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer()
                Menu {
                    ForEach(["blue", "purple", "green", "orange", "red", "teal", "gray"], id: \.self) { c in
                        Button(c) { model.tables[tableIndex].color = c == "blue" ? nil : c }
                    }
                } label: {
                    Circle().fill(ModelTableCard.colors[table.color ?? ""] ?? .accentColor).frame(width: 12, height: 12)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(tr("카드 색"))
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                    .buttonStyle(.hover)
                    .help(isES ? tr("인덱스 삭제") : tr("테이블 삭제"))
                Button { selection = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.hover)
                    .help(tr("닫기"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            switch tab {
            case 0: columnsGrid
            case 1: indexList
            case 2: relationList
            case 4: esSettings
            default:
                VStack(alignment: .leading, spacing: 6) {
                    Text(isES ? tr("인덱스 설명 (모델 메모로만 남고 매핑에는 안 들어가요)")
                              : tr("테이블 설명 (DB 코멘트에 논리명 다음 줄로 들어가요)")).font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $model.tables[tableIndex].comment)
                        .font(.body)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.15)))
                }
                .padding(12)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: 컬럼

    private var columnsGrid: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("").frame(width: 40)
                Text(tr("논리명")).frame(width: 140, alignment: .leading)
                Text(isES ? tr("필드명") : tr("물리명")).frame(width: 140, alignment: .leading)
                Text(tr("타입")).frame(width: 150, alignment: .leading)
                if isES {
                    Text(tr("옵션")).frame(width: 170, alignment: .leading)
                        .help(tr("text → analyzer, keyword → ignore_above"))
                } else {
                    Text("PK").frame(width: 26)
                    Text("NN").frame(width: 26)
                    Text("AI").frame(width: 26)
                    Text("UQ").frame(width: 26)
                    Text(tr("기본값")).frame(width: 110, alignment: .leading)
                }
                Text(tr("설명")).frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    model.tables[tableIndex].columns.append(
                        ModelColumn(logicalName: isES ? tr("새 필드") : tr("새 컬럼"),
                                    dataType: isES ? "keyword" : "varchar(100)"))
                } label: { Label(isES ? tr("필드 추가") : tr("컬럼 추가"), systemImage: "plus") }
                    .buttonStyle(.hover)
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 4)
            Divider()
            ScrollView {
                VStack(spacing: 2) {
                    ForEach($model.tables[tableIndex].columns) { $c in
                        columnRow($c)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 4)
            }
        }
    }

    private func columnRow(_ c: Binding<ModelColumn>) -> some View {
        let cols = model.tables[tableIndex].columns
        let index = cols.firstIndex { $0.id == c.wrappedValue.id } ?? 0
        let isFK = model.relations.contains { $0.child == table.id && $0.pairs.contains { $0.child == c.wrappedValue.id } }
        return HStack(spacing: 6) {
            HStack(spacing: 0) {
                Button { move(index, -1) } label: { Image(systemName: "chevron.up") }.disabled(index == 0)
                Button { move(index, 1) } label: { Image(systemName: "chevron.down") }.disabled(index == cols.count - 1)
            }
            .buttonStyle(.borderless)
            .frame(width: 40)
            TextField(tr("논리명"), text: c.logicalName).frame(width: 140)
            TextField(tr("물리명"), text: c.physicalName).frame(width: 140)
                .font(.system(.callout, design: .monospaced))
                .overlay(alignment: .trailing) {
                    if c.wrappedValue.physicalName.isEmpty {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).font(.caption).padding(.trailing, 4)
                    }
                }
            HStack(spacing: 2) {
                TextField(tr("타입"), text: c.dataType).font(.system(.callout, design: .monospaced))
                Menu {
                    ForEach(DataModel.commonTypes(model.kind), id: \.self) { t in Button(t) { c.wrappedValue.dataType = t } }
                } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .frame(width: 150)
            if isES {
                esOptionCell(c).frame(width: 170)
            } else {
                Toggle("", isOn: c.primaryKey).labelsHidden().frame(width: 26)
                Toggle("", isOn: Binding(get: { c.wrappedValue.notNull || c.wrappedValue.primaryKey },
                                         set: { c.wrappedValue.notNull = $0 }))
                    .labelsHidden().frame(width: 26).disabled(c.wrappedValue.primaryKey)
                Toggle("", isOn: c.autoIncrement).labelsHidden().frame(width: 26)
                Toggle("", isOn: c.unique).labelsHidden().frame(width: 26).disabled(c.wrappedValue.primaryKey)
                TextField(tr("없음"), text: c.defaultValue).frame(width: 110).font(.system(.callout, design: .monospaced))
            }
            TextField("", text: c.comment)
            if !isES {
                Image(systemName: "link").foregroundStyle(Color.accentColor).opacity(isFK ? 1 : 0).frame(width: 14)
                    .help(tr("관계로 생긴 FK 컬럼"))
            }
            Button(role: .destructive) {
                let id = c.wrappedValue.id
                app.modeling.checkpoint(model.id)
                model.tables[tableIndex].columns.removeAll { $0.id == id }
                for k in model.tables[tableIndex].indexes.indices { model.tables[tableIndex].indexes[k].columns.removeAll { $0 == id } }
                for r in model.relations.indices { model.relations[r].pairs.removeAll { $0.child == id || $0.parent == id } }
                model.relations.removeAll { $0.pairs.isEmpty }
            } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help(isES ? tr("필드 삭제") : tr("컬럼 삭제"))
        }
        .textFieldStyle(.roundedBorder)
        .font(.callout)
    }

    /// ES 필드 옵션 칸: 타입에 맞는 옵션만 보여준다 (text → analyzer, keyword → ignore_above).
    @ViewBuilder
    private func esOptionCell(_ c: Binding<ModelColumn>) -> some View {
        switch c.wrappedValue.dataType {
        case "text":
            TextField("analyzer", text: optBinding(c, "analyzer"))
                .font(.system(.callout, design: .monospaced))
                .help(tr("분석기 — 예: standard, english, nori"))
        case "keyword":
            TextField("ignore_above", text: optBinding(c, "ignore_above"))
                .font(.system(.callout, design: .monospaced))
                .help(tr("이 길이를 넘는 값은 색인하지 않아요 — 예: 256"))
        default:
            Text("—").foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// ModelColumn.esOptions 의 키 하나에 묶이는 문자열 바인딩 (빈 값이면 키 제거).
    private func optBinding(_ c: Binding<ModelColumn>, _ key: String) -> Binding<String> {
        Binding(get: { c.wrappedValue.esOptions?[key] ?? "" },
                set: { v in
                    var d = c.wrappedValue.esOptions ?? [:]
                    let t = v.trimmingCharacters(in: .whitespaces)
                    if t.isEmpty { d[key] = nil } else { d[key] = t }
                    c.wrappedValue.esOptions = d.isEmpty ? nil : d
                })
    }

    // MARK: ES 인덱스 설정 (shards / replicas / dynamic)

    private var esSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("인덱스 설정 — 생성 시 PUT 본문의 settings · mappings.dynamic 로 들어가요."))
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 24) {
                HStack(spacing: 6) {
                    Text(tr("샤드 수"))
                    TextField(tr("기본"), text: intBinding(\.esShards)).frame(width: 70).textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 6) {
                    Text(tr("복제본 수"))
                    TextField(tr("기본"), text: intBinding(\.esReplicas)).frame(width: 70).textFieldStyle(.roundedBorder)
                }
            }
            HStack(spacing: 8) {
                Text("dynamic")
                Picker("", selection: dynamicBinding) {
                    Text(tr("기본")).tag("")
                    Text("true").tag("true")
                    Text("false").tag("false")
                    Text("strict").tag("strict")
                }
                .pickerStyle(.segmented).fixedSize().labelsHidden()
                .help(tr("매핑에 없는 필드가 들어올 때 — 기본·true(추가) / false(무시) / strict(거부)"))
            }
            Spacer()
        }
        .padding(12)
    }

    private func intBinding(_ kp: WritableKeyPath<ModelTable, Int?>) -> Binding<String> {
        Binding(get: { model.tables[tableIndex][keyPath: kp].map(String.init) ?? "" },
                set: { v in
                    let t = v.trimmingCharacters(in: .whitespaces)
                    model.tables[tableIndex][keyPath: kp] = t.isEmpty ? nil : Int(t)
                })
    }

    private var dynamicBinding: Binding<String> {
        Binding(get: { model.tables[tableIndex].esDynamic ?? "" },
                set: { v in model.tables[tableIndex].esDynamic = v.isEmpty ? nil : v })
    }

    private func move(_ index: Int, _ by: Int) {
        let t = index + by
        guard model.tables[tableIndex].columns.indices.contains(t) else { return }
        model.tables[tableIndex].columns.swapAt(index, t)
    }

    // MARK: 인덱스

    private var indexList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(tr("PK 와 UQ 표시 컬럼은 자동으로 만들어져요. 여러 컬럼 인덱스를 여기서 추가하세요."))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        model.tables[tableIndex].indexes.append(ModelIndex(name: "idx_\(table.physicalName)_"))
                    } label: { Label(tr("인덱스 추가"), systemImage: "plus") }
                        .buttonStyle(.hover)
                }
                ForEach($model.tables[tableIndex].indexes) { $idx in
                    HStack(alignment: .top, spacing: 8) {
                        TextField(tr("이름"), text: $idx.name).frame(width: 200)
                            .font(.system(.callout, design: .monospaced))
                        Toggle("UNIQUE", isOn: $idx.unique)
                        // 고른 순서대로 컬럼
                        Menu {
                            ForEach(table.columns) { c in
                                Button {
                                    if let k = idx.columns.firstIndex(of: c.id) { idx.columns.remove(at: k) } else { idx.columns.append(c.id) }
                                } label: {
                                    Text((idx.columns.firstIndex(of: c.id).map { "\($0 + 1). " } ?? "") + c.displayName
                                         + (c.physicalName.isEmpty ? "" : " (\(c.physicalName))"))
                                }
                            }
                        } label: {
                            Text(idx.columns.isEmpty ? tr("컬럼 고르기") : idx.columns.compactMap { id in
                                table.columns.first { $0.id == id }?.displayName }.joined(separator: ", "))
                        }
                        .frame(maxWidth: 360)
                        Spacer()
                        Button(role: .destructive) {
                            model.tables[tableIndex].indexes.removeAll { $0.id == idx.id }
                        } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    }
                    .textFieldStyle(.roundedBorder)
                }
            }
            .padding(12)
        }
    }

    // MARK: 관계

    private var relationList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                let rels = model.relations.filter { $0.child == table.id || $0.parent == table.id }
                if rels.isEmpty {
                    Text(tr("관계가 없어요. 위 도구 막대의 1:N / 1:1 도구로 부모 → 자식 순서로 테이블을 누르세요."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(rels) { r in
                    Button { selection = .relation(r.id) } label: {
                        HStack {
                            Image(systemName: r.parent == table.id ? "arrow.right" : "arrow.left")
                            Text("\(model.table(r.parent)?.displayName ?? "?") → \(model.table(r.child)?.displayName ?? "?")")
                            Text(r.cardinality.title + (r.identifying ? tr(" · 식별") : tr(" · 비식별")))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.hover)
                }
            }
            .padding(12)
        }
    }
}

// MARK: - 관계 편집기

struct ModelRelationEditor: View {
    @Environment(AppState.self) private var app
    @Binding var model: DataModel
    let relationID: UUID
    @Binding var selection: ModelSelection?
    @State private var dropColumns = true

    var body: some View {
        if let r = model.relations.first(where: { $0.id == relationID }),
           let parent = model.table(r.parent), let child = model.table(r.child) {
            let set: (ModelRelation) -> Void = { new in model.updateRelation(new) }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Color.accentColor)
                    Text(tr("관계")).font(.headline)
                    Text(parent.displayName).fontWeight(.semibold)
                    Image(systemName: "arrow.right")
                    Text(child.displayName).fontWeight(.semibold)
                    Spacer()
                    Toggle(tr("FK 컬럼도 삭제"), isOn: $dropColumns).toggleStyle(.checkbox)
                    Button(tr("관계 삭제"), role: .destructive) {
                        app.modeling.checkpoint(model.id)
                        model.removeRelation(r.id, dropColumns: dropColumns)
                        selection = nil
                    }
                    Button { selection = nil } label: { Image(systemName: "xmark") }.buttonStyle(.hover)
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text(tr("카디널리티"))
                        Picker("", selection: Binding(get: { r.cardinality }, set: { var x = r; x.cardinality = $0; set(x) })) {
                            ForEach(ModelRelation.Cardinality.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        Toggle(tr("식별 관계 (FK 가 자식 PK 에 포함)"), isOn: Binding(get: { r.identifying },
                                                                            set: { var x = r; x.identifying = $0; set(x) }))
                        Toggle(tr("선택 (자식 FK NULL 허용)"), isOn: Binding(get: { r.optional },
                                                                       set: { var x = r; x.optional = $0; set(x) }))
                            .disabled(r.identifying)
                    }
                    GridRow {
                        Text(tr("FK 이름"))
                        TextField("fk_\(child.physicalName)_\(parent.physicalName)",
                                  text: Binding(get: { r.name }, set: { var x = r; x.name = $0; set(x) }))
                            .textFieldStyle(.roundedBorder).frame(width: 260)
                            .font(.system(.callout, design: .monospaced))
                        Toggle(tr("DB 에 FK 제약 만들기"), isOn: Binding(get: { r.createConstraint },
                                                                    set: { var x = r; x.createConstraint = $0; set(x) }))
                            .help(tr("끄면 다이어그램에만 보이는 논리 관계가 돼요 (운영 DB 처럼 FK 를 안 거는 경우)"))
                    }
                    GridRow {
                        Text("ON DELETE")
                        Picker("", selection: Binding(get: { r.onDelete }, set: { var x = r; x.onDelete = $0; set(x) })) {
                            ForEach(ModelRelation.Action.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        Text("ON UPDATE")
                        Picker("", selection: Binding(get: { r.onUpdate }, set: { var x = r; x.onUpdate = $0; set(x) })) {
                            ForEach(ModelRelation.Action.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
                Divider()
                Text(tr("컬럼 연결")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(r.pairs, id: \.self) { p in
                    let cc = child.columns.first { $0.id == p.child }
                    let pc = parent.columns.first { $0.id == p.parent }
                    HStack {
                        Text("\(child.displayName).\(cc?.displayName ?? "?")")
                        Text(cc?.physicalName ?? "").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        Image(systemName: "arrow.right")
                        Text("\(parent.displayName).\(pc?.displayName ?? "?")")
                        Text(pc?.physicalName ?? "").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

// MARK: - SQL 추출 (Forward Engineering)

struct ModelSQLSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let model: DataModel
    @State private var kind: DatabaseKind
    @State private var dropFirst = false

    init(model: DataModel) {
        self.model = model
        _kind = State(initialValue: model.kind)
    }

    private var result: Result<String, Error> { Result { try model.ddl(kind: kind, dropFirst: dropFirst) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(tr("SQL 추출 · %@", model.name), systemImage: "doc.text").font(.headline)
                Spacer()
                Picker("", selection: $kind) {
                    ForEach([DatabaseKind.mysql, .postgres, .mssql], id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).fixedSize()
                Toggle(tr("DROP 먼저"), isOn: $dropFirst).toggleStyle(.checkbox)
                    .help(tr("기존 테이블을 지우고 다시 만드는 스크립트 (데이터가 사라져요)"))
            }
            ScrollView {
                Group {
                    switch result {
                    case .success(let sql): Text(sql)
                    case .failure(let e): Text("-- " + e.localizedDescription).foregroundStyle(.red)
                    }
                }
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            if case .failure = result {
                Text(tr("도구 막대의 검사 버튼에서 물리명이 빠진 곳을 확인하세요.")).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if dropFirst {
                    Label(tr("DROP 이 들어 있어요. 운영 DB 에서 실행하지 마세요."), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).font(.callout)
                }
                Spacer()
                Button(tr("닫기")) { dismiss() }.keyboardShortcut(.cancelAction)
                if case .success(let sql) = result {
                    CopyButton(title: tr("복사")) { sql }
                    Button(tr(".sql 저장…")) { save(sql) }
                    Button(tr("쿼리 탭으로 열기")) {
                        app.mode = .query
                        app.addTab(text: sql, title: "DDL · \(model.name)")
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(app.state != .connected)
                    .help(app.state == .connected ? tr("연결된 접속의 새 쿼리 탭에 넣어요. 실행은 직접 하세요.")
                                                  : tr("먼저 접속을 연결하세요."))
                }
            }
        }
        .padding(16)
        .frame(width: 860, height: 620)
    }

    private func save(_ sql: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "sql") ?? .plainText]
        panel.nameFieldStringValue = "\(model.name).sql"
        if panel.runModal() == .OK, let url = panel.url { SaveFile.write(Data(sql.utf8), to: url) }
    }
}

// MARK: - 매핑 추출 (ES 모델 → PUT 인덱스)

/// ES 설계 모델을 PUT 인덱스 매핑 요청으로 뽑아 콘솔로 열거나 복사한다 (SQL 추출의 ES 판).
struct ESMappingExtractSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let model: DataModel

    private var text: String { ESModelGen.mappingRequests(model) }
    private var indexCount: Int { model.tables.filter { !ESModelGen.indexName($0).isEmpty }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(tr("매핑 추출 · %@", model.name), systemImage: "doc.text").font(.headline)
                Spacer()
                Text(tr("인덱스 %@개", "\(indexCount)")).foregroundStyle(.secondary).font(.callout)
            }
            Text(tr("인덱스 이름·필드 이름은 물리명(영문)으로 써야 ES 에서 만들어져요."))
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(text.isEmpty ? tr("아직 인덱스가 없어요. 테이블(인덱스)을 추가하세요.") : text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Text(tr("콘솔은 한 번에 요청 하나만 보내요. 여러 인덱스는 위에서부터 하나씩 보내세요."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(tr("닫기")) { dismiss() }.keyboardShortcut(.cancelAction)
                if !text.isEmpty {
                    CopyButton(title: tr("복사")) { text }
                    Button(tr("콘솔로 열기")) {
                        if let es = app.selectedES {
                            es.consoleText = text
                            es.consoleReloadToken += 1
                            app.mode = .query
                        }
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(app.selectedES == nil)
                    .help(app.selectedES == nil ? tr("먼저 ES 접속을 연결하세요.")
                                                : tr("연결된 ES 콘솔에 넣어요. 보내기는 직접 하세요."))
                }
            }
        }
        .padding(16)
        .frame(width: 760, height: 560)
    }
}

// MARK: - 비교 · 적용 (ES 모델 ↔ 라이브 인덱스 진단)

/// 설계 모델을 라이브 인덱스 매핑과 비교해 "즉시 추가" 와 "reindex 필요" 를 진단하고 콘솔로 넘긴다.
struct ESMappingSyncSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let model: DataModel
    @State private var loaded = false

    private var es: ESWorkspace? { app.selectedES }

    private func isLive(_ t: ModelTable) -> Bool {
        guard let es else { return false }
        let n = ESModelGen.indexName(t)
        return es.visibleIndices.contains { $0.name == n }
    }

    private func plan(for t: ModelTable) -> ESMappingDiff.Plan? {
        guard let es else { return nil }
        let live = es.modelFields[ESModelGen.indexName(t)] ?? []
        return ESMappingDiff.plan(model: ESMappingDiff.modelFields(t), live: live)
    }

    /// 즉시 추가 대상 필드의 모델 컬럼(옵션 포함)을 고른다.
    private func addedColumns(_ t: ModelTable, _ p: ESMappingDiff.Plan) -> [ModelColumn] {
        let names = Set(p.added.map(\.name))
        return t.columns.filter { names.contains(ESModelGen.fieldName($0)) }
    }

    private func openConsole(_ text: String) {
        es?.consoleText = text
        es?.consoleReloadToken += 1
        app.mode = .query
        dismiss()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(tr("비교 · 적용 · %@", model.name), systemImage: "arrow.left.arrow.right").font(.headline)
            if es == nil {
                Text(tr("먼저 ES 접속을 연결하세요.")).foregroundStyle(.secondary)
            } else if !loaded {
                HStack { ProgressView().controlSize(.small); Text(tr("라이브 매핑 불러오는 중…")) }
                    .foregroundStyle(.secondary)
            } else if model.tables.isEmpty {
                Text(tr("모델에 인덱스가 없어요.")).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(model.tables) { t in row(t) }
                    }
                    .padding(.vertical, 4)
                }
            }
            Spacer(minLength: 0)
            HStack {
                Text(tr("적용(보내기)은 콘솔에서 직접 하세요. 원본 인덱스는 보존돼요."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(tr("닫기")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 720, height: 540)
        .task { await load() }
    }

    private func load() async {
        await es?.loadAllModelFields(force: true)
        loaded = true
    }

    @ViewBuilder
    private func row(_ t: ModelTable) -> some View {
        let index = ESModelGen.indexName(t)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "tablecells").foregroundStyle(Color.accentColor)
                Text(index.isEmpty ? tr("(이름 없음)") : index).font(.headline)
                Spacer()
            }
            if index.isEmpty {
                Text(tr("인덱스 이름이 없어요.")).font(.callout).foregroundStyle(.orange)
            } else if !isLive(t) {
                Label(tr("라이브에 없는 새 인덱스 — '매핑 추출'로 생성하세요."), systemImage: "plus.circle")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let p = plan(for: t) {
                if !p.hasChanges {
                    Label(tr("변경 없음 — 라이브 매핑과 같아요."), systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(.green)
                } else {
                    if !p.added.isEmpty {
                        Text(tr("즉시 추가 가능: %@", p.added.map(\.name).joined(separator: ", ")))
                            .font(.callout)
                        Button(tr("즉시 추가 → 콘솔로")) {
                            openConsole(ESModelGen.addFieldsRequest(index: index, columns: addedColumns(t, p)))
                        }
                        .buttonStyle(.bordered)
                    }
                    if p.needsReindex {
                        if !p.typeChanged.isEmpty {
                            Text(tr("타입 변경: %@", p.typeChanged.map { "\($0.name)" }.joined(separator: ", ")))
                                .font(.callout).foregroundStyle(.orange)
                        }
                        if !p.removed.isEmpty {
                            Text(tr("삭제: %@", p.removed.map(\.name).joined(separator: ", ")))
                                .font(.callout).foregroundStyle(.orange)
                        }
                        Label(tr("타입 변경·삭제는 바로 못 고쳐요 → reindex 필요"), systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                        Button(tr("reindex 계획 → 콘솔로")) {
                            openConsole(ESModelGen.reindexRequests(index: index, model: t))
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            Divider()
        }
    }
}

// MARK: - DB 와 비교 (Synchronize)

struct ModelCompareSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let model: DataModel

    var body: some View {
        let result = Result { try model.compare(with: app.tables, dialect: app.dialect) }
        VStack(alignment: .leading, spacing: 10) {
            Label(tr("모델 → %@ / %@ 비교", app.selectedProfile?.name ?? "", app.currentDatabase),
                  systemImage: "arrow.left.arrow.right").font(.headline)
            Text(tr("모델을 기준으로 DB 에 없는 것, 다른 것, DB 에만 있는 것을 보여주고 DB 를 모델에 맞추는 SQL 을 만들어요."))
                .font(.caption).foregroundStyle(.secondary)
            if model.kind != app.selectedProfile?.kind {
                Label(tr("모델 대상 DB(%@)와 접속 DB(%@)가 달라서 타입 차이가 많이 보일 수 있어요.",
                         model.kind.title, app.selectedProfile?.kind.title ?? ""), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.callout)
            }
            switch result {
            case .failure(let e):
                Text(e.localizedDescription).foregroundStyle(.red)
                Spacer()
            case .success(let report):
                HStack(spacing: 14) {
                    Label(tr("DB 에 없음 %@", "\(report.missingCount)"), systemImage: "plus.circle").foregroundStyle(.green)
                    Label(tr("다름 %@", "\(report.differentCount)"), systemImage: "pencil.circle").foregroundStyle(.orange)
                    Label(tr("DB 에만 있음 %@", "\(report.extraCount)"), systemImage: "minus.circle").foregroundStyle(.secondary)
                    Text(tr("일치 테이블 %@", "\(report.matchedTables)")).foregroundStyle(.secondary)
                }
                .font(.callout)
                List(report.items) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(item.table + (item.object.map { ".\($0)" } ?? "")).font(.system(.callout, design: .monospaced))
                            Spacer()
                            Text(item.kind.rawValue).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(item.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 200)
                Text(tr("DB 를 모델에 맞추는 SQL (DB 에만 있는 것은 지우지 않아요)")).font(.caption.weight(.semibold))
                ScrollView {
                    Text(report.fixScript.isEmpty ? tr("-- 차이가 없어요.") : report.fixScript)
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: 160)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Spacer()
                    Button(tr("닫기")) { dismiss() }.keyboardShortcut(.cancelAction)
                    CopyButton(title: tr("복사")) { report.fixScript }
                    Button(tr("쿼리 탭으로 열기")) {
                        app.mode = .query
                        app.addTab(text: report.fixScript, title: "SYNC · \(model.name)")
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(report.fixScript.isEmpty)
                }
            }
            if case .failure = result {
                HStack { Spacer(); Button(tr("닫기")) { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
        .padding(16)
        .frame(width: 820, height: 640)
    }
}

// MARK: - 리버스 엔지니어링

struct ReverseEngineerSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<String> = []
    @State private var filter = ""
    @State private var inferred = true
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(tr("리버스 엔지니어링"), systemImage: "arrow.uturn.backward.square").font(.headline)
            if !app.canReverseEngineer {
                Text(tr("SQL DB 접속을 연결하고 스키마를 불러온 뒤 다시 열어 주세요.")).foregroundStyle(.secondary)
                Spacer()
                HStack { Spacer(); Button(tr("닫기")) { dismiss() }.keyboardShortcut(.cancelAction) }
            } else {
                Text(tr("%@ / %@ 의 테이블 구조를 모델로 가져와요. 코멘트 첫 줄은 논리명, 나머지는 설명이 되고, FK 는 관계가 돼요.",
                        app.selectedProfile?.name ?? "", app.currentDatabase))
                    .font(.caption).foregroundStyle(.secondary)
                TextField(tr("모델 이름"), text: $name).textFieldStyle(.roundedBorder)
                HStack {
                    TextField(tr("테이블 검색"), text: $filter).textFieldStyle(.roundedBorder)
                    Button(tr("모두")) { picked = Set(shown.map(\.name)) }
                    Button(tr("해제")) { picked.removeAll() }
                }
                List(shown) { t in
                    Toggle(isOn: Binding(get: { picked.contains(t.name) },
                                         set: { if $0 { picked.insert(t.name) } else { picked.remove(t.name) } })) {
                        HStack {
                            Text(t.name).font(.system(.callout, design: .monospaced))
                            if let l = logicalName(t.comment) { Text(l).foregroundStyle(.secondary) }
                            Spacer()
                            Text(tr("컬럼 %@", "\(t.columns.count)")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
                Toggle(tr("FK 제약이 없어도 컬럼 이름으로 관계 추정 (FK 제약 없는 논리 관계로 들어가요)"), isOn: $inferred)
                    .toggleStyle(.checkbox)
                HStack {
                    Text(tr("%@개 선택", "\(picked.count)")).foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(tr("모델 만들기")) { create() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(picked.isEmpty)
                }
            }
        }
        .padding(16)
        .frame(width: 620, height: 600)
        .onAppear {
            if name.isEmpty { name = "\(app.currentDatabase) " + tr("모델") }
            if picked.isEmpty {
                picked = app.selectedTables.isEmpty ? Set(app.tables.prefix(200).map(\.name)) : app.selectedTables
            }
        }
    }

    private var shown: [TableMeta] {
        filter.isEmpty ? app.tables : app.tables.filter { $0.name.localizedCaseInsensitiveContains(filter)
            || $0.comment.localizedCaseInsensitiveContains(filter) }
    }

    private func create() {
        let tables = app.tables.filter { picked.contains($0.name) }
        let names = Set(tables.map(\.name))
        let guesses = inferred ? DiagramLayout.inferredRelations(app.tables)
            .filter { names.contains($0.table) && names.contains($0.referencedTable) } : []
        let m = DataModel.reverse(tables, name: name.isEmpty ? app.currentDatabase : name,
                                  kind: app.selectedProfile?.kind ?? .mysql, inferred: guesses)
        app.modeling.add(m)
        app.mode = .modeling
        app.log(.info, .schema, tr("리버스 엔지니어링 · %@ · 테이블 %@개 · 관계 %@개", m.name, "\(m.tables.count)", "\(m.relations.count)"))
        dismiss()
    }
}
