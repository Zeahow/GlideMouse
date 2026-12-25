import AppKit
let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -23, wheel2: 12, wheel3: 0)!
func dump(_ label: String) {
    print(label, "point", e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), e.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), "fixed", e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2), "line", e.getIntegerValueField(.scrollWheelEventDeltaAxis1), e.getIntegerValueField(.scrollWheelEventDeltaAxis2))
}
dump("created")
e.location = CGPoint(x: 100, y: 200); dump("location")
e.flags = []; dump("flags")
e.setIntegerValueField(.eventSourceUserData, value: 1); dump("source")
e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1); dump("continuous")
e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -23); dump("pointY")
e.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 12); dump("pointX")
e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -2.3); dump("fixedY")
e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 1.2); dump("fixedX")
e.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -2); dump("lineY")
e.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: 1); dump("lineX")
e.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1); dump("phase")
e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0); dump("momentum")
