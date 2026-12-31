import Foundation

/// 저장한 ES 콘솔 요청 하나. SQL 저장 쿼리(SavedQuery)의 ES 판 — 다만 빈칸/다이얼렉트가 없어 단순하다.
/// 콘솔에 친 요청 텍스트("METHOD 경로 + 본문")를 이름으로 저장하고 다시 불러 쓴다.
public struct ESSavedRequest: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// 콘솔 요청 원문 (여러 줄 가능)
    public var text: String
    public var createdAt: Date
    public var lastUsedAt: Date?

    public init(id: UUID = UUID(), name: String, text: String,
                createdAt: Date = Date(), lastUsedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.text = text
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    enum CodingKeys: String, CodingKey { case id, name, text, createdAt, lastUsedAt }

    // Windows 판도 읽으므로 빠진 칸은 기본값으로 읽는다.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        text = try c.decode(String.self, forKey: .text)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    }

    /// 최근 사용 순 기준 (쓴 적 없으면 만든 시각)
    public var recency: Date { lastUsedAt ?? createdAt }

    /// 기본 이름: 첫 줄(공백 아닌) 앞 40자
    public static func defaultName(for text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return String(first.prefix(40))
    }
}

/// 저장 요청 목록. 형식: `{"version":1,"requests":[…]}`
public struct ESSavedRequestLibrary: Codable, Equatable, Sendable {
    public var version = 1
    public var requests: [ESSavedRequest] = []

    public init(requests: [ESSavedRequest] = []) { self.requests = requests }

    enum CodingKeys: String, CodingKey { case version, requests }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        requests = try c.decodeIfPresent([ESSavedRequest].self, forKey: .requests) ?? []
    }

    /// 최근 사용 순, 같으면 이름순
    public var sorted: [ESSavedRequest] {
        requests.sorted { a, b in
            a.recency != b.recency ? a.recency > b.recency
                : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// 같은 이름이 있으면 덮어쓰고(텍스트 갱신), 없으면 추가
    public mutating func upsert(name: String, text: String, now: Date = Date()) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        if let i = requests.firstIndex(where: { $0.name == n }) {
            requests[i].text = text
            requests[i].lastUsedAt = now
        } else {
            requests.append(ESSavedRequest(name: n, text: text, createdAt: now))
        }
    }

    public mutating func markUsed(_ id: UUID, now: Date = Date()) {
        guard let i = requests.firstIndex(where: { $0.id == id }) else { return }
        requests[i].lastUsedAt = now
    }

    public mutating func delete(_ id: UUID) {
        requests.removeAll { $0.id == id }
    }
}

public struct ESSavedRequestStore: Sendable {
    public static let shared = ESSavedRequestStore(
        file: AppPaths.dataDirectory.appendingPathComponent("es-saved-requests.json"))

    public let file: URL
    private let crypto: LocalDataCrypto

    /// 파일은 통째 암호화 (요청 본문에 데이터가 들어갈 수 있으므로).
    public init(file: URL, crypto: LocalDataCrypto = .shared) {
        self.file = file
        self.crypto = crypto
    }

    public static func decode(_ data: Data) throws -> ESSavedRequestLibrary {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(ESSavedRequestLibrary.self, from: data)
    }

    public static func encode(_ library: ESSavedRequestLibrary) throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(library)
    }

    public func load() -> ESSavedRequestLibrary {
        guard let data = crypto.readDocumentData(at: file),
              let lib = try? Self.decode(data) else { return ESSavedRequestLibrary() }
        return lib
    }

    /// 암호화해서 저장. 키가 없으면 쓰지 않는다 (평문으로 쓰지 않음).
    public func save(_ library: ESSavedRequestLibrary) {
        guard let data = try? Self.encode(library) else { return }
        do { try crypto.writeDocument(data, to: file) } catch {
            LocalDataCrypto.log.warning("GodDB: ES saved requests not saved (\(error.localizedDescription, privacy: .public))")
        }
    }
}
