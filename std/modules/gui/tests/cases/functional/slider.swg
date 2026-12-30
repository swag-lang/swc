#global private

using Swag, Core

var SliderHeadlessStartCount:   u32
var SliderHeadlessChangedCount: u32
var SliderHeadlessEndCount:     u32

func sliderHeadlessStart(_: *Slider)
{
    SliderHeadlessStartCount += 1
}

func sliderHeadlessChanged(_: *Slider)
{
    SliderHeadlessChangedCount += 1
}

func sliderHeadlessEnd(_: *Slider)
{
    SliderHeadlessEndCount += 1
}

func sliderHeadlessReset()
{
    SliderHeadlessStartCount   = 0
    SliderHeadlessChangedCount = 0
    SliderHeadlessEndCount     = 0
}

// setValue/value map through the [min..max] range and clamp.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    sliderHeadlessReset()

    let slider = Slider.create(ref host.root, {20, 20, 220, 30})
    slider.setBounds(0, 100)
    slider.sigStartChange += ref sliderHeadlessStart
    slider.sigChanged     += ref sliderHeadlessChanged
    slider.sigEndChange   += ref sliderHeadlessEnd

    slider.setValue(50)
    Swag.require(Math.abs(slider.value() - 50) < 0.01)
    Swag.require(Math.abs(slider.lowerRatio - 0.5) < 0.01)
    Swag.require(SliderHeadlessChangedCount == 1)
    Swag.require(SliderHeadlessStartCount == 1)
    Swag.require(SliderHeadlessEndCount == 1)

    slider.setValue(200)
    Swag.require(Math.abs(slider.value() - 100) < 0.01)

    slider.setValue(-50)
    Swag.require(Math.abs(slider.value() - 0) < 0.01)
}

// Steps snap the value to the nearest multiple.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    sliderHeadlessReset()

    let slider = Slider.create(ref host.root, {20, 20, 220, 30})
    slider.setBounds(0, 10, 1)

    slider.setValue(3.4)
    Swag.require(Math.abs(slider.value() - 3) < 0.01)

    slider.setValue(3.6)
    Swag.require(Math.abs(slider.value() - 4) < 0.01)
}

// A step that does not divide the range still clamps the upper endpoint exactly.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    let slider = Slider.create(ref host.root, {20, 20, 220, 30})
    slider.setBounds(0, 10, 6)
    slider.setValue(10)

    Swag.require(Math.abs(slider.value() - 10) < 0.01)
    Swag.require(Math.abs(slider.minimum() - 0) < 0.01)
    Swag.require(Math.abs(slider.maximum() - 10) < 0.01)
    Swag.require(Math.abs(slider.step() - 6) < 0.01)
}

// A step may span the whole range when the control represents exactly two values.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    let slider = Slider.create(ref host.root, {20, 20, 220, 30})
    slider.setBounds(0, 1, 1)

    slider.setValue(0.4)
    Swag.require(Math.abs(slider.value()) < 0.01)
    slider.setValue(0.6)
    Swag.require(Math.abs(slider.value() - 1) < 0.01)
}

// Integer rounding at fractional bounds stays inside the configured inclusive range.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    let slider = Slider.create(ref host.root, {20, 20, 220, 30})
    slider.setBounds(-9.6, -0.4)
    slider.flags.add(.Integer)

    slider.setValue(slider.minimum())
    Swag.require(Math.abs(slider.value() - slider.minimum()) < 0.001)
    Swag.require(slider.value() >= slider.minimum() - 0.001 and slider.value() <= slider.maximum() + 0.001)

    slider.setValue(slider.maximum())
    Swag.require(Math.abs(slider.value() - slider.maximum()) < 0.001)
    Swag.require(slider.value() >= slider.minimum() - 0.001 and slider.value() <= slider.maximum() + 0.001)
}

// A mouse press jumps the value to the click position and dragging updates it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    sliderHeadlessReset()

    let slider = Slider.create(ref host.root, {20, 20, 220, 30})
    slider.setBounds(0, 100)
    slider.sigStartChange += ref sliderHeadlessStart
    slider.sigEndChange   += ref sliderHeadlessEnd

    host.mouseDown({210, 35})
    Swag.require(slider.isMoving)
    Swag.require(host.app.mouseCaptureWnd == slider)
    Swag.require(SliderHeadlessStartCount == 1)
    let valRight = slider.value()
    Swag.require(valRight > 50)

    host.moveMouse({40, 35})
    let valLeft = slider.value()
    Swag.require(valLeft < 50)
    Swag.require(valLeft < valRight)

    host.mouseUp({40, 35})
    Swag.require(not slider.isMoving)
    Swag.require(host.app.mouseCaptureWnd == null)
    Swag.require(SliderHeadlessEndCount == 1)
}

