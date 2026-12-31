#global private

using Swag, Core, Pixel

const IconButtonHeadless_Command = "IconButtonHeadless.Command"

var IconButtonHeadlessPressedCount: u32
var IconButtonHeadlessCheckCount:   u32

func iconButtonHeadlessPressed(_: *Button)
{
    IconButtonHeadlessPressedCount += 1
}

func iconButtonHeadlessChecked(_: *IconButton)
{
    IconButtonHeadlessCheckCount += 1
}

func iconButtonHeadlessReset()
{
    IconButtonHeadlessPressedCount = 0
    IconButtonHeadlessCheckCount   = 0
}

// A framed choice keeps the same tint through hover, press, and selection.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 80)
    defer host.shutdown()
    host.theme.setDark()

    let choice = IconButton.create(ref host.root, {}, {20, 20, 48, 24}, flags: .Radio)
    choice.setForm(.RoundedRectangle)
    choice.setCheckIndicator(.Frame)
    host.pump()

    let point = choice.surfaceRect().center()
    let x     = cast(s32, point.x)
    let y     = cast(s32, point.y)
    host.moveMouse(point)
    let hot = host.renderSettled().pixelColor(x, y)

    host.mouseDown(point)
    let pressed = host.renderSettled().pixelColor(x, y)
    Swag.require(pressed.b > hot.b and pressed.rgbDistanceTo(hot) < 0.1,
                 "pressing a framed choice must deepen its hover tint")
    Swag.require(not choice.isChecked)

    host.mouseUp(point)
    let selected = host.renderSettled().pixelColor(x, y)
    Swag.require(choice.isChecked and selected == hot)
    host.mouseDown(point)
    Swag.require(host.renderSettled().pixelColor(x, y) == pressed,
                 "pressing the selected choice must use the same tint")
    host.mouseUp(point)
    Swag.require(choice.isChecked and host.renderSettled().pixelColor(x, y) == selected)
}

// A wide icon beside a label shrinks to the room of the button instead of overflowing it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 60)
    defer host.shutdown()

    let button = IconButton.create(ref host.root, {}, {40, 10, 40, 40})
    button.padding = {}
    button.setText(".")
    button.setIconSize(80, 20)

    var painted: Math.Rectangle
    let output = ref painted
    button.setIconPainter(func|output|(_, _, rect, _) { deref output = rect })
    for position in [IconButtonTextPosition.Left, .Right]
    {
        painted = {}
        button.setTextPosition(position)
        host.pump()
        discard host.renderSettled()
        Swag.require(painted.width > 0 and painted.x >= 0 and painted.right() <= 40)
    }
}

// A quiet icon button reflows when a menu arrow is added.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 100)

    let row = StackLayoutCtrl.create(ref host.root, .Left, {0, 0, 400, 40})
    let btn = IconButton.createQuiet(row, menu: false)
    btn.setQuietText("Open")
    btn.preferredSize.x = 0
    btn.invalidateLayout()
    host.pump()
    let originalWidth = btn.itf.measureContent({}).x

    btn.setArrowPosition(.RightDownward)
    host.pump()
    let measuredWidth = btn.itf.measureContent({}).x
    let layoutWidth   = btn.measure({}).preferred.x
    Swag.require(originalWidth != measuredWidth,
                 Format.toString("IconButton arrow widths: original %, measured %", originalWidth, measuredWidth).toString())
    Swag.require(btn.position.width == layoutWidth,
                 Format.toString("IconButton width after arrow: measured %, committed %", layoutWidth, btn.position.width).toString())
}

// A quiet icon button shrinks when its caption moves below the icon.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 100)

    let row  = StackLayoutCtrl.create(ref host.root, .Left, {0, 0, 400, 40})
    let icon = host.root.theme().icon(ThemeIcons.Play, 32)
    let btn  = IconButton.createQuiet(row, menu: false)
    btn.setIcon(icon)
    btn.setQuietText("A caption substantially wider than the icon")
    btn.preferredSize.x = 0
    btn.invalidateLayout()
    host.pump()
    let originalWidth = btn.itf.measureContent({}).x

    btn.setTextPosition(.Bottom)
    host.pump()
    let measuredWidth = btn.itf.measureContent({}).x
    let layoutWidth   = btn.measure({}).preferred.x
    Swag.require(originalWidth != measuredWidth,
                 Format.toString("IconButton text position widths: original %, measured %", originalWidth, measuredWidth).toString())
    Swag.require(btn.position.width == layoutWidth,
                 Format.toString("IconButton width after text position: measured %, committed %", layoutWidth, btn.position.width).toString())
}

