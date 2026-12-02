import Foundation
import Testing
@testable import GodDBCore

@Suite("App appearance")
struct AppAppearanceTests {
    @Test func defaultsToSystemAndReadsSavedValue() throws {
        let d = try #require(UserDefaults(suiteName: "goddb-appearance-\(UUID())"))
        #expect(AppAppearance.load(d) == .system)
        d.set("dark", forKey: AppAppearance.defaultsKey)
        #expect(AppAppearance.load(d) == .dark)
        d.set("light", forKey: AppAppearance.defaultsKey)
        #expect(AppAppearance.load(d) == .light)
        d.set("sepia", forKey: AppAppearance.defaultsKey)
        #expect(AppAppearance.load(d) == .system)
    }
}
