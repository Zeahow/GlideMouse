import Foundation
import MouseCore

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    precondition(condition(), label)
    checks += 1
}
func p(_ x: Double = 0, _ y: Double = 0) -> PointerPoint { .init(x: x, y: y) }

for button in [3, 4] {
    for inverted in [true, false] {
        for x in [-30.0, 30.0] {
            var machine = GestureMachine(configuration: .init(invertSpaceDirection: inverted))
            check(machine.handle(.down(button: button, point: p())) == .consume, "side capture")
            check(machine.handle(.move(point: p(x))) == .consume, "side drag")
            check(machine.handle(.up(button: button, point: p())) == .action((x > 0) == inverted ? .previousSpace : .nextSpace), "farthest out/back direction")
            check(!machine.isTracking, "release clears capture")
        }
    }
}
var machine = GestureMachine()
check(machine.handle(.down(button: 4, point: p())) == .consume, "fifth capture")
check(machine.handle(.up(button: 4, point: p(0, -30))) == .action(.missionControl), "up mission control")
check(machine.handle(.down(button: 3, point: p())) == .consume, "fourth capture")
check(machine.handle(.move(point: p(0, -40))) == .consume, "unsupported vertical drag")
check(machine.handle(.up(button: 3, point: p())) == .consume, "unsupported out/back is not click")
check(machine.handle(.down(button: 3, point: p())) == .consume, "mismatch capture")
check(machine.handle(.down(button: 4, point: p(100))) == .passThrough, "overlap does not steal capture")
check(machine.handle(.up(button: 4, point: p(100))) == .passThrough, "mismatched release passes")
check(machine.isTracking, "mismatch preserves capture")
check(machine.handle(.up(button: 3, point: p())) == .action(.back), "matching release alone acts")
check(machine.handle(.down(button: 2, point: p())) == .consume, "middle capture")
check(machine.handle(.move(point: p(10, 2))) == .consume, "middle buffers threshold")
check(machine.handle(.move(point: p(20, 4))) == .scroll(dx: 20, dy: 4), "first scroll includes buffer")
check(machine.handle(.move(point: p(23, 1))) == .scroll(dx: 3, dy: -3), "incremental scroll")
check(machine.handle(.move(point: p())) == .scroll(dx: -23, dy: -1), "reverse remains scroll")
check(machine.handle(.up(button: 2, point: p())) == .consume, "middle out/back never clicks")
check(machine.handle(.down(button: 2, point: p())) == .consume, "middle click capture")
check(machine.handle(.up(button: 2, point: p(3))) == .action(.middleClick), "small middle click")
check(machine.handle(.down(button: 3, point: p())) == .consume, "reset capture")
machine.reset()
check(!machine.isTracking, "reset state")
check(machine.handle(.up(button: 3, point: p())) == .passThrough, "reset release")
machine.configuration = .init(sideButtonsEnabled: false, middleDragEnabled: false)
for button in [0, 1, 2, 3, 4, 5] {
    check(machine.handle(.down(button: button, point: p())) == .passThrough, "disabled and noncaptured pass")
}
check(GestureConfiguration(threshold: -.infinity).threshold == 18, "nonfinite threshold")
check(GestureConfiguration(threshold: -10).threshold == 1, "negative threshold clamp")

for dt in [1.0 / 30, 1.0 / 60, 1.0 / 120, 1.0 / 240] {
    var smoother = ScrollSmoother()
    smoother.add(dx: 125.75, dy: -81.125)
    smoother.add(dx: .nan, dy: 100)
    let frozen = smoother.step(deltaTime: 0)
    check(frozen.dx == 0 && frozen.dy == 0 && smoother.hasPending, "zero time preserves")
    let first = smoother.step(deltaTime: dt)
    smoother.add(dx: -200, dy: 100)
    var x = first.dx
    var y = first.dy
    var steps = 0
    while smoother.hasPending && steps < 10_000 {
        let step = smoother.step(deltaTime: dt)
        x += step.dx
        y += step.dy
        steps += 1
    }
    check(!smoother.hasPending, "drain terminates")
    check(abs(x - (-74.25)) < 1e-10 && abs(y - 18.875) < 1e-10, "accumulation reversal conservation")
    let empty = smoother.step(deltaTime: dt)
    check(empty.dx == 0 && empty.dy == 0, "no repeated final residual")
}
var smoother = ScrollSmoother()
smoother.add(dx: 0.0005, dy: -0.0008)
let tiny = smoother.step(deltaTime: 0.01)
check(tiny.dx == 0.0005 && tiny.dy == -0.0008 && !smoother.hasPending, "tiny residual emitted once")
smoother.add(dx: 12, dy: -9)
smoother.add(dx: -12, dy: 9)
check(!smoother.hasPending, "exact reverse cancellation")
smoother.add(dx: 20, dy: 30)
smoother.reset()
check(!smoother.hasPending, "smoother reset")
print("Passed \(checks) core behavioral smoke assertions")
