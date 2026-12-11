#global if #command == Swag.CompilerCommand.Test
#global private

using Core

private func columnBox(view: *HtmlView, id: string)->Math.Rectangle
{
    return view.layout.constBox(view.boxOfNode(view.elementById(id))).rect
}

// IPython's four percentages sum to 100.1% after publication rounding.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 180)
    let view = HtmlView.createText(ref host.root, """
<style>body{margin:0}table{width:500px}</style>
<table><colgroup><col style="width:30.8%"><col style="width:23.1%"><col style="width:23.1%"><col style="width:23.1%"></colgroup>
<thead><tr><th id=a>Format</th><th id=b>REPL</th><th id=c>Notebook</th><th id=d>Qt Console</th></tr></thead>
<tbody><tr><td>_repr_javascript_</td><td>no</td><td>yes</td><td>no</td></tr></tbody></table>
""")
    view.resize(640, 180)
    view.applyLayout()
    view.rebuild()

    let a = columnBox(view, "a")
    let b = columnBox(view, "b")
    let c = columnBox(view, "c")
    let d = columnBox(view, "d")
    Swag.require(Math.abs(a.width - 154) < 1)
    Swag.require(Math.abs(b.width - 115.5) < 1 and
                 Math.abs(c.width - 115.5) < 1 and
                 Math.abs(d.width - 115.5) < 1)
    Swag.require(Math.abs(d.right() - a.x - 500) < 1)
}

// A group supplies widths to repeated columns. Their combined width is available to a spanning cell.
#test
{
    var host: Testing.HeadlessHost
    host.setup(580, 170)
    let view = HtmlView.createText(ref host.root, """
<style>body{margin:0}table{width:480px}</style>
<table><colgroup width="120"><col span="2"></colgroup><colgroup><col width="40" style="width:50%"></colgroup>
<tr><td id=a>A</td><td id=b>B</td><td id=c>C</td></tr>
<tr><td id=span colspan="2">Spanning cell</td><td id=d>D</td></tr></table>
""")
    view.resize(580, 170)
    view.applyLayout()
    view.rebuild()

    let a    = columnBox(view, "a")
    let b    = columnBox(view, "b")
    let c    = columnBox(view, "c")
    let span = columnBox(view, "span")
    let d    = columnBox(view, "d")
    Swag.require(a.width == 120 and b.width == 120 and c.width == 240)
    Swag.require(span.x == a.x and span.width == 240 and d.x == c.x and d.width == c.width)
}

// Intrinsic minima take precedence. Percentage columns leave surplus to automatic columns.
#test
{
    var host: Testing.HeadlessHost
    host.setup(520, 180)
    let view = HtmlView.createText(ref host.root, """
<style>body{margin:0}table{width:400px}</style>
<table><colgroup><col style="width:20%"><col style="width:20%"><col></colgroup>
<tr><td id=a>an_unbreakable_column_name</td><td id=b>B</td><td id=c>C</td></tr></table>
<table><colgroup span="2" style="width:25%"></colgroup><colgroup><col></colgroup>
<tr><td id=d>D</td><td id=e>E</td><td id=f>F</td></tr></table>
""")
    view.resize(520, 180)
    view.applyLayout()
    view.rebuild()

    let a = columnBox(view, "a")
    let b = columnBox(view, "b")
    let c = columnBox(view, "c")
    Swag.require(a.width > 140 and Math.abs(b.width - 80) < 1)
    Swag.require(Math.abs(c.right() - a.x - 400) < 1)
    Swag.require(columnBox(view, "d").width == 100 and
                 columnBox(view, "e").width == 100 and
                 columnBox(view, "f").width == 200)
}
