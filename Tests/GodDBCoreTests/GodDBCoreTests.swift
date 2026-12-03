import Foundation
import Testing
@testable import GodDBCore

@Suite("SQLText")
struct SQLTextTests {
    @Test func splitsStatementsIgnoringQuotedSemicolons() {
        let sql = "SELECT 'a;b' FROM t;\n-- x; y\nSELECT `c;d` FROM u;"
        let parts = SQLText.statements(in: sql).map(\.sql)
        #expect(parts.count == 2)
        #expect(parts[0] == "SELECT 'a;b' FROM t")
        #expect(parts[1].hasSuffix("SELECT `c;d` FROM u"))
    }

    @Test func picksStatementAtCursor() {
        let sql = "SELECT 1;\nSELECT 2;\nSELECT 3;"
        let cursor = (sql as NSString).range(of: "2").location
        #expect(SQLText.statement(in: sql, at: cursor) == "SELECT 2")
        #expect(SQLText.statement(in: sql, at: (sql as NSString).length) == "SELECT 3")
    }

    @Test func readOnlyGuard() {
        #expect(SQLText.isReadOnly("select * from t", kind: .mysql))
        #expect(SQLText.isReadOnly("/* hi */ SHOW TABLES", kind: .mysql))
        #expect(SQLText.isReadOnly("  explain select 1", kind: .mysql))
        #expect(!SQLText.isReadOnly("UPDATE t SET a = 1", kind: .mysql))
        #expect(!SQLText.isReadOnly("-- select\nDELETE FROM t", kind: .mysql))
        #expect(!SQLText.isReadOnly("SELECT * FROM t INTO OUTFILE '/tmp/x'", kind: .mysql))
        #expect(!SQLText.isReadOnly("WITH x AS (SELECT 1) DELETE FROM t", kind: .mysql))
    }

    @Test func appliesLimitOnlyWhenMissing() {
        #expect(SQLText.applyingLimit("SELECT * FROM t;", limit: 500) == "SELECT * FROM t\nLIMIT 500")
        #expect(SQLText.applyingLimit("SELECT * FROM t LIMIT 10", limit: 500) == "SELECT * FROM t LIMIT 10")
        #expect(SQLText.applyingLimit("SHOW TABLES", limit: 500) == "SHOW TABLES")
        #expect(SQLText.applyingLimit("SELECT 1", limit: 0) == "SELECT 1")
    }

    // SQL Server 는 ;가 아니라 GO 로만 배치를 나눈다 — DECLARE @… 변수가 다음 문장에서 유지되도록.
    @Test func mssqlKeepsDeclareBatchAsOneStatement() {
        let sql = "DECLARE @x INT = 1;\nDECLARE @y INT = 2;\nSELECT @x + @y;"
        // 기본(MySQL 등): ;로 3개로 쪼갠다
        #expect(SQLText.statements(in: sql).count == 3)
        // SQL Server: GO 가 없으니 전체가 한 배치
        let batches = SQLText.statements(in: sql, mssql: true).map(\.sql)
        #expect(batches.count == 1)
        #expect(batches[0].contains("DECLARE @x") && batches[0].contains("SELECT @x + @y"))
    }

    @Test func mssqlSplitsOnGoOnly() {
        let sql = "SELECT 1;\nSELECT 2;\nGO\nSELECT 3;"
        let batches = SQLText.statements(in: sql, mssql: true).map(\.sql)
        #expect(batches.count == 2)
        #expect(batches[0].contains("SELECT 1") && batches[0].contains("SELECT 2"))
        #expect(batches[1].contains("SELECT 3"))
    }

    @Test func mssqlBatchStatementAtCursor() {
        let sql = "DECLARE @x INT = 1;\nSELECT @x;"
        let cursor = (sql as NSString).range(of: "SELECT").location
        // 커서가 어디 있든 배치 전체를 돌려준다 (변수 유지)
        #expect(SQLText.statement(in: sql, at: cursor, mssql: true) == sql)
    }
}

@Suite("SchemaDiff")
struct SchemaDiffTests {
    let id = ColumnMeta(name: "id", columnType: "bigint", nullable: false, extra: "auto_increment", columnKey: "PRI", position: 1)
    let email = ColumnMeta(name: "email", columnType: "varchar(100)", nullable: true, comment: "메일", position: 2)
    let regDt = ColumnMeta(name: "reg_dt", columnType: "datetime", nullable: false,
                           defaultValue: "CURRENT_TIMESTAMP", extra: "DEFAULT_GENERATED", position: 3)

