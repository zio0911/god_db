import Foundation

/// 서버 정보 (GET / 응답)
public struct ESServerInfo: Sendable, Equatable {
    public let versionNumber: String
    /// "elasticsearch" | "opensearch"
    public let distribution: String
    public let clusterName: String

    public var isOpenSearch: Bool { distribution.lowercased() == "opensearch" }
    public var displayName: String { isOpenSearch ? "OpenSearch" : "Elasticsearch" }
    /// "Elasticsearch 8.13.0" / "OpenSearch 2.11.0"
    public var versionText: String { "\(displayName) \(versionNumber)" }
}

/// 인덱스 한 개 (_cat/indices 한 줄)
public struct ESIndexInfo: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let health: String   // green/yellow/red
    public let status: String   // open/close
    public let docsCount: Int?
    public let storeSize: String?
    /// 이름이 "." 로 시작하는 시스템 인덱스
    public var isSystem: Bool { name.hasPrefix(".") }
}

public enum ESError: LocalizedError, Equatable {
    case badURL
    case notConnected
    case http(status: Int, message: String)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .badURL: return "접속 주소가 올바르지 않아요."
        case .notConnected: return "연결되어 있지 않아요."
        case .http(let status, let message):
            return message.isEmpty ? "서버 오류 (HTTP \(status))" : "HTTP \(status): \(message)"
        case .badResponse: return "서버 응답을 이해하지 못했어요."
        }
    }
}

