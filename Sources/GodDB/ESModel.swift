import Foundation
import GodDBCore

/// Elasticsearch / OpenSearch 접속 하나의 화면 상태 (Redis 의 RedisWorkspace 에 대응).
@MainActor
@Observable
final class ESWorkspace {
    let profileID: UUID
    let session: ESSession
    weak var app: AppState?

    var info: ESServerInfo?
    var indices: [ESIndexInfo] = []
    /// 인덱스 → alias 목록
    var aliases: [String: [String]] = [:]
    var indicesLoading = false
    var showSystemIndices = false

    // 콘솔 (OpenSearch Dev Tools 식 범용 요청)
    /// 사이드바에서 고른 인덱스 (표시 강조용)
    var selectedIndex: String = ""
    var consoleText: String = "GET _cat/indices"
    /// 저장된 요청을 불러올 때 올려서 TextEditor 를 강제로 다시 그린다 (포커스 중 외부 변경 누락 방지)
    var consoleReloadToken = 0
    var result: QueryResult?
    var rawJSON: String = ""
    var running = false
    var errorText: String?
    /// 인덱스 관리 시트 라우팅 (추가 · 매핑수정 · 리인덱스). List Section 안이 아니라
    /// 안정적인 본문 뷰에서 present 하려고 워크스페이스가 들고 있는다 (취소 시 재표시 루프 방지)
    var indexSheet: ESIndexSheet?
    /// 매핑 수정 시트에 보여줄, 역설계한 현재 필드 목록
    var mappingFields: [ESField] = []
    var mappingFieldsLoading = false
    /// 모델 캔버스용 인덱스별 필드 캐시 (역설계)
    var modelFields: [String: [ESField]] = [:]
    /// 쓰기 요청을 보내기 전 확인 대기 (읽기전용이 아닐 때)
    var pendingWrite: ESRequest?
    /// 확인 대기 중인 쓰기의 감사 라벨 (예: "인덱스 삭제")
    var pendingLabel: String = ""
    /// 확인창에 보여줄 사람이 읽기 좋은 설명 (없으면 method+path)
    var pendingSummary: String = ""

    // 저장된 요청 (SQL 저장 쿼리의 ES 판 — 전역, 모든 접속 공용)
    var savedRequests: [ESSavedRequest] = []
    /// 저장 시트 이름 입력 (시트 표시는 indexSheet == .saveRequest 로)
    var saveRequestName = ""

    // 조회 히스토리 (SQL 히스토리와 같은 저장소 QueryHistory 공용, 이 접속 것만 추려 보여준다)
    var consoleHistory: [HistoryEntry] = []

    var name: String { session.profile.name }
    var readOnly: Bool { session.profile.readOnly }
    var visibleIndices: [ESIndexInfo] { showSystemIndices ? indices : indices.filter { !$0.isSystem } }

    /// 콘솔에 인덱스 검색 요청을 채운다 (사이드바에서 인덱스 클릭 시)
    func fillSearch(index: String) {
        selectedIndex = index
        let target = index.isEmpty ? "_all" : index
        consoleText = "GET \(target)/_search\n{\n  \"query\": { \"match_all\": {} },\n  \"size\": 50\n}"
    }

    init(profileID: UUID, session: ESSession, app: AppState) {
        self.profileID = profileID
        self.session = session
        self.app = app
        self.info = nil
        self.savedRequests = ESSavedRequestStore.shared.load().sorted
    }

    func loadInfo() async { info = await session.info }

    // MARK: - 저장된 요청

    /// 저장 시트 열기 (현재 콘솔 내용이 비어 있으면 무시). 기본 이름은 첫 줄.
    func beginSaveRequest() {
        let text = consoleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        saveRequestName = ESSavedRequest.defaultName(for: text)
        indexSheet = .saveRequest
    }

