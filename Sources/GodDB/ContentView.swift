import AppKit
import GodDBCore
import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow
    @AppStorage(AppSettings.assistantKey) private var assistantEnabled = true
    @AppStorage(Layout.logHeight) private var logHeight: Double = 220

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 520)
        } detail: {
            // VSplitView(NSSplitView) 를 쓰면 사이드바 경계 드래그가 꼬여서 직접 만든 경계선을 쓴다.
            GeometryReader { geo in
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Group {
                            switch app.mode {
                            case .query:
                                if let ws = app.selectedRedis {
                                    RedisWorkspaceView(ws: ws)
                                } else if let es = app.selectedES {
                                    ESWorkspaceView(es: es)
                                } else {
                                    QueryWorkspaceView()
                                }
                            case .compare: CompareView()
                            case .modeling: ModelingView()   // ES 도 설계-우선 모델링 (모델 kind 로 분기)
                            }
                        }
                        // 본문이 남은 폭에 맞춰 줄어들어야 AI 패널이 밀리지 않고 너비 조절도 된다
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .clipped()
                        if app.assistant.visible && assistantEnabled {
                            ResizeHandle(axis: .vertical, size: Binding(get: { app.assistant.width }, set: { app.assistant.width = $0 }),
                                         range: 320...max(320, min(760, geo.size.width - 420)))
                            AssistantPanel()
                                .frame(width: min(app.assistant.width, max(320, geo.size.width - 420)))
                        }
                    }
                    .frame(maxHeight: .infinity)

                    if app.showLog {
                        let maxLog = max(120, geo.size.height - 260)
                        ResizeHandle(axis: .horizontal, size: $logHeight.cgFloat, range: 100...maxLog)
                        LogPanelView()
                            .frame(height: min(CGFloat(logHeight), maxLog))
                    }
                    Divider()
                    MainStatusBar()
                }
            }
            .frame(minWidth: 520)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ConnectionBadge()
            }
            ToolbarItem(placement: .principal) {
                // Redis 는 스키마가 없어서 스키마 비교를 쓸 수 없다
                let isRedis = app.selectedProfile?.kind == .redis
                Picker(tr("모드"), selection: Binding(get: { app.mode },
                                                     set: { if !(isRedis && $0 == .compare) { app.mode = $0 } })) {
                    Label(tr("쿼리"), systemImage: "terminal").tag(MainMode.query)
                    Label(tr("스키마 비교"), systemImage: "arrow.left.arrow.right")
                        .foregroundStyle(isRedis ? .tertiary : .primary)
                        .tag(MainMode.compare)
                    Label(tr("모델링"), systemImage: "square.3.layers.3d").tag(MainMode.modeling)
                }
                .help(isRedis ? tr("Redis 는 스키마 비교를 지원하지 않아요.") : tr("쿼리 / 스키마 비교 / 모델링"))
                .pickerStyle(.segmented)
                .labelStyle(.titleAndIcon)
            }
        }
        .toolbar {
            if assistantEnabled {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { app.assistant.visible.toggle() }
                } label: {
                    Label(tr("AI 어시스턴트"), systemImage: "sparkles")
                        .foregroundStyle(app.assistant.visible ? Color.purple : Color.primary)
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .help(tr("AI 어시스턴트 열기/닫기 (⇧⌘I) · 테이블 정보·특이사항·SQL 을 로컬 Ollama 와 대화"))
            }
            }
        }
        .onChange(of: app.selectedProfileID) {
            if app.selectedProfile?.kind == .redis, app.mode == .compare { app.mode = .query }
        }
        .sheet(item: $app.editingProfile) { profile in
            ConnectionEditorView(profile: profile, isNew: app.editingIsNew)
        }
        .sheet(item: $app.importingTable) { table in CSVImportView(table: table) }
        .sheet(item: $app.alteringTable) { table in
            TableEditorView(table: table)
        }
        .overlay {
            if !app.startup.finished {
                SplashView(startup: app.startup).transition(.opacity)
            }
        }
        .task {
            await app.startup.run(app: app)
            app.startIdleWatcher()
        }
        // 새로운 기능은 별도 창으로 (설정 창 위에서 눌러도 앞에 보이도록)
        .onChange(of: app.showReleaseNotes) {
            guard app.showReleaseNotes else { return }
            app.showReleaseNotes = false
            openWindow(id: "release-notes")
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        .background(WindowReader { app.mainWindow = $0 })
        .sheet(isPresented: $app.showProblemReport) { ProblemReportView() }
        .sheet(isPresented: $app.showPreviousVersions) { PreviousVersionsView() }
        .sheet(isPresented: $app.showQuickOpen) { QuickOpenView() }
        .sheet(item: $app.idSearchRequest) { request in IDSearchView(request: request) }
        .sheet(item: $app.savedQuerySheet) { sheet in SavedQuerySheetView(sheet: sheet) }
        .sheet(item: $app.tableDescriptionsRequest) { request in TableDescriptionsView(request: request) }
        .onReceive(NotificationCenter.default.publisher(for: .goddbSaveQuery)) { _ in app.openSaveQuery() }
        .sheet(isPresented: $app.showHistory) { HistoryView() }
        .alert(tr("커밋하지 않은 변경이 있어요"), isPresented: Binding(get: { app.txPrompt != nil }, set: { if !$0 { app.txPrompt = nil } }),
               presenting: app.txPrompt) { prompt in
            Button(tr("커밋")) { Task { await app.resolveTxPrompt(prompt, commit: true) } }
            Button(tr("롤백"), role: .destructive) { Task { await app.resolveTxPrompt(prompt, commit: false) } }
            Button(tr("취소"), role: .cancel) { app.txPrompt = nil }
        } message: { prompt in
            Text(tr("열린 트랜잭션에 변경 %@건이 있어요. %@ 전에 커밋하거나 롤백해 주세요.", "\(app.txState(prompt.profileID).changes)",
                    prompt.reason.actionText))
        }
        .alert(tr("적용하지 않은 편집이 있어요"), isPresented: Binding(get: { app.discardPrompt != nil }, set: { if !$0 { app.discardPrompt = nil } }),
               presenting: app.discardPrompt) { prompt in
            Button(tr("버리고 계속"), role: .destructive) {
                app.discardPrompt = nil
                prompt.action()
            }
            Button(tr("취소"), role: .cancel) { app.discardPrompt = nil }
        } message: { prompt in
            Text(tr("결과 표에서 고치고 적용하지 않은 %@건이 사라져요.", "\(prompt.count)"))
        }
        .sheet(item: $app.exportRequest) { request in
            ExportSheet(request: request, onCancel: { app.exportRequest = nil },
                        onContinue: { app.continueExport(request, $0) })
        }
        .sheet(item: $app.editApply) { request in
            EditApplySheet(request: request)
        }
        .sheet(item: $app.tableAction) { request in
            TableActionSheet(request: request)
        }
        .sheet(item: $app.passwordPrompt) { prompt in
            PasswordPromptView(prompt: prompt)
        }
        .sheet(item: $app.securityPrompt) { request in
            SecurityPromptView(prompt: request.prompt, profileName: request.profileName,
                               onCancel: { app.securityPrompt = nil },
                               onAccept: { Task { await app.resolveSecurityPrompt(request, accept: true) } })
        }
        .sheet(isPresented: $app.showExportConnections) {
            ExportConnectionsSheet()
        }
        .sheet(item: $app.importRequest) { request in
            ImportConnectionsSheet(request: request)
        }
        .sheet(item: $app.groupPrompt) { prompt in
            GroupPromptView(prompt: prompt)
        }
    }
}

