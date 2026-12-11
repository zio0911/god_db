import Foundation
import Testing
@testable import GodDBCore

@Suite("ES 결과 평탄화 · 분류")
struct ESResultMapTests {
    let searchJSON = """
    {
      "took": 5,
      "hits": {
        "total": { "value": 2, "relation": "eq" },
        "hits": [
          { "_id": "1", "_source": { "name": "Kim", "age": 30, "active": true, "addr": { "city": "Seoul" }, "tags": ["a", "b"] } },
          { "_id": "2", "_source": { "name": "Lee", "age": 25, "active": false, "addr": { "city": "Busan" } } }
        ]
      }
    }
    """

    @Test func flattensSourceToDotColumns() {
        let r = ESResultMap.table(from: Data(searchJSON.utf8), elapsed: 0)
        let names = r.columns.map(\.name)
        #expect(names.first == "_id")                 // 메타가 첫 컬럼
        #expect(names.contains("addr.city"))          // 중첩 object → dot 경로
        #expect(names.contains("tags"))
        #expect(r.rows.count == 2)
        #expect(r.totalCount == 2)

        func value(_ col: String, row: Int) -> String? {
            guard let i = names.firstIndex(of: col) else { return nil }
            return r.rows[row].values[i]
        }
        #expect(value("name", row: 0) == "Kim")
        #expect(value("active", row: 0) == "true")    // bool → "true"/"false"
        #expect(value("active", row: 1) == "false")
        #expect(value("addr.city", row: 0) == "Seoul")
        #expect(value("age", row: 0) == "30")
        #expect(value("tags", row: 0) == "[\"a\",\"b\"]")  // 배열 → JSON 문자열
        #expect(value("tags", row: 1) == nil)          // 없는 필드 → nil
    }

    @Test func emptyHitsMessage() {
        let json = #"{ "hits": { "total": { "value": 0 }, "hits": [] } }"#
        let r = ESResultMap.table(from: Data(json.utf8), elapsed: 0)
        #expect(r.columns.isEmpty)
        #expect(r.rows.isEmpty)
        #expect(r.message?.contains("0건") == true)
    }

    @Test func totalHitsBothShapes() {
        // ES7+ {value, relation}
        #expect(ESResultMap.totalHits(["total": ["value": 42]]) == 42)
        // ES<7 숫자
        #expect(ESResultMap.totalHits(["total": 7]) == 7)
        #expect(ESResultMap.totalHits(nil) == nil)
    }

    @Test func classifyByMethodAndPath() {
        #expect(ESSession.classify(method: "GET", path: "/_cat/indices") == .read)
        #expect(ESSession.classify(method: "POST", path: "/idx/_search") == .read)
        #expect(ESSession.classify(method: "POST", path: "/_sql?format=json") == .read)
        #expect(ESSession.classify(method: "PUT", path: "/idx") == .ddl)
        #expect(ESSession.classify(method: "PUT", path: "/idx/_mapping") == .ddl)
        #expect(ESSession.classify(method: "DELETE", path: "/idx") == .delete)
        #expect(ESSession.classify(method: "POST", path: "/_reindex") == .execute)
        #expect(ESSession.classify(method: "POST", path: "/_aliases") == .ddl)
    }

    @Test func errorMessageParses() {
        let d = Data(#"{"error":{"type":"index_not_found_exception","reason":"no such index [foo]"}}"#.utf8)
        let msg = ESSession.errorMessage(d)
        #expect(msg.contains("no such index [foo]"))
        #expect(msg.contains("index_not_found_exception"))
    }

    // MARK: - Dev Tools 콘솔 요청 파싱

    @Test func parsesMethodPathAndBody() {
        let r = ESRequest.parse("POST users/_search\n{ \"query\": {} }")
        #expect(r?.method == "POST")
        #expect(r?.path == "/users/_search")      // 선행 / 보정
        #expect(r?.body == "{ \"query\": {} }")
        #expect(r?.isWrite == false)              // _search 는 조회
    }

    @Test func methodlessDefaultsToGet() {
        let r = ESRequest.parse("_cat/indices")
        #expect(r?.method == "GET")
        #expect(r?.path == "/_cat/indices")
        #expect(r?.body == "")
    }

    @Test func detectsWriteRequests() {
        #expect(ESRequest.parse("POST users/_doc\n{}")?.isWrite == true)    // 색인(등록)
        #expect(ESRequest.parse("PUT users/_mapping\n{}")?.isWrite == true) // 매핑 변경
        #expect(ESRequest.parse("DELETE users/_doc/1")?.isWrite == true)
        #expect(ESRequest.parse("POST _reindex\n{}")?.isWrite == true)
        #expect(ESRequest.parse("GET users/_search")?.isWrite == false)
        #expect(ESRequest.parse("POST users/_search\n{}")?.isWrite == false)
    }

    @Test func emptyConsoleIsNil() {
        #expect(ESRequest.parse("   \n   ") == nil)
    }

    // MARK: - 전송 메서드 (본문 있는 GET → POST, -1103 회피)

    @Test func wireMethodUpgradesGetWithBody() {
        #expect(ESSession.wireMethod("GET", hasBody: true) == "POST")   // 본문 있는 GET → POST
        #expect(ESSession.wireMethod("HEAD", hasBody: true) == "POST")
        #expect(ESSession.wireMethod("GET", hasBody: false) == "GET")   // 본문 없으면 그대로
        #expect(ESSession.wireMethod("POST", hasBody: true) == "POST")
        #expect(ESSession.wireMethod("PUT", hasBody: true) == "PUT")
        #expect(ESSession.wireMethod("DELETE", hasBody: false) == "DELETE")
    }
}
