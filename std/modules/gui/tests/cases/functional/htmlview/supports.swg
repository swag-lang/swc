#global private

using Core, Pixel

// `@supports` guards an improvement over a fallback, so only what is really laid out may pass.
#test
{
    let cases: [16] struct { condition: string, holds: bool } = [
        {"(display: grid)",                                  true},
        {"(display: ruby)",                                  false},
        {"not (display: ruby)",                              true},
        {"not (display: grid)",                              false},
        {"(display: flex) and (position: sticky)",           true},
        {"(display: flex) and (backdrop-filter: blur(4px))", false},
        {"(backdrop-filter: none) or (display: flex)",       true},
        {"((display: grid) and (not (display: ruby)))",      true},
        {"(grid-template-columns: subgrid)",                 false},
        {"(color: rgb(1 2 3)) and (width: calc(1px + 1%))",  true},
        {"(color: notacolor)",                               false},
        {"(--anything: 1)",                                  true},
        {"selector(a > b)",                                  true},
        {"selector(p::first-letter)",                        false},
        {"font-tech(color-COLRv1)",                          false},
        {"(display: grid",                                   true}]
    for sample in cases
    {
        var sheet: HtmlStyleSheet
        Swag.require(sheet.supports(sample.condition) == sample.holds, sample.condition)
    }

    var sheet: HtmlStyleSheet
    Swag.require(not sheet.supports("") and not sheet.supports("nonsense"))
    var nested: String
    for _ in 5000
    {
        nested += "("
    }

    Swag.require(not sheet.supports(nested.toString()))
}

// The fallback of a sheet survives the branches written for other engines.
#test
{
    var host: Testing.HeadlessHost
    let view = openHeadlessHtmlView(ref host, """

        <style>
        #box, #container, #scope { width: 40px }
        @supports (display: grid) { #box { width: 80px } }
        @supports (width: 1cqw) or (anchor-name: --a) { #box { width: 160px } }
        @container (min-width: 1px) { #container { width: 99px } }
        @scope (main) { #scope { width: 99px } }
        </style><div id="box"></div><div id="container"></div><div id="scope"></div>

        """, 400, 200)
    func width(view: *HtmlView, id: string)->f32 => view.layout.constBox(view.boxOfNode(view.elementById(id))).content.width
    Swag.require(width(view, "box") == 80)
    Swag.require(width(view, "container") == 40 and width(view, "scope") == 40)
}
