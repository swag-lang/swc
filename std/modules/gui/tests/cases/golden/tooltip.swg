#global private

using Swag, Core, Pixel

// The history label that exposed the clipping bug keeps one physical pixel beyond its measured
// run at fractional DPI, so the accented final glyph cannot land on the half-open clip edge.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 200, 1.5)

    let btn = PushButton.create(ref host.root, "Files", {20, 20, 100, 30})
    let lbl = showTip(btn, "Fichiers à côté de celui-ci")
    let tip = unwrap host.app.toolTip.current
    assertPassiveAndFits(tip, lbl)

    Swag.require(lbl.maxLines == 0)

    let rendered = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref rendered, "tooltip.history-fractional")
}

// The shapes a tip can take, rendered.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(460, 320)

    let btn = PushButton.create(ref host.root, "Library", {20, 20, 100, 30})

    discard showTip(btn, "Refresh")
    let short = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref short, "tooltip.short")

    discard showTip(btn, "Afficher la bibliothèque de captures et retrouver les images enregistrées pendant la session")
    let wrapped = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref wrapped, "tooltip.wrapped")

    let long = longAnnotation()
    discard showTip(btn, long.toString())
    let truncated = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref truncated, "tooltip.truncated")

    discard showMarkupTip(btn, "Read <b>the guide</b> at <a>swag-lang.org</a>, or ask on <span class=\"p1\">Discord</span>")
    let rich = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref rich, "tooltip.rich")
}

// A tip draws the shortcut of its action after the words, and the other keys it teaches under them.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(460, 240)

    let btn = PushButton.create(ref host.root, "Library", {20, 20, 100, 30})
    ToolTip.show(btn, {40, 40}, "Full screen", 0_s, "Ctrl Shift F11")
    let shortcut = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref shortcut, "tooltip.shortcut")

    btn.addToolTipHint("W A S D, Left Up Down Right", "move")
    btn.addToolTipHint("Shift Page Up", "look around")
    ToolTip.show(btn, {40, 40}, "Reset the camera", 0_s, "R", btn.toolTipHints.toSlice())
    let hints = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref hints, "tooltip.hints")
}
