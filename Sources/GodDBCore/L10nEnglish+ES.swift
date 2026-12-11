import Foundation

// Elasticsearch / OpenSearch 번역
extension L10nEnglish {
    static let elasticsearch: [String: String] = [
        "[%@] 인덱스 목록을 불러오지 못했어요": "[%@] couldn't load the index list",
        "전체 인덱스": "All indices",
        "인덱스 불러오는 중…": "Loading indices…",
        "인덱스 (%@)": "Indices (%@)",
        "시스템": "System",
        "점(.)으로 시작하는 시스템 인덱스 표시": "Show system indices (names starting with .)",
        "인덱스 새로고침": "Reload indices",
        "문서 %@": "%@ docs",
        "표": "Table",
        "결과가 없어요": "No results",
        // Dev Tools 식 콘솔
        "요청을 입력하세요. 예: GET _cat/indices": "Enter a request. e.g. GET _cat/indices",
        "읽기전용 접속이에요. 쓰기 요청(색인·삭제·매핑 변경)은 막혀 있어요.": "This is a read-only connection. Write requests (indexing, delete, mapping changes) are blocked.",
        "요청 보내기 (⌘↩)": "Send request (⌘↩)",
        "예: GET _cat/indices · POST 인덱스/_search · POST 인덱스/_doc": "e.g. GET _cat/indices · POST index/_search · POST index/_doc",
        "요청을 쓰고 ⌘↩ 로 보내세요.": "Write a request and press ⌘↩ to send.",
        "쓰기 요청을 보낼까요?": "Send this write request?",
        "데이터가 바뀔 수 있어요.": "This may change data.",
    ]
}
