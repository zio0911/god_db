import GodDBCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            // 기본 목록 선택색(진한 파랑)이 눈이 아프다는 의견으로, 선택은 직접 그린다 (TableNode)
            List {
                Section {
                    ProfileList()
                    HStack {
                        Button {
                            app.newProfile()
                        } label: {
                            Label(tr("새 접속"), systemImage: "plus")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        Spacer()
                        Menu {
                            Button(tr("접속 정보 내보내기…")) { app.showExportConnections = true }
                                .disabled(app.profiles.isEmpty)
                            Button(tr("접속 정보 가져오기…")) { app.chooseImportFile() }
                            Divider()
                            Button(tr("DataGrip 접속 정보 붙여넣기")) { app.pasteDataGrip() }
                            Button(tr("DBeaver 접속 정보 가져오기…")) { app.chooseDBeaverFile() }
                        } label: {
                            // 아이콘만으로는 작아서 잘 안 보여 글자를 함께 쓴다 ("새 접속"과 같은 모양)
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.arrow.down")
                                Text(tr("가져오기 · 내보내기"))
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help(tr("접속 정보 내보내기 / 가져오기"))
                    }
                } header: {
                    HStack {
                        Text(tr("접속"))
                        Spacer()
                        if app.profiles.count > 1 { ConnectionSortMenu() }
                    }
                    // 머리글을 한 덩어리로 묶지 않아야 정렬 메뉴가 따로 눌린다
                    .accessibilityElement(children: .contain)
                }

                if case .failed(let message) = app.state {
                    Section {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }

                if app.state == .connected, let ws = app.selectedRedis {
                    RedisSidebarSection(ws: ws)
                } else if app.state == .connected, let es = app.selectedES {
                    ESSidebarSection(es: es)
                } else if app.state == .connected {
                    Section {
                        if app.schemaLoading {
                            HStack { ProgressView().controlSize(.small); Text(tr("스키마 불러오는 중…")) }
                        }
                        ForEach(app.filteredTables) { table in
                            TableNode(table: table)
                        }
                    } header: {
                        HStack {
                            Text(app.selectedProfile?.kind.containerTitle ?? "DB").foregroundStyle(.secondary)
                            Picker("", selection: Binding(
                                get: { app.currentDatabase },
                                set: { db in Task { await app.selectDatabase(db) } }
                            )) {
                                ForEach(app.databases, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            // DB 이름이 길어도 오른쪽 버튼이 밀리지 않게 남은 폭 안에서 줄인다
                            .frame(minWidth: 50, maxWidth: .infinity, alignment: .leading)
                            .help(app.currentDatabase)
                            if app.selectedTables.count > 1 {
                                Text(tr("%@개 선택", "\(app.selectedTables.count)")).foregroundStyle(Color.accentColor)
                            } else {
                                Text("\(app.tables.count)").foregroundStyle(.secondary)
                            }
                            // 테이블 설명 (AI 참고, #185): 없으면 흐린 빈 말풍선, 있으면 보라색 채운 말풍선
                            let descriptions = app.currentDescriptions
                            Button { app.openTableDescriptions() } label: {
                                Image(systemName: descriptions == nil ? "text.bubble" : "text.bubble.fill")
                                    .foregroundStyle(descriptions == nil ? Color.secondary : Color.purple)
                            }
                            .buttonStyle(.borderless)
                            .help(descriptions.map { tr("테이블 설명 (AI 참고) — 테이블 %@개", "\($0.tables.count)") }
                                  ?? tr("테이블 설명 (AI 참고) — 아직 없어요"))
                            .accessibilityLabel(tr("테이블 설명 (AI 참고)"))
                            Button {
                                let id = app.selectedTables.count > 1
                                    ? app.makeDiagram(names: app.selectedTables)
                                    : app.makeDiagram(focus: nil)
                                if let id { openWindow(id: "diagram", value: id) }
                            } label: { Image(systemName: "point.3.connected.trianglepath.dotted") }
                            .buttonStyle(.borderless)
                            .help(app.selectedTables.count > 1
                                  ? tr("선택한 테이블 %@개로 ER 다이어그램", "\(app.selectedTables.count)")
                                  : tr("스키마 전체 ER 다이어그램 (⌘/⇧ 클릭으로 테이블을 여러 개 고르면 그 테이블만)"))
                            Button {
                                Task { await app.refreshSchema() }
                            } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .help(tr("스키마 새로고침 (⇧⌘R)"))
                        }
                        // 오른쪽 세로 스크롤바와 겹치지 않게
                        .padding(.trailing, 14)
                        .contextMenu {
                            Button(tr("테이블 설명 (AI 참고)…")) { app.openTableDescriptions() }
                        }
                    }

                    ForEach(RoutineMeta.Kind.allCases, id: \.self) { kind in
                        let items = app.filteredRoutines(kind)
                        if !items.isEmpty {
                            Section("\(kind.title) \(items.count)") {
                                ForEach(items) { RoutineRow(routine: $0) }
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            // 접속을 바꾸면 목록을 새로 그린다 (Redis 키와 DB 테이블 행이 섞여 보이지 않게)
            .id(app.selectedProfileID.map { "\($0)-\(app.state == .connected)-\(app.selectedRedis != nil)" } ?? "none")
            .transaction { $0.animation = nil }
            // DataGrip 에서 데이터 소스를 ⌘C 한 뒤 사이드바에서 ⌘V
            .onPasteCommand(of: [.plainText]) { _ in
                if let t = NSPasteboard.general.string(forType: .string), DataGripImport.looksLikeDataGrip(t) {
                    app.pasteDataGrip(t)
                }
            }

            if app.state == .connected, let ws = app.selectedRedis {
                Divider()
                RedisKeySearchBar(ws: ws)
            } else if app.state == .connected {
                Divider()
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(tr("테이블 검색"), text: $app.tableFilter)
                        .textFieldStyle(.plain)
                }
                .padding(8)
            }
        }
    }
}

struct ProfileRow: View {
    @Environment(AppState.self) private var app
    let profile: ConnectionProfile
    @State private var confirmDelete = false

    var body: some View {
        let selected = app.selectedProfileID == profile.id
        let state = app.connectionState(profile.id)
        let tabCount = app.tabs.filter { $0.profileID == profile.id }.count
        Button {
            // 다른 접속은 끊지 않고 이 접속을 열거나 보기로 바꾼다.
            Task { await app.open(profile.id) }
        } label: {
        HStack(spacing: 6) {
            // 연결 상태: 초록 = 연결됨, 빨강 = 실패, 회색 = 안 됨
            Circle()
                .fill(state == .connected ? Color.green : (state == .disconnected ? Color.secondary.opacity(0.4) : Color.red))
                .frame(width: 7, height: 7)
                .opacity(state == .connecting ? 0 : 1)
                .overlay { if state == .connecting { ProgressView().controlSize(.mini) } }
            KindBadge(kind: profile.kind, redshift: profile.redshift)
            Text(profile.name).lineLimit(1)
                .fontWeight(selected ? .semibold : .regular)
            EnvironmentBadge(environment: profile.environment)
            if profile.readOnly {
                Text(tr("읽기전용")).font(.caption2).foregroundStyle(.red)
            }
            Spacer()
            if tabCount > 0 {
                Text("\(tabCount)").font(.caption2).foregroundStyle(.secondary)
                    .help(tr("이 접속의 쿼리 탭 %@개", "\(tabCount)"))
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        }
        // List 안에서 .onTapGesture 로 선택하면, 가려진 줄을 누를 때 List 가 그 줄을 보이게 스크롤하며
        // 탭이 스크롤 후 손가락 밑에 온 다른 줄로 다시 전달돼 엉뚱한 줄이 눌렸다.
        // Button 은 그 줄에 고정돼 히트테스트되므로 이 재전달이 없다.
        .buttonStyle(.plain)
        .draggable(profile.id.uuidString)
        // 다른 접속을 이 줄에 놓으면 이 접속 바로 앞으로 (이 접속의 그룹으로) 옮긴다
        .dropDestination(for: String.self) { items, _ in
            let ids = items.compactMap(UUID.init(uuidString:)).filter { $0 != profile.id }
            for id in ids { app.reorderProfile(id, before: profile.id) }
            return !ids.isEmpty
        }
        // 더블클릭: 이 접속의 쿼리 탭으로 (없으면 새 탭)
        .simultaneousGesture(TapGesture(count: 2).onEnded { Task { await app.openQueryTab(for: profile.id) } })
        .contextMenu {
            if state == .connected {
                Button(tr("새 쿼리 탭")) {
                    app.selectedProfileID = profile.id
                    app.addTab(for: profile.id)
                }
                Button(tr("다시 연결")) { app.requestReconnect(profile.id) }
                Button(tr("연결 끊기")) { Task { await app.disconnect(profile.id) } }
            } else {
                Button(tr("연결")) { Task { await app.connect(profile.id) } }
            }
            Divider()
            Button(tr("편집…")) { app.edit(profile) }
            Button(tr("복제")) { app.duplicate(profile) }
            ProfileGroupMenu(profile: profile)
            Menu(tr("순서 바꾸기")) {
                Button(tr("맨 위로")) { app.reorderProfile(profile.id, .top) }
                Button(tr("위로")) { app.reorderProfile(profile.id, .up) }
                Button(tr("아래로")) { app.reorderProfile(profile.id, .down) }
                Button(tr("맨 아래로")) { app.reorderProfile(profile.id, .bottom) }
            }
            Divider()
            Button(tr("삭제…"), role: .destructive) { confirmDelete = true }
        }
        .alert(tr("'%@' 접속을 삭제할까요?", profile.name), isPresented: $confirmDelete) {
            Button(tr("삭제"), role: .destructive) { Task { await app.deleteProfile(profile) } }
            Button(tr("취소"), role: .cancel) {}
        } message: {
            let n = app.tabs.filter { $0.profileID == profile.id }.count
            Text(n > 0 ? tr("접속 정보와 저장된 비밀번호, 이 접속의 쿼리 탭 %@개가 함께 지워져요. 되돌릴 수 없어요.", "\(n)")
                       : tr("접속 정보와 저장된 비밀번호가 지워져요. 되돌릴 수 없어요."))
        }
    }
}

/// DB 종류 작은 표시 (MY / PG / MSSQL)
/// DB 종류 아이콘: 브랜드 로고(MySQL · PostgreSQL · Redis, Simple Icons)를 브랜드 색으로. SQL Server 는 자체 그림(MSSQLIcon).
struct KindBadge: View {
    let kind: DatabaseKind
    /// PostgreSQL 접속 중 Amazon Redshift
    var redshift = false
    var size: CGFloat = 16

    var body: some View {
        Group {
            if redshift && kind == .postgres {
                RedshiftIcon()
            } else if kind == .postgres {
                PostgresIcon()
            } else if let path = BrandLogo.paths[kind] {
                SVGLogoShape(path: path).fill(kind.iconColor)
            } else if kind == .mssql {
                MSSQLIcon(size: size)
            } else {
                Image(systemName: kind.iconName)
                    .font(.system(size: size * 0.78, weight: .semibold))
                    .foregroundStyle(kind.iconColor)
            }
        }
        .frame(width: size, height: size)
        .help(title)
        .accessibilityLabel(title)
    }

    private var title: String {
        redshift && kind == .postgres ? "Redshift" : kind.title
    }
}

extension DatabaseKind {
    /// 메뉴 안(색이 빠지는 곳)에서 쓰는 SF Symbol
    var iconName: String {
        switch self {
        case .mysql: return "fish.fill"
        case .postgres: return "cylinder.fill"
        case .mssql: return "server.rack"
        case .redis: return "square.stack.3d.up.fill"
        case .elasticsearch: return "magnifyingglass.circle.fill"
        }
    }

    /// 브랜드 색 (Simple Icons 기준, SQL Server 는 자체 아이콘의 주황)
    var iconColor: Color {
        switch self {
        case .mysql: return Color(red: 0x44 / 255, green: 0x79 / 255, blue: 0xA1 / 255)
        case .postgres: return PostgresIcon.blue
        case .mssql: return MSSQLIcon.body
        case .redis: return Color(red: 0xFF / 255, green: 0x44 / 255, blue: 0x38 / 255)
        case .elasticsearch: return Color(red: 0x00 / 255, green: 0xBF / 255, blue: 0xB3 / 255)
        }
    }
}

struct TableNode: View {
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow
    let table: TableMeta
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(table.columns) { col in
                HStack(spacing: 4) {
                    Image(systemName: col.isPrimaryKey ? "key.fill" : "circle.fill")
                        .font(.system(size: col.isPrimaryKey ? 9 : 4))
                        .foregroundStyle(col.isPrimaryKey ? .yellow : .secondary)
                        .frame(width: 12)
                    Text(col.name).lineLimit(1)
                    Text(col.columnType).foregroundStyle(.secondary).lineLimit(1)
                    if !col.nullable { Text("NN").font(.caption2).foregroundStyle(.tertiary) }
                }
                .font(.callout)
                .help(col.comment)
            }
            if !table.indexes.isEmpty {
                DisclosureGroup {
                    ForEach(table.indexes) { idx in
                        HStack(spacing: 4) {
                            Image(systemName: idx.isPrimary ? "key" : "list.bullet.indent")
                                .font(.caption).foregroundStyle(.purple).frame(width: 12)
                            Text(idx.name).lineLimit(1)
                            Text("(\(idx.columns.joined(separator: ", ")))").foregroundStyle(.secondary).lineLimit(1)
                            if idx.unique && !idx.isPrimary { Text("UQ").font(.caption2).foregroundStyle(.tertiary) }
                        }
                        .font(.callout)
                        .help("\(idx.unique ? "UNIQUE " : "")\(idx.name) (\(idx.columns.joined(separator: ", ")))")
                    }
                } label: {
                    Label(tr("인덱스 %@", "\(table.indexes.count)"), systemImage: "list.bullet.indent")
                        .font(.callout)
                        .contextMenu {
                            Button(tr("인덱스 상세 보기")) { app.openIndexes(table.name) }
                        }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Label(table.name, systemImage: "tablecells")
                    .lineLimit(1)
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 1)
                .padding(.horizontal, 4)
                .background(app.selectedTables.contains(table.name) ? Color.accentColor.opacity(0.15) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
                .help(table.comment.isEmpty ? table.name : table.comment)
                .contentShape(Rectangle())
                // 한 번 클릭은 목록 선택(⌘/⇧ 다중 선택)에 맡기고, 두 번 클릭만 가로챈다
                .simultaneousGesture(TapGesture(count: 2).onEnded { app.openTableQuery(table.name) })
                .simultaneousGesture(TapGesture(count: 1).onEnded { app.clickTable(table.name) })
                .contextMenu {
                    Button(tr("데이터 보기 (SELECT)")) { app.openTableQuery(table.name) }
                    Button(tr("새 쿼리로 데이터 보기")) { app.openTableQuery(table.name, newTab: true) }
                    Button(tr("테이블 수정 (ALTER)…")) { app.alteringTable = table }
                    Button(tr("CREATE 문 보기")) { Task { await app.openTableDDL(table) } }
                    Button(tr("인덱스 상세 보기")) { app.openIndexes(table.name) }
                    Button(tr("ID 로 찾기…")) { app.openIDSearch(table: table.name) }
                    // 여러 개를 골랐고 그중 하나를 우클릭했으면 → 고른 테이블 전부 (관계 없는 테이블도 따로)
                    // 아니면 → 이 테이블 + 바로 이어진 테이블
                    let useSelection = app.selectedTables.count > 1 && app.selectedTables.contains(table.name)
                    Button(useSelection ? tr("다이어그램 보기 (선택한 %@개)", "\(app.selectedTables.count)") : tr("다이어그램 보기")) {
                        let id = useSelection ? app.makeDiagram(names: app.selectedTables) : app.makeDiagram(focus: table.name)
                        if let id { openWindow(id: "diagram", value: id) }
                    }
                    Divider()
                    Button(tr("이름 복사")) { Pasteboard.copy(table.name) }
                    Divider()
                    let readOnly = app.selectedProfile?.readOnly == true
                    Button(tr("CSV 가져오기…")) { app.importingTable = table }
                        .disabled(readOnly)
                    Button(tr("이름 변경…")) { app.requestRename(table.name) }
                        .disabled(readOnly)
                    Button(tr("삭제 (DROP)…"), role: .destructive) { app.requestDrop(table.name) }
                        .disabled(readOnly)
                }
        }
    }
}

struct RoutineRow: View {
    @Environment(AppState.self) private var app
    let routine: RoutineMeta

    private var icon: String {
        switch routine.kind {
        case .view: return "eye"
        case .procedure: return "gearshape"
        case .function: return "function"
        case .trigger: return "bolt"
        }
    }

    var body: some View {
        Label(routine.name, systemImage: icon)
            .lineLimit(1)
            .help(routine.comment.isEmpty ? tr("더블클릭하면 정의를 열어요") : routine.comment)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { Task { await app.openRoutine(routine) } }
            .contextMenu {
                Button(tr("정의 보기")) { Task { await app.openRoutine(routine) } }
                if routine.kind == .view {
                    Button(tr("데이터 보기 (SELECT)")) { app.openTableQuery(routine.name) }
                    Button(tr("새 쿼리로 데이터 보기")) { app.openTableQuery(routine.name, newTab: true) }
                }
                if routine.kind == .procedure {
                    Button(tr("CALL 문 만들기")) {
                        app.addTab(text: app.dialect.callSQL(routine.name), title: tr("호출 · %@", "\(routine.name)"))
                    }
                }
                Divider()
                Button(tr("이름 복사")) { Pasteboard.copy(routine.name) }
            }
    }
}
