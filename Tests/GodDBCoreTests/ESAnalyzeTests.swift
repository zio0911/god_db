import Foundation
import Testing
@testable import GodDBCore

@Suite("ES 애널라이저 테스트")
struct ESAnalyzeTests {
    let sample = """
    {
      "tokens": [
        { "token": "quick", "start_offset": 0, "end_offset": 5, "type": "<ALPHANUM>", "position": 0 },
        { "token": "brown", "start_offset": 6, "end_offset": 11, "type": "<ALPHANUM>", "position": 1 }
      ]
    }
    """

    @Test func parsesTokensInOrder() {
        let t = ESAnalyze.tokens(from: Data(sample.utf8))
        #expect(t.count == 2)
        #expect(t[0].token == "quick")
        #expect(t[0].position == 0)
        #expect(t[1].token == "brown")
        #expect(t[1].endOffset == 11)
        #expect(t[0].id == 0 && t[1].id == 1)   // 응답 순서가 id
    }

    @Test func noTokensKeyGivesEmpty() {
        #expect(ESAnalyze.tokens(from: Data("{}".utf8)).isEmpty)
        #expect(ESAnalyze.tokens(from: Data("not json".utf8)).isEmpty)
    }

    /// 본문을 다시 JSON 으로 파싱해 검사 (키 순서에 의존하지 않음)
    private func parsed(_ body: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]) ?? [:]
    }

    @Test func bodyUsesAnalyzerWhenNoField() {
        let obj = parsed(ESAnalyze.body(analyzer: "standard", field: nil, text: "Hello World"))
        #expect(obj["analyzer"] as? String == "standard")
        #expect(obj["field"] == nil)
        #expect(obj["text"] as? String == "Hello World")
    }

    @Test func fieldWinsOverAnalyzer() {
        let obj = parsed(ESAnalyze.body(analyzer: "standard", field: "title", text: "x"))
        #expect(obj["field"] as? String == "title")
        #expect(obj["analyzer"] == nil)
    }

    @Test func escapesNewlinesAndQuotes() {
        // 줄바꿈·따옴표가 있어도 유효한 JSON 이어야 한다
        let obj = parsed(ESAnalyze.body(analyzer: "simple", field: nil, text: "line1\n\"quoted\""))
        #expect(obj["text"] as? String == "line1\n\"quoted\"")
    }
}