/// Elasticsearch / OpenSearch 접속 하나 (HTTP REST).
/// SQL 드라이버(DBSession)와 별개이며, Redis 처럼 자체 세션 타입이다.
/// 보내는 모든 요청은 감사 로그에 남는다 (#205 정책의 ES 확장).
public actor ESSession {
    public nonisolated let profile: ConnectionProfile
    public private(set) var info: ESServerInfo?

    private let baseURL: URL
    private let urlSession: URLSession
    private let username: String
    private var storedPassword: String?
    private var passwordProvider: (@Sendable () -> String?)?
    private var currentPassword: String? { storedPassword ?? passwordProvider?() }
    private let timeout: TimeInterval

    /// 감사 로그 대상 칸
    public nonisolated var target: String { profile.name }

    private init(profile: ConnectionProfile, baseURL: URL, urlSession: URLSession,
                 username: String, password: String?, timeout: TimeInterval) {
        self.profile = profile
        self.baseURL = baseURL
        self.urlSession = urlSession
        self.username = username
        self.storedPassword = password
        self.timeout = timeout
    }

    /// - Parameter passwordProvider: 주면 연결 뒤 비밀번호를 들고 있지 않고 요청마다 여기서 읽는다
    public static func connect(profile: ConnectionProfile, password: String?,
                               passwordProvider: (@Sendable () -> String?)? = nil,
                               timeout: TimeInterval = 15) async throws -> ESSession {
        let scheme = profile.useTLS ? "https" : "http"
        let host = profile.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, let url = URL(string: "\(scheme)://\(host):\(profile.port)") else {
            throw ESError.badURL
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.httpAdditionalHeaders = ["Accept": "application/json"]
        // 응답을 캐시에 저장하지 않는다. macOS 의 URL 캐시가 로컬 http 응답을 저장하려다
        // "resource exceeds maximum size"(-1103) 를 던지는 걸 막는다. DB 조회라 캐시도 불필요.
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // TLS 서버 인증서 확인: tlsVerify 가 꺼져 있고 https 면 자체 서명 허용 (MySQL · Redis 와 같은 수준)
        let delegate: ESURLDelegate? = (profile.useTLS && !profile.tlsVerify) ? ESURLDelegate() : nil
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

        let s = ESSession(profile: profile, baseURL: url, urlSession: session,
                          username: profile.username.trimmingCharacters(in: .whitespaces),
                          password: password, timeout: timeout)
        do {
            let info = try await QueryAudit.labeled(QueryAudit.origin.map { "\($0) · 세션 설정" } ?? "세션 설정") {
                try await s.fetchInfo()
            }
            await s.store(info: info, provider: passwordProvider)
        } catch {
            session.invalidateAndCancel()
            throw error
        }
        return s
    }

    private func store(info: ESServerInfo, provider: (@Sendable () -> String?)?) {
        self.info = info
        if let provider {
            self.passwordProvider = provider
            self.storedPassword = nil
        }
    }

    public func close() {
        urlSession.invalidateAndCancel()
    }

    // MARK: - 인증 헤더

    private func authHeader() -> String? {
        let pw = currentPassword ?? ""
        if username.isEmpty, pw.isEmpty { return nil }   // 익명
        guard let data = "\(username):\(pw)".data(using: .utf8) else { return nil }
        return "Basic " + data.base64EncodedString()
    }

    // MARK: - 요청 (감사 로그 포함)

    /// method · path(쿼리스트링 포함, baseURL 기준) · body(JSON). 4xx/5xx 는 ESError.http 로 던진다.
    @discardableResult
    func send(_ method: String, _ path: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: path, relativeTo: baseURL) else { throw ESError.badURL }
        var req = URLRequest(url: url)
        let hasBody = (body?.isEmpty == false)
        req.httpMethod = Self.wireMethod(method, hasBody: hasBody)
        req.timeoutInterval = timeout
        if let body, hasBody {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let auth = authHeader() { req.setValue(auth, forHTTPHeaderField: "Authorization") }

        let started = Date()
        let bodyText = body.flatMap { String(data: $0, encoding: .utf8) }
        let statement = "\(method) \(path)" + (bodyText.map { " " + $0 } ?? "")
        let action = Self.classify(method: method, path: path)

        do {
            let (data, resp) = try await urlSession.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status >= 400 {
                let e = ESError.http(status: status, message: Self.errorMessage(data))
                QueryAudit.record(statement: statement, action: action, target: target,
                                  started: started, rows: nil, error: e)
                throw e
            }
            QueryAudit.record(statement: statement, action: action, target: target,
                              started: started, rows: nil, error: nil)
            return data
        } catch let e as ESError {
            throw e
        } catch {
            QueryAudit.record(statement: statement, action: action, target: target,
                              started: started, rows: nil, error: error)
            throw error
        }
    }

    /// Dev Tools 식 범용 요청: method · path(쿼리스트링 포함) · body(JSON). 응답 원본 반환.
    @discardableResult
    public func request(method: String, path: String, body: Data?) async throws -> Data {
        let p = path.hasPrefix("/") ? path : "/" + path
        return try await send(method, p, body: body)
    }

    /// HTTP 메서드·경로로 감사 구분을 고른다
    /// 실제 전송 메서드. 본문 있는 GET/HEAD 는 POST 로 보낸다 —
    /// macOS URLSession 이 "본문 있는 GET" 에 -1103(resource exceeds maximum size) 를 던지고,
    /// ES 는 _search 등 조회 엔드포인트에서 GET 과 POST 를 동일하게 처리하기 때문.
    public static func wireMethod(_ method: String, hasBody: Bool) -> String {
        let m = method.uppercased()
        return (hasBody && (m == "GET" || m == "HEAD")) ? "POST" : method
    }

    public static func classify(method: String, path: String) -> AuditRecord.Action {
        let m = method.uppercased()
        let p = path.lowercased()
        switch m {
        case "GET", "HEAD": return .read
        case "DELETE": return .delete
        case "PUT": return .ddl                 // 인덱스 생성 · 매핑/설정 변경
        case "POST":
            // 읽기 전용 POST 엔드포인트 (본문 있는 GET 을 POST 로 보내는 것 포함)
            let reads = ["/_search", "/_msearch", "/_count", "/_sql", "/_analyze",
                         "/_field_caps", "/_mget", "/_termvectors", "/_mtermvectors",
                         "/_explain", "/_validate"]
            if reads.contains(where: { p.contains($0) }) { return .read }
            if p.contains("/_reindex") { return .execute }
            if p.contains("/_aliases") { return .ddl }
            return .execute
        default: return .execute
        }
    }

    /// ES 오류 응답에서 사람이 읽을 메시지 뽑기
    static func errorMessage(_ data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(data: data, encoding: .utf8)?.prefix(300).description ?? ""
        }
        if let err = json["error"] as? [String: Any] {
            let reason = err["reason"] as? String ?? ""
            let type = err["type"] as? String ?? ""
            return [type, reason].filter { !$0.isEmpty }.joined(separator: ": ")
        }
        if let err = json["error"] as? String { return err }
        return ""
    }

    // MARK: - 조회 API

    public func fetchInfo() async throws -> ESServerInfo {
        let data = try await send("GET", "/")
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ESError.badResponse
        }
        let cluster = json["cluster_name"] as? String ?? ""
        let ver = json["version"] as? [String: Any] ?? [:]
        let number = ver["number"] as? String ?? ""
        let dist = (ver["distribution"] as? String) ?? "elasticsearch"
        return ESServerInfo(versionNumber: number, distribution: dist, clusterName: cluster)
    }

    /// 인덱스 목록 (_cat/indices)
    public func indices() async throws -> [ESIndexInfo] {
        let data = try await send("GET", "/_cat/indices?format=json&h=index,health,status,docs.count,store.size&s=index")
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ESError.badResponse
        }
        return rows.compactMap { row in
            guard let name = row["index"] as? String else { return nil }
            return ESIndexInfo(name: name,
                               health: row["health"] as? String ?? "",
                               status: row["status"] as? String ?? "",
                               docsCount: (row["docs.count"] as? String).flatMap { Int($0) },
                               storeSize: row["store.size"] as? String)
        }
    }

    /// 인덱스 → alias 목록
    public func aliases() async throws -> [String: [String]] {
        let data = try await send("GET", "/_alias")
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: [String]] = [:]
        for (index, v) in json {
            if let dict = v as? [String: Any], let a = dict["aliases"] as? [String: Any], !a.isEmpty {
                out[index] = a.keys.sorted()
            }
        }
        return out
    }

    /// Query DSL 검색 → 원본 JSON 응답
    public func search(index: String, body: String) async throws -> Data {
        let idx = index.trimmingCharacters(in: .whitespaces)
        let target = idx.isEmpty ? "_all" : idx
        let payload = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Data("{}".utf8) : Data(body.utf8)
        return try await send("POST", "/\(target)/_search", body: payload)
    }

    /// SQL 조회 (_sql) → 원본 JSON 응답
    public func sql(_ query: String) async throws -> Data {
        let payload = try JSONSerialization.data(withJSONObject: ["query": query])
        return try await send("POST", "/_sql?format=json", body: payload)
    }
}