// A quiet icon button reflows when it hides its caption.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 100)

    let row  = StackLayoutCtrl.create(ref host.root, .Left, {0, 0, 400, 40})
    let icon = host.root.theme().icon(ThemeIcons.Play, 32)
    let btn  = IconButton.createQuiet(row, menu: false)
    btn.setIcon(icon)
    btn.setQuietText("A caption substantially wider than the icon")
    btn.preferredSize.x = 0
    btn.invalidateLayout()
    host.pump()
    let originalWidth = btn.itf.measureContent({}).x

    btn.updateFlags(.IconOnly)
    host.pump()
    let measuredWidth = btn.itf.measureContent({}).x
    let layoutWidth   = btn.measure({}).preferred.x
    Swag.require(originalWidth != measuredWidth,
                 Format.toString("IconButton flag widths: original %, measured %", originalWidth, measuredWidth).toString())
    Swag.require(btn.position.width == layoutWidth,
                 Format.toString("IconButton width after flag: measured %, committed %", layoutWidth, btn.position.width).toString())
}

// A value that opens a menu, as a zoom reading "18 %" with its chevron, is one control: the
// chevron follows the words as their mark rather than standing apart like a second, tiny button,
// a press on the words opens the menu as surely as one on the chevron, and the hover ground spans
// both. A glyph with a menu keeps its own air before the chevron, which keeps the menu visible.
#test
{
    iconButtonHeadlessReset()
    defer iconButtonHeadlessReset()

    var host: Testing.HeadlessHost
    host.setup(240, 80)
    defer host.shutdown()
    host.theme.setDark()

    let metrics = host.root.themeMetrics()
    let reading = IconButton.create(ref host.root, {}, {20, 20, 120, 32}, flags: .CenterContent)
    reading.setText("18 %")
    let words = reading.itf.measureContent({}).x
    reading.setArrowPosition(.RightUpward)
    let whole = reading.itf.measureContent({}).x
    Swag.require(whole == words + metrics.btnIcon_ArrowSize + metrics.btnIcon_SpacingArrowH,
                 "the chevron of a value follows its words closely")
    reading.resize(Math.ceil(whole), 32)
    reading.sigPressed += ref iconButtonHeadlessPressed
    host.pump()

    // The words stand left of the chevron, and the chevron on the right edge, inside the padding.
    let rect    = reading.surfaceRect()
    let onWords = Math.Point{rect.x + reading.padding.x + 2, rect.vertCenter()}
    let onArrow = Math.Point{rect.right() - reading.padding.z - 2, rect.vertCenter()}
    Swag.require(host.wndAt(onWords) == reading and host.wndAt(onArrow) == reading)

    let rest = host.renderSettled().pixelColor(cast(s32, rect.x + 2), cast(s32, rect.vertCenter()))
    host.moveMouse(onWords)
    let hovered = host.renderSettled()
    let left    = hovered.pixelColor(cast(s32, rect.x + 2), cast(s32, rect.vertCenter()))
    let right   = hovered.pixelColor(cast(s32, rect.right() - 3), cast(s32, rect.vertCenter()))
    Swag.require(left != rest and left == right, "one hover ground spans the value and its chevron")

    host.click(onWords)
    Swag.require(IconButtonHeadlessPressedCount == 1, "a press on the words opens the menu")
    host.click(onArrow)
    Swag.require(IconButtonHeadlessPressedCount == 2, "a press on the chevron opens the same menu")

    let action = IconButton.create(ref host.root, host.root.theme().icon(ThemeIcons.Settings, 16), {20, 20, 120, 32}, flags: .CenterContent)
    let glyph  = action.itf.measureContent({}).x
    action.setArrowPosition(.RightUpward)
    Swag.require(action.itf.measureContent({}).x == glyph + metrics.btnIcon_ArrowSize + metrics.btnIcon_SpacingArrowH,
                 "a glyph keeps the same air before the chevron as words do")
}

