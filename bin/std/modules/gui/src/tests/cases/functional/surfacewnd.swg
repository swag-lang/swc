#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

// A document palette styles all caption controls and survives their full-screen recreation.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    buildChromeWindow(ref host)
    let applicationInk = host.theme.colors.wnd_BtnIcon
    var paper = ThemeColors.papierPalette()
    host.surfaceWnd.setChromePalette(ref paper)
    Swag.require(host.surfaceWnd.themeColors().wnd_Bk == paper.ground)
    Swag.require(host.surfaceWnd.minimizeBtn!.themeColors().btnIcon_Icon == paper.faintText)
    Swag.require(host.theme.colors.wnd_BtnIcon == applicationInk)
    Swag.require(host.root.themeColors().wnd_Bk == host.theme.colors.wnd_Bk)

    host.surface.updateFlags(remove: .MinimizeButton | .MaximizeButton | .CloseButton)
    host.surface.updateFlags(add: .MinimizeButton | .MaximizeButton | .CloseButton)
    Swag.require(host.surfaceWnd.minimizeBtn.themeColors().btnIcon_Icon == paper.faintText)
    Swag.require(host.surfaceWnd.closeBtn!.themeColors().btnIcon_HotIcon == host.surfaceWnd.themeColors().wnd_BtnCloseHotIcon)
    host.surfaceWnd.setChromePalette(null)
    Swag.require(host.surfaceWnd.minimizeBtn.themeColors().btnIcon_Icon == applicationInk)
}

// Each caption button keeps its full hit area and remains apart from its neighbors.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    buildChromeWindow(ref host)

    let close    = unwrap host.surfaceWnd.closeBtn
    let maximize = unwrap host.surfaceWnd.maximizeBtn
    let minimize = unwrap host.surfaceWnd.minimizeBtn
    let metrics  = host.theme.metrics
    for button in [close, maximize, minimize]
    {
        Swag.require(button.position.width >= metrics.wnd_CaptionButtonMinWidth)
        Swag.require(button.position.height == metrics.wnd_CaptionButtonHeight)
    }

    Swag.require(minimize.position.right() + metrics.wnd_CaptionButtonGap <= maximize.position.x)
    Swag.require(maximize.position.right() + metrics.wnd_CaptionButtonGap <= close.position.x)
}

// The window glyph is the shape of the mark alone, in white, so the chrome can tint it with one
// ink in either theme: its Voltage and its ink tile are both gone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    host.app.setAppIcon(chromeTestMark())

    let glyph  = host.app.appGlyph(18)
    let pixels = host.app.renderer.readTexturePixels(glyph.imageList!.texture, .RGBA8)

    func at(pixels: [..] const u8, x, y: s32)->u32
    {
        let offset = cast(u64, (y * 32 + x) * 4)
        return Math.make32(pixels[offset + 3], pixels[offset], pixels[offset + 1], pixels[offset + 2])
    }

    Swag.require(glyph.sizeX == 18 and glyph.color.a == 0)
    Swag.require(at(pixels.toSlice(), 8, 8) == 0xFFFFFFFF)
    Swag.require(at(pixels.toSlice(), 2, 2) >> 24 == 0)
    Swag.require(at(pixels.toSlice(), 16, 16) >> 24 == 0)
}

// The top strip is the window's own ground: no band, no rail and no glow. It stays draggable
// wherever no control sits, the title included, and the window buttons are not part of it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 120)
    buildChromeWindow(ref host)

    let strip = host.theme.metrics.wnd_StripHeight
    Swag.require(host.surfaceWnd.stripHeight() == strip)
    Swag.require(host.surfaceWnd.hitTestCaption({240, strip * 0.5}))
    Swag.require(host.surfaceWnd.hitTestCaption({10, strip * 0.5}))
    Swag.require(not host.surfaceWnd.hitTestCaption({240, strip + 10}))

    let close = unwrap host.surfaceWnd.closeBtn
    Swag.require(not host.surfaceWnd.hitTestCaption(close.surfaceRect().center()))
    Swag.require(close.position.right() <= host.surfaceWnd.clientRect().right())

    var image  = host.render(ref host.surfaceWnd)
    let ground = host.theme.colors.wnd_Bk
    Swag.require(image.pixelColor(240, 4).argb == ground.argb)
    Swag.require(image.pixelColor(240, cast(s32, strip) + 8).argb == ground.argb)
}

