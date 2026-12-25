#global private

using Core, Pixel

private func summaryTextPoint(view: *HtmlView, id: string, fraction = 0.5_f32)->Math.Point
{
    let node = view.document.childAt(view.elementById(id), 0)
    for box in view.layout.boxes
    {
        for ref item in box.items where item.node == node and item.visible and item.sourceEnd > item.sourceStart
        {
            return view.canvas.localToSurface(Math.Point{item.x + item.width * fraction, item.y + item.ascent * 0.5})
        }
    }

    Swag.require(false, "Missing disclosure test label")
    return {}
}

// A summary click toggles its details, including the open selector and the original text.
#test
{
    var host: Testing.HeadlessHost
    host.setup(520, 270)
    let view = HtmlView.createText(ref host.root, """

        <style>details[open] > summary { color: #b00000 }</style>
        <details id=details>
        <summary id=summary><strong id=label>Changelog</strong></summary>
        Hidden direct text<div id=note>Added in version 6.0.</div>
        <summary id=secondary>Additional summary</summary>
        </details>
        <details id=authored open>
        <summary><span id=already>First state is open</span></summary>
        <p>Another note.</p>
        </details>

        """)

    view.resize(520, 270)
    view.applyLayout()
    view.rebuild()
    let details   = view.elementById("details")
    let summary   = view.elementById("summary")
    let secondary = view.elementById("secondary")
    let authored  = view.elementById("authored")
    Swag.require(view.document.hasAttribute(authored, "open"))
    Swag.require(not view.document.hasAttribute(details, "open"))
    Swag.require(view.layout.styleOfNode(secondary).display == .None)
    Swag.require(not view.findText("Hidden direct text") and not view.findText("Added in version 6.0."))

    host.click(summaryTextPoint(view, "label"))
    Swag.require(view.document.hasAttribute(details, "open"))
    Swag.require(view.layout.styleOfNode(summary).color == Color.fromRgb(176, 0, 0))
    let box = view.layout.constBox(view.boxOfNode(summary))
    Swag.require(box.markerKind == .DisclosureOpen)
    Swag.require(view.layout.constBox(view.boxOfNode(secondary)).markerKind == .None)
    Swag.require(view.findText("Hidden direct text") and view.findText("Added in version 6.0."))

    view.resize(505, 270)
    view.applyLayout()
    view.rebuild()
    Swag.require(view.document.hasAttribute(details, "open"))
    host.click(summaryTextPoint(view, "label"))
    Swag.require(not view.document.hasAttribute(details, "open") and not view.findText("Added in version 6.0."))

    host.click(summaryTextPoint(view, "already"))
    Swag.require(not view.document.hasAttribute(authored, "open") and not view.findText("Another note."))
}

// Dragging to select text or clicking a link within a summary keeps its disclosure state.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 200)
    let view = HtmlView.createText(ref host.root, """

        <details id=details><summary><b id=label>Changelog</b> <a id=link href="#destination">Reference</a></summary>
        <p>Details for this release.</p></details>
        <p style="margin-top:450px;height:500px" id=destination>Destination</p>

        """)
    view.resize(480, 200)
    view.applyLayout()
    view.rebuild()
    let details = view.elementById("details")
    host.drag(summaryTextPoint(view, "label", 0.12), summaryTextPoint(view, "label", 0.88))
    Swag.require(view.hasSelection() and not view.document.hasAttribute(details, "open"))

    host.click(summaryTextPoint(view, "link"))
    Swag.require(view.scroll.scrollPosition().y > 100 and not view.document.hasAttribute(details, "open"))

    view.scroll.setScrollPos(0, 0)
    host.click(summaryTextPoint(view, "label"))
    Swag.require(view.document.hasAttribute(details, "open"))
}
