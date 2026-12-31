import Foundation

/// `_analyze` 결과 토큰 하나.
public struct ESToken: Identifiable, Equatable, Sendable {
    public let id: Int          // 응답 순서
    public let position: Int
    public let token: String
    public let type: String
    public let startOffset: Int
    public let endOffset: Int

    public init(id: Int, position: Int, token: String, type: String, startOffset: Int, endOffset: Int) {
        self.id = id
        self.position = position
        self.token = token
        self.type = type
        self.startOffset = startOffset
        self.endOffset = endOffset
    }
}

/// `_analyze` 요청 본문 생성 · 응답 파싱. Mac · Windows 공용 규칙.
public enum ESAnalyze {
    /// 응답: `{ "tokens": [ { "token", "start_offset", "end_offset", "type", "position" }, ... ] }`
    public static func tokens(from data: Data) -> [ESToken] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["tokens"] as? [[String: Any]] else { return [] }
        return arr.enumerated().map { (i, t) in
            ESToken(id: i,
                    position: t["position"] as? Int ?? i,
                    token: t["token"] as? String ?? "",
                    type: t["type"] as? String ?? "",
                    startOffset: t["start_offset"] as? Int ?? 0,
                    endOffset: t["end_offset"] as? Int ?? 0)
        }
    }

    /// 요청 본문(JSON). field 가 있으면 field(그 필드의 애널라이저)를, 없으면 analyzer 를 쓴다. text 필수.
    /// JSONSerialization 으로 만들어 줄바꿈·따옴표 등을 안전하게 이스케이프한다.
    public static func body(analyzer: String?, field: String?, text: String) -> String {
        var dict: [String: Any] = ["text": text]
        if let f = field?.trimmingCharacters(in: .whitespaces), !f.isEmpty {
            dict["field"] = f
        } else if let a = analyzer?.trimmingCharacters(in: .whitespaces), !a.isEmpty {
            dict["analyzer"] = a
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// 자주 쓰는 내장 애널라이저
    public static let commonAnalyzers = [
        "standard", "simple", "whitespace", "keyword", "stop", "english",
    ]
}