// The view takes the whole body and the strip floats over it. Content reaching the top edge
// passes under the title and still drags the window there, a control set in the strip keeps its
// clicks, and a band that must keep clear of the chrome reads its inset.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 200)
    buildChromeWindow(ref host)

    let strip = host.theme.metrics.wnd_StripHeight
    Swag.require(host.root.position.y == 1 and host.root.position.height == 198)
    Swag.require(host.root.stripInset() == strip - 1)

    // A document continuing below the strip is content: the strip drags over it.
    with let document = Wnd.create!{Wnd}(ref host.root, {0, 0, 478, 198})
    {
        .focusPolicy = .Tab
    }

    Swag.require(host.surfaceWnd.hitTestCaption({240, 20}))
    Swag.require(not host.surfaceWnd.hitTestCaption({240, strip + 10}))
    Swag.require(document.stripInset() == strip - 1)

    // A button set in the strip is a control: it keeps its clicks, and the strip around it drags.
    let share = PushButton.create(ref host.root, "Share", {100, 10, 80, 32})
    Swag.require(not host.surfaceWnd.hitTestCaption({140, 26}))
    Swag.require(host.surfaceWnd.hitTestCaption({240, 26}))

    // A band laid below the strip has nothing to keep clear of.
    let band = Wnd.create!{Wnd}(ref host.root, {0, strip, 478, 40})
    Swag.require(band.stripInset() == 0)

    // The window buttons stay above the view, and over them nothing drags.
    let close = unwrap host.surfaceWnd.closeBtn
    Swag.require(host.surfaceWnd.windowAt(close.position.horzCenter(), close.position.vertCenter(), true) == close)

    share.destroy()
    band.destroy()
    host.pump()
}

// Under the strip, the view names its own ground: there, and only there, the window drags.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 200)
    buildChromeWindow(ref host)

    let strip = host.theme.metrics.wnd_StripHeight
    Swag.require(not host.surfaceWnd.hitTestCaption({40, strip + 40}))

    host.surfaceWnd.groundHitTest = func(pos: Math.Point)->bool => pos.x < 100
    Swag.require(host.surfaceWnd.hitTestCaption({40, strip + 40}))
    Swag.require(not host.surfaceWnd.hitTestCaption({240, strip + 40}))
    Swag.require(host.surfaceWnd.hitTestCaption({240, strip * 0.5}))

    // The window buttons never drag, whatever the view answers.
    host.surfaceWnd.groundHitTest = func(_: Math.Point)->bool => true
    let close = unwrap host.surfaceWnd.closeBtn
    Swag.require(not host.surfaceWnd.hitTestCaption(close.surfaceRect().center()))
}

// Taking the caption away, as full screen does, removes the strip and tells the view, even when
// its size does not change.
#test
{
    var resizes = 0
    var host: Testing.HeadlessHost
    host.setup(480, 200)
    buildChromeWindow(ref host)
    host.surface.updateFlags(remove: .Border)

    host.root.hookOnEvent = func|resizes = ref resizes|(_, evt)->bool
    {
        if evt is ResizeEvent
        {
            deref resizes += 1
        }

        return false
    }

    host.surface.updateFlags(remove: .LargeCaption)
    Swag.require(host.surfaceWnd.stripHeight() == 0)
    Swag.require(host.root.stripInset() == 0)
    Swag.require(resizes > 0)
    Swag.require(not host.surfaceWnd.hitTestCaption({240, 20}))

    host.surface.updateFlags(add: .LargeCaption)
    Swag.require(host.root.stripInset() == host.theme.metrics.wnd_StripHeight)
}

// A document that writes the title itself takes it out of the strip, and gives it back; the
// surface keeps it for the system either way.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 120)
    buildChromeWindow(ref host)
    let title = String.from(host.surfaceWnd.name.text)
    host.surfaceWnd.showTitle(false)
    Swag.require(host.surfaceWnd.titleHidden and host.surfaceWnd.name.text == title)
    host.surfaceWnd.showTitle(true)
    Swag.require(not host.surfaceWnd.titleHidden)
}

// A quiet icon button set in the strip, which takes no keyboard focus, keeps its clicks in every
// part of it, inside a layout as an application strip holds it, and with the body of the window
// set in by the margin its shadow is cast into.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 200)
    buildChromeWindow(ref host)

    let margin = 18.0
    host.surfaceWnd.setPosition(Math.Rectangle{margin, margin, 480 - 2 * margin, 200 - 2 * margin})
    host.surfaceWnd.applyLayout()

    let strip     = host.theme.metrics.wnd_StripHeight
    with let band = Wnd.create!{Wnd}(ref host.root, {0, 0, 440, strip - 1})
    {
        .dockStyle = .Float
    }

    with let layout = StackLayoutCtrl.create(band, .Left)
    {
        .backgroundStyle = .Transparent
    }

    with let button = IconButton.createQuiet(layout, menu: false)
    {
        .focusPolicy = .None
        .setQuietText("Capture")
    }

    let size = layout.itf.measureContent({})
    layout.setPosition(Math.Rectangle{100, Math.round((strip - 1 - size.y) * 0.5), size.x, size.y})
    layout.applyLayout()

    let rect = button.surfaceRect()
    Swag.require(rect.x > margin and rect.y > margin)
    Swag.require(not host.surfaceWnd.hitTestCaption({rect.x + 2, rect.y + 2}))
    Swag.require(not host.surfaceWnd.hitTestCaption(rect.center()))
    Swag.require(not host.surfaceWnd.hitTestCaption({rect.right() - 2, rect.bottom() - 2}))
    Swag.require(host.surfaceWnd.hitTestCaption({rect.right() + 40, rect.vertCenter()}))
}
