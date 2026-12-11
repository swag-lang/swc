#global if #command == Swag.CompilerCommand.Test
#global private

using Core

private func openVisibility(host: *Testing.HeadlessHost, source: string)->*HtmlView
{
    host.setup(480, 240)
    let view = HtmlView.createText(ref host.root, source)
    view.resize(480, 240)
    view.applyLayout()
    view.rebuild()
    return view
}

private func pointOnRun(view: *HtmlView, block, text: string)->Math.Point
{
    let box = view.layout.constBox(view.boxOfNode(view.elementById(block)))
    for item in box.items where item.kind == .Text and view.layout.inlineText(item) == text
    {
        return {Math.floor(item.x + item.width * 0.5), Math.floor(item.y + item.ascent * 0.5)}
    }

    Swag.require(false, "Missing text run in the visibility fixture")
    return {}
}

// Texinfo's heading pattern changes paint and hit targets without reflow, and the link still scrolls to its fragment.
#test
{
    var host: Testing.HeadlessHost
    let view    = openVisibility(ref host, """
<style>
<!--
body{margin:0}h2{margin:12px 0}
a.copiable-link{visibility:hidden;text-decoration:none;line-height:0em}
span:hover a.copiable-link{visibility:visible;font-size:150px}
-->
</style>
<h2 id=heading><span>Heading<a class=copiable-link href=#destination>&para;</a></span></h2>
<div style="height:400px"></div><h2 id=destination>Destination</h2><div style="height:300px"></div>
""")
    let trigger = pointOnRun(view, "heading", "Heading")
    let glyph   = pointOnRun(view, "heading", "¶")
    let rest    = host.render(view)
    Swag.require(not view.linkAt(view.painter().nodeAt(glyph)).count)

    var rebuilt = 0
    view.sigDocumentChanged += func|counter = ref rebuilt|(_) { deref counter += 1 }
    host.moveMouse(trigger)
    let shown = host.render(view)
    Swag.require(view.linkAt(view.painter().nodeAt(glyph)) == "#destination")
    Swag.require(pointOnRun(view, "heading", "¶") == glyph and rebuilt == 0)
    Swag.require(not Slice.equals(rest.pixels.toSlice(), shown.pixels.toSlice()))

    host.moveMouse({400, 150})
    let hidden = host.render(view)
    Swag.require(not view.linkAt(view.painter().nodeAt(glyph)).count)
    Swag.require(Slice.equals(rest.pixels.toSlice(), hidden.pixels.toSlice()))

    host.moveMouse(glyph)
    Swag.require(view.linkAt(view.painter().nodeAt(glyph)) == "#destination")
    host.click(glyph)
    let destination = view.layout.constBox(view.boxOfNode(view.elementById("destination")))
    Swag.require(Math.abs(destination.rect.y - view.scroll.scrollPosition().y) <= 1)
}

// Visibility follows the cascade and inheritance even when its source is a hover selector.
#test
{
    var host: Testing.HeadlessHost
    let view        = openVisibility(ref host, """
<style>
body{margin:0}
.hide{visibility:hidden}
#pulse:hover{visibility:hidden}
#pulse:hover .strong{visibility:visible!important}
#pulse:hover .weak{visibility:visible}
#restore{visibility:visible}
</style>
<div id=pulse>Trigger
  <a id=normal href=#pulse>Inherited</a>
  <a id=weak class="hide weak" href=#pulse style="visibility:hidden">Weak</a>
  <a id=strong class="hide strong" href=#pulse style="visibility:hidden">Strong</a>
</div>
<div class=hide><a id=restore href=#pulse>Restored</a></div>
""")
    let inherited   = pointOnRun(view, "pulse", "Inherited")
    let weakPoint   = pointOnRun(view, "pulse", "Weak")
    let strongPoint = pointOnRun(view, "pulse", "Strong")
    Swag.require(view.linkAt(view.painter().nodeAt(inherited)) == "#pulse")
    discard view.setHovered(view.elementById("pulse"))
    let painter = view.painter()
    Swag.require(not view.linkAt(painter.nodeAt(inherited)).count)
    Swag.require(not view.linkAt(painter.nodeAt(weakPoint)).count)
    Swag.require(view.linkAt(painter.nodeAt(strongPoint)) == "#pulse")
    Swag.require(painter.styleVisible(view.layout.styleOfNode(view.elementById("restore"))))
}
