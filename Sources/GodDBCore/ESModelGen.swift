import Foundation

/// 설계-우선 모델(DataModel, kind=.elasticsearch)을 ES 인덱스 생성 요청으로 뽑는다.
/// SQL 의 `DataModel.ddl(...)` 에 대응하는 ES 판(Forward Engineering). Mac · Windows 공용.
public enum ESModelGen {
    /// 인덱스 이름 = 물리명(없으면 논리명), 공백 정리.
    public static func indexName(_ t: ModelTable) -> String {
        let p = t.physicalName.trimmingCharacters(in: .whitespaces)
        return p.isEmpty ? t.logicalName.trimmingCharacters(in: .whitespaces) : p
    }

    /// 필드 이름 = 물리명(없으면 논리명), 공백 정리.
    public static func fieldName(_ c: ModelColumn) -> String {
        let p = c.physicalName.trimmingCharacters(in: .whitespaces)
        return p.isEmpty ? c.logicalName.trimmingCharacters(in: .whitespaces) : p
    }

    /// 필드 한 개의 매핑 property (타입 + 고급 옵션). ignore_above 는 숫자, index/doc_values/norms 는 false 일 때만.
    static func property(_ c: ModelColumn) -> [String: Any] {
        var p: [String: Any] = ["type": c.dataType]
        for (k, raw) in (c.esOptions ?? [:]) {
            let v = raw.trimmingCharacters(in: .whitespaces)
            guard !v.isEmpty else { continue }
            switch k {
            case "ignore_above": if c.dataType == "keyword", let i = Int(v) { p[k] = i }   // keyword 전용
            case "analyzer", "search_analyzer": if c.dataType == "text" { p[k] = v }        // text 전용
            case "index", "doc_values", "norms": if v.lowercased() == "false" { p[k] = false }
            default: p[k] = v   // format, null_value, copy_to 등
            }
        }
        return p
    }

    static func properties(_ t: ModelTable) -> [String: Any] {
        var props: [String: Any] = [:]
        for c in t.columns {
            let n = fieldName(c)
            guard !n.isEmpty else { continue }
            props[n] = property(c)
        }
        return props
    }

    /// 인덱스 생성 본문: { settings?, mappings:{ dynamic?, properties } }.
    public static func createBody(for t: ModelTable) -> String {
        var mappings: [String: Any] = ["properties": properties(t)]
        if let dyn = t.esDynamic?.trimmingCharacters(in: .whitespaces), !dyn.isEmpty {
            if dyn == "true" { mappings["dynamic"] = true }
            else if dyn == "false" { mappings["dynamic"] = false }
            else { mappings["dynamic"] = dyn }   // "strict"
        }
        var body: [String: Any] = ["mappings": mappings]
        var settings: [String: Any] = [:]
        if let s = t.esShards { settings["number_of_shards"] = s }
        if let r = t.esReplicas { settings["number_of_replicas"] = r }
        if !settings.isEmpty { body["settings"] = settings }
        return prettyJSON(body) ?? "{\n  \"mappings\" : {\n    \"properties\" : { }\n  }\n}"
    }

    /// 테이블 한 개 → "PUT /index\n{매핑}" (없으면 nil).
    public static func request(for t: ModelTable) -> String? {
        let index = indexName(t)
        guard !index.isEmpty else { return nil }
        return "PUT /\(index)\n\(createBody(for: t))"
    }

    /// 모델의 모든 인덱스를 콘솔용 텍스트(요청 사이 빈 줄)로 잇는다.
    public static func mappingRequests(_ model: DataModel) -> String {
        model.tables.compactMap { request(for: $0) }.joined(separator: "\n\n")
    }

    /// 즉시 필드 추가(옵션 포함): `PUT /index/_mapping { properties }`. 빈 이름 제외.
    public static func addFieldsRequest(index: String, columns: [ModelColumn]) -> String {
        var props: [String: Any] = [:]
        for c in columns {
            let n = fieldName(c)
            guard !n.isEmpty else { continue }
            props[n] = property(c)
        }
        return "PUT /\(index)/_mapping\n" + (prettyJSON(["properties": props]) ?? "{\n  \"properties\" : { }\n}")
    }

    /// 즉시 필드 추가(타입만): 테스트·간단 경로용.
    public static func addFieldsRequest(index: String, fields: [(name: String, type: String)]) -> String {
        var props: [String: Any] = [:]
        for f in fields {
            let n = f.name.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { continue }
            props[n] = ["type": f.type]
        }
        return "PUT /\(index)/_mapping\n" + (prettyJSON(["properties": props]) ?? "{\n  \"properties\" : { }\n}")
    }

    /// reindex 계획(모델 전체 매핑): 새 인덱스 생성 + `_reindex`. dest 기본값 = `{index}_v2`.
    /// (alias 전환·구 인덱스 삭제는 적용 후 별칭 기능으로 — 원본은 보존.)
    public static func reindexRequests(index: String, dest: String? = nil, model t: ModelTable) -> String {
        reindexText(index: index, dest: dest, create: "PUT /\(dest ?? index + "_v2")\n\(createBody(for: t))")
    }

    /// reindex 계획(타입만): 테스트·간단 경로용.
    public static func reindexRequests(index: String, dest: String? = nil,
                                       fields: [(name: String, type: String)]) -> String {
        reindexText(index: index, dest: dest, create: "PUT /\(dest ?? index + "_v2")\n\(ESMapping.createBody(fields: fields))")
    }

    private static func reindexText(index: String, dest: String?, create: String) -> String {
        let d = dest ?? (index + "_v2")
        let body = prettyJSON(["source": ["index": index], "dest": ["index": d]]) ?? "{}"
        return create + "\n\n" + "POST /_reindex\n" + body
    }

    private static func prettyJSON(_ obj: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 기존 ES 인덱스(역설계한 필드 목록)를 설계 모델로 가져온다 (리버스 임포트).
    /// 인덱스 = 테이블(물리명=논리명=인덱스 이름), 필드 = 컬럼(물리명=경로, 논리명=끝 조각, 타입=ES 타입).
    public static func model(name: String, fromES indices: [(name: String, fields: [ESField])]) -> DataModel {
        let tables: [ModelTable] = indices.enumerated().map { (i, idx) in
            let cols = idx.fields.map { f in
                ModelColumn(logicalName: f.leaf, physicalName: f.path, dataType: f.type)
            }
            return ModelTable(logicalName: idx.name, physicalName: idx.name, columns: cols,
                              x: 40 + Double(i % 4) * 300, y: 40 + Double(i / 4) * 260)
        }
        return DataModel(name: name, kind: .elasticsearch, tables: tables)
    }
}
