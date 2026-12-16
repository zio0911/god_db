import Testing
@testable import GodDBCore

@Suite("ES 매핑 변경 진단 (즉시 vs reindex)")
struct ESMappingDiffTests {

    private func f(_ name: String, _ type: String) -> ESField { ESField(path: name, type: type) }

    @Test("새 필드만 → 즉시 추가, reindex 불필요")
    func addedOnly() {
        let plan = ESMappingDiff.plan(
            model: [f("name", "keyword"), f("age", "long"), f("city", "text")],
            live:  [f("name", "keyword"), f("age", "long")])
        #expect(plan.added.map(\.name) == ["city"])
        #expect(plan.removed.isEmpty)
        #expect(plan.typeChanged.isEmpty)
        #expect(plan.needsReindex == false)
        #expect(plan.hasChanges)
        #expect(plan.addFields.count == 1)
        #expect(plan.addFields[0] == (name: "city", type: "text"))
    }

    @Test("타입 변경 → reindex 필요")
    func typeChange() {
        let plan = ESMappingDiff.plan(
            model: [f("age", "keyword")],
            live:  [f("age", "long")])
        #expect(plan.added.isEmpty)
        #expect(plan.typeChanged.count == 1)
        #expect(plan.typeChanged[0].name == "age")
        #expect(plan.typeChanged[0].type == "keyword")
        #expect(plan.typeChanged[0].kind == .typeChanged(from: "long"))
        #expect(plan.needsReindex)
    }

    @Test("라이브에만 있는 필드 → 삭제, reindex 필요")
    func removedField() {
        let plan = ESMappingDiff.plan(
            model: [f("name", "keyword")],
            live:  [f("name", "keyword"), f("legacy", "text")])
        #expect(plan.removed.map(\.name) == ["legacy"])
        #expect(plan.removed[0].kind == .removed)
        #expect(plan.needsReindex)
    }

    @Test("변경 없음")
    func noChange() {
        let plan = ESMappingDiff.plan(
            model: [f("name", "keyword"), f("age", "long")],
            live:  [f("age", "long"), f("name", "keyword")])
        #expect(plan.hasChanges == false)
        #expect(plan.needsReindex == false)
    }

    @Test("추가 + 타입변경 + 삭제 동시")
    func mixed() {
        let plan = ESMappingDiff.plan(
            model: [f("name", "keyword"), f("age", "keyword"), f("email", "keyword")],
            live:  [f("name", "keyword"), f("age", "long"), f("old", "text")])
        #expect(plan.added.map(\.name) == ["email"])
        #expect(plan.typeChanged.map(\.name) == ["age"])
        #expect(plan.removed.map(\.name) == ["old"])
        #expect(plan.needsReindex)
    }

    @Test("빈 이름 필드는 무시")
    func ignoresEmpty() {
        let plan = ESMappingDiff.plan(
            model: [f("", "keyword"), f("  ", "long"), f("ok", "text")],
            live:  [])
        #expect(plan.added.map(\.name) == ["ok"])
    }

    @Test("ModelTable → 비교용 필드 (물리명 우선)")
    func modelFieldsFromTable() {
        var t = ModelTable(logicalName: "주문", physicalName: "orders")
        t.columns = [
            ModelColumn(logicalName: "주문번호", physicalName: "order_no", dataType: "keyword"),
            ModelColumn(logicalName: "제목", physicalName: "", dataType: "text"),   // 물리명 없음 → 논리명
            ModelColumn(logicalName: "", physicalName: "", dataType: "long"),        // 둘 다 없음 → 제외
        ]
        let fields = ESMappingDiff.modelFields(t)
        #expect(fields.map(\.path) == ["order_no", "제목"])
        #expect(fields.map(\.type) == ["keyword", "text"])
    }
}
