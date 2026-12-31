import Testing
@testable import GodDBCore

@Suite("ES 모델 → 매핑 추출 / 리버스 임포트")
struct ESModelGenTests {

    private func esModel() -> DataModel {
        var m = DataModel(name: "shop", kind: .elasticsearch)
        var orders = ModelTable(logicalName: "주문", physicalName: "orders")
        orders.columns = [
            ModelColumn(logicalName: "주문번호", physicalName: "order_no", dataType: "keyword"),
            ModelColumn(logicalName: "금액", physicalName: "amount", dataType: "long"),
        ]
        m.tables = [orders]
        return m
    }

    @Test("인덱스 이름은 물리명 우선, 없으면 논리명")
    func indexName() {
        #expect(ESModelGen.indexName(ModelTable(logicalName: "주문", physicalName: "orders")) == "orders")
        #expect(ESModelGen.indexName(ModelTable(logicalName: "members", physicalName: "")) == "members")
        #expect(ESModelGen.indexName(ModelTable(logicalName: "  ", physicalName: "  ")) == "")
    }

    @Test("테이블 하나 → PUT 요청 + 필드 매핑")
    func singleRequest() {
        let t = esModel().tables[0]
        let req = ESModelGen.request(for: t)
        #expect(req != nil)
        let r = req!
        #expect(r.hasPrefix("PUT /orders\n"))
        #expect(r.contains("\"order_no\""))
        #expect(r.contains("\"keyword\""))
        #expect(r.contains("\"amount\""))
        #expect(r.contains("\"long\""))
    }

    @Test("이름 없는 인덱스는 건너뛴다")
    func skipsEmptyIndex() {
        #expect(ESModelGen.request(for: ModelTable(logicalName: "", physicalName: "")) == nil)
    }

    @Test("필드 이름은 물리명 우선, 빈 이름 필드는 제외")
    func fieldNameFallback() {
        var t = ModelTable(logicalName: "idx", physicalName: "idx")
        t.columns = [
            ModelColumn(logicalName: "제목", physicalName: "", dataType: "text"),  // 물리명 없음 → 논리명 사용
            ModelColumn(logicalName: "", physicalName: "", dataType: "keyword"),   // 둘 다 없음 → 제외
        ]
        let r = ESModelGen.request(for: t)!
        #expect(r.contains("\"제목\""))
        // 빈 이름 필드는 들어가지 않는다 (필드 1개만)
        #expect(r.components(separatedBy: "\"type\"").count - 1 == 1)
    }

    @Test("여러 인덱스는 빈 줄로 구분")
    func multipleRequests() {
        var m = esModel()
        m.tables.append(ModelTable(logicalName: "회원", physicalName: "members",
                                   columns: [ModelColumn(logicalName: "이름", physicalName: "name", dataType: "keyword")]))
        let text = ESModelGen.mappingRequests(m)
        #expect(text.contains("PUT /orders"))
        #expect(text.contains("PUT /members"))
        #expect(text.contains("\n\n"))
    }

    @Test("리버스 임포트: ES 필드 → 설계 모델")
    func importFromES() {
        let fields = [
            ESField(path: "name", type: "keyword"),
            ESField(path: "profile.city", type: "text"),
        ]
        let model = ESModelGen.model(name: "불러온 모델", fromES: [(name: "users", fields: fields)])
        #expect(model.kind == .elasticsearch)
        #expect(model.tables.count == 1)
        let t = model.tables[0]
        #expect(t.physicalName == "users")
        #expect(t.columns.count == 2)
        #expect(t.columns[0].physicalName == "name")
        #expect(t.columns[0].dataType == "keyword")
        #expect(t.columns[1].physicalName == "profile.city")
        #expect(t.columns[1].logicalName == "city")
    }

    @Test("즉시 필드 추가 요청 (PUT /_mapping)")
    func addFieldsRequest() {
        let r = ESModelGen.addFieldsRequest(index: "members", fields: [("age", "long"), ("  ", "x"), ("city", "text")])
        #expect(r.hasPrefix("PUT /members/_mapping\n"))
        #expect(r.contains("\"properties\""))
        #expect(r.contains("\"age\""))
        #expect(r.contains("\"long\""))
        #expect(r.contains("\"city\""))
        // 빈 이름 필드는 제외
        #expect(!r.contains("\"  \""))
    }

