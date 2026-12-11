import SwiftUI
import GodDBCore

/// DB 종류 선택: 아이콘 버튼 2열 그리드.
/// 종류가 늘면서 세그먼트가 밀려서, 전부 한눈에 보이는 버튼식으로 바꿨다.
struct DBTypePicker: View {
    @Binding var selection: ConnectionType
    private let columns = 2

    var body: some View {
        let all = ConnectionType.allCases
        let rows = stride(from: 0, to: all.count, by: columns).map {
            Array(all[$0 ..< min($0 + columns, all.count)])
        }
        VStack(spacing: 6) {
            ForEach(rows.indices, id: \.self) { ri in
                HStack(spacing: 6) {
                    ForEach(rows[ri]) { button($0) }
                    // 마지막 줄이 홀수면 빈칸으로 채워 폭을 맞춘다
                    if rows[ri].count < columns {
                        ForEach(0 ..< (columns - rows[ri].count), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
    }

    private func button(_ t: ConnectionType) -> some View {
        let selected = selection == t
        return Button {
            selection = t
        } label: {
            HStack(spacing: 7) {
                Image(systemName: t.kind.iconName)
                    .foregroundStyle(t.kind.iconColor)
                    .frame(width: 18)
                Text(t.title)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 6).padding(.horizontal, 9)
            .frame(maxWidth: .infinity)
            .background(selected ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08),
                       in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(t.title)
    }
}
