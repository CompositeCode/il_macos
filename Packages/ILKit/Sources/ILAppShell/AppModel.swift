import Foundation
import ILCore
import ILMock
import Observation

/// Builds the app's environment: production by default, or the in-process mock when launched with
/// `-ILMockAPI YES` or `IL_API_MODE=mock` (end-to-end tests, SPECIFICATION.md 18).
@MainActor
@Observable
public final class AppModel {
    public let accounts: AccountManager
    public let mock: MockInterlinedList?
    public let router = AppRouter()

    public init(arguments: [String] = ProcessInfo.processInfo.arguments,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0.1"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        let useMock = arguments.contains("-ILMockAPI") || environment["IL_API_MODE"] == "mock"
        if useMock {
            let mock = MockInterlinedList()
            self.mock = mock
            accounts = AccountManager(environment: mock.environment(appVersion: version, build: build))
        } else {
            mock = nil
            let base = environment["IL_API_BASE_URL"].flatMap(URL.init(string:)) ?? URL(string: "https://interlinedlist.com")!
            accounts = AccountManager(environment: .live(baseURL: base, appVersion: version, build: build))
        }
    }

    public var isMock: Bool { mock != nil }
}
