import Foundation

public enum DBError: LocalizedError {
    case readOnlyBlocked
    /// 읽기전용 접속에서 막은 문장 (걸린 단어 · 함수를 알려 준다)
    case readOnlyRejected(SQLText.ReadOnlyViolation)
    case notConnected
    case transactionOpen
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .readOnlyBlocked: return tr("읽기전용 접속이라 이 쿼리는 실행할 수 없어요. (SELECT / SHOW / DESC / EXPLAIN 만 허용)")
        case .readOnlyRejected(let v): return v.message
        case .notConnected: return tr("DB 연결이 끊어졌어요. 다시 연결해 주세요.")
        case .transactionOpen: return tr("커밋하지 않은 트랜잭션이 있어요. 먼저 커밋하거나 롤백해 주세요.")
        case .cancelled: return tr("쿼리를 취소했어요.")
        }
    }
}

/// 접속 하나 (필요하면 SSH 터널 포함). DB 종류에 맞는 드라이버와 문법(Dialect)을 쓴다. 쿼리는 순차 실행된다.
public actor DBSession {
    public nonisolated let profile: ConnectionProfile
    /// 문법. PostgreSQL 접속이 Redshift 로 확인되면 연결 직후 Redshift 용으로 바뀐다 (connect 가 돌려주기 전)
    public nonisolated var dialect: any SQLDialect { dialectBox.value }
    private nonisolated let dialectBox: DialectBox
    private var tunnel: SSHTunnel?
    private var driver: (any DBDriver)?
    /// 다시 연결 · 취소용 연결에 쓰는 주소 (터널을 거쳤다면 로컬 주소)
    private var endpoint: DriverEndpoint?
    /// 서버 쪽 세션 번호 (MySQL CONNECTION_ID, PostgreSQL pid, SQL Server SPID)
    private var serverSessionID: Int?
    /// 실행 중인 문장 수 / 취소 요청 여부
    private var running = 0
    private var cancelRequested = false
    /// 현재 선택된 DB(MySQL/SQL Server) 또는 스키마(PostgreSQL)
    public private(set) var current: String = "" {
        didSet { (driver as? AuditingDriver)?.setDatabase(current) }
    }
    /// 연결의 TLS 상태 (상태창 한 줄 — F9-3)
    public private(set) var tlsStatus: TLSStatus = .off

    // MARK: 트랜잭션 (자동 커밋 / 수동 커밋)
    /// 자동 커밋. 끄면 쓰기 문장을 실행할 때 트랜잭션을 열고, 커밋/롤백할 때까지 반영하지 않는다.
    public private(set) var autoCommit = true
    /// 열린 트랜잭션이 있는지
    public private(set) var inTransaction = false
    /// 전체 내보내기가 연 읽기 스냅샷 트랜잭션 안인지 (사용자 트랜잭션과 따로, #199)
    private var inSnapshot = false
    /// 마지막으로 이 접속을 쓴 시각 (쿼리 · 페이지 · 내보내기 · 스키마 읽기 모두 raw 를 거친다) — 운영 접속 자동 끊기에 쓴다
    public private(set) var lastActivity = Date()
    /// 열린 트랜잭션 안에서 실행한 쓰기 문장 수
    public private(set) var pendingChanges = 0

    public struct TransactionState: Sendable, Equatable {
        public var autoCommit: Bool
        public var open: Bool
        public var changes: Int

        public init(autoCommit: Bool = true, open: Bool = false, changes: Int = 0) {
            self.autoCommit = autoCommit
            self.open = open
            self.changes = changes
        }
    }
    public var transactionState: TransactionState {
        TransactionState(autoCommit: autoCommit, open: inTransaction, changes: pendingChanges)
    }

    public init(profile: ConnectionProfile) {
        self.profile = profile
        self.dialectBox = DialectBox(Dialects.of(profile.kind))
    }

    /// DB 서버 연결(로그인 · 세션 설정까지)에 기다리는 최대 시간. SSH 터널은 따로 15초.
    public static let defaultConnectTimeout: Double = 15

    /// - Parameter passwordProvider: 비밀번호를 그때그때 읽어 오는 곳 (예: 키체인).
    ///   주면 연결한 뒤 세션이 비밀번호를 들고 있지 않고, 취소 · 별도 연결 · 다시 연결 때마다 여기서 읽는다 (메모리에 덜 남게).
    public static func connect(profile: ConnectionProfile, password: String?,
                               passwordProvider: (@Sendable () -> String?)? = nil,
                               timeout: Double = defaultConnectTimeout) async throws -> DBSession {
        let session = DBSession(profile: profile)
        await session.setConnectTimeout(timeout)
        await session.setPasswordProvider(passwordProvider)
        try await session.open(password: password)
        return session
    }

    private var passwordProvider: (@Sendable () -> String?)?
    private func setPasswordProvider(_ p: (@Sendable () -> String?)?) { passwordProvider = p }

    /// 새 연결을 열 때 쓸 주소: 비밀번호를 들고 있지 않으면 읽어 와서 채운다
    private func liveEndpoint() -> DriverEndpoint? {
        guard var e = endpoint else { return nil }
        if e.password == nil, let provider = passwordProvider { e.password = provider() }
        return e
    }

    private var connectTimeout = defaultConnectTimeout
    private func setConnectTimeout(_ t: Double) { connectTimeout = t }

    private func open(password: String?) async throws {
        var host = profile.host
        var port = profile.port
        if let ssh = profile.ssh {
            let t = try SSHTunnel(config: ssh, remoteHost: profile.host, remotePort: profile.port)
            try await t.start()
            tunnel = t
            host = "127.0.0.1"
            port = t.localPort
        }
        let endpoint = DriverEndpoint(
            host: host, port: port,
            serverName: (profile.ssh == nil && !HostResolver.isIPAddress(profile.host)) ? profile.host : nil,
            username: profile.username, password: password,
            database: profile.database, useTLS: profile.useTLS,
            tls: TLSPolicy.of(profile), auditName: profile.name)
        self.endpoint = endpoint
        do {
            try await openDriver(endpoint)
            // 비밀번호를 다시 읽어 올 곳이 있으면 세션은 비밀번호를 들고 있지 않는다
            if passwordProvider != nil { self.endpoint?.password = nil }
        } catch {
            await driver?.close()
            driver = nil
            tunnel?.stop()
            tunnel = nil
            throw error
        }
    }

    /// 드라이버를 열고 감사 기록 드라이버로 감싼다 (#205: 이 뒤로 보내는 모든 문장이 감사 로그에 남는다)
    static func makeDriver(_ kind: DatabaseKind, _ endpoint: DriverEndpoint) async throws -> any DBDriver {
        let inner: any DBDriver = switch kind {
        case .mysql: try await MySQLDriver.connect(endpoint)
        case .postgres: try await PostgresDriver.connect(endpoint)
        case .mssql: try await MSSQLDriver.connect(endpoint)
        case .redis, .elasticsearch: throw DBError.notConnected  // Redis 는 RedisSession 을 쓴다
        }
        let d = AuditingDriver(inner, name: endpoint.auditName, database: endpoint.database)
        if kind == .mssql {
            do {
                _ = try await QueryAudit.labeled(QueryAudit.origin ?? "세션 설정") { try await d.query(MSSQLDriver.sessionDefaultsSQL) }
            } catch {
                await d.close()
                throw error
            }
        }
        return d
    }

    /// 드라이버 연결 + 세션 설정. 드라이버들은 서버가 응답하지 않으면 끝없이 기다리므로 시간 제한을 둔다.
    private func openDriver(_ endpoint: DriverEndpoint) async throws {
        let kind = profile.kind
        let dialect = dialect
        let readOnly = profile.readOnly
        let opened = try await ConnectDeadline.run(seconds: connectTimeout, late: { await $0.driver.close() }) {
            try await Self.prepareDriver(kind, endpoint, dialect: dialect, readOnly: readOnly)
        }
        driver = opened.driver
        if !current.isEmpty { (opened.driver as? AuditingDriver)?.setDatabase(current) }
        tlsStatus = opened.driver.tlsStatus
        serverSessionID = opened.sessionID
        if opened.redshift, !dialect.isRedshift { dialectBox.value = PostgresDialect(redshift: true) }
    }

    struct OpenedDriver: Sendable {
        let driver: any DBDriver
        let sessionID: Int?
        var redshift = false
    }

    static func prepareDriver(_ kind: DatabaseKind, _ endpoint: DriverEndpoint,
                                      dialect: any SQLDialect, readOnly: Bool) async throws -> OpenedDriver {
        try await QueryAudit.labeled(QueryAudit.origin.map { "\($0) · 세션 설정" } ?? "세션 설정") {
            try await prepareDriverBody(kind, endpoint, dialect: dialect, readOnly: readOnly)
        }
    }

    private static func prepareDriverBody(_ kind: DatabaseKind, _ endpoint: DriverEndpoint,
                                          dialect: any SQLDialect, readOnly: Bool) async throws -> OpenedDriver {
        let d = try await makeDriver(kind, endpoint)
        var dialect = dialect
        var redshift = false
        if kind == .postgres, !dialect.isRedshift,
           let v = try? await d.query("SELECT version()").rows.first?.first ?? nil,
           PostgresDialect.redshiftVersion(v) != nil {
            redshift = true
            dialect = PostgresDialect(redshift: true)
        }
        do {
            if let sql = dialect.sessionSetupSQL { _ = try? await d.query(sql) }
            // 실행 시간 제한을 서버 세션에도 (#198). 지원하지 않는 서버(MariaDB 등)면 무시
            let limit = QueryTimeLimit.seconds
            if limit > 0, let sql = dialect.statementTimeoutSQL(milliseconds: limit * 1000) { _ = try? await d.query(sql) }
            if readOnly, let sql = dialect.readOnlySessionSQL {
                // 서버 측에서도 변경을 거부하도록 세션을 읽기전용으로 설정
                _ = try await d.query(sql)
            }
        } catch {
            await d.close()
            throw error
        }
        let id = try? await d.query(dialect.sessionIDSQL).rows.first?.first.flatMap { $0.flatMap { Int($0) } }
        return OpenedDriver(driver: d, sessionID: id, redshift: redshift || dialect.isRedshift)
    }

    /// 실행 중인 쿼리가 있는지
    public var isRunning: Bool { running > 0 }

    /// 실행 중인 쿼리를 멈춘다. 별도 연결을 잠깐 열어 서버에 취소를 보낸다.
    /// 실행 중이던 호출은 DBError.cancelled 로 끝난다. 실행 중이 아니면 false.
    @discardableResult
    public func cancelRunning() async throws -> Bool {
        guard running > 0, let endpoint = liveEndpoint(), let id = serverSessionID else { return false }
        cancelRequested = true
        let sql = dialect.cancelSQL(sessionID: id)
        try await QueryAudit.labeled("쿼리 취소") {
            let other = try await Self.makeDriver(profile.kind, endpoint)
            defer { Task { await other.close() } }
            _ = try await other.query(sql)
        }
        return true
    }

    /// 잠깐 쓰는 별도 연결 (AI 데이터 찾기의 샘플 조회). 같은 주소 · 계정 · 읽기전용 설정 · 지금 DB 로 새 연결을 연다.
    /// 시간이 넘은 조회는 그 연결만 끊으므로 사용자의 이 세션(열린 트랜잭션 · 실행 중인 쿼리)은 그대로다.
    /// 연결 전이면 nil.
    public func sideConnection() -> SideConnection? {
        guard let endpoint = liveEndpoint(), driver != nil else { return nil }
        return SideConnection(kind: profile.kind, dialect: dialect, endpoint: endpoint, readOnly: profile.readOnly,
                              container: current, connectTimeout: min(connectTimeout, 10))
    }

    /// SQL Server 는 취소하면 세션이 끊기므로 다시 연결하고 보던 DB 로 돌아간다. 열린 트랜잭션은 서버가 롤백했다.
    private func reopenAfterKill() async {
        await driver?.close()
        driver = nil
        inTransaction = false
        pendingChanges = 0
        guard let endpoint = liveEndpoint() else { return }
        do {
            try await openDriver(endpoint)
            if !current.isEmpty {
                let sql = dialect.useSQL(current)
                _ = try? await QueryAudit.labeled("세션 설정") { try await driver?.query(sql) }
            }
        } catch {
            driver = nil
        }
    }

    public func close() async {
        await driver?.close()
        driver = nil
        tunnel?.stop()
        tunnel = nil
    }

    public var isConnected: Bool { driver?.isOpen ?? false }

    // MARK: - 쿼리

    /// 사용자 쿼리 실행. 읽기전용 접속이면 쓰기 쿼리를 차단한다.
    /// - Parameters:
    ///   - limit: 페이지 크기 (0 이면 전부). SELECT 는 이 크기로 페이지 단위로 가져온다.
    ///   - page: 0부터 시작하는 페이지 번호
    ///   - sort: DB 에서 정렬할 컬럼 (원래 쿼리를 감싸 ORDER BY)
    /// 결과 표에 담을 한 칸의 최대 글자 수 (긴 TEXT/BLOB 로 메모리가 넘치지 않게). 내보내기는 자르지 않는다.
    public static let maxCellCharacters = 1_000_000

    public func execute(_ sql: String, limit: Int, page: Int = 0, sort: ResultSort? = nil,
                        capCells: Bool = true) async throws -> QueryResult {
        try checkReadOnly(sql)
        try await beginIfNeeded(for: sql)
        let source = sort.flatMap { dialect.sortedSQL(sql, sort: $0) } ?? sql
        let paged = dialect.pagedSQL(source, limit: limit, offset: max(0, page) * limit)
        let started = Date()
        var (columns, rows) = try await readOnlyGuardedRaw(paged?.sql ?? source, primary: true)
        let elapsed = Date().timeIntervalSince(started)
        var hasMore = false
        if let paged {
            if paged.skip > 0 { rows = Array(rows.dropFirst(paged.skip)) }
            hasMore = rows.count > limit
            if hasMore { rows = Array(rows.prefix(limit)) }
        }
        let kw = SQLText.firstKeyword(sql)
        let message: String? = columns.isEmpty
            ? (["SELECT", "SHOW", "DESC", "DESCRIBE", "EXPLAIN", "WITH"].contains(kw) ? tr("결과 없음") : tr("실행 완료"))
            : nil
        if kw == "USE" { current = (try? await currentContainer()) ?? current }
        var truncated = 0
        if capCells {
            let cap = Self.maxCellCharacters
            for r in rows.indices {
                for c in rows[r].indices {
                    if let v = rows[r][c], v.utf8.count > cap, v.count > cap {
                        rows[r][c] = String(v.prefix(cap)) + "…"
                        truncated += 1
                    }
                }
            }
        }
        var result = QueryResult(columns: columns, rows: rows, elapsed: elapsed, message: message)
        result.truncatedCells = truncated
        if paged != nil {
            result.page = max(0, page)
            result.pageSize = limit
            result.hasMore = hasMore
        }
        if source != sql { result.serverSort = sort }
        noteExecuted(sql)
        return result
    }

    /// SQL Server 배치 실행: `;` 로 쪼개지 않고 한 배치(GO 단위)를 통째로 실행한다.
    /// DECLARE @… 등 배치 범위 변수가 유지되고, 결과 집합이 여러 개면 모두 돌려준다 (SSMS 처럼).
    /// 페이징·행 제한은 적용하지 않는다 (배치는 한 번에 실행 — 단일 SELECT 는 execute 를 쓴다).
    public func executeBatch(_ sql: String, limit: Int) async throws -> [QueryResult] {
        try checkReadOnly(sql)
        try await beginIfNeeded(for: sql)
        guard let mssql = driver as? MSSQLDriver else {
            // SQL Server 가 아니면 단일 결과로 (배치 실행은 MSSQL 전용 경로)
            return [try await execute(sql, limit: limit)]
        }
        guard mssql.isOpen else { throw DBError.notConnected }
        running += 1
        lastActivity = Date()
        defer { running -= 1; lastActivity = Date() }
        let started = Date()
        let sets: [(columns: [String], rows: [[String?]])]
        do {
            sets = try await QueryAudit.primary(true) { try await mssql.queryAll(sql) }
        } catch {
            if cancelRequested {
                cancelRequested = false
                await reopenAfterKill()
                throw DBError.cancelled
            }
            throw error
        }
        if cancelRequested { cancelRequested = false; throw DBError.cancelled }
        let elapsed = Date().timeIntervalSince(started)
        noteExecuted(sql)
        guard !sets.isEmpty else {
            return [QueryResult(columns: [], rows: [], elapsed: elapsed, message: tr("실행 완료"))]
        }
        let cap = Self.maxCellCharacters
        return sets.map { set in
            var rows = set.rows
            var truncated = 0
            for r in rows.indices {
                for c in rows[r].indices {
                    if let v = rows[r][c], v.utf8.count > cap, v.count > cap {
                        rows[r][c] = String(v.prefix(cap)) + "…"
                        truncated += 1
                    }
                }
            }
            var result = QueryResult(columns: set.columns, rows: rows, elapsed: elapsed,
                                     message: set.columns.isEmpty ? tr("결과 없음") : nil)
            result.truncatedCells = truncated
            return result
        }
    }

    /// 읽기전용 접속이면 문장 전체를 검사해 쓰기 · 상태 변경을 막는다
    func checkReadOnly(_ sql: String) throws {
        guard profile.readOnly, let v = SQLText.readOnlyViolation(sql, kind: dialect.kind) else { return }
        throw DBError.readOnlyRejected(v)
    }

    /// 읽기전용 PostgreSQL: 문장마다 READ ONLY 트랜잭션 안에서 실행하고 끝나면 롤백한다.
    /// 세션의 READ ONLY 는 set_config · SET 으로 끌 수 있지만, BEGIN READ ONLY 로 연 트랜잭션은 안에서 쓰기로 바꿀 수 없다.
    /// 롤백하므로 문장 안에서 바꾼 세션 설정(set_config(…, false) 등)도 남지 않는다. 앱 쪽 검사는 그대로 먼저 한다.
    func readOnlyGuardedRaw(_ sql: String, primary: Bool = false) async throws -> (columns: [String], rows: [[String?]]) {
        guard profile.readOnly, dialect.kind == .postgres, !inTransaction, !inSnapshot else { return try await raw(sql, primary: primary) }
        _ = try await QueryAudit.labeled("읽기전용 보호") { try await raw("BEGIN READ ONLY") }
        do {
            let r = try await raw(sql, primary: primary)
            _ = try? await QueryAudit.labeled("읽기전용 보호") { try await raw("ROLLBACK") }
            return r
        } catch {
            _ = try? await QueryAudit.labeled("읽기전용 보호") { try await raw("ROLLBACK") }
            throw error
        }
    }

    /// 읽기 스냅샷 시작 (#199). 사용자가 연 트랜잭션이 있거나 지원하지 않는 DB 면 열지 않고 false
    func beginSnapshot() async -> Bool {
        guard !inTransaction, !inSnapshot, let sql = dialect.snapshotBeginSQL else { return false }
        do { _ = try await QueryAudit.labeled("읽기 스냅샷") { try await raw(sql) } } catch { return false }
        inSnapshot = true
        return true
    }

    /// 읽기 스냅샷 끝 (읽기 전용이라 COMMIT 과 ROLLBACK 이 같다)
    func endSnapshot() async {
        guard inSnapshot else { return }
        inSnapshot = false
        _ = try? await QueryAudit.labeled("읽기 스냅샷") { try await raw(dialect.rollbackSQL) }
    }

    /// 수동 커밋 모드에서 쓰기 문장이면 먼저 트랜잭션을 연다
    private func beginIfNeeded(for sql: String) async throws {
        guard !autoCommit, !inTransaction, !inSnapshot else { return }
        let kw = SQLText.firstKeyword(SQLText.stripComments(sql))
        guard !SQLText.isReadOnly(sql, kind: dialect.kind), !Self.transactionControl.contains(kw) else { return }
        // MySQL 의 DDL 은 어차피 자동 커밋되므로 트랜잭션을 열지 않는다
        if dialect.kind == .mysql, Self.ddl.contains(kw) { return }
        _ = try await QueryAudit.labeled("자동 트랜잭션 시작") { try await raw(dialect.beginSQL) }
        inTransaction = true
        pendingChanges = 0
    }

    private static let transactionControl: Set<String> = ["BEGIN", "START", "COMMIT", "ROLLBACK", "SAVEPOINT", "RELEASE", "SET", "USE"]
    private static let ddl: Set<String> = ["CREATE", "ALTER", "DROP", "RENAME", "TRUNCATE"]

    /// 실행 뒤 트랜잭션 상태 갱신 (사용자가 직접 COMMIT/ROLLBACK/BEGIN 을 쓴 경우, MySQL DDL 의 암묵적 커밋)
    private func noteExecuted(_ sql: String) {
        let kw = SQLText.firstKeyword(SQLText.stripComments(sql))
        switch kw {
        case "COMMIT", "ROLLBACK", "END":
            if !sql.uppercased().contains("TO SAVEPOINT") { inTransaction = false; pendingChanges = 0 }
        case "BEGIN", "START":
            if dialect.kind != .mssql || sql.uppercased().contains("TRAN") { inTransaction = true; pendingChanges = 0 }
        default:
            if dialect.kind == .mysql, Self.ddl.contains(kw) {
                inTransaction = false; pendingChanges = 0
            } else if inTransaction, !SQLText.isReadOnly(sql, kind: dialect.kind) {
                pendingChanges += 1
            }
        }
    }

    /// 자동 커밋 켜기/끄기. 열린 트랜잭션이 있으면 먼저 커밋/롤백해야 한다.
    public func setAutoCommit(_ on: Bool) throws {
        if on && inTransaction { throw DBError.transactionOpen }
        autoCommit = on
    }

    /// 열린 트랜잭션 커밋. 커밋한 변경 수를 돌려준다.
    @discardableResult
    public func commit() async throws -> Int {
        let n = pendingChanges
        _ = try await raw(dialect.commitSQL, primary: true)
        inTransaction = false
        pendingChanges = 0
        return n
    }

    /// 열린 트랜잭션 롤백. 되돌린 변경 수를 돌려준다.
    @discardableResult
    public func rollback() async throws -> Int {
        let n = pendingChanges
        _ = try await raw(dialect.rollbackSQL, primary: true)
        inTransaction = false
        pendingChanges = 0
        return n
    }

    /// 쿼리 결과의 전체 행 수 (SELECT 만)
    public func count(_ sql: String) async throws -> Int? {
        try checkReadOnly(sql)
        guard let countSQL = dialect.countSQL(sql) else { return nil }
        return try await readOnlyGuardedRaw(countSQL, primary: true).rows.first?.first.flatMap { $0.flatMap { Int($0) } }
    }

    /// 실행 계획. 트리 형태 텍스트가 있으면 함께 돌려준다.
    public func explain(_ sql: String) async throws -> (result: QueryResult, tree: String?) {
        // 읽기전용: 계획만 보더라도 쓰기 문장 · EXPLAIN ANALYZE 같은 실제 실행은 막는다
        try checkReadOnly(sql)
        let steps = dialect.explain(sql)
        let started = Date()
        for s in steps.before { _ = try await QueryAudit.labeled("실행 계획 준비") { try await raw(s) } }
        let main: (columns: [String], rows: [[String?]])
        do {
            main = try await readOnlyGuardedRaw(steps.main, primary: true)
        } catch {
            for s in steps.after { _ = try? await QueryAudit.labeled("실행 계획 정리") { try await raw(s) } }
            throw error
        }
        for s in steps.after { _ = try await QueryAudit.labeled("실행 계획 정리") { try await raw(s) } }
        let result = QueryResult(columns: main.columns, rows: main.rows, elapsed: Date().timeIntervalSince(started))
        var tree: String? = nil
        if let treeSQL = steps.treeSQL {
            tree = try? await QueryAudit.labeled("실행 계획 트리") { try await raw(treeSQL) }.rows.first?.first ?? nil
        } else if let col = steps.treeColumn, let i = main.columns.firstIndex(of: col) {
            tree = main.rows.compactMap { $0[i] }.joined(separator: "\n")
        }
        return (result, tree)
    }

    /// SQLServerCheck 용: 검사 명령을 드라이버로 바로 보낸다.
    /// 실행 중 표시 · 마지막 활동 시각(유휴 끊기)은 바꾸지 않는다. 드라이버가 요청을 차례로 처리한다.
    func runCheck(_ sql: String) async -> SQLServerCheck.Failure? {
        guard let driver, driver.isOpen else { return nil }
        let (check, cleanup) = SQLServerCheck.commands(for: sql, kind: profile.kind)
        var failure: SQLServerCheck.Failure? = nil
        await QueryAudit.labeled("편집기 검사") {
            for command in check {
                do {
                    _ = try await driver.query(command)
                } catch {
                    failure = SQLServerCheck.failure(from: error, sql: sql, kind: profile.kind)
                    break
                }
            }
            for command in cleanup { _ = try? await driver.query(command) }
        }
        return failure
    }

    /// 모든 값을 문자열로 받는다.
    /// - primary: 이 작업의 주 문장 (호출한 쪽이 `QueryAudit.audited` 로 직접 감사 기록하면 드라이버 쪽은 건너뛴다)
    public func raw(_ sql: String, primary: Bool = false) async throws -> (columns: [String], rows: [[String?]]) {
        guard let driver, driver.isOpen else { throw DBError.notConnected }
        running += 1
        lastActivity = Date()
        defer { running -= 1; lastActivity = Date() }
        do {
            let r = try await QueryAudit.primary(primary) { try await driver.query(sql) }
            // MySQL 은 KILL QUERY 로 멈춘 SLEEP 등이 오류 없이 끝나기도 한다 → 취소를 요청했으면 취소로 본다
            if cancelRequested {
                cancelRequested = false
                throw DBError.cancelled
            }
            return r
        } catch {
            if cancelRequested {
                cancelRequested = false
                if profile.kind == .mssql { await reopenAfterKill() }
                throw DBError.cancelled
            }
            throw error
        }
    }

    // MARK: - 메타데이터

    /// 메타데이터 조회 (감사 로그 출처 "메타데이터"). 다른 출처가 붙어 있으면 그대로 둔다.
    private func meta(_ sql: String) async throws -> (columns: [String], rows: [[String?]]) {
        try await QueryAudit.labeled(QueryAudit.origin ?? "메타데이터") { try await raw(sql) }
    }

    /// 서버 버전 (예: MySQL 8.0.36, PostgreSQL 16.4, SQL Server 16.0.4315.2 Developer Edition)
    public func serverVersion() async throws -> String {
        if dialect.isRedshift {
            // SHOW server_version 은 슈퍼유저만 → version() 에서 "Redshift 1.0.x"
            let v = try await meta("SELECT version()").rows.first?.first ?? nil
            return "Amazon " + (v.flatMap(PostgresDialect.redshiftVersion) ?? "Redshift")
        }
        let v = try await meta(dialect.versionSQL).rows.first?.first ?? nil
        return "\(profile.kind.title) \(v ?? "")".trimmingCharacters(in: .whitespaces)
    }

    /// 빠른 찾기용 모든 스키마의 테이블 · 뷰 (지원하지 않으면 빈 배열)
    public func allTables() async throws -> [(schema: String, name: String, isView: Bool)] {
        guard let sql = dialect.allTablesSQL else { return [] }
        return try await meta(sql).rows.compactMap { r in
            guard r.count >= 3, let s = r[0], let n = r[1] else { return nil }
            return (s, n, (r[2] ?? "").uppercased().contains("VIEW"))
        }
    }

    public func databases() async throws -> [String] {
        try await meta(dialect.databasesSQL).rows.compactMap { $0.first ?? nil }
    }

    public func use(_ name: String) async throws {
        _ = try await QueryAudit.labeled("DB 전환") { try await raw(dialect.useSQL(name)) }
        current = name
    }

    private func currentContainer() async throws -> String? {
        let sql: String
        switch profile.kind {
        case .mysql, .redis, .elasticsearch: sql = "SELECT DATABASE()"
        case .postgres: sql = "SELECT current_schema()"
        case .mssql: sql = "SELECT DB_NAME()"
        }
        return try await meta(sql).rows.first?.first ?? nil
    }

    public func loadSchema(_ schema: String) async throws -> [TableMeta] {
        if dialect.metadataNeedsUse && current != schema { try await use(schema) }
        let tableRows = try await meta(dialect.tablesSQL(schema)).rows
        let columnRows = try await meta(dialect.columnsSQL(schema)).rows
        let indexRows = try await meta(dialect.indexesSQL(schema)).rows
        var tables = SchemaBuilder.build(tableRows: tableRows, columnRows: columnRows, indexRows: indexRows)
        // 외래 키는 권한 등으로 못 읽어도 스키마 자체는 보여준다
        if let fkRows = try? await meta(dialect.foreignKeysSQL(schema)).rows {
            tables = SchemaBuilder.attachForeignKeys(tables, rows: fkRows)
        }
        return tables
    }

    public func loadRoutines(_ schema: String) async throws -> [RoutineMeta] {
        if dialect.metadataNeedsUse && current != schema { try await use(schema) }
        return try await meta(dialect.routinesSQL(schema)).rows.compactMap { r in
            guard let type = r[0], let name = r[1], let kind = RoutineMeta.Kind(rawValue: type) else { return nil }
            return RoutineMeta(kind: kind, name: name, comment: r.count > 2 ? (r[2] ?? "") : "")
        }
    }

    /// 뷰/프로시저/함수/트리거 정의 전체
    public func definition(of routine: RoutineMeta) async throws -> String? {
        let (columns, rows) = try await meta(dialect.definitionSQL(routine, schema: current))
        guard let row = rows.first else { return nil }
        let wanted = ["Create View", "Create Procedure", "Create Function", "SQL Original Statement"]
        let body: String?
        if let i = columns.firstIndex(where: { wanted.contains($0) }) {
            body = row[i]
        } else {
            body = row.compactMap { $0 }.max { $0.count < $1.count }
        }
        return body.map { dialect.formatDefinition(routine, schema: current, body: $0) }
    }

    /// 테이블 CREATE 문. MySQL 은 서버가 주는 DDL, 나머지는 메타데이터로 만든다.
    public func tableDDL(_ table: TableMeta) async throws -> String {
        if let sql = dialect.showCreateTableSQL(table.name),
           let ddl = try await meta(sql).rows.first.flatMap({ $0.count > 1 ? $0[1] : nil }) {
            return ddl + ";"
        }
        return dialect.createTableSQL(table)
    }

    /// MySQL 의 SHOW CREATE TABLE (스키마 비교에서 누락 테이블 생성용). 다른 DB 는 nil.
    public func showCreateTable(_ table: String) async throws -> String? {
        guard let sql = dialect.showCreateTableSQL(table) else { return nil }
        return try await meta(sql).rows.first.flatMap { $0.count > 1 ? $0[1] : nil }
    }
}

