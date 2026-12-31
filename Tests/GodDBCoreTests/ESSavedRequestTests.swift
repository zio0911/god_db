import Testing
import Foundation
@testable import GodDBCore

@Suite("ES 저장 요청")
struct ESSavedRequestTests {
    @Test func upsertAddsThenOverwritesByName() {
        var lib = ESSavedRequestLibrary()
        lib.upsert(name: "회원 검색", text: "GET members/_search")
        #expect(lib.requests.count == 1)
        // 같은 이름 → 덮어쓰기 (개수 그대로, 텍스트 갱신)
        lib.upsert(name: "회원 검색", text: "GET members/_search\n{}")
        #expect(lib.requests.count == 1)
        #expect(lib.requests[0].text == "GET members/_search\n{}")
        // 다른 이름 → 추가
        lib.upsert(name: "집계", text: "GET members/_search\n{\"aggs\":{}}")
        #expect(lib.requests.count == 2)
    }

    @Test func blankNameIgnored() {
        var lib = ESSavedRequestLibrary()
        lib.upsert(name: "   ", text: "GET _cat/indices")
        #expect(lib.requests.isEmpty)
    }

    @Test func sortedByRecencyThenName() {
        var lib = ESSavedRequestLibrary()
        let old = Date(timeIntervalSince1970: 1000)
        let new = Date(timeIntervalSince1970: 2000)
        lib.requests = [
            ESSavedRequest(name: "B", text: "x", createdAt: old),
            ESSavedRequest(name: "A", text: "y", createdAt: new),
        ]
        #expect(lib.sorted.map(\.name) == ["A", "B"])  // 최근(new) 먼저
    }

    @Test func deleteRemovesById() {
        var lib = ESSavedRequestLibrary()
        lib.upsert(name: "A", text: "x")
        let id = lib.requests[0].id
        lib.delete(id)
        #expect(lib.requests.isEmpty)
    }

    @Test func defaultNameIsFirstNonBlankLine() {
        #expect(ESSavedRequest.defaultName(for: "\n\n GET members/_search \n{}") == "GET members/_search")
        #expect(ESSavedRequest.defaultName(for: "").isEmpty)
    }

    @Test func roundTripsThroughStore() throws {
        // ISO8601 은 초 미만을 버리므로 정수 초 날짜로 비교
        let whole = Date(timeIntervalSince1970: 1_700_000_000)
        let lib = ESSavedRequestLibrary(requests: [
            ESSavedRequest(name: "회원", text: "GET members/_search", createdAt: whole)
        ])
        let data = try ESSavedRequestStore.encode(lib)
        let back = try ESSavedRequestStore.decode(data)
        #expect(back == lib)
    }
}
