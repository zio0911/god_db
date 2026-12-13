import Foundation

/// 설계-우선 모델(DataModel, kind=.elasticsearch)을 ES 인덱스 생성 요청으로 뽑는다.
/// SQL 의 `DataModel.ddl(...)` 에 대응하는 ES 판(Forward Engineering). Mac · Windows 공용.
public enum ESModelGen {
    /// 인덱스 이름 = 물리명(없으면 논리명), 공백 정리.
    public static func indexName(_ t: ModelTable) -> String {
        let p = t.physicalName.trimmingCharacters(in: .whitespaces)
        return p.isEmpty ? t.logicalName.trimmingCharacters(in: .whitespaces) : p
    }

    /// 테이블 한 개 → "PUT /index\n{매핑}" (없으면 nil).
    public static func request(for t: ModelTable) -> String? {
        let index = indexName(t)
        guard !index.isEmpty else { return nil }
        let fields = t.columns.compactMap { c -> (name: String, type: String)? in
            let p = c.physicalName.trimmingCharacters(in: .whitespaces)
            let name = p.isEmpty ? c.logicalName.trimmingCharacters(in: .whitespaces) : p
            guard !name.isEmpty else { return nil }
            return (name: name, type: c.dataType)
        }
        return "PUT /\(index)\n\(ESMapping.createBody(fields: fields))"
    }

    /// 모델의 모든 인덱스를 콘솔용 텍스트(요청 사이 빈 줄)로 잇는다.
    public static func mappingRequests(_ model: DataModel) -> String {
        model.tables.compactMap { request(for: $0) }.joined(separator: "\n\n")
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
