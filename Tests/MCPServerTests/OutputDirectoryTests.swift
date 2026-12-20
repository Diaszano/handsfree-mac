import Foundation
import Testing

@testable import handsfree_mac

struct OutputDirectoryTests {
    private func makeTempDir() throws -> String {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("mcp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func test_prune_removesOnlyOldResponseFiles() throws {
        let fm = FileManager.default
        let dir = try makeTempDir()
        defer { try? fm.removeItem(atPath: dir) }
        let now = Date()
        let old = now.addingTimeInterval(-2 * 86_400)
        for (name, date) in [("1_old.txt", old), ("2_old.png", old), ("3_new.txt", now), ("keep.json", old)] {
            let path = (dir as NSString).appendingPathComponent(name)
            fm.createFile(atPath: path, contents: Data())
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: path)
        }
        pruneResponseFiles(in: dir, olderThan: 86_400, now: now)
        #expect(Set(try fm.contentsOfDirectory(atPath: dir)) == ["3_new.txt", "keep.json"])
    }

    @Test func test_shouldPrune_onlyAfterAnHour() {
        let last = Date()
        #expect(!shouldPrune(lastPrune: last, now: last.addingTimeInterval(59 * 60)))
        #expect(shouldPrune(lastPrune: last, now: last.addingTimeInterval(61 * 60)))
        #expect(shouldPrune(lastPrune: last, now: last.addingTimeInterval(120), every: 60))
    }

    @Test func test_pruneIfDue_runsOncePerHour() throws {
        let fm = FileManager.default
        let dir = try makeTempDir()
        defer { try? fm.removeItem(atPath: dir) }
        let now = Date().addingTimeInterval(10 * 3600)
        let path = (dir as NSString).appendingPathComponent("1_old.txt")
        func plantOld() throws {
            fm.createFile(atPath: path, contents: Data())
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: path)
        }
        try plantOld()
        pruneResponseFilesIfDue(in: dir, now: now)
        #expect(!fm.fileExists(atPath: path))
        try plantOld()
        pruneResponseFilesIfDue(in: dir, now: now.addingTimeInterval(60))
        #expect(fm.fileExists(atPath: path), "a second call within the hour does not prune again")
        pruneResponseFilesIfDue(in: dir, now: now.addingTimeInterval(3601))
        #expect(!fm.fileExists(atPath: path))
    }

    @Test func test_prepareOutputDirectory_setsOwnerOnlyPermissions() throws {
        let parent = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: parent) }
        let dir = (parent as NSString).appendingPathComponent("handsfree-mac")
        try prepareOutputDirectory(dir)
        let perms = try FileManager.default.attributesOfItem(atPath: dir)[.posixPermissions] as? Int
        #expect(perms == 0o700)
    }

    @Test func test_prepareOutputDirectory_tightensExistingDirectory() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir)
        try prepareOutputDirectory(dir)
        let perms = try FileManager.default.attributesOfItem(atPath: dir)[.posixPermissions] as? Int
        #expect(perms == 0o700)
    }

    @Test func test_prepareOutputDirectory_rejectsRegularFile() throws {
        let parent = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: parent) }
        let path = (parent as NSString).appendingPathComponent("handsfree-mac")
        FileManager.default.createFile(atPath: path, contents: Data())
        #expect(throws: (any Error).self) { try prepareOutputDirectory(path) }
    }

    @Test func test_prepareOutputDirectory_rejectsSymlink() throws {
        let parent = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: parent) }
        let target = (parent as NSString).appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false)
        let path = (parent as NSString).appendingPathComponent("handsfree-mac")
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
        #expect(throws: (any Error).self) { try prepareOutputDirectory(path) }
    }

    @Test func test_resolveOutputDir_usesEnv() {
        #expect(resolveOutputDir(environment: ["HANDSFREE_OUTPUT_DIR": "/x/y"]) == "/x/y")
    }

    @Test func test_resolveOutputDir_emptyFallsBack() {
        let path = resolveOutputDir(environment: ["HANDSFREE_OUTPUT_DIR": ""])
        #expect(path.hasSuffix("/handsfree-mac"))
        #expect(resolveOutputDir(environment: [:]) == path)
    }

    @Test func test_resolveOutputDir_expandsTilde() {
        let path = resolveOutputDir(environment: ["HANDSFREE_OUTPUT_DIR": "~/hf-out"])
        #expect(!path.hasPrefix("~"))
        #expect(path.hasSuffix("/hf-out"))
    }

    @Test func test_prune_keepsUserFilesInACustomDir() throws {
        let fm = FileManager.default
        let dir = try makeTempDir()
        defer { try? fm.removeItem(atPath: dir) }
        let old = Date().addingTimeInterval(-2 * 86_400)
        let names = ["requirements.txt", "logo.png", "1796504644024_click.txt", "1796504644024_click.png"]
        for name in names {
            let path = (dir as NSString).appendingPathComponent(name)
            fm.createFile(atPath: path, contents: Data())
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: path)
        }
        pruneResponseFiles(in: dir, olderThan: 86_400)
        #expect(Set(try fm.contentsOfDirectory(atPath: dir)) == ["requirements.txt", "logo.png"])
    }

    @Test func test_resolveOutputDir_makesRelativePathsAbsolute() {
        let path = resolveOutputDir(environment: ["HANDSFREE_OUTPUT_DIR": "./.handsfree"])
        #expect(path.hasPrefix("/"))
        #expect(path.hasSuffix("/.handsfree"))
    }
}
