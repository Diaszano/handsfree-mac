import Foundation
import Testing

@testable import handsfree_mac

struct HelperPathTests {
    @Test func test_helperPath_followsTheLinkToTheRealExecutable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("helper-\(UUID().uuidString)")
        let real = root.appendingPathComponent("real")
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        FileManager.default.createFile(atPath: real.appendingPathComponent("handsfree-mac").path, contents: Data())
        try FileManager.default.createSymbolicLink(
            at: bin.appendingPathComponent("handsfree-mac"),
            withDestinationURL: real.appendingPathComponent("handsfree-mac"))
        let path = helperPath(executable: bin.appendingPathComponent("handsfree-mac"))
        // The temporary folder itself may sit behind a link (/var -> /private/var): compare resolved paths
        #expect(
            path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
                == real.appendingPathComponent("screenshot-helper").resolvingSymlinksInPath().path)
    }

    @Test func test_helperPath_withoutAnExecutableIsNil() {
        #expect(helperPath(executable: nil) == nil)
    }
}
