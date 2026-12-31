import Foundation

/// 별칭(alias) 원자적 조작 한 개. `POST /_aliases` 의 actions 한 항목에 대응.
public enum ESAliasOp: Equatable, Sendable {
    case add(index: String, alias: String)
    case remove(index: String, alias: String)
}

/// 별칭 조작을 `POST /_aliases` 본문(JSON)으로 만든다. Mac · Windows 공용 규칙.
/// 여러 조작을 한 번에 넣으면 ES 가 원자적으로 적용한다 (무중단 cutover).
public enum ESAliasActions {
    /// 이름의 " 와 \ 는 이스케이프한다. 빈 index/alias 가 있는 조작은 건너뛴다.
    public static func body(_ ops: [ESAliasOp]) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
             .replacingOccurrences(of: "\"", with: "\\\"")
        }
        let lines: [String] = ops.compactMap { op in
            switch op {
            case .add(let index, let alias):
                let i = index.trimmingCharacters(in: .whitespaces)
                let a = alias.trimmingCharacters(in: .whitespaces)
                guard !i.isEmpty, !a.isEmpty else { return nil }
                return "    { \"add\": { \"index\": \"\(esc(i))\", \"alias\": \"\(esc(a))\" } }"
            case .remove(let index, let alias):
                let i = index.trimmingCharacters(in: .whitespaces)
                let a = alias.trimmingCharacters(in: .whitespaces)
                guard !i.isEmpty, !a.isEmpty else { return nil }
                return "    { \"remove\": { \"index\": \"\(esc(i))\", \"alias\": \"\(esc(a))\" } }"
            }
        }
        if lines.isEmpty { return "{\n  \"actions\": []\n}" }
        return "{\n  \"actions\": [\n" + lines.joined(separator: ",\n") + "\n  ]\n}"
    }

    /// 무중단 cutover: 별칭을 old 인덱스에서 떼어 new 인덱스에 붙인다 (한 요청, 원자적).
    /// old 가 비어 있으면(아직 별칭이 없던 경우) add 만 한다.
    public static func cutoverBody(alias: String, from old: String, to new: String) -> String {
        var ops: [ESAliasOp] = []
        if !old.trimmingCharacters(in: .whitespaces).isEmpty {
            ops.append(.remove(index: old, alias: alias))
        }
        ops.append(.add(index: new, alias: alias))
        return body(ops)
    }
}
