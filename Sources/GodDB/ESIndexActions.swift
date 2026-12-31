import SwiftUI
import GodDBCore

/// ES 필드 타입 (자주 쓰는 것)
enum ESFieldType: String, CaseIterable, Identifiable {
    case keyword, text, long, integer, double, float, boolean, date, object, nested, geo_point, ip
    var id: String { rawValue }
}

/// 인덱스 이름 규칙 (앱에서 ES 보다 엄격하게): 영문 소문자·숫자·.-_ 만, _ - + . 로 시작 금지.
/// 한글·공백·대문자를 막는다. 반환값이 nil 이면 올바른 이름.
func esIndexNameError(_ raw: String) -> String? {
    let n = raw.trimmingCharacters(in: .whitespaces)
    if n.isEmpty { return nil }   // 빈 값은 버튼 비활성으로만 처리 (문구 없음)
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
    if n.unicodeScalars.contains(where: { !allowed.contains($0) }) {
        return tr("영문 소문자·숫자·.-_ 만 쓸 수 있어요 (한글·공백·대문자 불가).")
    }
    if let f = n.first, "_-+.".contains(f) { return tr("이름은 _ - + . 로 시작할 수 없어요.") }
    return nil
}

func esValidIndexName(_ raw: String) -> Bool {
    let n = raw.trimmingCharacters(in: .whitespaces)
    return !n.isEmpty && esIndexNameError(n) == nil
}

/// 필드 이름 규칙: 영문·숫자·_- 만 (한글·공백·특수문자 불가). nil 이면 올바름.
func esFieldNameError(_ raw: String) -> String? {
    let n = raw.trimmingCharacters(in: .whitespaces)
    if n.isEmpty { return nil }
    let allowed = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
    if n.unicodeScalars.contains(where: { !allowed.contains($0) }) {
        return tr("필드 이름은 영문·숫자·_- 만 돼요 (한글·공백 불가).")
    }
    return nil
}

func esValidFieldName(_ raw: String) -> Bool {
    let n = raw.trimmingCharacters(in: .whitespaces)
    return !n.isEmpty && esFieldNameError(n) == nil
}

// MARK: - 인덱스 추가 (필드 설계기)

/// 설계 중인 필드 한 줄
struct ESDraftField: Identifiable, Equatable {
    let id = UUID()
    var name: String = ""
    var type: ESFieldType = .keyword
}

struct ESAddIndexSheet: View {
    @Bindable var es: ESWorkspace
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var fields: [ESDraftField] = [ESDraftField(name: "name", type: .keyword)]
    @State private var rawMode = false
    @State private var bodyJSON = ""   // JSON 직접 모드에서 편집