// A range slider keeps two ordered values.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    sliderHeadlessReset()

    let slider = Slider.create(ref host.root, {20, 20, 220, 30}, null, true)
    slider.setBounds(0, 100)
    slider.setRange(20, 80)

    Swag.require(Math.abs(slider.lowerValue() - 20) < 0.01)
    Swag.require(Math.abs(slider.upperValue() - 80) < 0.01)
    Swag.require(slider.lowerRatio <= slider.upperRatio)

    sliderHeadlessReset()
    slider.sigStartChange += ref sliderHeadlessStart
    slider.sigChanged     += ref sliderHeadlessChanged
    slider.sigEndChange   += ref sliderHeadlessEnd
    slider.setRange(-20, 120)
    Swag.require(Math.abs(slider.lowerValue() - 0) < 0.01)
    Swag.require(Math.abs(slider.upperValue() - 100) < 0.01)
    Swag.require(SliderHeadlessStartCount == 1)
    Swag.require(SliderHeadlessChangedCount == 1)
    Swag.require(SliderHeadlessEndCount == 1)
}

// Keyboard control: arrows step the value, Home/End jump to the bounds.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    sliderHeadlessReset()

    let slider = Slider.create(ref host.root, {20, 20, 220, 30})
    slider.setBounds(0, 100)
    slider.setValue(50)
    slider.sigChanged += ref sliderHeadlessChanged
    host.focus(slider)

    // Default step is 5% of the range = 5 units.
    host.keyPress(Input.Key.Right)
    Swag.require(Math.abs(slider.value() - 55) < 0.01)
    host.keyPress(Input.Key.Left)
    Swag.require(Math.abs(slider.value() - 50) < 0.01)
    Swag.require(SliderHeadlessChangedCount == 2)

    host.keyPress(Input.Key.Home)
    Swag.require(Math.abs(slider.value() - 0) < 0.01)
    host.keyPress(Input.Key.End)
    Swag.require(Math.abs(slider.value() - 100) < 0.01)

    // Up/Down mirror Right/Left.
    host.keyPress(Input.Key.Down)
    Swag.require(Math.abs(slider.value() - 95) < 0.01)
    host.keyPress(Input.Key.Up)
    Swag.require(Math.abs(slider.value() - 100) < 0.01)
}

// Keyboard stepping snaps to integer steps when configured.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    sliderHeadlessReset()

    let slider = Slider.create(ref host.root, {20, 20, 220, 30})
    slider.setBounds(0, 10, 1)
    slider.setValue(5)
    host.focus(slider)

    host.keyPress(Input.Key.Right)
    Swag.require(Math.abs(slider.value() - 6) < 0.01)
    host.keyPress(Input.Key.Left)
    Swag.require(Math.abs(slider.value() - 5) < 0.01)
}

// A range that is not a whole number of steps shows no mark past its end.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    let slider = Slider.create(ref host.root, {20, 20, 220, 30})
    slider.setBounds(0, 100, 3)
    let plain = host.render(slider)
    slider.flags.add(.ShowSteps)
    let marked = host.render(slider)

    // The last mark is at 99, and the next would stand at 102, four pixels after the end of the track.
    for y in cast(s32, plain.height)
    {
        for x in 236 until 240
        {
            Swag.require(plain.pixelColor(x, y) == marked.pixelColor(x, y))
        }
    }

    Swag.require(plain.pixelColor(231, 35) != marked.pixelColor(231, 35))
}

// A slider squeezed below the size of its marker still answers a press.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    let slider = Slider.create(ref host.root, {20, 20, 220, 30})
    slider.setValue(0.5)
    slider.setPosition({20, 20, slider.themeMetrics().slider_BoxSize, 30})
    host.clickWnd(slider)
    Swag.require(slider.value() >= 0 and slider.value() <= 1)
}

// When both values stand at the end of the track, the marker that is taken there is the one that
// can leave it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 80)
    let slider = Slider.create(ref host.root, {20, 20, 220, 30}, null, true)
    slider.setRange(1, 1)
    let grab = Math.Point{slider.surfaceRect().right() - 8, slider.surfaceRect().vertCenter()}
    host.moveMouse(grab)
    Swag.require(slider.isLowerHot and not slider.isUpperHot)
    host.drag(grab, {130, 35})
    Swag.require(slider.lowerValue() < 0.6 and slider.upperValue() == 1)
}
