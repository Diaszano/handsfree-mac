import Foundation
import MacosUseSDK
import Testing

@testable import handsfree_mac

struct LogRedactionTests {
    @Test func test_carriesText_onlyForTypeAndSetValue() {
        #expect(carriesText(.input(action: .type(text: "s3cret"))))
        #expect(carriesText(.input(action: .axSetValue(point: .zero, value: "s3cret", pid: 1))))
        #expect(!carriesText(.input(action: .press(keyName: "Return", flags: []))))
        #expect(!carriesText(.traverseOnly))
    }

    @Test func test_withStderrSilenced_dropsWritesAndRestores() async throws {
        let path = NSTemporaryDirectory() + "stderr-\(UUID().uuidString).log"
        FileManager.default.createFile(atPath: path, contents: nil)
        defer { try? FileManager.default.removeItem(atPath: path) }
        fflush(stderr)
        let saved = dup(STDERR_FILENO)
        let file = open(path, O_WRONLY)
        dup2(file, STDERR_FILENO)
        let result = await withStderrSilenced { () -> Int in
            fputs("s3cret\n", stderr)
            return 7
        }
        fputs("visible\n", stderr)
        fflush(stderr)
        dup2(saved, STDERR_FILENO)
        close(saved)
        close(file)
        let written = try String(contentsOfFile: path, encoding: .utf8)
        #expect(result == 7)
        #expect(!written.contains("s3cret"))
        #expect(written.contains("visible"))
    }
}