// A plain icon button posts a command and fires sigPressed on click.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 120)
    host.recordCommands()
    iconButtonHeadlessReset()

    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40})
    btn.sigPressed += ref iconButtonHeadlessPressed

    host.click({40, 40})
    Swag.require(IconButtonHeadlessPressedCount == 1)
    Swag.require(not btn.isChecked)
}

// A Toggle button flips its checked state on every click.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 120)
    host.recordCommands()
    iconButtonHeadlessReset()

    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40}, IconButtonHeadless_Command)
    btn.updateFlags(.Toggle)
    btn.sigCheckedChanged += ref iconButtonHeadlessChecked

    host.click({40, 40})
    Swag.require(btn.isChecked)
    Swag.require(IconButtonHeadlessCheckCount == 1)

    host.click({40, 40})
    Swag.require(not btn.isChecked)
    Swag.require(IconButtonHeadlessCheckCount == 2)
}

// A Checkable button shows what its owner sets: a click runs the action and never changes it again.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 120)
    iconButtonHeadlessReset()

    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40}, flags: .Checkable)
    btn.sigCheckedChanged += ref iconButtonHeadlessChecked
    btn.sigPressed        += func|btn|(_) { btn.setChecked(not btn.isChecked) }
    host.click({40, 40})
    Swag.require(btn.isChecked)
    host.click({40, 40})
    Swag.require(not btn.isChecked and IconButtonHeadlessCheckCount == 0)
}

// Command names remain available on icon bars without changing their layout.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    let bar    = IconBar.create(ref host.root, 16)
    let button = bar.addToggleButton(host.theme.icon(.Remove), "remove")
    let size   = button.itf.measureContent({})
    button.setText("Remove")
    let namedSize = button.itf.measureContent({})
    Swag.require(button.flags.has(.IconOnly) and button.flags.has(.Toggle))
    Swag.require(size.x == namedSize.x and size.y == namedSize.y)
}

// A radio button can only be set, never unset, by user activation.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 120)
    host.recordCommands()
    iconButtonHeadlessReset()

    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40})
    btn.updateFlags(.Radio)
    btn.sigCheckedChanged += ref iconButtonHeadlessChecked

    host.click({40, 40})
    Swag.require(btn.isChecked)
    Swag.require(IconButtonHeadlessCheckCount == 1)

    host.click({40, 40})
    Swag.require(btn.isChecked)
    Swag.require(IconButtonHeadlessCheckCount == 1)
}

// Programmatic checked-state changes support both stateful modes and remain silent.
#test
{
    var host: Testing.HeadlessHost
    host.setup(180, 120)
    iconButtonHeadlessReset()

    let toggle = IconButton.create(ref host.root, {}, {20, 20, 40, 40}, flags: .Toggle)
    toggle.sigCheckedChanged += ref iconButtonHeadlessChecked
    toggle.setChecked(true)
    Swag.require(toggle.isChecked)
    Swag.require(IconButtonHeadlessCheckCount == 0)

    toggle.setChecked(false)
    Swag.require(not toggle.isChecked)
    Swag.require(IconButtonHeadlessCheckCount == 0)

    let radio = IconButton.create(ref host.root, {}, {80, 20, 40, 40}, flags: .Radio)
    radio.sigCheckedChanged += ref iconButtonHeadlessChecked
    radio.setChecked(true)
    Swag.require(radio.isChecked)
    Swag.require(IconButtonHeadlessCheckCount == 0)
}

// Space and Enter activate a focused toggle with the same state, signal, and command contract as a click.
#test
{
    var host: Testing.HeadlessHost
    host.setup(180, 120)
    host.recordCommands()
    iconButtonHeadlessReset()

    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40}, IconButtonHeadless_Command, .Toggle)
    btn.sigCheckedChanged += ref iconButtonHeadlessChecked
    host.keyPress(.Tab)

    host.keyPress(Input.Key.Space)
    Swag.require(btn.isChecked)
    host.keyPress(Input.Key.Return)
    Swag.require(not btn.isChecked)
    Swag.require(IconButtonHeadlessCheckCount == 2)
    Swag.require(host.commandCount == 2 and host.lastCommand == IconButtonHeadless_Command)
}

// Number of pixels painted in one exact color.
func iconButtonColorCount(image: *const Image, color: Color)->s32
{
    var result = 0
    for y in cast(s32, image.height)
    {
        for x in cast(s32, image.width)
        {
            if image.pixelColor(x, y).argb == color.argb
            {
                result += 1
            }
        }
    }

    return result
}