    /// 저장 확정: 같은 이름이면 덮어쓰기
    func commitSaveRequest() {
        let text = consoleText.trimmingCharacters(in: .whitespacesAndNewlines)
        let nm = saveRequestName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !nm.isEmpty else { return }
        var lib = ESSavedRequestStore.shared.load()
        lib.upsert(name: nm, text: text)
        ESSavedRequestStore.shared.save(lib)
        savedRequests = lib.sorted
    }

    /// 메뉴에서 저장 요청 클릭: 콘솔이 비어 있으면 바로 넣고, 내용이 있으면 "아래에 추가할까요?" 확인 시트
    func requestLoadSaved(_ req: ESSavedRequest) {
        if consoleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            applySavedRequest(req)
        } else {
            indexSheet = .confirmLoad(req)
        }
    }

    /// 텍스트를 콘솔에 "아래줄에 추가"한다 (비어 있으면 그대로 넣음). 저장요청·히스토리 공용.
    /// 포커스 중 TextEditor 가 외부 변경을 놓치는 걸 막으려 토큰을 올려 다시 그린다.
    func appendConsoleText(_ text: String) {
        if consoleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            consoleText = text
        } else {
            var base = consoleText
            while base.hasSuffix("\n") { base.removeLast() }   // 끝 빈 줄 정리
            consoleText = base + "\n\n" + text                 // 한 줄 띄워 아래에 추가
        }
        consoleReloadToken += 1
    }

    /// 저장된 요청을 콘솔에 불러오기 (아래줄에 추가) + 사용 시각 갱신
    func applySavedRequest(_ req: ESSavedRequest) {
        appendConsoleText(req.text)
        var lib = ESSavedRequestStore.shared.load()
        lib.markUsed(req.id)
        ESSavedRequestStore.shared.save(lib)
        savedRequests = lib.sorted
    }

    func deleteSavedRequest(_ req: ESSavedRequest) {
        var lib = ESSavedRequestStore.shared.load()
        lib.delete(req.id)
        ESSavedRequestStore.shared.save(lib)
        savedRequests = lib.sorted
    }

    // MARK: - 조회 히스토리

    /// 이 접속의 히스토리를 SQL과 같은 저장소에서 추려 불러온다 (디스크 I/O 는 백그라운드).
    func loadConsoleHistory() async {
        let id = profileID
        let list = await Task.detached {
            QueryHistory.filter(QueryHistory.shared.all(), query: "", profileID: id)
        }.value
        consoleHistory = Array(list.prefix(50))
    }

    /// 실행한 요청 한 건을 히스토리에 남긴다 (SQL 히스토리와 같은 저장소). 로컬 목록에도 즉시 반영.
    func recordHistory(_ req: ESRequest, ms: Int, ok: Bool, summary: String?) {
        let text = req.body.isEmpty ? "\(req.method) \(req.path)"
                                    : "\(req.method) \(req.path)\n\(req.body)"
        let db = selectedIndex.isEmpty ? "Elasticsearch" : selectedIndex
        let entry = HistoryEntry(profileID: profileID, profileName: name, database: db,
                                 sql: text, elapsedMs: ms, ok: ok, summary: summary)
        consoleHistory.insert(entry, at: 0)
        if consoleHistory.count > 50 { consoleHistory.removeLast(consoleHistory.count - 50) }
        DispatchQueue.global(qos: .utility).async { QueryHistory.shared.append(entry) }
    }

    /// 히스토리 요청을 콘솔로: 비어 있으면 바로 넣고, 내용이 있으면 "아래에 추가할까요?" 확인 시트
    func requestLoadHistory(_ text: String) {
        if consoleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            appendConsoleText(text)
        } else {
            indexSheet = .confirmLoadHistory(text)
        }
    }

    func reloadIndices() async {
        indicesLoading = true
        defer { indicesLoading = false }
        do {
            let idx = try await session.indices()
            let al = (try? await session.aliases()) ?? [:]
            indices = idx
            aliases = al
        } catch {
            app?.logError(error, .schema, context: tr("[%@] 인덱스 목록을 불러오지 못했어요", name))
        }
    }

    /// 보내기(⌘↩/▶): 콘솔 요청을 파싱해, 쓰기면 안전장치를 거치고 아니면 바로 보낸다
    func run() async {
        errorText = nil
        guard let req = ESRequest.parse(consoleText) else {
            errorText = tr("요청을 입력하세요. 예: GET _cat/indices")
            return
        }
        if req.isWrite {
            if readOnly {
                errorText = tr("읽기전용 접속이에요. 쓰기 요청(색인·삭제·매핑 변경)은 막혀 있어요.")
                result = nil
                return
            }
            queueWrite(req, label: tr("콘솔"))   // 확인창 → confirmPendingWrite()
            return
        }
        await perform(req)
    }

    /// 쓰기 요청을 확인 대기열에 올린다 (읽기전용이면 막는다). 메뉴 액션 · 콘솔 공용.
    func queueWrite(_ req: ESRequest, label: String, summary: String = "") {
        guard req.isWrite else { Task { await perform(req, label: label) }; return }
        if readOnly {
            errorText = tr("읽기전용 접속이에요. 쓰기 요청(색인·삭제·매핑 변경)은 막혀 있어요.")
            result = nil
            return
        }
        errorText = nil
        pendingLabel = label
        pendingSummary = summary
        pendingWrite = req
    }

    func confirmPendingWrite() async {
        guard let req = pendingWrite else { return }
        let label = pendingLabel.isEmpty ? tr("콘솔") : pendingLabel
        pendingWrite = nil
        await perform(req, label: label)
    }

    func cancelPendingWrite() { pendingWrite = nil }

    private func perform(_ req: ESRequest, label: String = tr("콘솔")) async {
        running = true
        defer { running = false }
        let started = Date()
        do {
            let body = req.body.isEmpty ? nil : Data(req.body.utf8)
            let data = try await QueryAudit.labeled(label) {
                try await session.request(method: req.method, path: req.path, body: body)
            }
            rawJSON = ESResultMap.prettyJSON(data)
            if req.path.lowercased().contains("/_search") {
                result = ESResultMap.table(from: data, elapsed: Date().timeIntervalSince(started))
            } else {
                result = nil     // 검색 외 응답은 JSON 으로만
            }
            if req.isWrite { await reloadIndices() }   // 색인/삭제/매핑 변경 후 목록 갱신
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            recordHistory(req, ms: ms, ok: true, summary: result?.message)
        } catch {
            errorText = (error as? ESError)?.errorDescription ?? ErrorText.describe(error).message
            result = nil
            rawJSON = ""
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            recordHistory(req, ms: ms, ok: false, summary: errorText)
        }
    }

    func close() async {}
}

