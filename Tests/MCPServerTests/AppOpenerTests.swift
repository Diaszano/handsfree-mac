import Foundation
import Testing

@testable import handsfree_mac

@MainActor
struct AppOpenerTests {
    private let textEditPath = "/System/Applications/TextEdit.app"

    @Test func test_appLocation_byBundleID() throws {
        let found = try #require(appLocation(for: "com.apple.TextEdit"))
        #expect(found.url.path == textEditPath)
        #expect(found.bundleID == "com.apple.TextEdit")
    }

    @Test func test_appLocation_byPath() throws {
        let found = try #require(appLocation(for: textEditPath))
        #expect(found.url.path == textEditPath)
        #expect(found.bundleID == "com.apple.TextEdit")
    }

    @Test func test_appLocation_byName() throws {
        let found = try #require(appLocation(for: "TextEdit"))
        #expect(found.url.path == textEditPath)
    }

    @Test func test_appLocation_unknownNameAndBlankAreNil() {
        #expect(appLocation(for: "NoSuchApp-zzz") == nil)
        #expect(appLocation(for: "   ") == nil)
    }

    @Test func test_appLocation_pathThatIsNotAnAppIsNil() {
        #expect(appLocation(for: "/nowhere/Nothing.app") == nil)
    }

    @Test func test_openApplication_blankIdentifierSaysEmpty() async {
        await #expect(throws: AppOpenerError.self) { try await openApplication(identifier: "  ") }
    }
}