    @Test func identicalSchemasHaveNoDiff() {
        let t = TableMeta(name: "tb_member", columns: [id, email], indexes: [IndexMeta(name: "PRIMARY", unique: true, columns: ["id"])])
        let report = SchemaDiff.compare(source: [t], target: [t])
        #expect(report.items.isEmpty)
        #expect(report.matchedTables == 1)
    }

    @Test func detectsMissingAndDifferentColumns() {
        var shortEmail = email
        shortEmail.columnType = "varchar(50)"
        let source = TableMeta(name: "tb_member", columns: [id, email, regDt])
        let target = TableMeta(name: "tb_member", columns: [id, shortEmail])
        let report = SchemaDiff.compare(source: [source], target: [target])

        let diff = report.items.first { $0.kind == .differentColumn }
        #expect(diff?.fixSQL == "ALTER TABLE `tb_member` MODIFY COLUMN `email` varchar(100) NULL COMMENT '메일';")

        let missing = report.items.first { $0.kind == .missingColumn }
        #expect(missing?.fixSQL == "ALTER TABLE `tb_member` ADD COLUMN `reg_dt` datetime NOT NULL DEFAULT CURRENT_TIMESTAMP AFTER `email`;")
    }

    @Test func quotesLiteralDefaults() {
        let c = ColumnMeta(name: "status", columnType: "char(1)", nullable: false, defaultValue: "A")
        #expect(SchemaDiff.columnDefinition(c) == "`status` char(1) NOT NULL DEFAULT 'A'")
    }

    @Test func indexesAndTables() {
        let source = [
            TableMeta(name: "a", columns: [id], indexes: [
                IndexMeta(name: "idx_x", unique: false, columns: ["x"]),
                IndexMeta(name: "uq_y", unique: true, columns: ["y", "z"]),
            ]),
            TableMeta(name: "b", columns: [id]),
        ]
        let target = [
            TableMeta(name: "a", columns: [id], indexes: [IndexMeta(name: "idx_x", unique: false, columns: ["x", "w"])]),
            TableMeta(name: "c", columns: [id]),
        ]
        let report = SchemaDiff.compare(source: source, target: target, createStatements: ["b": "CREATE TABLE `b` (...)"])
        #expect(report.items.first { $0.kind == .differentIndex }?.fixSQL
                == "ALTER TABLE `a` DROP INDEX `idx_x`, ADD INDEX `idx_x` (`x`);")
        #expect(report.items.first { $0.kind == .missingIndex }?.fixSQL
                == "ALTER TABLE `a` ADD UNIQUE INDEX `uq_y` (`y`, `z`);")
        #expect(report.items.first { $0.kind == .missingTable }?.fixSQL == "CREATE TABLE `b` (...);")
        #expect(report.items.contains { $0.kind == .extraTable && $0.table == "c" && $0.fixSQL == nil })
        #expect(!report.fixScript.contains("DROP TABLE"))
    }

    @Test func buildsSchemaFromRows() {
        let tables = SchemaBuilder.build(
            tableRows: [["t", "코멘트"]],
            columnRows: [["t", "id", "bigint", "NO", nil, "auto_increment", "PRI", "", "1"]],
            indexRows: [["t", "PRIMARY", "0", "id"], ["t", "idx_ab", "1", "a"], ["t", "idx_ab", "1", "b"]]
        )
        #expect(tables.count == 1)
        #expect(tables[0].columns[0].isPrimaryKey)
        #expect(tables[0].indexes.first { $0.name == "idx_ab" }?.columns == ["a", "b"])
        #expect(tables[0].indexes.first { $0.name == "PRIMARY" }?.unique == true)
    }
}

@Suite("SSHTunnel")
struct SSHTunnelTests {
    @Test func buildsSSHArguments() {
        let args = SSHTunnel.arguments(
            config: SSHConfig(host: "bastion", port: 22, username: "ec2-user", keyPath: "/k.pem"),
            localPort: 40000, remoteHost: "db.internal", remotePort: 3306)
        #expect(args.contains("127.0.0.1:40000:db.internal:3306"))
        #expect(args.last == "ec2-user@bastion")
        #expect(args.contains("/k.pem"))
    }

    @Test func findsFreePort() {
        let port = SSHTunnel.findFreePort()
        #expect(port != nil && port! > 0)
    }
}
