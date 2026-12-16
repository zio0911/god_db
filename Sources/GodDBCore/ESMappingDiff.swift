import Foundation

/// 설계 모델과 라이브 인덱스 매핑을 비교해 "즉시 적용(필드 추가)" 과 "reindex 필요(타입 변경·필드 삭제)" 로
/// 자동 진단한다. 모델러의 핵심 가치 — "매핑은 바로 못 고친다" 를 올바른 절차로 변환. Mac · Windows 공용.
public enum ESMappingDiff {

    /// 필드 하나의 변경.
    public struct Change: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case added                       // 모델에만 있음 → 즉시 PUT /_mapping
            case removed                     // 라이브에만 있음 → reindex 필요
            case typeChanged(from: String)   // 타입이 다름 → reindex 필요
        }
        public let name: String   // 점 표기 경로
        public let type: String   // 목표(모델) 타입. removed 는 라이브 타입.
        public let kind: Kind
    }

    /// 한 인덱스에 대한 적용 계획.
    public struct Plan: Equatable, Sendable {
        public let added: [Change]        // 즉시 추가 가능
        public let removed: [Change]      // reindex 필요
        public let typeChanged: [Change]  // reindex 필요

        public var needsReindex: Bool { !removed.isEmpty || !typeChanged.isEmpty }
        public var hasChanges: Bool { needsReindex || !added.isEmpty }
        /// 즉시 추가할 필드들의 (이름, 타입) — PUT /_mapping 본문용.
        public var addFields: [(name: String, type: String)] { added.map { ($0.name, $0.type) } }
    }

    /// model: 설계한 필드(경로·타입), live: 역설계한 라이브 필드. 경로(이름)로 매칭.
    /// 빈 이름은 무시. 같은 이름이 모델에 여러 번이면 첫 타입을 쓴다.
    public static func plan(model: [ESField], live: [ESField]) -> Plan {
        var modelByName: [String: String] = [:]   // name → type
        var modelOrder: [String] = []
        for f in model {
            let n = f.path.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty, modelByName[n] == nil else { continue }
            modelByName[n] = f.type
            modelOrder.append(n)
        }
        var liveByName: [String: String] = [:]
        for f in live {
            let n = f.path.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { continue }
            liveByName[n] = f.type
        }

        var added: [Change] = []
        var typeChanged: [Change] = []
        for n in modelOrder {
            let mType = modelByName[n]!
            if let lType = liveByName[n] {
                if lType != mType {
                    typeChanged.append(Change(name: n, type: mType, kind: .typeChanged(from: lType)))
                }
            } else {
                added.append(Change(name: n, type: mType, kind: .added))
            }
        }
        var removed: [Change] = []
        for f in live {
            let n = f.path.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty, modelByName[n] == nil else { continue }
            removed.append(Change(name: n, type: f.type, kind: .removed))
        }
        return Plan(added: added, removed: removed, typeChanged: typeChanged)
    }

    /// ModelTable(설계) → 라이브 비교용 필드 목록. 필드 이름 = 물리명(없으면 논리명).
    public static func modelFields(_ t: ModelTable) -> [ESField] {
        t.columns.compactMap { c in
            let p = c.physicalName.trimmingCharacters(in: .whitespaces)
            let name = p.isEmpty ? c.logicalName.trimmingCharacters(in: .whitespaces) : p
            guard !name.isEmpty else { return nil }
            return ESField(path: name, type: c.dataType)
        }
    }
}
