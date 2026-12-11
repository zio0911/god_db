import Foundation

/// 지원하는 DB 종류
public enum DatabaseKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case mysql
    case postgres
    case mssql
    case redis
    case elasticsearch

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mysql: return "MySQL"
        case .postgres: return "PostgreSQL"
        case .mssql: return "SQL Server"
        case .redis: return "Redis"
        case .elasticsearch: return "Elasticsearch"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .mysql: return 3306
        case .postgres: return 5432
        case .mssql: return 1433
        case .redis: return 6379
        case .elasticsearch: return 9200
        }
    }

    /// 사이드바 DB 선택 드롭다운이 의미하는 것
    public var containerTitle: String {
        self == .postgres ? tr("스키마") : "DB"
    }

    /// SQL DB 인지 (Redis 는 아님)
    public var isSQL: Bool { self != .redis && self != .elasticsearch }
}

/// Redis 접속 방식
public enum RedisMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 단일 서버 (또는 ElastiCache 클러스터 모드 끔)
    case standalone
    /// Redis Cluster: 노드 하나만 적으면 나머지 노드와 슬롯을 찾아 키마다 맞는 노드로 보낸다
    case cluster
    /// Sentinel: 센티널에게 현재 마스터 주소를 물어 접속
    case sentinel

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .standalone: return tr("단일")
        case .cluster: return "Cluster"
        case .sentinel: return "Sentinel"
        }
    }
}

/// 저장되는 접속 정보. 비밀번호는 여기 담지 않고 키체인에 따로 보관한다.
public struct ConnectionProfile: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var kind: DatabaseKind
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    public var database: String
    public var useTLS: Bool
    public var readOnly: Bool
    public var ssh: SSHConfig?
    /// true 면 비밀번호를 키체인에 저장, false 면 연결할 때마다 묻는다.
    public var savePassword: Bool
    /// true 면 비밀번호가 없는 접속 — 빈 비밀번호로 바로 연결하고 비밀번호를 묻지 않는다.
    public var noPassword: Bool = false
    /// Redis 접속 방식 (Redis 일 때만)
    public var redisMode: RedisMode = .standalone
    /// Sentinel 마스터 이름 (예: mymaster)
    public var sentinelMaster: String = ""
    /// 사이드바 그룹 이름 (비우면 그룹 없음). "회사/운영" 처럼 쓰지 않고 한 단계만.
    public var group: String = ""
    /// 접속 환경 (운영이면 데이터를 바꾸기 전에 항상 확인)
    public var environment: ConnectionEnvironment = .none
    /// TLS 서버 인증서 확인 (F9-3, 기본 켬 — 예전 접속도 켬으로 읽는다)
    public var tlsVerify: Bool = true
    /// 사용자가 신뢰한 서버 인증서(맨 앞, DER)의 SHA-256 "3F:A2:…" (없으면 nil)
    public var tlsPinSHA256: String?
    /// Amazon Redshift (kind 는 .postgres — PostgreSQL 프로토콜로 연결). 아이콘 · 종류 표시용,
    /// 실제 Redshift 여부는 연결할 때 서버 버전으로 다시 알아낸다.
    public var redshift: Bool = false
    /// 마지막으로 연결에 성공한 시각 (사이드바 "최근 연결순" 정렬)
    public var lastConnectedAt: Date?

    public init(
        id: UUID = UUID(),
        kind: DatabaseKind = .mysql,
        name: String = tr("새 접속"),
        host: String = "",
        port: Int = 3306,
        username: String = "",
        database: String = "",
        useTLS: Bool = true,
        tlsVerify: Bool = true,
        readOnly: Bool = false,
        ssh: SSHConfig? = nil,
        savePassword: Bool = true,
        noPassword: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.database = database
        self.useTLS = useTLS
        self.tlsVerify = tlsVerify
        self.readOnly = readOnly
        self.ssh = ssh
        self.savePassword = savePassword
        self.noPassword = noPassword
    }

    // 예전 버전 profiles.json (savePassword 없음) 도 읽을 수 있게 직접 디코딩
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decodeIfPresent(DatabaseKind.self, forKey: .kind) ?? .mysql
        name = try c.decode(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decode(Int.self, forKey: .port)
        username = try c.decode(String.self, forKey: .username)
        database = try c.decodeIfPresent(String.self, forKey: .database) ?? ""
        useTLS = try c.decodeIfPresent(Bool.self, forKey: .useTLS) ?? true
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        ssh = try c.decodeIfPresent(SSHConfig.self, forKey: .ssh)
        savePassword = try c.decodeIfPresent(Bool.self, forKey: .savePassword) ?? true
        noPassword = try c.decodeIfPresent(Bool.self, forKey: .noPassword) ?? false
        redisMode = try c.decodeIfPresent(RedisMode.self, forKey: .redisMode) ?? .standalone
        sentinelMaster = try c.decodeIfPresent(String.self, forKey: .sentinelMaster) ?? ""
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
        environment = try c.decodeIfPresent(ConnectionEnvironment.self, forKey: .environment) ?? .none
        tlsVerify = try c.decodeIfPresent(Bool.self, forKey: .tlsVerify) ?? true
        tlsPinSHA256 = try c.decodeIfPresent(String.self, forKey: .tlsPinSHA256)
        redshift = try c.decodeIfPresent(Bool.self, forKey: .redshift) ?? false
        lastConnectedAt = try c.decodeIfPresent(Date.self, forKey: .lastConnectedAt)
    }
}

