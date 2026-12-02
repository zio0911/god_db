import Foundation

/// 화면 모드 (#207): 시스템 설정과 따로 앱만 라이트 / 다크로 쓸 수 있다.
public enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    /// 시스템 설정 따르기 (기본)
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return tr("자동 (시스템 설정 따르기)")
        case .light: return tr("라이트")
        case .dark: return tr("다크")
        }
    }

    static let defaultsKey = "GodDB.appearance"

    /// 저장된 화면 모드. 없거나 모르는 값이면 자동.
    public static var current: AppAppearance {
        get { load(UserDefaults.standard) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }

    static func load(_ defaults: UserDefaults) -> AppAppearance {
        defaults.string(forKey: defaultsKey).flatMap(AppAppearance.init(rawValue:)) ?? .system
    }
}
