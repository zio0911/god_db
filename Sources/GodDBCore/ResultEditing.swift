import Foundation

/// 바이너리 값 표시 (0x 16진수)
public enum BinaryText {
    public static func hex<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        let digits = Array("0123456789ABCDEF".utf8)
        var out = [UInt8]("0x".utf8)
        out.reserveCapacity(2 + bytes.count * 2)
        for b in bytes {
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// "0x…" 형태의 올바른 16진수인지
    public static func isHex(_ s: String) -> Bool {
        s.range(of: "^0[xX]([0-9A-Fa-f]{2})*$", options: .regularExpression) != nil
    }

    /// 바이너리 컬럼 타입인지 (varbinary, binary, blob, bytea, image)
    public static func isBinaryType(_ columnType: String) -> Bool {
        let t = columnType.lowercased()
        return t.contains("binary") || t.contains("blob") || t.hasPrefix("bytea") || t == "image"
    }
}

/// 결과를 직접 고칠 수 있는 대상 테이블 정보
public struct EditTarget: Sendable, Equatable {
    public let table: TableMeta
    /// 기본 키 컬럼 이름
    public let primaryKey: [String]
    /// 결과 컬럼 번호 → 테이블 컬럼 이름 (테이블 컬럼과 이름이 같은 결과 컬럼만)
    public let columnMap: [Int: String]

    /// 결과에서 기본 키 컬럼 번호
    public var primaryKeyIndexes: [Int] {
        primaryKey.compactMap { pk in columnMap.first { $0.value.lowercased() == pk.lowercased() }?.key }
    }
}

/// 결과 편집 대기 중인 변경 (적용 전까지 화면에만 있음)
public struct PendingEdits: Sendable, Equatable {
    /// 기존 행 id → (결과 컬럼 번호 → 새 값, nil 은 NULL)
    public var updates: [Int: [Int: String?]] = [:]
    /// 새 행 (결과 컬럼 번호 → 값). 비어 있는 컬럼은 INSERT 에서 빼서 DB 기본값을 쓴다.
    public var inserts: [[Int: String?]] = []
    /// 삭제할 기존 행 id
    public var deletes: Set<Int> = []

    public init() {}

    public var count: Int {
        updates.values.reduce(0) { $0 + $1.count } + inserts.count + deletes.count
    }

    public var isEmpty: Bool { count == 0 }
}

public enum ResultEditingError: LocalizedError, Equatable {
    case notSingleTable
    case tableNotFound(String)
    case noPrimaryKey(String)
    case primaryKeyNotSelected(String)
    case valuesTruncated
    /// Redshift: 기본 키가 정보용이라 행을 하나로 고를 수 없다
    case keysNotEnforced
    /// 결과 열이 어느 컬럼인지 SELECT 목록으로 확실히 알 수 없다
    case columnsUnclear

    public var errorDescription: String? {
        switch self {
        case .notSingleTable:
            return tr("테이블 하나만 조회한 결과만 고칠 수 있어요. (JOIN, GROUP BY, DISTINCT, UNION, 서브쿼리가 없는 SELECT)")
        case .tableNotFound(let t):
            return tr("테이블 %@ 을(를) 사이드바 스키마에서 찾지 못했어요. 스키마를 새로고침해 보세요.", t)
        case .noPrimaryKey(let t):
            return tr("테이블 %@ 에 기본 키가 없어서 행을 정확히 고를 수 없어요.", t)
        case .primaryKeyNotSelected(let cols):
            return tr("결과에 기본 키 컬럼(%@)이 있어야 고칠 수 있어요. SELECT 에 넣어 주세요.", cols)
        case .valuesTruncated:
            return tr("값이 너무 커서 앞부분만 불러온 칸이 있어 이 결과는 표에서 고칠 수 없어요. UPDATE 문으로 수정하세요.")
        case .columnsUnclear:
            return tr("결과 열이 테이블의 어느 컬럼인지 확실하지 않아 고치지 않아요. 별칭 · 식 없이 컬럼 이름이나 * 로 조회해 주세요.")
        case .keysNotEnforced:
            return tr("Redshift 는 기본 키를 강제하지 않아 같은 키의 행이 여러 개일 수 있어서, 결과 표에서 고치지 않아요. UPDATE 문으로 수정하세요.")
        }
    }
}

public enum ResultEditing {

