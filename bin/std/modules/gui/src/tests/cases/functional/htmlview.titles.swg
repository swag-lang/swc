#global if #command == Swag.CompilerCommand.Test
#global private

using Core

private func titledTextPoint(view: *HtmlView, id: string)->Math.Point
{
    let element = view.elementById(id)
    let node    = view.document.childAt(element, 0)
    let box     = view.layout.constBox(view.boxOfNode(element))
    for ref item in box.items where item.node == node and item.visible
    {
        return view.canvas.localToSurface(Math.Point{item.x + item.width * 0.5, item.y + item.ascent * 0.5})
    }

    Swag.require(false, "The target text is missing from the tooltip fixture")
    return {}
}

// Titled HTML elements use the toolkit's delay and literal text, even when the pointer is on a child.
#test
{
    var host: Testing.HeadlessHost
    host.setup(660, 240)
    let view = HtmlView.createText(ref host.root, """
<p><span title="Inherited &lt;b&gt;"><b id=first>Alpha</b>
<a href="#below" title="Link advisory"><code id=link>Gamma</code></a>
<em title=""><span id=quiet>Beta</span></em></span></p>
<div id=below style="height:600px">More text</div>
""")
    view.resize(500, 240)
    view.applyLayout()
    view.rebuild()

    let tip   = ref host.app.toolTip
    let first = titledTextPoint(view, "first")
    let link  = titledTextPoint(view, "link")
    let quiet = titledTextPoint(view, "quiet")
    host.moveMouse(first)
    tip.update(0.25)
    Swag.require(tip.current == null and tip.pending != null)
    tip.update(0.30)
    let firstTip = unwrap tip.current
    let label    = assume cast(*Label, firstTip.view)
    Swag.require(tip.currentOwner == view.canvas and label.text() == "Inherited <b>")
    Swag.require(not label.name.hasUrl)

    host.moveMouse(link)
    Swag.require(tip.current == null and tip.pending != null)
    tip.update(0.6)
    Swag.require(tip.current != null)
    let linkTip = tip.current
    Swag.require((assume cast(*Label, linkTip.view)).text() == "Link advisory")
    Swag.require(view.linkAt(view.painter().nodeAt(view.canvas.surfaceToLocal(link))) == "#below")

    host.moveMouse(quiet)
    tip.update(0.6)
    Swag.require(tip.current == null and tip.pending == null)

    host.moveMouse(first)
    tip.update(0.6)
    Swag.require(tip.current != null)
    host.moveMouse({620, 170})
    Swag.require(tip.current == null and tip.pending == null)

    host.moveMouse(first)
    Swag.require(tip.pending != null)
    view.scroll.setScrollPos(0, 100)
    tip.update(0.6)
    Swag.require(tip.current == null and tip.pending == null)
}
