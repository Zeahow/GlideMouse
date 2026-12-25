import XCTest
@testable import MouseCore

final class GestureMachineTests: XCTestCase {
    private func point(_ x: Double = 0, _ y: Double = 0) -> PointerPoint {
        PointerPoint(x: x, y: y)
    }

    private func gesture(
        button: Int,
        destination: PointerPoint,
        configuration: GestureConfiguration = .init()
    ) -> GestureResult {
        var machine = GestureMachine(configuration: configuration)
        XCTAssertEqual(machine.handle(.down(button: button, point: point())), .consume)
        XCTAssertEqual(machine.handle(.move(point: destination)), .consume)
        let result = machine.handle(.up(button: button, point: destination))
        XCTAssertFalse(machine.isTracking)
        return result
    }

    func testValueTypesAndConfigurationDefaults() throws {
        XCTAssertEqual(point(2, 3), PointerPoint(x: 2, y: 3))
        XCTAssertNotEqual(point(2, 3), point(3, 2))
        let configuration = GestureConfiguration()
        XCTAssertTrue(configuration.sideButtonsEnabled)
        XCTAssertTrue(configuration.middleDragEnabled)
        XCTAssertEqual(configuration.threshold, 18)
        XCTAssertTrue(configuration.invertSpaceDirection)
        XCTAssertEqual(MouseAction.allCases.count, 6)
        for action in MouseAction.allCases {
            let data = try JSONEncoder().encode(action)
            XCTAssertEqual(try JSONDecoder().decode(MouseAction.self, from: data), action)
        }
    }