    private var validName: Bool { esValidIndexName(name) }
    /// 비어 있지 않은 필드 중 이름 규칙 위반이 있나
    private var hasInvalidFieldName: Bool {
        fields.contains { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty && esFieldNameError($0.name) != nil }
    }
    /// 필드 설계 → 생성될 PUT 본문
    private var generatedBody: String {
        ESMapping.createBody(fields: fields.map { (name: $0.name, type: $0.type.rawValue) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("인덱스 추가")).font(.headline)
            TextField(tr("인덱스 이름 (소문자)"), text: $name)
                .textFieldStyle(.roundedBorder)
            if let err = esIndexNameError(name) {
                Text(err).font(.caption).foregroundStyle(.red)
            }

            Picker("", selection: $rawMode) {
                Text(tr("필드로 설계")).tag(false)
                Text(tr("JSON 직접")).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()

            if rawMode {
                TextEditor(text: $bodyJSON)
                    .font(.system(.callout, design: .monospaced))
                    .frame(minHeight: 160)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.3)))
            } else {
                GroupBox(tr("필드")) {
                    VStack(spacing: 6) {
                        ForEach($fields) { $f in
                            HStack(spacing: 6) {
                                TextField(tr("필드 이름"), text: $f.name).textFieldStyle(.roundedBorder)
                                Picker("", selection: $f.type) {
                                    ForEach(ESFieldType.allCases) { Text($0.rawValue).tag($0) }
                                }
                                .labelsHidden().frame(width: 120)
                                Button {
                                    fields.removeAll { $0.id == f.id }
                                } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .disabled(fields.count <= 1)
                            }
                        }
                        if hasInvalidFieldName {
                            Text(tr("필드 이름은 영문·숫자·_- 만 돼요 (한글·공백 불가)."))
                                .font(.caption).foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button { fields.append(ESDraftField()) } label: {
                            Label(tr("필드 추가"), systemImage: "plus")
                        }
                        .buttonStyle(.borderless)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(6)
                }
                DisclosureGroup(tr("생성될 매핑 보기")) {
                    Text(generatedBody)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack {
                Spacer()
                Button(tr("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("만들기")) {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    let b = rawMode ? bodyJSON : generatedBody
                    Task { await es.createIndex(name: n, bodyJSON: b) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!validName || (!rawMode && hasInvalidFieldName))
            }
        }
        .padding(16)
        .frame(width: 460)
        // JSON 모드로 처음 들어가면 현재 필드 설계로 채워 준다
        .onChange(of: rawMode) { _, now in
            if now, bodyJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                bodyJSON = generatedBody
            }
        }
    }
}

// MARK: - 매핑 수정 (필드 추가) + 리인덱스 안내

struct ESEditMappingSheet: View {
    @Bindable var es: ESWorkspace
    let index: String
    var openReindex: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var field = ""
    @State private var type: ESFieldType = .keyword

    private var validField: Bool { esValidFieldName(field) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("매핑 수정 · %@", index)).font(.headline)

            // 현재 필드 (역설계)
            GroupBox(tr("현재 필드")) {
                Group {
                    if es.mappingFieldsLoading && es.mappingFields.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text(tr("불러오는 중…")) }
                            .font(.caption).foregroundStyle(.secondary)
                    } else if es.mappingFields.isEmpty {
                        Text(tr("필드가 없어요")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(es.mappingFields) { f in
                                    HStack(spacing: 6) {
                                        Text(f.leaf)
                                            .font(.system(.callout, design: .monospaced))
                                            .padding(.leading, CGFloat(f.depth) * 14)
                                        Spacer()
                                        Text(f.type).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 140)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }

            // 필드 추가 (즉시 반영 — 매핑에 필드 추가는 불변 제약이 없다)
            GroupBox(tr("필드 추가 (바로 반영)")) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        TextField(tr("필드 이름"), text: $field).textFieldStyle(.roundedBorder)
                        Picker("", selection: $type) {
                            ForEach(ESFieldType.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().frame(width: 120)
                        Button(tr("추가")) {
                            let f = field.trimmingCharacters(in: .whitespaces)
                            let t = type.rawValue
                            Task { await es.addField(index: index, field: f, type: t) }
                            dismiss()
                        }
                        .disabled(!validField)
                    }
                    if let err = esFieldNameError(field) {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(6)
            }

            // 타입 변경 · 필드 삭제 → 리인덱스 안내
            GroupBox(tr("타입 변경 · 필드 삭제")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("Elasticsearch 는 이미 있는 필드의 타입 변경 · 삭제를 바로 못 해요. 새 인덱스를 만들고 리인덱스로 옮겨야 해요."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    // dismiss 없이 시트 아이템만 교체 → edit 시트가 마이그레이션 설계기로 자연 전환
                    Button(tr("매핑 바꿔 옮기기…")) { openReindex(index) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }

            HStack {
                Button(tr("현재 매핑 보기")) { es.showMapping(index); dismiss() }
                Spacer()
                Button(tr("닫기")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 460)
        .task { await es.loadMappingFields(index) }
    }
}

// MARK: - 마이그레이션 (기존 매핑을 설계기로 불러와 고쳐 새 인덱스로 리인덱스)

/// 기존 인덱스의 매핑을 역설계해 필드 설계기로 띄우고, 타입 변경·필드 삭제·추가를 반영해
/// "새 인덱스 생성 + 리인덱스"로 옮긴다. ES 는 기존 필드의 타입 변경·삭제를 바로 못 하므로.
struct ESMigrateSheet: View {
    @Bindable var es: ESWorkspace
    let source: String
    @Environment(\.dismiss) private var dismiss
    @State private var dest = ""
    @State private var fields: [ESDraftField] = []
    @State private var loaded = false

    private var validDest: Bool {
        let d = dest.trimmingCharacters(in: .whitespaces)
        return esValidIndexName(d) && d != source
    }
    private var hasInvalidFieldName: Bool {
        fields.contains { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty && esFieldNameError($0.name) != nil }
    }
    /// 중첩(object/nested 하위) 필드가 있으면 설계기로는 최상위만 다룬다
    private var hasNested: Bool { es.mappingFields.contains { $0.depth > 0 } }
    private var generatedBody: String {
        ESMapping.createBody(fields: fields.map { (name: $0.name, type: $0.type.rawValue) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("매핑 바꿔 옮기기 · %@", source)).font(.headline)
            Text(tr("원본 '%@' 의 매핑을 불러왔어요. 타입을 바꾸거나 필드를 지우고, 새 인덱스로 옮겨요. 원본은 그대로 둬요.", source))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text(tr("새 인덱스"))
                TextField(tr("새 인덱스 이름"), text: $dest).textFieldStyle(.roundedBorder)
            }
            if let err = esIndexNameError(dest) {
                Text(err).font(.caption).foregroundStyle(.red)
            }

            if es.mappingFieldsLoading && !loaded {
                HStack { ProgressView().controlSize(.small); Text(tr("불러오는 중…")) }
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                GroupBox(tr("필드")) {
                    VStack(spacing: 6) {
                        ForEach($fields) { $f in
                            HStack(spacing: 6) {
                                TextField(tr("필드 이름"), text: $f.name).textFieldStyle(.roundedBorder)
                                Picker("", selection: $f.type) {
                                    ForEach(ESFieldType.allCases) { Text($0.rawValue).tag($0) }
                                }
                                .labelsHidden().frame(width: 120)
                                Button {
                                    fields.removeAll { $0.id == f.id }
                                } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .disabled(fields.count <= 1)
                            }
                        }
                        if hasInvalidFieldName {
                            Text(tr("필드 이름은 영문·숫자·_- 만 돼요 (한글·공백 불가)."))
                                .font(.caption).foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button { fields.append(ESDraftField()) } label: {
                            Label(tr("필드 추가"), systemImage: "plus")
                        }
                        .buttonStyle(.borderless)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(6)
                }
                if hasNested {
                    Text(tr("중첩 필드는 설계기에서 못 바꿔요. 최상위 필드만 반영하고, 중첩 필드는 리인덱스 때 자동 매핑돼요."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup(tr("생성될 매핑 보기")) {
                    Text(generatedBody)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            HStack {
                Spacer()
                Button(tr("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("옮기기")) {
                    let d = dest.trimmingCharacters(in: .whitespaces)
                    let b = generatedBody
                    Task { await es.migrate(source: source, dest: d, bodyJSON: b) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!validDest || hasInvalidFieldName || fields.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 480)
        .onAppear { if dest.isEmpty { dest = source + "_v2" } }
        .task {
            await es.loadMappingFields(source)
            if !loaded {
                // 최상위 필드만 설계기 행으로 (중첩은 리인덱스 자동 매핑에 맡긴다)
                let top = es.mappingFields.filter { $0.depth == 0 }.map {
                    ESDraftField(name: $0.leaf, type: ESFieldType(rawValue: $0.type) ?? .keyword)
                }
                fields = top.isEmpty ? [ESDraftField()] : top
                loaded = true
            }
        }
    }
}

// MARK: - 애널라이저 테스트 (_analyze)

/// 텍스트가 애널라이저/필드로 어떻게 토큰화되는지 테스트한다.
struct ESAnalyzeSheet: View {
    @Bindable var es: ESWorkspace
    let index: String
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var useField = false
    @State private var analyzer = "standard"
    @State private var field = ""
    @State private var tokens: [ESToken] = []
    @State private var error: String?
    @State private var running = false
    @State private var ran = false

    /// 선택 가능한 필드 경로 (역설계)
    private var fieldPaths: [String] { es.mappingFields.map(\.path) }
    private var canRun: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !running
            && (!useField || !field.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("애널라이저 테스트 · %@", index)).font(.headline)
            Text(tr("텍스트가 어떤 토큰으로 쪼개지는지 미리 봐요. 검색이 왜 그렇게 되는지 이해하는 데 좋아요."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("", selection: $useField) {
                Text(tr("애널라이저")).tag(false)
                Text(tr("필드")).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()

            if useField {
                if fieldPaths.isEmpty {
                    Text(tr("필드가 없어요")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker(tr("필드"), selection: $field) {
                        Text(tr("고르기")).tag("")
                        ForEach(fieldPaths, id: \.self) { Text($0).tag($0) }
                    }
                }
            } else {
                Picker(tr("애널라이저"), selection: $analyzer) {
                    ForEach(ESAnalyze.commonAnalyzers, id: \.self) { Text($0).tag($0) }
                }
            }

            Text(tr("테스트할 텍스트")).font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(.callout, design: .monospaced))
                .frame(minHeight: 70, maxHeight: 110)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.3)))

            HStack {
                Button(tr("테스트")) {
                    running = true; error = nil
                    let a: String? = useField ? nil : analyzer
                    let f: String? = useField ? field : nil
                    Task {
                        let r = await es.runAnalyze(index: index, analyzer: a, field: f, text: text)
                        tokens = r.tokens; error = r.error; ran = true; running = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canRun)
                if running { ProgressView().controlSize(.small) }
                Spacer()
                if ran && error == nil { Text(tr("토큰 %@개", "\(tokens.count)")).font(.caption).foregroundStyle(.secondary) }
            }

            // 결과
            if let err = error {
                ScrollView {
                    Text(err).font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.red).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
            } else if ran && tokens.isEmpty {
                Text(tr("토큰이 없어요")).font(.caption).foregroundStyle(.secondary)
            } else if !tokens.isEmpty {
                // 칩 (한눈에)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(tokens) { t in
                            Text(t.token).font(.system(.caption, design: .monospaced))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.tint.opacity(0.18), in: Capsule())
                        }
                    }
                }
                // 상세 (위치·타입)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(tokens) { t in
                            HStack(spacing: 8) {
                                Text("\(t.position)").font(.caption2).foregroundStyle(.secondary)
                                    .frame(width: 24, alignment: .trailing)
                                Text(t.token).font(.system(.callout, design: .monospaced))
                                Spacer()
                                Text(t.type).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 150)
            }

            HStack {
                Spacer()
                Button(tr("닫기")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 460)
        .task {
            await es.loadMappingFields(index)
            if field.isEmpty { field = es.mappingFields.first?.path ?? "" }
        }
    }
}

// MARK: - 별칭(alias) 관리

/// 인덱스의 별칭을 붙이고 떼고, 다른 인덱스로 무중단 전환(cutover)한다.
struct ESAliasSheet: View {
    @Bindable var es: ESWorkspace
    let index: String
    @Environment(\.dismiss) private var dismiss
    @State private var newAlias = ""
    @State private var cutoverAlias = ""
    @State private var cutoverTarget = ""

    private var current: [String] { es.aliases[index] ?? [] }
    /// cutover 대상 후보: 이 인덱스를 뺀 나머지 (시스템 제외)
    private var others: [String] { es.visibleIndices.map(\.name).filter { $0 != index } }
    private var validNewAlias: Bool {
        let a = newAlias.trimmingCharacters(in: .whitespaces)
        return esValidIndexName(a) && !current.contains(a)
    }
    private var canCutover: Bool {
        !cutoverAlias.isEmpty && !cutoverTarget.isEmpty && cutoverTarget != index
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("별칭 관리 · %@", index)).font(.headline)
            Text(tr("별칭은 인덱스의 또 다른 이름이에요. 앱이 별칭으로 접속하면, 뒤의 실제 인덱스를 바꿔도 접속은 그대로예요."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // 현재 별칭
            GroupBox(tr("현재 별칭")) {
                if current.isEmpty {
                    Text(tr("별칭이 없어요")).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                } else {
                    VStack(spacing: 4) {
                        ForEach(current, id: \.self) { a in
                            HStack {
                                Text(a).font(.system(.callout, design: .monospaced))
                                Spacer()
                                Button(role: .destructive) {
                                    Task { await es.removeAlias(index: index, alias: a) }
                                } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .help(tr("이 별칭 떼기"))
                            }
                        }
                    }
                    .padding(6)
                }
            }

            // 별칭 붙이기
            GroupBox(tr("별칭 붙이기")) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        TextField(tr("새 별칭 이름"), text: $newAlias).textFieldStyle(.roundedBorder)
                        Button(tr("붙이기")) {
                            let a = newAlias.trimmingCharacters(in: .whitespaces)
                            Task { await es.addAlias(index: index, alias: a) }
                            newAlias = ""
                        }
                        .disabled(!validNewAlias)
                    }
                    if let err = esIndexNameError(newAlias) {
                        Text(err).font(.caption).foregroundStyle(.red)
                    } else if !newAlias.trimmingCharacters(in: .whitespaces).isEmpty && current.contains(newAlias.trimmingCharacters(in: .whitespaces)) {
                        Text(tr("이미 있는 별칭이에요.")).font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(6)
            }

            // 무중단 전환 (cutover)
            if !current.isEmpty && !others.isEmpty {
                GroupBox(tr("무중단 전환")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(tr("별칭을 다른 인덱스로 한 번에 옮겨요. 접속 중단 없이 전환돼요."))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Picker(tr("별칭"), selection: $cutoverAlias) {
                                Text(tr("고르기")).tag("")
                                ForEach(current, id: \.self) { Text($0).tag($0) }
                            }
                            Picker(tr("대상"), selection: $cutoverTarget) {
                                Text(tr("고르기")).tag("")
                                ForEach(others, id: \.self) { Text($0).tag($0) }
                            }
                        }
                        Button(tr("전환")) {
                            Task { await es.cutoverAlias(alias: cutoverAlias, from: index, to: cutoverTarget) }
                            dismiss()
                        }
                        .disabled(!canCutover)
                    }
                    .padding(6)
                }
            }

            HStack {
                Spacer()
                Button(tr("닫기")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 460)
    }
}

// MARK: - 리인덱스

struct ESReindexSheet: View {
    @Bindable var es: ESWorkspace
    let source: String
    @Environment(\.dismiss) private var dismiss
    @State private var dest = ""

    private var validDest: Bool {
        let d = dest.trimmingCharacters(in: .whitespaces)
        return esValidIndexName(d) && d != source
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("리인덱스")).font(.headline)
            Text(tr("원본 '%@' 의 문서를 대상 인덱스로 복사해요. 대상 인덱스는 미리 원하는 매핑으로 만들어 두세요.", source))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent(tr("원본")) { Text(source).font(.callout.monospaced()) }
            HStack {
                Text(tr("대상"))
                TextField(tr("새 인덱스 이름"), text: $dest).textFieldStyle(.roundedBorder)
            }
            if let err = esIndexNameError(dest) {
                Text(err).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(tr("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("리인덱스")) {
                    let d = dest.trimmingCharacters(in: .whitespaces)
                    Task { await es.reindex(source: source, dest: d) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!validDest)
            }
        }
        .padding(16)
        .frame(width: 440)
        .onAppear { if dest.isEmpty { dest = source + "_v2" } }
    }
}

// MARK: - 저장 요청 불러오기 확인 (콘솔에 내용이 있을 때)

/// 콘솔에 이미 내용이 있을 때, 저장 요청을 아래에 추가할지 확인
struct ESConfirmLoadSheet: View {
    @Bindable var es: ESWorkspace
    let req: ESSavedRequest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("저장된 요청 불러오기")).font(.headline)
            Text(tr("콘솔에 내용이 있어요. '%@' 를 맨 아래에 추가할까요?", req.name))
                .fixedSize(horizontal: false, vertical: true)
            Text(ESSavedRequest.defaultName(for: req.text))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(1)
            HStack {
                Spacer()
                Button(tr("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("아래에 추가")) {
                    es.applySavedRequest(req)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 400)
    }
}

/// 콘솔에 이미 내용이 있을 때, 히스토리 요청을 아래에 추가할지 확인
struct ESConfirmLoadHistorySheet: View {
    @Bindable var es: ESWorkspace
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("조회 히스토리 불러오기")).font(.headline)
            Text(tr("콘솔에 내용이 있어요. '%@' 를 맨 아래에 추가할까요?", ESSavedRequest.defaultName(for: text)))
                .fixedSize(horizontal: false, vertical: true)
            Text(ESSavedRequest.defaultName(for: text))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(1)
            HStack {
                Spacer()
                Button(tr("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("아래에 추가")) {
                    es.appendConsoleText(text)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 400)
    }
}

// MARK: - 인덱스 삭제 확인

/// 인덱스 삭제 확인 시트 (컨텍스트메뉴→확인다이얼로그 충돌을 피하려 시트로 띄운다)
struct ESDeleteIndexSheet: View {
    @Bindable var es: ESWorkspace
    let index: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("인덱스 삭제")).font(.headline)
            Text(tr("인덱스 '%@' 를 삭제해요. 문서가 모두 사라지고 되돌릴 수 없어요.", index))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(tr("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("삭제"), role: .destructive) {
                    Task { await es.runDeleteIndex(index) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 400)
    }
}

// MARK: - 요청 저장

/// 현재 콘솔 요청을 이름 붙여 저장 (SQL 저장 쿼리처럼)
struct ESSaveRequestSheet: View {
    @Bindable var es: ESWorkspace
    @Environment(\.dismiss) private var dismiss

    private var canSave: Bool {
        !es.saveRequestName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var isOverwrite: Bool {
        let n = es.saveRequestName.trimmingCharacters(in: .whitespacesAndNewlines)
        return es.savedRequests.contains { $0.name == n }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("요청 저장")).font(.headline)
            TextField(tr("이름"), text: $es.saveRequestName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if canSave { es.commitSaveRequest(); dismiss() } }
            if isOverwrite {
                Text(tr("같은 이름이 있어요. 저장하면 덮어써요."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            // 미리보기 (첫 줄)
            Text(ESSavedRequest.defaultName(for: es.consoleText))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(1)
            HStack {
                Spacer()
                Button(tr("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("저장")) { es.commitSaveRequest(); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(16)
        .frame(width: 380)
    }
}