// MARK: - 인덱스 관리 액션 (추가 · 삭제 · 수정 · 리인덱스)

extension ESWorkspace {
    /// 인덱스 매핑 보기 (읽기) — 콘솔에 GET _mapping 을 채우고 바로 보낸다
    func showMapping(_ index: String) {
        selectedIndex = index
        consoleText = "GET /\(index)/_mapping"
        Task { await run() }
    }

    /// 모델 캔버스용: 보이는 인덱스 전부의 필드를 역설계해 캐시에 채운다 (ER 배치 계산에 필요)
    func loadAllModelFields(force: Bool = false) async {
        for idx in visibleIndices {
            await loadModelFields(idx.name, force: force)
        }
    }

    /// 모델 캔버스용: 인덱스 하나의 필드를 역설계해 캐시에 넣는다 (이미 있으면 다시 안 읽음, force 로 강제)
    func loadModelFields(_ index: String, force: Bool = false) async {
        if !force, modelFields[index] != nil { return }
        do {
            let data = try await QueryAudit.labeled(tr("매핑")) {
                try await session.request(method: "GET", path: "/\(index)/_mapping", body: nil)
            }
            modelFields[index] = ESMapping.fields(from: data)
        } catch {
            modelFields[index] = []
        }
    }

    /// 매핑 수정 시트용: 현재 필드 목록을 역설계해 불러온다 (읽기)
    func loadMappingFields(_ index: String) async {
        mappingFieldsLoading = true
        defer { mappingFieldsLoading = false }
        do {
            let data = try await QueryAudit.labeled(tr("매핑")) {
                try await session.request(method: "GET", path: "/\(index)/_mapping", body: nil)
            }
            mappingFields = ESMapping.fields(from: data)
        } catch {
            mappingFields = []
        }
    }

