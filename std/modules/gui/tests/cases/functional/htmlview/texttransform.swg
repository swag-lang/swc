#global private

using Core

private func renderedText(view: *HtmlView, id: string)->String
{
    var result: #returntype
    for item in view.layout.constBox(view.boxOfNode(view.elementById(id))).items where item.kind == .Text or item.kind == .Space
    {
        result += view.layout.inlineText(item)
    }

    return result
}

// Case is changed letter by letter, never byte by byte: accents, Greek and Cyrillic keep their
// words, and capitalizing touches only the first letter of each word.
#test
{
    var host: Testing.HeadlessHost
    let view = openHeadlessHtmlView(ref host, """

        <style>#upper { text-transform: uppercase } #lower { text-transform: lowercase }
        #title { text-transform: capitalize }</style>
        <p id="upper">déjà vu à Noël, ñandú, привет</p><p id="lower">ÉTÉ À ÅRHUS, ΑΒΓ</p>
        <p id="title">(élan) vital “à la” co&shy;operative mcDonald 3d</p>

        """, 600, 300)
    Swag.require(renderedText(view, "upper") == "DÉJÀ VU À NOËL, ÑANDÚ, ПРИВЕТ")
    Swag.require(renderedText(view, "lower") == "été à århus, αβγ")
    Swag.require(renderedText(view, "title") == "(Élan) Vital “À La” Cooperative McDonald 3d")
}

// A letter whose other case is spelled with another number of bytes keeps the search and the
// selection on whole runs instead of cutting a letter in two.
#test
{
    var host: Testing.HeadlessHost
    let view = openHeadlessHtmlView(ref host, "<p id='text' style='text-transform: uppercase'>ɐaı end</p>", 400, 200)
    let node = view.layout.constBox(view.boxOfNode(view.elementById("text"))).items[0].node
    Swag.require(not view.layout.constBox(view.boxOfNode(view.elementById("text"))).items[0].mapsSource())
    Swag.require(view.findText("end"))
    view.selAnchorNode   = node
    view.selAnchorOffset = 1
    view.selCaretNode    = node
    view.selCaretOffset  = 3
    Swag.require(view.selectedText() == "ⱯAI")
}

// The margins a browser gives a block are lengths of the size the author chose for it.
#test
{
    var host: Testing.HeadlessHost
    let view      = openHeadlessHtmlView(ref host, """

        <style>body { font-size: 10px } h1 { font-size: 1em } h2 { font-size: 2em; margin-top: 3px }
        #shorthand { font: 300%/1 serif } li { font-size: 5px }</style>
        <h1 id="same">Same</h1><h2 id="partial">Partial</h2><h3 id="shorthand">Shorthand</h3><h4 id="plain">Plain</h4>

        """, 400, 400)
    let same      = view.layout.styleOfNode(view.elementById("same"))
    let partial   = view.layout.styleOfNode(view.elementById("partial"))
    let shorthand = view.layout.styleOfNode(view.elementById("shorthand"))
    let plain     = view.layout.styleOfNode(view.elementById("plain"))
    Swag.require(same.fontSize == 10 and Math.abs(same.margin.top.value - 6.7) < 0.01)
    Swag.require(partial.fontSize == 20 and
                 partial.margin.top.value == 3 and
                 Math.abs(partial.margin.bottom.value - 16.6) < 0.01)
    Swag.require(shorthand.fontSize == 30 and Math.abs(shorthand.margin.top.value - 30) < 0.01)
    Swag.require(plain.fontSize == 10 and Math.abs(plain.margin.top.value - 13.3) < 0.01)
}