struct ConnectionBadge: View {
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 6) {
            switch app.state {
            case .connected:
                Circle().fill(.green).frame(width: 8, height: 8)
                Text(app.selectedProfile?.name ?? "")
                if app.selectedProfile?.ssh != nil {
                    Text("SSH").font(.caption2).padding(.horizontal, 4)
                        .background(.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                }
                EnvironmentBadge(environment: app.selectedProfile?.environment ?? .none)
                if app.selectedProfile?.readOnly == true {
                    Text(tr("읽기전용")).font(.caption2).foregroundStyle(.red).padding(.horizontal, 4)
                        .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                }
            case .connecting:
                ProgressView().controlSize(.small)
                Text(tr("연결 중…"))
            case .failed:
                Circle().fill(.red).frame(width: 8, height: 8)
                Text(tr("연결 실패"))
            case .disconnected:
                Circle().fill(.secondary).frame(width: 8, height: 8)
                Text(tr("연결 안 됨")).foregroundStyle(.secondary)
            }
            if app.connectedCount > 1 {
                Text(tr("· 열린 접속 %@개", "\(app.connectedCount)")).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }
}

/// 비밀번호를 저장하지 않는 접속이거나, 저장된 비밀번호가 틀렸을 때 뜨는 입력창
struct PasswordPromptView: View {
    @Environment(AppState.self) private var app
    let prompt: PasswordPrompt
    @State private var password = ""
    @State private var save: Bool

    init(prompt: PasswordPrompt) {
        self.prompt = prompt
        _save = State(initialValue: prompt.profile.savePassword)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(tr("%@ 비밀번호", "\(prompt.profile.name)"), systemImage: "key").font(.headline)
            Text("\(prompt.profile.username)@\(prompt.profile.host):\(String(prompt.profile.port))")
                .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            if let message = prompt.message {
                Text(message).foregroundStyle(.red).font(.callout)
            }
            PasswordField(title: tr("비밀번호"), text: $password, onSubmit: submit)
                .textFieldStyle(.roundedBorder)
            Toggle(tr("macOS 키체인에 비밀번호 저장"), isOn: $save)
            Text(save ? tr("다음부터는 묻지 않고 바로 연결해요.") : tr("앱을 끄기 전까지만 기억하고, 다음 실행 때 다시 물어봐요."))
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Text(tr("비밀번호가 없는 DB(레디스 등)인가요? '비밀번호 없음'으로 바꾸면 다음부터 안 물어봐요."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(tr("비밀번호 없음으로 변경")) { app.useNoPassword(for: prompt.profile) }
                    .help(tr("이 접속을 '비밀번호 없음'으로 바꾸고 빈 비밀번호로 바로 연결해요."))
                Spacer()
                Button(tr("취소")) { app.passwordPrompt = nil }
                    .keyboardShortcut(.cancelAction)
                Button(tr("연결"), action: submit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func submit() {
        app.submitPassword(password, save: save, for: prompt.profile)
    }
}

/// 이 화면이 들어 있는 NSWindow 를 알려 준다 (뷰가 창에 붙는 순간에 알린다)
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }

    func makeNSView(context: Context) -> NSView {
        let v = Probe()
        v.onWindow = onWindow
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        (v as? Probe)?.onWindow = onWindow
        if let w = v.window { onWindow(w) }
    }
}