    /// 인덱스 삭제 — DELETE. 확인은 삭제 시트가 하므로(컨텍스트메뉴→다이얼로그 충돌 회피) 바로 실행한다.
    func runDeleteIndex(_ index: String) async {
        await runWrite(ESRequest(method: "DELETE", path: "/\(index)", body: ""), label: tr("인덱스 삭제"))
    }

    /// 시트에서 온 쓰기를 바로 실행한다. 시트의 폼 + 버튼이 곧 확인이라 확인창을 또 띄우지 않는다.
    /// (시트가 닫히는 것과 확인창이 뜨는 게 같은 사이클에 겹치면 확인창이 바로 취소돼 요청이 안 나감)
    func runWrite(_ req: ESRequest, label: String) async {
        if readOnly {
            errorText = tr("읽기전용 접속이에요. 쓰기 요청(색인·삭제·매핑 변경)은 막혀 있어요.")
            result = nil
            return
        }
        await perform(req, label: label)
    }

    /// 인덱스 생성 — PUT /name {매핑}
    func createIndex(name: String, bodyJSON: String) async {
        let body = bodyJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        await runWrite(ESRequest(method: "PUT", path: "/\(name)", body: body), label: tr("인덱스 생성"))
    }

    /// 필드 추가 — PUT /index/_mapping (매핑에 필드 추가는 즉시 반영된다)
    func addField(index: String, field: String, type: String) async {
        let body = "{\n  \"properties\": {\n    \"\(field)\": { \"type\": \"\(type)\" }\n  }\n}"
        await runWrite(ESRequest(method: "PUT", path: "/\(index)/_mapping", body: body), label: tr("필드 추가"))
    }

    /// 리인덱스 — POST _reindex. 타입 변경 · 필드 삭제처럼 매핑 불변 제약을 우회할 때.
    func reindex(source: String, dest: String) async {
        let body = "{\n  \"source\": { \"index\": \"\(source)\" },\n  \"dest\": { \"index\": \"\(dest)\" }\n}"
        await runWrite(ESRequest(method: "POST", path: "/_reindex", body: body), label: tr("리인덱스"))
    }

    // MARK: - 애널라이저 테스트 (_analyze)

    /// `_analyze` 로 텍스트가 어떻게 토큰화되는지 테스트한다 (읽기). 콘솔 결과는 건드리지 않고 토큰을 돌려준다.
    /// index 가 비면 전역(`/_analyze`), 있으면 인덱스 범위. field 를 주면 그 필드의 애널라이저를 쓴다.
    func runAnalyze(index: String, analyzer: String?, field: String?, text: String) async -> (tokens: [ESToken], error: String?) {
        let path = index.trimmingCharacters(in: .whitespaces).isEmpty ? "/_analyze" : "/\(index)/_analyze"
        let body = ESAnalyze.body(analyzer: analyzer, field: field, text: text)
        do {
            let data = try await QueryAudit.labeled(tr("애널라이저 테스트")) {
                try await session.request(method: "POST", path: path, body: Data(body.utf8))
            }
            return (ESAnalyze.tokens(from: data), nil)
        } catch {
            let msg = (error as? ESError)?.errorDescription ?? ErrorText.describe(error).message
            return ([], msg)
        }
    }

