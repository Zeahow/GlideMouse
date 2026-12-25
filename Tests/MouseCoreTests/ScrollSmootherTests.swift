import XCTest
@testable import MouseCore

final class ScrollSmootherTests: XCTestCase {
    private func drain(
        _ smoother: inout ScrollSmoother,
        deltaTime: Double = 1.0 / 120.0,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> (dx: Double, dy: Double) {
        var total = (dx: 0.0, dy: 0.0)
        var steps = 0
        while smoother.hasPending && steps < 10_000 {
            let value = smoother.step(deltaTime: deltaTime)
            total.dx += value.dx
            total.dy += value.dy
            steps += 1
        }
        XCTAssertFalse(smoother.hasPending, file: file, line: line)
        return total
    }

    func testEmptyAndZeroInputHaveNoPendingDisplacement() {
        var smoother = ScrollSmoother()
        XCTAssertFalse(smoother.hasPending)
        let empty = smoother.step(deltaTime: 0.016)
        XCTAssertEqual(empty.dx, 0)
        XCTAssertEqual(empty.dy, 0)
        smoother.add(dx: 0, dy: 0)
        XCTAssertFalse(smoother.hasPending)
    }

    func testDrainConservesBothAxesAtDifferentFrameRates() {
        for dt in [1.0 / 30.0, 1.0 / 60.0, 1.0 / 120.0, 1.0 / 240.0] {
            var smoother = ScrollSmoother()
            smoother.add(dx: 125.75, dy: -81.125)
            XCTAssertTrue(smoother.hasPending)
            let total = drain(&smoother, deltaTime: dt)
            XCTAssertEqual(total.dx, 125.75, accuracy: 1e-10)
            XCTAssertEqual(total.dy, -81.125, accuracy: 1e-10)
            let after = smoother.step(deltaTime: dt)
            XCTAssertEqual(after.dx, 0)
            XCTAssertEqual(after.dy, 0)
        }
    }

    func testExponentialDrainUses65MillisecondTimeConstant() {
        var smoother = ScrollSmoother()
        smoother.add(dx: 100, dy: -50)
        let step = smoother.step(deltaTime: 0.065)
        let fraction = 1 - exp(-1.0)
        XCTAssertEqual(step.dx, 100 * fraction, accuracy: 1e-12)
        XCTAssertEqual(step.dy, -50 * fraction, accuracy: 1e-12)
        XCTAssertTrue(smoother.hasPending)
    }

    func testNewInputAccumulatesDuringDrainWithoutLosingDisplacement() {
        var smoother = ScrollSmoother()
        smoother.add(dx: 10, dy: 20)
        let first = smoother.step(deltaTime: 0.01)
        smoother.add(dx: 5, dy: -7)
        smoother.add(dx: -2, dy: 9)
        let rest = drain(&smoother)
        XCTAssertEqual(first.dx + rest.dx, 13, accuracy: 1e-10)
        XCTAssertEqual(first.dy + rest.dy, 22, accuracy: 1e-10)
    }

    func testReversalsCancelPendingNaturally() {
        var smoother = ScrollSmoother()
        smoother.add(dx: 12, dy: -9)
        smoother.add(dx: -12, dy: 9)
        XCTAssertFalse(smoother.hasPending)
        XCTAssertEqual(smoother.step(deltaTime: 0.01).dx, 0)

        smoother.add(dx: 10, dy: 0)
        let first = smoother.step(deltaTime: 0.01)
        smoother.add(dx: -20, dy: 0)
        let reversed = smoother.step(deltaTime: 0.01)
        XCTAssertLessThan(reversed.dx, 0)
        let rest = drain(&smoother)
        XCTAssertEqual(first.dx + reversed.dx + rest.dx, -10, accuracy: 1e-10)
        XCTAssertEqual(rest.dy, 0)
    }

    func testZeroAndNegativeTimePreservePendingIncludingTinyResiduals() {
        for deltaTime in [0.0, -0.016, -100.0] {
            var smoother = ScrollSmoother()
            smoother.add(dx: 0.0002, dy: -0.0003)
            let frozen = smoother.step(deltaTime: deltaTime)
            XCTAssertEqual(frozen.dx, 0)
            XCTAssertEqual(frozen.dy, 0)
            XCTAssertTrue(smoother.hasPending)
            let total = drain(&smoother)
            XCTAssertEqual(total.dx, 0.0002)
            XCTAssertEqual(total.dy, -0.0003)
        }
    }

    func testLongDeltaTimeClampsToQuarterSecond() {
        var regular = ScrollSmoother()
        var long = ScrollSmoother()
        regular.add(dx: 100, dy: -200)
        long.add(dx: 100, dy: -200)
        let regularStep = regular.step(deltaTime: 0.25)
        let longStep = long.step(deltaTime: 10_000)
        XCTAssertEqual(longStep.dx, regularStep.dx)
        XCTAssertEqual(longStep.dy, regularStep.dy)
        XCTAssertTrue(long.hasPending)
    }

    func testNonfiniteTimeDoesNotAdvanceOrPoisonPending() {
        var smoother = ScrollSmoother()
        smoother.add(dx: 3, dy: 4)
        for time in [Double.nan, .infinity, -.infinity] {
            let step = smoother.step(deltaTime: time)
            XCTAssertEqual(step.dx, 0)
            XCTAssertEqual(step.dy, 0)
            XCTAssertTrue(smoother.hasPending)
        }
        let total = drain(&smoother)
        XCTAssertEqual(total.dx, 3, accuracy: 1e-10)
        XCTAssertEqual(total.dy, 4, accuracy: 1e-10)
    }

    func testNonfiniteSamplesAreRejectedAtomically() {
        var smoother = ScrollSmoother()
        for invalid in [Double.nan, .infinity, -.infinity] {
            smoother.add(dx: invalid, dy: 5)
            smoother.add(dx: 5, dy: invalid)
            XCTAssertFalse(smoother.hasPending)
        }
        smoother.add(dx: 2, dy: -3)
        smoother.add(dx: .nan, dy: 100)
        smoother.add(dx: 100, dy: .infinity)
        let total = drain(&smoother)
        XCTAssertEqual(total.dx, 2, accuracy: 1e-10)
        XCTAssertEqual(total.dy, -3, accuracy: 1e-10)
    }

    func testOverflowingAccumulationIsRejectedWithoutPoisoningOtherAxis() {
        var smoother = ScrollSmoother()
        smoother.add(dx: Double.greatestFiniteMagnitude, dy: 2)
        smoother.add(dx: Double.greatestFiniteMagnitude, dy: 100)
        smoother.add(dx: -Double.greatestFiniteMagnitude, dy: -2)
        XCTAssertFalse(smoother.hasPending)
    }

    func testTinyFinalResidualIsEmittedExactlyOnce() {
        var smoother = ScrollSmoother()
        smoother.add(dx: 0.0005, dy: -0.0008)
        let final = smoother.step(deltaTime: 1.0 / 120.0)
        XCTAssertEqual(final.dx, 0.0005)
        XCTAssertEqual(final.dy, -0.0008)
        XCTAssertFalse(smoother.hasPending)
        let next = smoother.step(deltaTime: 1.0 / 120.0)
        XCTAssertEqual(next.dx, 0)
        XCTAssertEqual(next.dy, 0)
    }

    func testTinyAxisIsNotDiscardedWhileOtherAxisDrains() {
        var smoother = ScrollSmoother()
        smoother.add(dx: 0.0000001, dy: 100)
        let total = drain(&smoother)
        XCTAssertEqual(total.dx, 0.0000001, accuracy: 1e-18)
        XCTAssertEqual(total.dy, 100, accuracy: 1e-10)
    }

    func testResetClearsPendingAndAllowsReuse() {
        var smoother = ScrollSmoother()
        smoother.add(dx: 20, dy: -30)
        _ = smoother.step(deltaTime: 0.01)
        smoother.reset()
        XCTAssertFalse(smoother.hasPending)
        let empty = smoother.step(deltaTime: 0.01)
        XCTAssertEqual(empty.dx, 0)
        XCTAssertEqual(empty.dy, 0)
        smoother.reset()
        smoother.add(dx: -4, dy: 8)
        let total = drain(&smoother)
        XCTAssertEqual(total.dx, -4, accuracy: 1e-10)
        XCTAssertEqual(total.dy, 8, accuracy: 1e-10)
    }

    func testSameInputsAndTimesProduceIdenticalResults() {
        var first = ScrollSmoother()
        var second = ScrollSmoother()
        for index in 0..<100 {
            let dx = Double(index % 7) - 3
            let dy = Double(index % 11) - 5
            first.add(dx: dx, dy: dy)
            second.add(dx: dx, dy: dy)
            let time = Double(index % 5) / 240
            let a = first.step(deltaTime: time)
            let b = second.step(deltaTime: time)
            XCTAssertEqual(a.dx, b.dx)
            XCTAssertEqual(a.dy, b.dy)
            XCTAssertEqual(first.hasPending, second.hasPending)
        }
        let a = drain(&first)
        let b = drain(&second)
        XCTAssertEqual(a.dx, b.dx)
        XCTAssertEqual(a.dy, b.dy)
    }
}