// A checked button draws the indicator its placement asks for, and none at all when it asks
// for none.
//
// An indicator on one edge is the two-pixel Arc rule of a tab underline. Drawn under a color
// swatch, a field of a form, or a preset cell painted in the user's own colors, it would read as
// one more thing painted in the cell, which is why the two indicator-less placements draw none.
#test
{
    var host: Testing.HeadlessHost
    host.setup(80, 80)

    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40}, flags: .Toggle)
    btn.setForm(.Rectangle)
    btn.setChecked(true)

    let rule = host.theme.colors.btnIcon_CheckedRule
    Swag.require(rule.a == 255)

    for indicator in [IconButtonCheckIndicator.None, .Ink]
    {
        btn.setCheckIndicator(indicator)
        host.finishAnimations()
        var image = host.render()
        Swag.require(iconButtonColorCount(ref image, rule) == 0)
    }

    for indicator in [IconButtonCheckIndicator.Bottom, .Top, .Left, .Right]
    {
        btn.setCheckIndicator(indicator)
        host.finishAnimations()
        var image = host.render()
        Swag.require(iconButtonColorCount(ref image, rule) > 0)
    }

    // A full mark and a frame are the selection ground and an Arc ring around the whole cell.
    btn.setCheckIndicator(.Ink)
    host.finishAnimations()
    let unmarked = host.render()
    for indicator in [IconButtonCheckIndicator.Full, .Frame]
    {
        btn.setCheckIndicator(indicator)
        host.finishAnimations()
        var marked = host.render()
        Swag.require(not Slice.equals(marked.pixels.toSlice(), unmarked.pixels.toSlice()))
        Swag.require(iconButtonColorCount(ref marked, rule) == 0)
    }
}

// The checked frame is drawn on the shape the button has.
//
// A rectangular tool takes the control corner like a rounded one. The frame and the focus ring
// have to follow that corner, or either mark crosses the fill at the corners — which leaves the
// corner pixel of the cell on the ground it stands on.
#test
{
    var host: Testing.HeadlessHost
    host.setup(80, 80)

    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40}, flags: .Toggle)
    btn.setCheckIndicator(.Frame)
    btn.setChecked(true)

    for light in [false, true]
    {
        if light
        {
            host.theme.setLight()
        }
        else
        {
            host.theme.setDark()
        }

        host.notify(.ThemeChanged)

        for form in [IconButtonForm.RoundedRectangle, .Rectangle]
        {
            btn.setForm(form)
            host.finishAnimations()
            var image = host.render()
            Swag.require(btn.focusRingRadius == host.theme.rects.btnIcon_SquareBk.radius)
            Swag.require(image.pixelColor(20, 20) == host.theme.colors.dlg_Bk)
        }
    }
}

// A checked tool is written in Arc in both themes, and never in the ink of a fill.
#test
{
    var host: Testing.HeadlessHost
    host.setup(80, 80)

    let btn = IconButton.create(ref host.root, host.theme.icon(.Filter, 24), {20, 20, 40, 40}, flags: .Toggle)
    btn.setChecked(true)

    for light in [false, true]
    {
        if light
        {
            host.theme.setLight()
        }
        else
        {
            host.theme.setDark()
        }

        host.notify(.ThemeChanged)

        for indicator in [IconButtonCheckIndicator.Full, .Frame]
        {
            btn.setCheckIndicator(indicator)
            host.finishAnimations()
            var image = host.render()
            let glyph = host.theme.colors.btnIcon_CheckedIcon
            Swag.require(glyph == host.theme.colors.arc)
            Swag.require(iconButtonColorCount(ref image, glyph) > 0)
        }
    }
}

// The two indicator-less placements differ by what they leave the state colors saying: `None`
// reads as pressed, `Ink` keeps the checked ink so the glyph itself carries the state.
#test
{
    var host: Testing.HeadlessHost
    host.setup(80, 80)

    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40}, flags: .Toggle)
    btn.setForm(.Rectangle)
    btn.setChecked(true)

    let colors = host.theme.colors

    btn.setCheckIndicator(.None)
    host.finishAnimations()
    var pressed = host.render()
    Swag.require(iconButtonColorCount(ref pressed, colors.btnIcon_CheckedPressedBk) > 0)

    btn.setCheckIndicator(.Ink)
    host.finishAnimations()
    var ink = host.render()
    Swag.require(iconButtonColorCount(ref ink, colors.btnIcon_CheckedPressedBk) == 0)
}