    /// SELECT 문에서 대상 테이블 이름을 찾는다. 테이블 하나짜리 단순 조회가 아니면 nil.
    public static func singleTable(in sql: String) -> String? {
        let cleaned = SQLText.stripComments(sql).trimmingCharacters(in: .whitespacesAndNewlines)
        guard SQLText.firstKeyword(cleaned) == "SELECT" else { return nil }
        let upper = cleaned.uppercased()
        let blocked = "\\bJOIN\\b|\\bUNION\\b|\\bGROUP\\s+BY\\b|\\bDISTINCT\\b|\\bHAVING\\b|\\bINTO\\b|\\(\\s*SELECT\\b|\\bINTERSECT\\b|\\bEXCEPT\\b"
        guard upper.range(of: blocked, options: .regularExpression) == nil else { return nil }
        let pattern = #"\bFROM\s+((?:`[^`]+`|"[^"]+"|\[[^\]]+\]|[A-Za-z0-9_$#@]+)(?:\.(?:`[^`]+`|"[^"]+"|\[[^\]]+\]|[A-Za-z0-9_$#@]+))*)(\s*,)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = cleaned as NSString
        let matches = regex.matches(in: cleaned, range: NSRange(location: 0, length: ns.length))
        guard matches.count == 1, let m = matches.first, m.range(at: 2).location == NSNotFound else { return nil }
        let raw = ns.substring(with: m.range(at: 1))
        let parts = raw.split(separator: ".").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "`\"[]")) }
        return parts.joined(separator: ".")
    }

    /// SQL 에 쓴 테이블 이름으로 스키마의 테이블을 찾는다 (대소문자 무시, `db.t` · `dbo.t` 도)
    public static func table(named name: String, in tables: [TableMeta]) -> TableMeta? {
        let lower = name.lowercased()
        let last = name.split(separator: ".").last.map { String($0).lowercased() } ?? lower
        return tables.first(where: { $0.name.lowercased() == lower })
            ?? tables.first(where: { $0.name.lowercased() == last })
            ?? tables.first(where: { $0.name.lowercased() == "dbo." + last })
    }

    /// SELECT 목록의 항목 (맨 위 수준 쉼표로 나눔). TOP · ALL 같은 앞부분은 뺀다. 읽을 수 없으면 nil
    static func selectItems(_ sql: String) -> [String]? {
        let s = Array(SQLText.stripComments(sql))
        var i = 0, depth = 0
        var items: [String] = []
        var cur = ""
        var start: Int?
        func word(at k: Int) -> String {
            var j = k, w = ""
            while j < s.count, s[j].isLetter || s[j] == "_" { w.append(s[j]); j += 1 }
            return w.uppercased()
        }
        func boundary(_ k: Int) -> Bool { k < 0 || !(s[k].isLetter || s[k].isNumber || s[k] == "_") }
        while i < s.count {
            let ch = s[i]
            if ch == "'" || ch == "\"" || ch == "`" || ch == "[" {
                let close: Character = ch == "[" ? "]" : ch
                var j = i + 1
                while j < s.count, s[j] != close { j += 1 }
                if start != nil { cur += String(s[i...min(j, s.count - 1)]) }
                i = j + 1
                continue
            }
            if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }
            if depth == 0, boundary(i - 1) {
                let w = word(at: i)
                if start == nil, w == "SELECT" { start = i + 6; i += 6; continue }
                if start != nil, w == "FROM" {
                    items.append(cur)
                    break
                }
            }
            if start != nil {
                if depth == 0, ch == "," { items.append(cur); cur = "" } else { cur.append(ch) }
            }
            i += 1
        }
        guard start != nil, !items.isEmpty else { return nil }
        var list = items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        // SQL Server TOP (n) [PERCENT] [WITH TIES], ALL
        if let first = list.first {
            let stripped = first.replacingOccurrences(
                of: #"^(?i)(ALL\s+)?(TOP\s*(\(\s*\d+\s*\)|\d+)(\s+PERCENT)?(\s+WITH\s+TIES)?\s+)?"#,
                with: "", options: .regularExpression)
            list[0] = stripped
        }
        return list.contains(where: \.isEmpty) ? nil : list
    }

    /// 결과 열마다 실제 컬럼 이름 (식 · 다른 이름의 별칭이면 nil). SELECT 목록과 결과 열 수가 맞지 않으면 nil
    static func columnSources(sql: String, columns: [String], table: TableMeta) -> [String?]? {
        guard let items = selectItems(sql) else { return nil }
        let ident = #"(?:`[^`]+`|"[^"]+"|\[[^\]]+\]|[A-Za-z0-9_$#@]+)"#
        let star = try! NSRegularExpression(pattern: "^(?:\(ident)\\.)*\\*$")
        let ref = try! NSRegularExpression(
            pattern: "^((?:\(ident)\\.)*)(\(ident))(?:\\s+(?:(?i:AS)\\s+)?(\(ident)))?$")
        func unquote(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: "`\"[]")) }
        var out: [String?] = []
        for item in items {
            let ns = item as NSString
            let all = NSRange(location: 0, length: ns.length)
            if star.firstMatch(in: item, range: all) != nil {
                out += table.columns.map { Optional($0.name) }
            } else if let m = ref.firstMatch(in: item, range: all) {
                let col = unquote(ns.substring(with: m.range(at: 2)))
                let alias = m.range(at: 3).location == NSNotFound ? col : unquote(ns.substring(with: m.range(at: 3)))
                out.append(alias.lowercased() == col.lowercased() ? col : nil)
            } else {
                out.append(nil)  // 식 · 함수 · 상수
            }
        }
        return out.count == columns.count ? out : nil
    }

    /// 편집할 수 있는지 확인하고 대상 정보를 만든다.
    public static func target(sql: String, columns: [String], tables: [TableMeta]) throws -> EditTarget {
        guard let name = singleTable(in: sql) else { throw ResultEditingError.notSingleTable }
        guard let table = table(named: name, in: tables) else {
            throw ResultEditingError.tableNotFound(name)
        }
        guard let pk = table.indexes.first(where: \.isPrimary), !pk.columns.isEmpty else {
            throw ResultEditingError.noPrimaryKey(table.name)
        }
        // 결과 열이 실제로 어느 컬럼인지: SELECT 목록을 보고, 별칭이 다른 이름이거나 식인 열은 고치지 않는다 (#194).
        // (이름만 맞춰 보면 SELECT name AS id 의 'id' 를 기본 키로 보고 다른 행을 바꿀 수 있다)
        guard let sources = columnSources(sql: sql, columns: columns, table: table) else {
            throw ResultEditingError.columnsUnclear
        }
        var map: [Int: String] = [:]
        var used = Set<String>()
        for (i, col) in columns.enumerated() {
            guard let source = sources[i], source.lowercased() == col.lowercased() else { continue }
            if let c = table.columns.first(where: { $0.name.lowercased() == source.lowercased() }),
               used.insert(c.name.lowercased()).inserted {
                map[i] = c.name
            }
        }
        let target = EditTarget(table: table, primaryKey: pk.columns, columnMap: map)
        guard target.primaryKeyIndexes.count == pk.columns.count else {
            throw ResultEditingError.primaryKeyNotSelected(pk.columns.joined(separator: ", "))
        }
        return target
    }

    /// 대기 중인 변경을 SQL 문들로 만든다. 순서: DELETE → UPDATE → INSERT
    public static func statements(_ edits: PendingEdits, target: EditTarget, rows: [QueryResult.Row],
                                  dialect: any SQLDialect) -> [String] {
        let table = dialect.quoteTable(target.table.name)
        let binaryColumns = Set(target.table.columns.filter { BinaryText.isBinaryType($0.columnType) }.map { $0.name.lowercased() })
        func literal(_ v: String?, column: Int) -> String {
            guard let v else { return "NULL" }
            if let name = target.columnMap[column]?.lowercased(), binaryColumns.contains(name), BinaryText.isHex(v) {
                return dialect.binaryLiteral(hex: String(v.dropFirst(2)))
            }
            return dialect.quoteString(v)
        }
        func whereClause(_ row: QueryResult.Row) -> String {
            target.primaryKeyIndexes.map { i in
                let col = dialect.quoteIdent(target.columnMap[i]!)
                let v = row.values[i]
                return v == nil ? "\(col) IS NULL" : "\(col) = \(literal(v, column: i))"
            }.joined(separator: " AND ")
        }
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [String] = []
        for id in edits.deletes.sorted() {
            guard let row = byID[id] else { continue }
            out.append("DELETE FROM \(table) WHERE \(whereClause(row));")
        }
        for id in edits.updates.keys.sorted() where !edits.deletes.contains(id) {
            guard let row = byID[id], let changes = edits.updates[id], !changes.isEmpty else { continue }
            let sets = changes.keys.sorted().compactMap { i -> String? in
                guard let col = target.columnMap[i] else { return nil }
                return "\(dialect.quoteIdent(col)) = \(literal(changes[i]!, column: i))"
            }
            guard !sets.isEmpty else { continue }
            out.append("UPDATE \(table) SET \(sets.joined(separator: ", ")) WHERE \(whereClause(row));")
        }
        for row in edits.inserts {
            let cols = row.keys.sorted().filter { target.columnMap[$0] != nil }
            guard !cols.isEmpty else {
                out.append(dialect.kind == .mysql ? "INSERT INTO \(table) () VALUES ();" : "INSERT INTO \(table) DEFAULT VALUES;")
                continue
            }
            let names = cols.map { dialect.quoteIdent(target.columnMap[$0]!) }.joined(separator: ", ")
            let values = cols.map { literal(row[$0]!, column: $0) }.joined(separator: ", ")
            out.append("INSERT INTO \(table) (\(names)) VALUES (\(values));")
        }
        return out
    }
}

