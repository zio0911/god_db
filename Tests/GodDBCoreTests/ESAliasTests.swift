import Foundation
import Testing
@testable import GodDBCore

@Suite("ES 별칭 액션 본문")
struct ESAliasTests {
    /// 본문이 유효한 JSON 인지 + actions 배열을 돌려준다
    private func actions(_ body: String) -> [[String: Any]] {
        let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
        return (obj?["actions"] as? [[String: Any]]) ?? []
    }

    @Test func addBuildsOneAction() {
        let body = ESAliasActions.body([.add(index: "members_v2", alias: "members")])
        let acts = actions(body)
        #expect(acts.count == 1)
        let add = acts.first?["add"] as? [String: Any]
        #expect(add?["index"] as? String == "members_v2")
        #expect(add?["alias"] as? String == "members")
    }

    @Test func removeBuildsOneAction() {
        let body = ESAliasActions.body([.remove(index: "members", alias: "m")])
        let acts = actions(body)
        #expect(acts.count == 1)
        #expect((acts.first?["remove"] as? [String: Any])?["alias"] as? String == "m")
    }

    @Test func emptyIndexOrAliasIsSkipped() {
        let body = ESAliasActions.body([.add(index: "", alias: "a"), .remove(index: "i", alias: " ")])
        #expect(actions(body).isEmpty)
    }

    @Test func cutoverRemovesOldThenAddsNew() {
        let body = ESAliasActions.cutoverBody(alias: "members", from: "members_v1", to: "members_v2")
        let acts = actions(body)
        #expect(acts.count == 2)
        // 순서: remove(old) → add(new), 한 요청이라 원자적
        #expect((acts[0]["remove"] as? [String: Any])?["index"] as? String == "members_v1")
        #expect((acts[1]["add"] as? [String: Any])?["index"] as? String == "members_v2")
    }

    @Test func cutoverWithNoOldJustAdds() {
        let body = ESAliasActions.cutoverBody(alias: "members", from: "  ", to: "members_v2")
        let acts = actions(body)
        #expect(acts.count == 1)
        #expect(acts.first?["add"] != nil)
    }

    @Test func escapesQuotesInNames() {
        let body = ESAliasActions.body([.add(index: "a\"b", alias: "c\\d")])
        // 유효한 JSON 으로 다시 파싱돼야 한다
        let acts = actions(body)
        #expect(acts.count == 1)
        #expect((acts.first?["add"] as? [String: Any])?["index"] as? String == "a\"b")
        #expect((acts.first?["add"] as? [String: Any])?["alias"] as? String == "c\\d")
    }
}