    func testInvalidThresholdsClampOnInitializationAndMutation() {
        for threshold in [0.0, -18.0, 0.5] {
            XCTAssertEqual(GestureConfiguration(threshold: threshold).threshold, 1)
        }
        for threshold in [Double.nan, .infinity, -.infinity] {
            XCTAssertEqual(GestureConfiguration(threshold: threshold).threshold, 18)
        }
        var machine = GestureMachine()
        machine.configuration.threshold = -1
        XCTAssertEqual(machine.configuration.threshold, 1)
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .consume)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point(2))), .action(.previousSpace))
        machine.configuration.threshold = .nan
        XCTAssertEqual(machine.configuration.threshold, 18)
    }

    func testIdleAndNoncapturedButtonsPassThrough() {
        var machine = GestureMachine()
        XCTAssertFalse(machine.isTracking)
        XCTAssertEqual(machine.handle(.move(point: point(50))), .passThrough)
        for button in [-1, 0, 1, 5, 10] {
            XCTAssertEqual(machine.handle(.down(button: button, point: point())), .passThrough)
            XCTAssertEqual(machine.handle(.up(button: button, point: point(50))), .passThrough)
            XCTAssertFalse(machine.isTracking)
        }
        XCTAssertEqual(machine.handle(.up(button: 3, point: point())), .passThrough)
    }

    func testSideButtonClicksAndSmallMotion() {
        XCTAssertEqual(gesture(button: 3, destination: point()), .action(.back))
        XCTAssertEqual(gesture(button: 4, destination: point(3, -4)), .action(.forward))
        XCTAssertEqual(gesture(button: 3, destination: point(17.9)), .action(.back))
    }

    func testDefaultHorizontalSpaceMappingsForBothSideButtons() {
        for button in [3, 4] {
            XCTAssertEqual(gesture(button: button, destination: point(30)), .action(.previousSpace))
            XCTAssertEqual(gesture(button: button, destination: point(-30)), .action(.nextSpace))
        }
    }

    func testSpaceDirectionCanBeReversed() {
        let configuration = GestureConfiguration(invertSpaceDirection: false)
        for button in [3, 4] {
            XCTAssertEqual(
                gesture(button: button, destination: point(30), configuration: configuration),
                .action(.nextSpace)
            )
            XCTAssertEqual(
                gesture(button: button, destination: point(-30), configuration: configuration),
                .action(.previousSpace)
            )
        }
    }

    func testUpwardFifthButtonOpensMissionControl() {
        XCTAssertEqual(gesture(button: 4, destination: point(4, -30)), .action(.missionControl))
    }

    func testUnsupportedVerticalGesturesConsumeWithoutClick() {
        XCTAssertEqual(gesture(button: 3, destination: point(0, -30)), .consume)
        XCTAssertEqual(gesture(button: 3, destination: point(0, 30)), .consume)
        XCTAssertEqual(gesture(button: 4, destination: point(0, 30)), .consume)
    }

    func testEuclideanThresholdAndHorizontalDiagonalTie() {
        XCTAssertEqual(gesture(button: 3, destination: point(13, 13)), .action(.previousSpace))
        XCTAssertEqual(gesture(button: 3, destination: point(18)), .action(.previousSpace))
    }

    func testExcursionUsesPressLocationNotScreenOrigin() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 4, point: point(200, 500))), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(200, 470))), .consume)
        XCTAssertEqual(machine.handle(.up(button: 4, point: point(200, 470))), .action(.missionControl))
    }

    func testSideOutAndBackDoesNotBecomeClick() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .consume)
        XCTAssertTrue(machine.isTracking)
        XCTAssertEqual(machine.handle(.move(point: point(40))), .consume)
        XCTAssertEqual(machine.handle(.move(point: point())), .consume)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point())), .action(.previousSpace))
        XCTAssertFalse(machine.isTracking)
    }

    func testUnsupportedExcursionOutAndBackStillConsumes() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 4, point: point())), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(0, 40))), .consume)
        XCTAssertEqual(machine.handle(.up(button: 4, point: point())), .consume)
    }

    func testFarthestExcursionDeterminesDirectionNotEndpoint() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 4, point: point())), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(60))), .consume)
        XCTAssertEqual(machine.handle(.up(button: 4, point: point(0, -30))), .action(.previousSpace))
    }

    func testStrictlyFartherReversedDirectionWins() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(30))), .consume)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point(-50))), .action(.nextSpace))
    }

    func testEqualExcursionKeepsFirstDirection() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(40))), .consume)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point(-40))), .action(.previousSpace))
    }

    func testReleaseLocationParticipatesInExcursion() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .consume)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point(-40))), .action(.nextSpace))
    }

    func testOverlappingButtonsAndMismatchedReleasePreserveCapture() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .consume)
        for button in [0, 2, 4] {
            XCTAssertEqual(machine.handle(.down(button: button, point: point(100))), .passThrough)
            XCTAssertEqual(machine.handle(.up(button: button, point: point(100))), .passThrough)
            XCTAssertTrue(machine.isTracking)
        }
        XCTAssertEqual(machine.handle(.move(point: point(30))), .consume)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point(30))), .action(.previousSpace))
        XCTAssertEqual(machine.handle(.up(button: 4, point: point(30))), .passThrough)
    }

    func testDuplicateDownDoesNotResetOriginOrExcursion() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(40))), .consume)
        XCTAssertEqual(machine.handle(.down(button: 3, point: point(40))), .consume)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point())), .action(.previousSpace))
    }

    func testDisabledOptionsPassThroughIndependently() {
        var machine = GestureMachine(configuration: .init(sideButtonsEnabled: false))
        for button in [3, 4] {
            XCTAssertEqual(machine.handle(.down(button: button, point: point())), .passThrough)
            XCTAssertEqual(machine.handle(.move(point: point(40))), .passThrough)
            XCTAssertEqual(machine.handle(.up(button: button, point: point(40))), .passThrough)
        }
        XCTAssertEqual(machine.handle(.down(button: 2, point: point())), .consume)
        XCTAssertEqual(machine.handle(.up(button: 2, point: point())), .action(.middleClick))

        machine.configuration = .init(middleDragEnabled: false)
        XCTAssertEqual(machine.handle(.down(button: 2, point: point())), .passThrough)
        XCTAssertEqual(machine.handle(.move(point: point(40))), .passThrough)
        XCTAssertEqual(machine.handle(.up(button: 2, point: point(40))), .passThrough)
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .consume)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point())), .action(.back))
    }

    func testActiveGestureUsesConfigurationAtPressTime() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .consume)
        machine.configuration = .init(sideButtonsEnabled: false, threshold: 100, invertSpaceDirection: false)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point(30))), .action(.previousSpace))
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .passThrough)
    }

    func testResetClearsAllTrackingAndAllowsNewGesture() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 3, point: point())), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(40))), .consume)
        machine.reset()
        XCTAssertFalse(machine.isTracking)
        XCTAssertEqual(machine.handle(.move(point: point())), .passThrough)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point())), .passThrough)
        XCTAssertEqual(machine.handle(.down(button: 4, point: point())), .consume)
        XCTAssertEqual(machine.handle(.up(button: 4, point: point())), .action(.forward))
        machine.reset()
        XCTAssertFalse(machine.isTracking)
    }

    func testMiddleClickWithSubthresholdMotion() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 2, point: point())), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(5, 5))), .consume)
        XCTAssertEqual(machine.handle(.up(button: 2, point: point(5, 5))), .action(.middleClick))
        XCTAssertFalse(machine.isTracking)
    }

    func testMiddleDragIncludesBufferedMotionThenEmitsIncrementalScroll() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 2, point: point(100, 200))), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(105, 202))), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(112, 206))), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(120, 210))), .scroll(dx: 20, dy: 10))
        XCTAssertEqual(machine.handle(.move(point: point(123, 208))), .scroll(dx: 3, dy: -2))
        XCTAssertEqual(machine.handle(.move(point: point(123, 208))), .scroll(dx: 0, dy: 0))
        XCTAssertEqual(machine.handle(.up(button: 2, point: point(123, 208))), .consume)
        XCTAssertFalse(machine.isTracking)
    }

    func testMiddleOutAndBackKeepsScrollingAndNeverClicks() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 2, point: point())), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(30))), .scroll(dx: 30, dy: 0))
        XCTAssertEqual(machine.handle(.move(point: point(5))), .scroll(dx: -25, dy: 0))
        XCTAssertEqual(machine.handle(.move(point: point())), .scroll(dx: -5, dy: 0))
        XCTAssertEqual(machine.handle(.up(button: 2, point: point())), .consume)
    }

    func testMiddleReleaseBeyondThresholdCannotClickWithoutMoveEvent() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 2, point: point())), .consume)
        XCTAssertEqual(machine.handle(.up(button: 2, point: point(0, 30))), .consume)
    }

    func testMiddleMismatchedReleaseAndOverlappingSidePressCannotStealCapture() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 2, point: point())), .consume)
        XCTAssertEqual(machine.handle(.down(button: 3, point: point(500))), .passThrough)
        XCTAssertEqual(machine.handle(.up(button: 3, point: point(500))), .passThrough)
        XCTAssertTrue(machine.isTracking)
        XCTAssertEqual(machine.handle(.move(point: point(0, 25))), .scroll(dx: 0, dy: 25))
        XCTAssertEqual(machine.handle(.up(button: 2, point: point(0, 25))), .consume)
    }

    func testMiddleResetDiscardsBufferedAndScrollingState() {
        var machine = GestureMachine()
        XCTAssertEqual(machine.handle(.down(button: 2, point: point())), .consume)
        XCTAssertEqual(machine.handle(.move(point: point(0, 25))), .scroll(dx: 0, dy: 25))
        machine.reset()
        XCTAssertFalse(machine.isTracking)
        XCTAssertEqual(machine.handle(.up(button: 2, point: point())), .passThrough)
        XCTAssertEqual(machine.handle(.down(button: 2, point: point(100))), .consume)
        XCTAssertEqual(machine.handle(.up(button: 2, point: point(100))), .action(.middleClick))
    }
}
