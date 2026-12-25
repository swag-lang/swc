#global private

using Swag, Core, Pixel

var CircularHeadlessChangedCount: u32

func circularHeadlessChanged(_: *Circular)
{
    CircularHeadlessChangedCount += 1
}

// setValue/value map through the [min..max] range and emit sigChanged.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 160)
    CircularHeadlessChangedCount = 0

    let circ = Circular.create(ref host.root, {20, 20, 120, 120})
    circ.setBounds(0, 100)
    circ.sigChanged += ref circularHeadlessChanged

    circ.setValue(50)
    Swag.require(Math.abs(circ.value() - 50) < 0.01)
    Swag.require(Math.abs(circ.lowerRatio - 0.5) < 0.01)
    Swag.require(CircularHeadlessChangedCount == 1)

    circ.setValue(25)
    Swag.require(Math.abs(circ.value() - 25) < 0.01)
    Swag.require(CircularHeadlessChangedCount == 2)

    // Same value again does not re-emit.
    circ.setValue(25)
    Swag.require(CircularHeadlessChangedCount == 2)
}

// A partial arc applies its start angle exactly once when positioning markers.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 160)
    let circ = Circular.create(ref host.root, {20, 20, 120, 120})
    circ.setAngleRange(Math.Angle.fromDegrees(90), Math.Angle.fromDegrees(270))
    circ.updateGeometry()

    let start = circ.pointAt(circ.valueToAngle(0), circ.radius)
    Swag.require(start.x > circ.centerX)
    Swag.require(Math.abs(start.y - circ.centerY) < 0.01)
}

// A range circular keeps two ordered values.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 160)
    let circ = Circular.create(ref host.root, {20, 20, 120, 120}, null, true)
    circ.setBounds(0, 100)

    // Either endpoint can be assigned first because range controls start at the full span.
    circ.setLowerValue(30)
    circ.setUpperValue(70)

    Swag.require(Math.abs(circ.lowerValue() - 30) < 0.01)
    Swag.require(Math.abs(circ.upperValue() - 70) < 0.01)
    Swag.require(circ.lowerRatio <= circ.upperRatio)
}

// Integer snapping keeps fractional inclusive bounds in range at both endpoints.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 160)
    let circ = Circular.create(ref host.root, {20, 20, 120, 120})
    circ.flags.add(.Integer)
    circ.setBounds(0.2, 0.8)

    circ.setValue(0.2)
    Swag.require(circ.lowerValue() >= circ.minimum() and circ.lowerValue() <= circ.maximum())
    circ.setValue(0.8)
    Swag.require(circ.lowerValue() >= circ.minimum() and circ.lowerValue() <= circ.maximum())
}

// The theme fill covers the inside of the dial, in the color of the enabled or disabled state.
#test
{
    const Fill         = Color.fromArgb(0xFF204060)
    const DisabledFill = Color.fromArgb(0xFF604020)

    var host: Testing.HeadlessHost
    host.setup(160, 160)
    host.theme.colors.circular_Bk         = Fill
    host.theme.colors.circular_DisabledBk = DisabledFill

    let circ = Circular.create(ref host.root, {20, 20, 120, 120})
    Swag.require(host.render().pixelColor(80, 80) == Fill)
    Swag.require(host.render().pixelColor(21, 21) != Fill)

    circ.disable()
    Swag.require(host.renderSettled().pixelColor(80, 80) == DisabledFill)
}
