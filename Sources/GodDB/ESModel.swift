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
    var result: QueryResult?
    var rawJSON: String = ""
    var running = false
    var errorText: String?
    /// 쓰기 요청을 보내기 전 확인 대기 (읽기전용이 아닐 때)
    var pendingWrite: ESRequest?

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
    }

    func loadInfo() async { info = await session.info }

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
            pendingWrite = req          // 확인창 → confirmPendingWrite()
            return
        }
        await perform(req)
    }

    func confirmPendingWrite() async {
        guard let req = pendingWrite else { return }
        pendingWrite = nil
        await perform(req)
    }

    func cancelPendingWrite() { pendingWrite = nil }

    private func perform(_ req: ESRequest) async {
        running = true
        defer { running = false }
        let started = Date()
        do {
            let body = req.body.isEmpty ? nil : Data(req.body.utf8)
            let data = try await QueryAudit.labeled(tr("콘솔")) {
                try await session.request(method: req.method, path: req.path, body: body)
            }
            rawJSON = ESResultMap.prettyJSON(data)
            if req.path.lowercased().contains("/_search") {
                result = ESResultMap.table(from: data, elapsed: Date().timeIntervalSince(started))
            } else {
                result = nil     // 검색 외 응답은 JSON 으로만
            }
            if req.isWrite { await reloadIndices() }   // 색인/삭제/매핑 변경 후 목록 갱신
        } catch {
            errorText = (error as? ESError)?.errorDescription ?? ErrorText.describe(error).message
            result = nil
            rawJSON = ""
        }
    }

    func close() async {}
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
