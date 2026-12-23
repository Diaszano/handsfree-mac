import CoreGraphics
import Testing

@testable import handsfree_mac

struct AutoScrollTests {
    private let here = CGPoint(x: 1, y: 2)
    private let other = CGPoint(x: 9, y: 9)
    private let window = CGRect(x: 0, y: 0, width: 400, height: 600)

    // The point asked for is what gets clicked, not the center of a group taller than the window
    @Test func test_trackedPoint_movesWithTheElement() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 9000)
        #expect(
            trackedPoint(CGPoint(x: 50, y: 2000), start: start, now: start.offsetBy(dx: 0, dy: -1500))
                == CGPoint(x: 50, y: 500))
    }

    @Test func test_sightTarget_theHeldElementWinsOverATwin() {
        #expect(
            sightTarget(
                held: here, heldText: "Excluir", wantedText: "Excluir", textIsUnique: false, search: { other })
                == .at(here))
    }

    @Test func test_sightTarget_followsAnElementWithoutText() {
        #expect(
            sightTarget(held: here, heldText: nil, wantedText: nil, textIsUnique: false, search: { other })
                == .at(here))
    }

    @Test func test_sightTarget_neverGuessesAmongTwins() {
        #expect(
            sightTarget(held: nil, heldText: nil, wantedText: "Excluir", textIsUnique: false, search: { other })
                == .lost)
        #expect(
            sightTarget(held: nil, heldText: nil, wantedText: nil, textIsUnique: false, search: { other }) == .lost)
    }

    // A list that reuses its rows shows another item in the same element
    @Test func test_sightTarget_aReusedElementIsNotTheTarget() {
        #expect(
            sightTarget(
                held: here, heldText: "Outro", wantedText: "Excluir", textIsUnique: false, search: { other }) == .lost)
    }

    @Test func test_sightTarget_searchesForAUniqueText() {
        #expect(
            sightTarget(held: nil, heldText: nil, wantedText: "Único", textIsUnique: true, search: { other })
                == .at(other))
        #expect(
            sightTarget(held: nil, heldText: nil, wantedText: "Único", textIsUnique: true, search: { nil })
                == .notSeen)
    }

    /// A list that moves 40 points per wheel line, with the target starting at `y`.
    private final class List {
        var y: CGFloat
        var wheels = 0
        var covers = 0
        init(y: CGFloat) { self.y = y }
        func roll(_ lines: Int32) {
            wheels += 1
            y += CGFloat(lines) * 40
        }
    }

    private func scroll(
        _ list: List, look: (() -> TargetSight)? = nil, covered: Bool = false,
        wheel: ((Int32) async throws -> Void)? = nil
    ) async throws -> CGPoint? {
        try await scrollToTarget(
            from: CGPoint(x: 50, y: list.y), window: window,
            look: look ?? { .at(CGPoint(x: 50, y: list.y)) },
            isCovered: { _ in
                list.covers += 1
                return covered
            },
            wheel: wheel ?? { list.roll($0) }, pause: {})
    }

    @Test(arguments: [2400.0, -3000.0, 620.0, -20.0]) func test_reachesTheTarget(startY: Double) async throws {
        let point = try #require(try await scroll(List(y: startY)))
        #expect(point.y > 15 && point.y < 585)
    }

    @Test func test_lostTargetStopsWithoutScrollingFurther() async throws {
        let list = List(y: 5000)
        let point = try await scroll(
            list, look: { list.wheels < 2 ? .at(CGPoint(x: 50, y: list.y)) : .lost })
        #expect(point == nil)
        #expect(list.wheels == 2)
    }

    @Test func test_unreachableTargetGivesNil() async throws {
        let list = List(y: 2400)
        let point = try await scroll(list, wheel: { _ in list.wheels += 1 })
        #expect(point == nil)
        #expect(list.wheels == 30)
    }

    // Content coming down from above enters the window under the app's toolbar
    @Test func test_coveredTargetScrollsOnButOnlyFromAbove() async throws {
        let above = List(y: -100)
        #expect(try await scroll(above, covered: true) != nil)
        #expect(above.covers == 6)
        let below = List(y: 700)
        #expect(try await scroll(below, covered: true) != nil)
        #expect(below.covers == 0)
    }

    // An app that animates the wheel is still moving when the target first shows up
    @Test func test_targetStillMovingIsNotClickedUntilItRests() async throws {
        var positions: [CGFloat] = [580, 450, 300, 300]
        let point = try await scroll(
            List(y: 700), look: { .at(CGPoint(x: 50, y: positions.count > 1 ? positions.removeFirst() : 300)) })
        #expect(point?.y == 300)
    }

    @Test func test_targetThatNeverRestsGivesNil() async throws {
        var y: CGFloat = 100
        let point = try await scroll(
            List(y: 700),
            look: {
                y = y == 100 ? 200 : 100
                return .at(CGPoint(x: 50, y: y))
            })
        #expect(point == nil)
    }

    // The layout shifted between the read that gave the point and the click
    @Test func test_pointOnTarget_usesTheCenterOnlyWhenTheElementLeftThePoint() {
        let frame = CGRect(x: 0, y: 100, width: 40, height: 20)
        #expect(pointOnTarget(CGPoint(x: 5, y: 105), frame: frame) == CGPoint(x: 5, y: 105))
        #expect(pointOnTarget(CGPoint(x: 5, y: 300), frame: frame) == CGPoint(x: 20, y: 110))
        #expect(pointOnTarget(CGPoint(x: 5, y: 300), frame: nil) == CGPoint(x: 5, y: 300))
    }

    // Wheeling down moves content up: a held row that lands far below is the same element showing another item
    @Test func test_jumpedAgainst_onlyForALeapAgainstTheWheel() {
        #expect(jumpedAgainst(wheel: -5, from: 100, to: 650, window: 600))
        #expect(jumpedAgainst(wheel: 5, from: 500, to: -50, window: 600))
        #expect(!jumpedAgainst(wheel: -5, from: 700, to: 100, window: 600))
        #expect(!jumpedAgainst(wheel: -5, from: 500, to: 560, window: 600))  // the bounce at the end of a page
    }

    @Test func test_sightTarget_aReusedElementWithTheSameTextIsNotTheTarget() {
        func sight(unique: Bool, jumped: Bool) -> TargetSight {
            sightTarget(
                held: CGPoint(x: 1, y: 2), heldText: "Excluir", wantedText: "Excluir", textIsUnique: unique,
                jumped: jumped, search: { nil })
        }
        #expect(sight(unique: false, jumped: true) == .lost)
        #expect(sight(unique: false, jumped: false) == .at(CGPoint(x: 1, y: 2)))
        #expect(sight(unique: true, jumped: true) == .at(CGPoint(x: 1, y: 2)))
    }

    @Test func test_cancelStopsTheScroll() async {
        let list = List(y: 5000)
        await #expect(throws: InputGuardCancelled.self) {
            _ = try await scroll(
                list,
                wheel: { lines in
                    if list.wheels == 2 { throw InputGuardCancelled() }
                    list.roll(lines)
                })
        }
        #expect(list.wheels == 2)
    }
}
