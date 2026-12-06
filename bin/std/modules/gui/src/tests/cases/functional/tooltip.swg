#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

// A tip holding one short line is exactly as large as that line, and shows nothing else.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 200)

    let btn = PushButton.create(ref host.root, "Refresh", {20, 20, 100, 30})
    let lbl = showTip(btn, "Refresh")

    let tip = unwrap host.app.toolTip.current
    assertPassiveAndFits(tip, lbl)

    // Nothing was dropped, so no line budget was needed and the text is intact.
    Swag.require(lbl.maxLines == 0)
    Swag.require(lbl.text() == "Refresh")

    // One line of text, plus the tip's own inset, and no room spent on anything else.
    let metrics = host.root.themeMetrics()
    let line    = lbl.font().regular!.height
    Swag.require(tip.position.height <= Math.ceil(line + metrics.toolTip_Padding.y + metrics.toolTip_Padding.w))
}

// A tip longer than the width cap wraps instead of growing, and still holds all of its text.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 300)

    let btn = PushButton.create(ref host.root, "Library", {20, 20, 100, 30})
    let lbl = showTip(btn, "Afficher la bibliothèque de captures et retrouver les images enregistrées pendant la session")

    let tip = unwrap host.app.toolTip.current
    assertPassiveAndFits(tip, lbl)

    // Wrapped, not cut: several lines tall, and no budget was imposed.
    let line = lbl.font().regular!.height
    Swag.require(tip.position.height > line * 1.5)
    Swag.require(lbl.maxLines == 0)
}

// A tip taller than the height cap stops there and marks its last line, rather than scrolling.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 400)

    let long = longAnnotation()
    let btn  = PushButton.create(ref host.root, "Help", {20, 20, 100, 30})
    let lbl  = showTip(btn, long.toString())

    let tip = unwrap host.app.toolTip.current
    assertPassiveAndFits(tip, lbl)

    // The height cap bit, so the label carries the line budget that produces the ellipsis.
    let metrics = host.root.themeMetrics()
    Swag.require(lbl.maxLines > 1)
    Swag.require(tip.position.height > metrics.toolTip_MaxHeight - lbl.font().regular!.height)
}

// A window smaller than the theme's caps bounds the tip too, rather than shoving it back inside.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 110)

    let long = longAnnotation()
    let btn  = PushButton.create(ref host.root, "Help", {10, 10, 60, 24})
    let lbl  = showTip(btn, long.toString())

    assertPassiveAndFits(unwrap host.app.toolTip.current, lbl)
}

var g_LinkOwner: maybe *Wnd
var g_LinkText:  String

// A tip carrying a link is reachable, keeps its markup colors, and says which owner it came from.
#test
{
    var host: Testing.HeadlessHost
    host.setup(460, 220)

    let btn = PushButton.create(ref host.root, "Docs", {20, 20, 100, 30})
    let lbl = showMarkupTip(btn, "Read <b>the guide</b> at <a>swag-lang.org</a> for the rest")

    assertPassiveAndFits(unwrap host.app.toolTip.current, lbl)
    Swag.require(lbl.name.hasUrl)

    // The palette survived. A tip that painted its text with one explicit color would collapse
    // the link, the three markup slots and the plain ink into the same value.
    let colors = lbl.themeColors()
    Swag.require(colors.label_Text == colors.toolTip_Text)
    Swag.require(colors.url_Text == colors.toolTip_Link)
    Swag.require(colors.richColor1 == colors.toolTip_Rich1)
    Swag.require(colors.url_Text != colors.label_Text)

    // The pointer may rest on it, which is what makes the link clickable; leaving ends it.
    host.app.toolTip.pointerMoved(btn, lbl)
    Swag.require(host.app.toolTip.current != null)
    host.app.toolTip.pointerMoved(lbl, ref host.root)
    Swag.require(host.app.toolTip.current == null)

    host.app.toolTip.sigLinkActivated += func(owner, link)
    {
        g_LinkOwner = owner
        g_LinkText  = link
    }

    let again = showMarkupTip(btn, "Read <a>swag-lang.org</a>")
    again.sigLinkActivated.call(again, "swag-lang.org")
    Swag.require(g_LinkOwner == btn)
    Swag.require(g_LinkText == "swag-lang.org")
}

// A tip with nothing to click stays out of the way: the pointer reaching it ends it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 200)

    let btn = PushButton.create(ref host.root, "Refresh", {20, 20, 100, 30})
    let lbl = showTip(btn, "Refresh")

    Swag.require(not lbl.name.hasUrl)
    host.app.toolTip.pointerMoved(btn, lbl)
    Swag.require(host.app.toolTip.current == null)
}

// A tip belongs to its application, so one left open cannot reach the next application.
//
// The state used to be held per process, and a test that ended with a tip on screen handed a live
// window — parented to a surface that had just gone — to whatever ran next. Neither host here
// tears its tip down on purpose; the second one must still start empty.
#test
{
    var first: Testing.HeadlessHost
    first.setup(420, 200)
    let btn = PushButton.create(ref first.root, "Refresh", {20, 20, 100, 30})
    discard showTip(btn, "Refresh")
    Swag.require(first.app.toolTip.current != null)
    first.shutdown()

    var second: Testing.HeadlessHost
    second.setup(420, 200)
    Swag.require(second.app.toolTip.current == null)
    Swag.require(second.app.toolTip.pending == null)
}

// A window destroyed while its tip is still waiting on its delay takes the request with it, and a
// window destroyed under its visible tip takes the tip: neither outlives the window it annotates.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 200)
    defer host.shutdown()

    let stop = PushButton.create(ref host.root, "Stop", {20, 20, 100, 30})
    ToolTip.show(stop, stop.localToSurface(Math.Point{10, 10}), "Stop recording")
    Swag.require(host.app.toolTip.pending != null)
    stop.destroy()
    host.pump()
    Swag.require(host.app.toolTip.pending == null)
    host.app.toolTip.update(1)
    Swag.require(host.app.toolTip.current == null)

    let pause = PushButton.create(ref host.root, "Pause", {20, 20, 100, 30})
    ToolTip.show(pause, pause.localToSurface(Math.Point{10, 10}), "Pause recording", 0_s)
    Swag.require(host.app.toolTip.current != null)
    pause.destroy()
    host.pump()
    Swag.require(host.app.toolTip.current == null and host.app.toolTip.currentOwner == null)
}