/// 새 접속 화면에서 고르는 DB 종류. Redshift 는 PostgreSQL 프로토콜이라 kind 는 .postgres + redshift 표시.
public enum ConnectionType: String, CaseIterable, Identifiable, Sendable {
    case mysql, postgres, redshift, mssql, redis, elasticsearch

    public var id: String { rawValue }

    public var kind: DatabaseKind {
        switch self {
        case .mysql: return .mysql
        case .postgres, .redshift: return .postgres
        case .mssql: return .mssql
        case .redis: return .redis
        case .elasticsearch: return .elasticsearch
        }
    }

    public var title: String {
        switch self {
        case .redshift: return "Redshift"
        case .elasticsearch: return "Elasticsearch / OpenSearch"
        default: return kind.title
        }
    }

    public var defaultPort: Int { self == .redshift ? 5439 : kind.defaultPort }
}

extension ConnectionProfile {
    /// 화면에 보이는 DB 종류 (Redshift 포함)
    public var type: ConnectionType {
        get {
            if redshift && kind == .postgres { return .redshift }
            switch kind {
            case .mysql: return .mysql
            case .postgres: return .postgres
            case .mssql: return .mssql
            case .redis: return .redis
            case .elasticsearch: return .elasticsearch
            }
        }
        set {
            let old = type
            guard newValue != old else { return }
            // 포트가 이전 종류의 기본값이면 새 종류의 기본값으로
            if port == old.defaultPort { port = newValue.defaultPort }
            kind = newValue.kind
            redshift = newValue == .redshift
            // Redshift 는 TLS 가 기본
            if newValue == .redshift { useTLS = true }
        }
    }

    /// 표시용 종류 이름 (Redshift 면 "Redshift")
    public var typeTitle: String { type.title }
}

/// 접속 환경 태그 (사이드바 · 탭 · 도구 막대에 색으로 표시)
public enum ConnectionEnvironment: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, development, staging, production

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none: tr("표시 안 함")
        case .development: tr("개발")
        case .staging: tr("스테이징")
        case .production: tr("운영")
        }
    }
}

public struct SSHConfig: Codable, Hashable, Sendable {
    public var host: String
    public var port: Int
    public var username: String
    /// 개인키 파일 경로. 비어 있으면 ssh-agent / ~/.ssh/config 설정을 따른다.
    public var keyPath: String

    public init(host: String = "", port: Int = 22, username: String = "ec2-user", keyPath: String = "") {
        self.host = host
        self.port = port
        self.username = username
        self.keyPath = keyPath
    }
}

/// 접속 목록을 ~/Library/Application Support/GodDB/profiles.json 에 저장한다.
public struct ProfileStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = AppPaths.dataDirectory.appendingPathComponent("profiles.json")
        }
    }

    public func load() -> [ConnectionProfile] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        // 예전 버전이 만든 파일(0644)도 나만 읽게 맞춘다
        Self.restrict(fileURL)
        return (try? JSONDecoder().decode([ConnectionProfile].self, from: data)) ?? []
    }

    public func save(_ profiles: [ConnectionProfile]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profiles).write(to: fileURL, options: .atomic)
        Self.restrict(fileURL)
    }

    /// 접속 목록(호스트 · 계정 · SSH 키 경로)은 나만 읽고 쓰게 (0600). 비밀번호는 키체인에 따로 있다
    static func restrict(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