/// 콘솔 요청 한 건 (OpenSearch Dev Tools 식: "METHOD 경로" + JSON 본문).
/// 파싱·쓰기 판별 규칙은 Mac · Windows 공용.
public struct ESRequest: Equatable, Identifiable, Sendable {
    public var id: String { method + " " + path }
    public let method: String
    public let path: String        // 선행 "/" 포함
    public let body: String

    public init(method: String, path: String, body: String) {
        self.method = method
        self.path = path
        self.body = body
    }

    /// 조회가 아니면 쓰기(색인·삭제·매핑 변경 등)
    public var isWrite: Bool { ESSession.classify(method: method, path: path) != .read }

    /// 첫 비어있지 않은 줄 = "METHOD 경로", 그 아래 = 본문. 메서드 생략 시 GET.
    public static func parse(_ text: String) -> ESRequest? {
        let lines = text.components(separatedBy: "\n")
        guard let firstIdx = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return nil
        }
        let header = lines[firstIdx].trimmingCharacters(in: .whitespaces)
        let methods: Set<String> = ["GET", "POST", "PUT", "DELETE", "HEAD", "PATCH"]
        var method = "GET"
        var path = header
        let parts = header.split(separator: " ", maxSplits: 1).map(String.init)
        if parts.count == 2, methods.contains(parts[0].uppercased()) {
            method = parts[0].uppercased()
            path = parts[1].trimmingCharacters(in: .whitespaces)
        }
        if path.isEmpty { return nil }
        if !path.hasPrefix("/") { path = "/" + path }
        let body = lines[(firstIdx + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return ESRequest(method: method, path: path, body: body)
    }
}

/// tlsVerify 가 꺼져 있을 때 자체 서명 인증서를 허용하는 URLSession 델리게이트
final class ESURLDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
