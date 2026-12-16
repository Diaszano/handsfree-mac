import Testing

@testable import handsfree_mac

struct AppResolverTests {
    private let running = [RunningAppName(name: "Editor de Texto", bundleID: "com.apple.TextEdit")]

    @Test func test_resolve_matchesRunningAppByDisplayedName() {
        let id = resolveAppIdentifier("editor de texto", running: running, searchDirs: [], exists: { _ in false })
        #expect(id == "com.apple.TextEdit")
    }

    @Test func test_resolve_findsAppInExtraDirs() {
        let id = resolveAppIdentifier(
            "Kiri", running: [], searchDirs: ["/Users/x/Applications"],
            exists: { $0 == "/Users/x/Applications/Kiri.app" })
        #expect(id == "/Users/x/Applications/Kiri.app")
    }

    @Test func test_resolve_leavesPathsAndUnknownNamesAlone() {
        #expect(
            resolveAppIdentifier("/A/B.app", running: running, searchDirs: [], exists: { _ in true }) == "/A/B.app")
        #expect(resolveAppIdentifier("Nope", running: running, searchDirs: ["/d"], exists: { _ in false }) == "Nope")
    }
}
