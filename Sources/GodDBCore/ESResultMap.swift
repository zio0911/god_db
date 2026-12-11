import Foundation

/// Elasticsearch / OpenSearch `_search` 응답(JSON)을 테이블(컬럼+행)로 편다.
/// Mac · Windows 공용 평탄화 규칙:
/// - `hits.hits[]._source` 를 **dot 경로**(`user.name`)로 펼쳐 컬럼으로.
/// - object 는 재귀, 배열은 compact JSON 문자열(셀에서 JSON 트리로 펼침).
/// - 메타 `_id` 는 첫 컬럼. 필드 컬럼은 이름순(결정적).
public enum ESResultMap {

    public static func table(from data: Data, elapsed: TimeInterval) -> QueryResult {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return QueryResult(columns: [], rows: [], elapsed: elapsed, message: "응답을 읽지 못했어요.")
        }
        let hitsObj = json["hits"] as? [String: Any]
        let hits = hitsObj?["hits"] as? [[String: Any]] ?? []
        let total = totalHits(hitsObj)
        let hasAggs = (json["aggregations"] as? [String: Any])?.isEmpty == false

        if hits.isEmpty {
            var msg = "0건"
            if let total, total > 0 { msg += " · 전체 \(total)" }
            if hasAggs { msg += " · 집계 결과는 콘솔 JSON 참고" }
            return QueryResult(columns: [], rows: [], elapsed: elapsed, message: msg)
        }

        var paths = Set<String>()
        var flatRows: [[String: String?]] = []
        flatRows.reserveCapacity(hits.count)
        for hit in hits {
            var flat: [String: String?] = [:]
            flat["_id"] = hit["_id"] as? String
            if let src = hit["_source"] as? [String: Any] {
                flatten(prefix: "", src, into: &flat)
            }
            for k in flat.keys where k != "_id" { paths.insert(k) }
            flatRows.append(flat)
        }

        let cols = ["_id"] + paths.sorted()
        let rows: [[String?]] = flatRows.map { fr in cols.map { fr[$0] ?? nil } }

        var shownMsg = "\(hits.count)건 표시"
        if let total, total != hits.count { shownMsg += " · 전체 \(total)" }
        var result = QueryResult(columns: cols, rows: rows, elapsed: elapsed, message: shownMsg)
        result.totalCount = total
        return result
    }

    // MARK: - 평탄화

    static func flatten(prefix: String, _ value: [String: Any], into out: inout [String: String?]) {
        for (k, v) in value {
            let path = prefix.isEmpty ? k : prefix + "." + k
            switch v {
            case let dict as [String: Any]:
                if dict.isEmpty { out[path] = "{}" } else { flatten(prefix: path, dict, into: &out) }
            case let arr as [Any]:
                out[path] = jsonString(arr)
            case is NSNull:
                out[path] = nil
            default:
                out[path] = scalarString(v)
            }
        }
    }

    static func scalarString(_ v: Any) -> String? {
        if let num = v as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return num.boolValue ? "true" : "false" }
            return num.stringValue
        }
        if let s = v as? String { return s }
        return String(describing: v)
    }

    static func jsonString(_ obj: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(obj),
              let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
            return String(describing: obj)
        }
        return String(data: d, encoding: .utf8)
    }

    static func totalHits(_ hitsObj: [String: Any]?) -> Int? {
        guard let t = hitsObj?["total"] else { return nil }
        if let d = t as? [String: Any] { return (d["value"] as? NSNumber)?.intValue }  // ES7+ {value,relation}
        if let n = t as? NSNumber { return n.intValue }                                 // ES<7 숫자
        return nil
    }

    /// 예쁘게 들여쓴 JSON (콘솔 원본 보기용). 실패하면 원본 문자열.
    public static func prettyJSON(_ data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let s = String(data: pretty, encoding: .utf8) else {
            return String(data: data, encoding: .utf8) ?? ""
        }
        return s
    }
}
