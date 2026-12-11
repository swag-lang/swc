#global if #command == Swag.CompilerCommand.Test
#global private

using Core

private func openFlexMargins(host: *Testing.HeadlessHost, source: string)->*HtmlView
{
    host.setup(520, 300)
    let view = HtmlView.createText(ref host.root, source)
    view.resize(520, 300)
    view.applyLayout()
    view.rebuild()
    return view
}

private func marginBox(view: *HtmlView, id: string)->*const HtmlBox
{
    return view.layout.constBox(view.boxOfNode(view.elementById(id)))
}

// The sidebar layout used by Sphinx reserves space in the article and brings a later flex
// item back into that space with a negative percentage margin.
#test
{
    var host: Testing.HeadlessHost
    let view    = openFlexMargins(ref host, """
<style>
body{margin:0}
.document{display:flex;width:400px}
#page{width:100%}#article{height:30px;margin-left:25%}
#side{width:25%;height:30px;margin-left:-100%}
</style>
<div class=document><div id=page><div id=article>Article</div></div><div id=side>Contents</div></div>
""")
    let page    = marginBox(view, "page").rect
    let article = marginBox(view, "article").rect
    let side    = marginBox(view, "side").rect
    Swag.require(page.width == 400 and article.width == 300 and side.width == 100)
    Swag.require(side.x == page.x and side.right() == article.x and article.right() == page.right())
    Swag.require(side.y == article.y)
}

// Fixed margins count before flexible sizing and auto margins take any space left afterwards.
#test
{
    var host: Testing.HeadlessHost
    let view    = openFlexMargins(ref host, """
<style>
body{margin:0}.row{display:flex;width:400px;column-gap:10px}
#mark{width:60px;margin-left:10%;margin-right:5%;height:10px}
#actions{width:80px;margin-left:auto;margin-right:10%;height:10px}
#grow{width:300px}#fixed{width:100px;margin:0 10%;height:10px}
#fill{flex:1 1 0;margin:0 5% 0 -5%;padding-left:5%;height:10px}
#shrink{width:300px;column-gap:0}#shrink>div{width:150px;height:10px}
#left{margin-right:10%}
</style>
<div id=nav class=row><div id=mark></div><div id=actions></div></div>
<div id=grow class=row><div id=fixed></div><div id=fill></div></div>
<div id=shrink class=row><div id=left></div><div id=right></div></div>
""")
    let nav     = marginBox(view, "nav").rect
    let mark    = marginBox(view, "mark").rect
    let actions = marginBox(view, "actions").rect
    Swag.require(mark.x - nav.x == 40 and mark.width == 60)
    Swag.require(actions.x - nav.x == 280 and nav.right() - actions.right() == 40)

    let grow  = marginBox(view, "grow").rect
    let fixed = marginBox(view, "fixed").rect
    let fill  = marginBox(view, "fill")
    Swag.require(fixed.x - grow.x == 30 and fixed.width == 100)
    Swag.require(fill.rect.x - grow.x == 155 and fill.rect.width == 130)
    Swag.require(fill.content.x - fill.rect.x == 15)

    let left  = marginBox(view, "left").rect
    let right = marginBox(view, "right").rect
    Swag.require(left.width == 135 and right.width == 135 and right.x - left.right() == 30)
}

// A positive margin can cause a line break and a negative one can keep a pair on one line.
#test
{
    var host: Testing.HeadlessHost
    let view = openFlexMargins(ref host, """
<style>
body{margin:0}.row{display:flex;flex-wrap:wrap;width:300px;gap:10px}
.row>div{height:10px;flex-shrink:0}
#positive>div{width:130px}#a{margin-right:15%}
#negative>div{width:180px}#d{margin-left:-35%}
</style>
<div id=positive class=row><div id=a></div><div id=b></div></div>
<div id=negative class=row><div id=c></div><div id=d></div></div>
""")
    let a    = marginBox(view, "a").rect
    let b    = marginBox(view, "b").rect
    let c    = marginBox(view, "c").rect
    let d    = marginBox(view, "d").rect
    Swag.require(a.x == b.x and b.y == a.bottom() + 10)
    Swag.require(c.y == d.y and d.x - c.x == 85 and d.right() - c.x == 265)
}
