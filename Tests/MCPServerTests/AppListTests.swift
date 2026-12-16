import CoreGraphics
import Testing

@testable import handsfree_mac

struct AppListTests {
    @Test func test_formatAppList_oneLinePerAppAndWindow() {
        let apps = [
            AppInfo(
                pid: 501, name: "Safari", bundleID: "com.apple.Safari", frontmost: true,
                windows: [AppWindowInfo(title: "Início", frame: CGRect(x: 0, y: 30, width: 1080, height: 960))]),
            AppInfo(pid: 77, name: "Kiri", bundleID: nil, frontmost: false, windows: []),
        ]
        #expect(
            formatAppList(apps) == """
                pid:501 "Safari" com.apple.Safari [frontmost]
                  window "Início" x:0 y:30 w:1080 h:960
                pid:77 "Kiri" -
                """)
    }

    @Test func test_formatAppList_empty() {
        #expect(formatAppList([]) == "No regular apps running.")
    }
}