    @Test("reindex 계획: 새 인덱스 + _reindex")
    func reindexRequests() {
        let r = ESModelGen.reindexRequests(index: "orders", fields: [("order_no", "keyword")])
        #expect(r.contains("PUT /orders_v2"))
        #expect(r.contains("POST /_reindex"))
        #expect(r.contains("\"source\""))
        #expect(r.contains("\"orders\""))
        #expect(r.contains("\"order_no\""))
    }

    @Test("고급 옵션: analyzer(text)·ignore_above(keyword)·settings·dynamic")
    func advancedOptions() {
        var t = ModelTable(logicalName: "글", physicalName: "docs")
        t.esShards = 2; t.esReplicas = 1; t.esDynamic = "strict"
        t.columns = [
            ModelColumn(physicalName: "title", dataType: "text", esOptions: ["analyzer": "english"]),
            ModelColumn(physicalName: "tag", dataType: "keyword", esOptions: ["ignore_above": "256"]),
            ModelColumn(physicalName: "note", dataType: "text", esOptions: ["ignore_above": "99"]),   // text 엔 ignore_above 무시
            ModelColumn(physicalName: "code", dataType: "keyword", esOptions: ["analyzer": "english"]),// keyword 엔 analyzer 무시
        ]
        let body = ESModelGen.createBody(for: t)
        #expect(body.contains("analyzer") && body.contains("english"))
        #expect(body.contains("256"))
        #expect(body.contains("number_of_shards"))
        #expect(body.contains("number_of_replicas"))
        #expect(body.contains("strict"))
        #expect(!body.contains("99"))                      // text 필드의 ignore_above 는 안 들어감
        // keyword(code)의 analyzer 는 무시 → english 는 title(text) 때문에 한 번만
        #expect(body.components(separatedBy: "english").count - 1 == 1)
    }

    @Test("옵션 없는 모델은 settings/dynamic 없이 properties 만")
    func noOptionsStaysSimple() {
        var t = ModelTable(physicalName: "plain")
        t.columns = [ModelColumn(physicalName: "name", dataType: "keyword")]
        let body = ESModelGen.createBody(for: t)
        #expect(body.contains("properties"))
        #expect(!body.contains("settings"))
        #expect(!body.contains("dynamic"))
    }

    @Test("ES 관계는 링크 전용 — FK 컬럼·매핑에 안 들어감")
    func esRelationIsLinkOnly() {
        var m = DataModel(name: "링크", kind: .elasticsearch)
        let parent = ModelTable(logicalName: "주문", physicalName: "orders",
                                columns: [ModelColumn(physicalName: "order_no", dataType: "keyword")])
        let child = ModelTable(logicalName: "품목", physicalName: "items",
                               columns: [ModelColumn(physicalName: "sku", dataType: "keyword")])
        m.tables = [parent, child]
        let childColsBefore = m.tables[1].columns.count
        let rid = m.addRelation(parent: parent.id, child: child.id, createColumns: false)
        #expect(rid != nil)
        #expect(m.relations.count == 1)
        #expect(m.relations[0].pairs.isEmpty)              // 연결선만
        #expect(m.tables[1].columns.count == childColsBefore)  // FK 컬럼 안 생김
        // 매핑 추출에 FK 흔적(order 참조)이 전혀 없어야 함
        let text = ESModelGen.mappingRequests(m)
        #expect(!text.lowercased().contains("order_no_") && !text.lowercased().contains("orders_id") && !text.contains("fk"))
        #expect(text.contains("sku") && text.contains("order_no"))  // 원래 필드는 그대로
    }

    @Test("ES 자주 쓰는 타입은 ES 전용 (SQL 타입 아님)")
    func esCommonTypes() {
        let types = DataModel.commonTypes(.elasticsearch)
        #expect(types.contains("keyword"))
        #expect(types.contains("text"))
        #expect(types.contains("nested"))
        #expect(!types.contains("varchar(100)"))
        #expect(!types.contains("bigint"))
    }
}