/// 메타데이터 조회 결과(문자열 행)를 TableMeta 로 조립한다. 컬럼 순서는 SQLDialect 설명 참고.
public enum SchemaBuilder {
    public static func build(tableRows: [[String?]], columnRows: [[String?]], indexRows: [[String?]]) -> [TableMeta] {
        var tables: [String: TableMeta] = [:]
        var order: [String] = []
        for r in tableRows {
            guard let name = r[0], tables[name] == nil else { continue }
            tables[name] = TableMeta(name: name, comment: r.count > 1 ? (r[1] ?? "") : "")
            order.append(name)
        }
        for r in columnRows {
            guard let t = r[0], let name = r[1], tables[t] != nil else { continue }
            tables[t]!.columns.append(ColumnMeta(
                name: name,
                columnType: r[2] ?? "",
                nullable: (r[3] ?? "") == "YES",
                defaultValue: r[4],
                extra: r[5] ?? "",
                columnKey: r[6] ?? "",
                comment: r[7] ?? "",
                position: Int(r[8] ?? "") ?? 0
            ))
        }
        for r in indexRows {
            guard let t = r[0], let idx = r[1], let col = r[3], tables[t] != nil else { continue }
            if let i = tables[t]!.indexes.firstIndex(where: { $0.name == idx }) {
                tables[t]!.indexes[i].columns.append(col)
            } else {
                let primary = r.count > 4 ? r[4].map { $0 == "1" } : nil
                let constraint = r.count > 5 ? r[5].map { $0 == "1" } : nil
                tables[t]!.indexes.append(IndexMeta(name: idx, unique: (r[2] ?? "1") == "0", columns: [col],
                                                    primary: primary, constraint: constraint))
            }
        }
        return order.compactMap { tables[$0] }
    }
}

/// 세션 문법 보관 (연결 직후 한 번 바뀔 수 있어 잠금으로 읽고 쓴다)
final class DialectBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: any SQLDialect
    init(_ d: any SQLDialect) { current = d }
    var value: any SQLDialect {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}
