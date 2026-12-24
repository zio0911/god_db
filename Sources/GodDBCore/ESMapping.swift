import Foundation

/// 인덱스 매핑의 필드 하나 (평탄화된 경로 + 타입). Mac · Windows 공용 규칙.
public struct ESField: Identifiable, Equatable, Sendable {
    public let path: String     // 점 표기 경로, 예: "profile.city"
    public let type: String     // "keyword", "integer", "object" 등
    public var id: String { path }
    /// 중첩 깊이 (0 = 최상위)
    public var depth: Int { path.reduce(0) { $0 + ($1 == "." ? 1 : 0) } }
    /// 표시용 이름 (마지막 경로 조각)
    public var leaf: String { path.split(separator: ".").last.map(String.init) ?? path }

    public init(path: String, type: String) {
        self.path = path
        self.type = type
    }
}

/// `_mapping` 응답을 필드 목록으로 역설계한다.
public enum ESMapping {
    /// 응답 형태: `{ "<index>": { "mappings": { "properties": { ... } } } }`
    /// object/nested 컨테이너는 그 자체도 한 필드로 넣고 하위를 점 표기로 펼친다. 경로순 정렬.
    public static func fields(from data: Data) -> [ESField] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var out: [ESField] = []
        for (_, value) in root {
            guard let idx = value as? [String: Any],
                  let mappings = idx["mappings"] as? [String: Any],
                  let props = mappings["properties"] as? [String: Any] else { continue }
            collect(props, prefix: "", into: &out)
        }
        return out.sorted { $0.path < $1.path }
    }

    /// 필드(이름·타입) 목록으로 인덱스 생성 본문(PUT /index)을 만든다. 순서 유지, 빈 이름 제외.
    /// 필드 이름의 " 와 \ 는 이스케이프한다.
    public static func createBody(fields: [(name: String, type: String)]) -> String {
        let valid = fields
            .map { (name: $0.name.trimmingCharacters(in: .whitespaces), type: $0.type) }
            .filter { !$0.name.isEmpty }
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
             .replacingOccurrences(of: "\"", with: "\\\"")
        }
        if valid.isEmpty {
            return "{\n  \"mappings\": {\n    \"properties\": {}\n  }\n}"
        }
        let props = valid
            .map { "      \"\(esc($0.name))\": { \"type\": \"\($0.type)\" }" }
            .joined(separator: ",\n")
        return "{\n  \"mappings\": {\n    \"properties\": {\n\(props)\n    }\n  }\n}"
    }

    private static func collect(_ props: [String: Any], prefix: String, into out: inout [ESField]) {
        for (name, raw) in props {
            guard let field = raw as? [String: Any] else { continue }
            let path = prefix.isEmpty ? name : prefix + "." + name
            if let sub = field["properties"] as? [String: Any] {
                // object(기본) 또는 nested 컨테이너 — 자신도 한 필드로, 하위도 펼친다
                out.append(ESField(path: path, type: (field["type"] as? String) ?? "object"))
                collect(sub, prefix: path, into: &out)
            } else {
                out.append(ESField(path: path, type: (field["type"] as? String) ?? "object"))
            }
        }
    }
}
