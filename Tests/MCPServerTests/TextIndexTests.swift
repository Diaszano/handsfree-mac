import Foundation
import MacosUseSDK
import Testing

@testable import handsfree_mac

/// The implementation `TextIndex` replaced, kept verbatim as the behavior to preserve.
private func legacyFindText(_ element: ElementData, in traversal: ResponseData?) -> String? {
    if let text = element.text, !text.isEmpty { return text }
    guard let elements = traversal?.elements else { return nil }
    if let x = element.x, let y = element.y,
        let w = element.width, let h = element.height
    {
        let bounds = CGRect(x: x, y: y, width: w, height: h)
        for el in elements {
            if let elText = el.text, !elText.isEmpty,
                let elX = el.x, let elY = el.y,
                bounds.contains(CGPoint(x: elX, y: elY))
            {
                return elText
            }
        }
    }
    if let x = element.x, let y = element.y {
        for (i, el) in elements.enumerated() {
            if el.role == element.role,
                let elX = el.x, let elY = el.y,
                abs(elX - x) < 2, abs(elY - y) < 2
            {
                for j in (i + 1)..<min(i + 6, elements.count) {
                    if let text = elements[j].text, !text.isEmpty {
                        return text
                    }
                    if elements[j].role.contains("AXRow") && j > i + 1 { break }
                }
                break
            }
        }
    }
    return nil
}

struct TextIndexTests {
    @Test func test_textIndex_matchesLegacyOnFixtures() {
        let fixture = response([
            element(#"{"role":"AXRow","x":0,"y":0,"width":100,"height":20}"#),
            element(#"{"role":"AXStaticText","text":"Inbox","x":5,"y":5,"width":40,"height":10}"#),
            element(#"{"role":"AXRow","x":0,"y":20,"width":100,"height":20}"#),
            element(#"{"role":"AXStaticText","text":"Sent","x":5,"y":25,"width":40,"height":10}"#),
            element(#"{"role":"AXRow","x":0,"y":40,"width":100,"height":20}"#),
            element(#"{"role":"AXRow"}"#),
            element(#"{"role":"AXStaticText","text":"Orphan"}"#),
            element(#"{"role":"AXButton","x":200,"y":0,"width":10,"height":10}"#),
            element(#"{"role":"AXGroup","x":0,"y":0,"width":1000,"height":1000}"#),
            element(#"{"role":"AXRow","x":500.5,"y":500.4,"width":0,"height":0}"#),
            element(#"{"role":"AXRow","x":501.9,"y":500.4}"#),
            element(#"{"role":"AXStaticText","text":"Near","x":502,"y":501,"width":4,"height":4}"#),
            element(#"{"role":"AXRow","x":-30,"y":-30,"width":10,"height":10}"#),
            element(#"{"role":"AXCell","x":300,"y":300}"#),
            element(#"{"role":"AXStaticText","text":"Last"}"#),
            element(#"{"role":"AXRow","x":900,"y":900}"#),
        ])
        for e in fixture.elements {
            #expect(
                TextIndex(fixture).text(for: e) == legacyFindText(e, in: fixture),
                "\(e.role) \(String(describing: e.x)),\(String(describing: e.y))")
        }
        let loose = element(#"{"role":"AXRow","x":1,"y":1,"width":2,"height":2}"#)
        #expect(TextIndex(fixture).text(for: loose) == legacyFindText(loose, in: fixture))
        #expect(TextIndex(nil).text(for: loose) == nil)
    }

    @Test func test_buildToolResponse_largeDiffUnderTwoSeconds() {
        let n = 5000
        let before = (0..<n).map {
            element(#"{"role":"AXRow","x":0,"y":\#($0 * 10),"width":100,"height":10}"#)
        }
        let afterRows = (0..<n).map {
            element(#"{"role":"AXRow","x":500,"y":\#($0 * 10),"width":100,"height":10}"#)
        }
        let afterTexts = (0..<n).map {
            element(#"{"role":"AXStaticText","text":"t\#($0)","x":505,"y":\#($0 * 10 + 2),"width":30,"height":6}"#)
        }
        let result = ActionResult(
            traversalBefore: response(before), traversalAfter: response(afterRows + afterTexts))
        let start = Date()
        let built = buildToolResponse(result, hasDiff: true)
        #expect(Date().timeIntervalSince(start) < 2)
        // every new text, plus every new row (kept because it resolves its child text)
        #expect(built.diff?.added.count == 2 * n)
    }
}
