#global private

using Core

// The baseline of the first text item of the box named `id`, which an inline block holds in document coordinates.
func baselineOf(view: *HtmlView, id: string)->f32
{
    let box = view.layout.constBox(view.boxOfNode(view.elementById(id)))
    for item in box.items where item.kind == .Text
    {
        return item.y + item.ascent
    }

    Swag.assert(false, id)
    return 0
}

// An inline block stands on the baseline of its last line, padding, nested blocks and margins included, and one that
// clips its content or has no text stands on its bottom margin edge.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 500)
    var source = String.from("<style>body, p, div { margin: 0; font-size: 20px } b { display: inline-block; font-weight: normal }</style>")
    source += "<p id='p1'>text<b id='b1'>label</b></p>"
    source += "<p id='p2'>text<b id='b2' style='padding: 3px 0 12px; margin-bottom: 5px'>label</b></p>"
    source += "<div id='p3'>text<b><div>first</div><div id='b3'>last</div></b></div>"
    source += "<p id='p4'>text<b id='b4' style='overflow: hidden'>label</b></p>"
    source += "<p id='p5'>text<b id='b5' style='width: 9px; height: 30px; margin-bottom: 4px'></b></p>"
    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(600, 500)
    view.applyLayout()
    for number in 1 to 3
    {
        let text  = baselineOf(view, Format.toString("p%", number))
        let label = baselineOf(view, Format.toString("b%", number))
        Swag.require(Math.abs(text - label) < 0.01, Format.toString("% % %", number, text, label))
    }

    Swag.require(baselineOf(view, "p4") > baselineOf(view, "b4") + 2)
    let bare = view.layout.constBox(view.boxOfNode(view.elementById("b5"))).rect
    Swag.require(Math.abs(bare.bottom() + 4 - baselineOf(view, "p5")) < 0.01)

    // The part of the label below the baseline still counts in the height of the line.
    let line  = view.layout.constBox(view.boxOfNode(view.elementById("p2"))).lines[0]
    let label = view.layout.constBox(view.boxOfNode(view.elementById("b2"))).rect
    Swag.require(line.top <= label.y + 0.01 and label.bottom() + 5 <= line.top + line.height + 0.01)
}
