import Testing

@testable import handsfree_mac

struct LogRedactionTests {
    @Test func test_carriesText_onlyForTyping() {
        #expect(carriesText(.input(action: .type(text: "s3cret"))))
        #expect(!carriesText(.input(action: .press(keyName: "Return", flags: []))))
        #expect(!carriesText(.traverseOnly))
    }
}