    // MARK: - 별칭(alias)

    /// 별칭 붙이기 — POST /_aliases {add}
    func addAlias(index: String, alias: String) async {
        let body = ESAliasActions.body([.add(index: index, alias: alias)])
        await runWrite(ESRequest(method: "POST", path: "/_aliases", body: body), label: tr("별칭 추가"))
    }

    /// 별칭 떼기 — POST /_aliases {remove}
    func removeAlias(index: String, alias: String) async {
        let body = ESAliasActions.body([.remove(index: index, alias: alias)])
        await runWrite(ESRequest(method: "POST", path: "/_aliases", body: body), label: tr("별칭 제거"))
    }

    /// 무중단 cutover — 별칭을 old 에서 떼고 new 에 붙인다 (한 요청, 원자적)
    func cutoverAlias(alias: String, from old: String, to new: String) async {
        let body = ESAliasActions.cutoverBody(alias: alias, from: old, to: new)
        await runWrite(ESRequest(method: "POST", path: "/_aliases", body: body), label: tr("별칭 전환"))
    }

    /// 마이그레이션 — 설계기에서 고친 매핑으로 새 인덱스를 만들고(PUT) 원본을 리인덱스(POST)로 옮긴다.
    /// 원본은 그대로 둔다. 생성이 실패하면 리인덱스는 하지 않는다.
    func migrate(source: String, dest: String, bodyJSON: String) async {
        errorText = nil
        let body = bodyJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        await runWrite(ESRequest(method: "PUT", path: "/\(dest)", body: body), label: tr("인덱스 생성"))
        if errorText != nil { return }   // 새 인덱스 생성 실패면 리인덱스 중단
        await reindex(source: source, dest: dest)
    }
}

extension AppState {
    var selectedES: ESWorkspace? {
        selectedProfileID.flatMap { esWorkspaces[$0] }
    }

    func connectES(_ profile: ConnectionProfile, password: String?, route: String = "") async {
        let id = profile.id
        do {
            let s = try await ESSession.connect(profile: profile, password: password,
                                                passwordProvider: keychainPasswordProvider(profile))
            let ws = ESWorkspace(profileID: id, session: s, app: self)
            esWorkspaces[id] = ws
            updateConnection(id) { $0.state = .connected }
            noteConnected(id)
            let ver = (await s.info)?.versionText ?? "Elasticsearch"
            log(.success, .connection, tr("%@ 연결됨", "\(profile.name)") + " · " + ver
                + (profile.readOnly ? tr(" (읽기전용)") : ""),
                audit: AuditRecord(.connect, target: profile.name,
                                   result: "성공 · " + ver + (profile.readOnly ? " (읽기전용)" : ""),
                                   statement: route))
            await ws.reloadIndices()
        } catch {
            let message = logError(error, .connection, context: tr("%@ 연결 실패", "\(profile.name)"),
                                   audit: AuditRecord(.connect, target: profile.name, statement: route))
            updateConnection(id) { $0.state = .failed(message) }
            if presentSecurityPrompt(for: error, profile: profile) { return }
            var authFailed = ErrorText.isAuthFailure(error)
            if case .http(let st, _)? = error as? ESError, st == 401 || st == 403 { authFailed = true }
            if authFailed {
                sessionPasswords[id] = nil
                passwordPrompt = PasswordPrompt(profile: profile, message: tr("비밀번호가 틀렸어요. 다시 입력해 주세요."))
            }
        }
    }

    func disconnectES(_ id: UUID, reason: String? = nil, auditResult: String = "") async {
        guard let ws = esWorkspaces[id] else { return }
        await ws.close()
        await ws.session.close()
        esWorkspaces[id] = nil
        log(reason == nil ? .info : .warning, .connection, reason ?? tr("%@ 연결 끊음", ws.name),
            audit: AuditRecord(.disconnect, target: ws.name, result: auditResult))
    }
}