// Hiding a button resets both its pointer state and its animated overlay state.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 120)
    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40})
    btn.isHot          = true
    btn.isPressed      = true
    btn.aniBk.themeCrc = 42_u32

    btn.hide()

    Swag.require(not btn.isHot)
    Swag.require(not btn.isPressed)
    Swag.require(btn.aniBk.themeCrc == Swag.U32.Max)
}

// Disabling a button keeps it in the layout, but still drops transient input/paint state.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 120)
    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40})
    btn.isHot              = true
    btn.isIn               = true
    btn.isPressed          = true
    btn.isPressing         = true
    btn.aniBk.themeCrc     = 42_u32
    host.app.mouseEnterWnd = btn
    host.app.setMouseCaptureRaw(btn)

    btn.disable()

    Swag.require(not btn.isHot)
    Swag.require(not btn.isIn)
    Swag.require(not btn.isPressed)
    Swag.require(not btn.isPressing)
    Swag.require(btn.aniBk.themeCrc == Swag.U32.Max)
    Swag.require(host.app.mouseEnterWnd == null)
    Swag.require(host.app.mouseCaptureWnd == null)
}

// An icon button answers what its content needs, so a longer wording widens the button
// instead of being crowded by it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)

    let icon = host.root.theme().icon(ThemeIcons.Play, 18)
    let btn  = IconButton.create(ref host.root, icon, {0, 0, 80, 30}, IconButtonHeadless_Command)
    btn.setText("Save")
    btn.setTextPosition(.Right)

    let short = btn.itf.measureContent({320, 200})
    btn.setText("Enregistrer sous")
    let long = btn.itf.measureContent({320, 200})
    Swag.require(long.x > short.x)
    Swag.require(long.y == short.y)

    // Stacked, the same wording grows the other axis instead.
    btn.setTextPosition(.Bottom)
    let stacked = btn.itf.measureContent({320, 200})
    Swag.require(stacked.y > short.y)

    // A button hiding its label answers for the icon alone, whatever the wording is.
    btn.updateFlags(.IconOnly)
    let hidden = btn.itf.measureContent({320, 200})
    btn.setText("A much longer caption nobody sees")
    Swag.require(btn.itf.measureContent({320, 200}).x == hidden.x)
}

// A popup anchored to a button closes on a click outside it, when another application becomes
// the active one, and on a press the system takes to move the window: no window hears those.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 240)
    defer host.shutdown()

    let btn = IconButton.create(ref host.root, {}, {20, 20, 40, 40}, flags: .Popup)
    btn.sigPopupRequested += func(b)
    {
        discard (assume cast(*IconButton, b)).createAnchorPopup(80, 60)
    }

    host.click({40, 40})
    Swag.require(btn.popup != null)
    host.click({200, 200})
    Swag.require(btn.popup == null)

    host.click({40, 40})
    Swag.require(btn.popup != null)
    host.app.setActivated(true)
    host.app.setActivated(false)
    Swag.require(btn.popup == null)

    host.click({40, 40})
    Swag.require(btn.popup != null)
    host.app.notifyPressedElsewhere()
    Swag.require(btn.popup == null)
}

// A split button is one control with two targets: its words and its chevron.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 80)
    defer host.shutdown()

    let split = IconButton.create(ref host.root, {}, {20, 20, 0, 32}, flags: .CenterContent)
    split.setText("Capture")
    split.setArrowPosition(.RightDownward)
    split.setSplit("Choose")
    split.resize(Math.ceil(split.itf.measureContent({}).x), 32)

    var words, chevron = 0
    split.sigPressed += func|ref words|(_) { words += 1 }
    split.sigArrowPressed += func|ref chevron|(_) { chevron += 1 }
    host.pump()

    let rect = split.surfaceRect()
    host.click({rect.x + 6, rect.vertCenter()})
    Swag.require(words == 1 and chevron == 0, "the words act alone")
    host.click(split.arrowRect().center())
    Swag.require(words == 1 and chevron == 1, "the chevron has its own click")
}
