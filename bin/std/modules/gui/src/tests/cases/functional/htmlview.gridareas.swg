#global if #command == Swag.CompilerCommand.Test
#global private

using Core

private func openGrid(host: *Testing.HeadlessHost, source: string)->*HtmlView
{
    host.setup(500, 300)
    let view = HtmlView.createText(ref host.root, source)
    view.resize(500, 300)
    view.applyLayout()
    view.rebuild()
    return view
}

private func gridRect(view: *HtmlView, id: string)->Math.Rectangle
{
    return view.layout.constBox(view.boxOfNode(view.elementById(id))).rect
}

// A full-width lead and a spanning sidebar use their named areas regardless of source order.
#test
{
    var host: Testing.HeadlessHost
    let view  = openGrid(ref host, """
<style>
body{margin:0}
#grid{display:grid;width:500px;column-gap:10px;row-gap:5px;
  grid-template-areas:'lead lead' 'title bar' 'meta bar';
  grid-template-columns:minmax(105px,1fr) minmax(0,max-content);
  grid-template-rows:minmax(25px,min-content) min-content min-content}
#lead{grid-area:lead;height:10px}#title{grid-area:title;height:20px}
#meta{grid-area:meta;height:10px}#bar{grid-area:bar;width:70px;height:12px}
</style>
<div id=grid><div id=meta></div><div id=bar></div><div id=lead></div><div id=title></div></div>
""")
    let lead  = gridRect(view, "lead")
    let title = gridRect(view, "title")
    let meta  = gridRect(view, "meta")
    let bar   = gridRect(view, "bar")
    Swag.require(lead.width == 500 and title.width == 420 and title.y == lead.y + 30)
    Swag.require(title.x == lead.x and meta.x == lead.x and meta.y == title.bottom() + 5)
    Swag.require(bar.x == title.right() + 10 and bar.y == title.y and bar.right() == lead.right())
    Swag.require(gridRect(view, "grid").bottom() == meta.bottom())
}

// Anonymous cells use the first available positions after reserving the named areas.
#test
{
    var host: Testing.HeadlessHost
    let view = openGrid(ref host, """
<style>
body{margin:0}
#grid{display:grid;grid-template-columns:30px 40px 50px;grid-template-areas:'one.. .' '. two two';gap:4px}
#grid>div{height:10px} #one{grid-area:one} #two{grid-area:two}
</style>
<div id=grid><div id=a></div><div id=b></div><div id=c></div><div id=one></div><div id=two></div></div>
""")
    let one  = gridRect(view, "one")
    let two  = gridRect(view, "two")
    let a    = gridRect(view, "a")
    let b    = gridRect(view, "b")
    let c    = gridRect(view, "c")
    Swag.require(a.x == one.right() + 4 and b.x == a.right() + 4 and a.y == b.y and b.y == one.y)
    Swag.require(c.x == one.x and c.y == one.bottom() + 4 and two.x == a.x and two.y == c.y)
    Swag.require(two.width == a.width + b.width + 4)
}

// Invalid declarations leave a valid area in the cascade or use ordinary source-order layout.
#test
{
    var host: Testing.HeadlessHost
    let view = openGrid(ref host, """
<style>
body{margin:0}
.grid{display:grid;grid-template-columns:30px 40px}
#good{grid-template-areas:'b a';grid-template-areas:'a b' 'b a'}
#bad{grid-template-areas:'b a' 'a'}
.grid>div{height:10px}.a{grid-area:a}.b{grid-area:b}
</style>
<div id=good class=grid><div id=a class=a></div><div id=b class=b></div></div>
<div id=bad class=grid><div id=c class=a></div><div id=d class=b></div></div>
""")
    Swag.require(gridRect(view, "a").x == gridRect(view, "b").right())
    Swag.require(gridRect(view, "d").x == gridRect(view, "c").right())
}
