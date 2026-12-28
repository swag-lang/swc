#global private

using Core, Pixel

// Returns the x of the first text item of `box` whose text is `text`, with its right edge in `right`.
func itemOf(view: *HtmlView, id, text: string)->struct { x: f32, right: f32 }
{
    var result: #returntype
    let box = view.layout.constBox(view.boxOfNode(view.elementById(id)))
    for item in box.items where item.kind == .Text and view.layout.inlineText(item) == text
    {
        result.x     = item.x
        result.right = item.x + item.width
        return result
    }

    Swag.assert(false, text)
    return result
}

// A tab goes to the first stop of its ruler past the text before it, whatever the width of that text. A label that
// is wider than a stop moves it to the next stop, and past the last stop the default grid takes over.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 300)
    var source = String.from("<style>p { margin: 0; font-size: 16px; -swc-tab-stops: 100px, 250px; tab-size: 70px }</style>")
    source += "<p id='a'>ab\tFIRST</p><p id='b'>abcdefghijklmnopqr\tSECOND\tTHIRD</p>"
    source += "<p id='c'>ab\tFIRST\tSECOND\tGRID\tNEXT</p><p id='d'>\tLEAD</p>"
    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(600, 300)
    view.applyLayout()
    let origin = itemOf(view, "a", "ab").x
    Swag.require(Math.abs(itemOf(view, "a", "FIRST").x - origin - 100) < 1)
    Swag.require(Math.abs(itemOf(view, "d", "LEAD").x - origin - 100) < 1)

    // The label ends past 100 px and before 250 px, so the second value goes to 250 px, and the third past
    // the last stop to the next 70 px multiple.
    let wide = itemOf(view, "b", "abcdefghijklmnopqr")
    Swag.require(wide.right - origin > 100 and wide.right - origin < 250)
    Swag.require(Math.abs(itemOf(view, "b", "SECOND").x - origin - 250) < 1)
    Swag.require(Math.abs(itemOf(view, "b", "THIRD").x - origin - 350) < 1)

    // Each stop is used once and the grid continues past the last one, on multiples of 70 px: SECOND ends past
    // 280 px, so GRID goes to 350 px and NEXT, whose text before it ends before 420 px, to 420 px.
    Swag.require(Math.abs(itemOf(view, "c", "SECOND").x - origin - 250) < 1)
    Swag.require(itemOf(view, "c", "SECOND").right - origin > 280)
    Swag.require(Math.abs(itemOf(view, "c", "GRID").x - origin - 350) < 1)
    Swag.require(Math.abs(itemOf(view, "c", "NEXT").x - origin - 420) < 1)
}

// Right, center and decimal stops align the text after the tab on the stop.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 300)
    var source = String.from("<style>p { margin: 0; font-size: 16px }</style>")
    source += "<p id='r' style='-swc-tab-stops: 300px right'>Total\t1234.50</p>"
    source += "<p id='c' style='-swc-tab-stops: 300px center'>Mid\tCENTERED</p>"
    source += "<p id='d' style='-swc-tab-stops: 300px decimal'>Price\t12.5</p>"
    source += "<p id='e' style='-swc-tab-stops: 300px decimal'>Price\t1234.567</p>"
    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(600, 300)
    view.applyLayout()
    let origin = itemOf(view, "r", "Total").x
    let right  = itemOf(view, "r", "1234.50")
    Swag.require(Math.abs(right.right - origin - 300) < 1.5)
    let center = itemOf(view, "c", "CENTERED")
    Swag.require(Math.abs((center.x + center.right) * 0.5 - origin - 300) < 1.5)

    // The decimal separator, not the end, sits on the stop: both values leave the same room before it.
    let narrow = itemOf(view, "d", "12.5")
    let wide   = itemOf(view, "e", "1234.567")
    Swag.require(narrow.x > wide.x)
    Swag.require(narrow.right > 300 + origin)
}

// The ruler offsets from the content edge: a stop of the margin is reached from an indented block.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 300)
    var source = String.from("<style>p { margin: 0; font-size: 16px; tab-size: 100px }</style>")
    source += "<p id='a' style='margin-left: 40px; -swc-tab-origin: -40px'>ab\tONE\tTWO</p>"
    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(600, 300)
    view.applyLayout()
    let origin = itemOf(view, "a", "ab").x
    Swag.require(Math.abs(itemOf(view, "a", "ONE").x - origin - 60) < 1)
    Swag.require(Math.abs(itemOf(view, "a", "TWO").x - origin - 160) < 1)
}

// A stop carries the leader that fills the tab up to it, a stop of another kind leaves it empty, and a bar stop is not
// a tab position.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 300)
    var source = String.from("<style>p { margin: 0; font-size: 16px }</style>")
    source += "<p id='d' style='-swc-tab-stops: 200px bar, 300px right dot'>Entry\t12</p>"
    source += "<p id='h' style='-swc-tab-stops: 300px left hyphen'>Entry\tvalue</p>"
    source += "<p id='u' style='-swc-tab-stops: 300px left underscore'>Entry\tvalue</p>"
    source += "<p id='n' style='-swc-tab-stops: 300px left'>Entry\tvalue</p>"
    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(600, 300)
    view.applyLayout()
    var found   = 0
    let ids     = ["d", "h", "u", "n"]
    let leaders = [HtmlTabLeader.Dot, HtmlTabLeader.Hyphen, HtmlTabLeader.Underscore, HtmlTabLeader.None]
    for index in 4
    {
        let box = view.layout.constBox(view.boxOfNode(view.elementById(ids[index])))
        for item in box.items where item.kind == .Tab
        {
            Swag.require(item.leader == leaders[index])
            Swag.require(item.width > 100)
            found += 1
        }
    }

    // The bar at 200 px is no stop: the tab of the first paragraph goes to its right stop.
    let origin = itemOf(view, "d", "Entry").x
    Swag.require(found == 4)
    Swag.require(Math.abs(itemOf(view, "d", "12").right - origin - 300) < 1.5)
}