extension SQLDialect {
    /// 16진수 → 바이너리 값 (0x 없이 넘긴다)
    public func binaryLiteral(hex: String) -> String {
        switch kind {
        case .mysql, .redis, .elasticsearch: return "X'\(hex)'"
        case .postgres: return "decode('\(hex)', 'hex')"
        case .mssql: return hex.isEmpty ? "0x" : "0x\(hex)"
        }
    }

    public var beginSQL: String {
        switch kind {
        case .mysql, .redis, .elasticsearch: return "START TRANSACTION"
        case .postgres: return "BEGIN"
        case .mssql: return "BEGIN TRANSACTION"
        }
    }

    /// 전체 내보내기용: 모든 페이지를 같은 시점(스냅샷)으로 읽는 읽기 전용 트랜잭션 (#199).
    /// SQL Server 는 스냅샷 격리가 DB 설정에 달려 있고, Redshift 는 기본이 직렬화라 nil (지금처럼)
    public var snapshotBeginSQL: String? {
        switch kind {
        case .mysql: return "START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY"
        case .postgres: return isRedshift ? nil : "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY"
        case .mssql, .redis, .elasticsearch: return nil
        }
    }

    public var commitSQL: String { kind == .mssql ? "COMMIT TRANSACTION" : "COMMIT" }
    public var rollbackSQL: String { kind == .mssql ? "ROLLBACK TRANSACTION" : "ROLLBACK" }
}

extension DBSession {
    /// 여러 변경 문을 한 트랜잭션으로 실행한다. 하나라도 실패하면 전부 되돌린다.
    /// - Returns: 실패하면 (실패한 문장 번호, 오류)
    public func executeInTransaction(_ statements: [String]) async throws {
        for s in statements { try checkReadOnly(s) }
        // 수동 커밋 모드면 열린 트랜잭션에 합류하고 커밋하지 않는다 (사용자가 커밋/롤백)
        if !autoCommit || inTransaction {
            for s in statements { _ = try await execute(s, limit: 0) }
            return
        }
        _ = try await QueryAudit.labeled("트랜잭션") { try await raw(dialect.beginSQL) }
        do {
            for s in statements { _ = try await raw(s, primary: true) }
            _ = try await QueryAudit.labeled("트랜잭션") { try await raw(dialect.commitSQL) }
        } catch {
            _ = try? await QueryAudit.labeled("트랜잭션") { try await raw(dialect.rollbackSQL) }
            throw error
        }
    }
}
