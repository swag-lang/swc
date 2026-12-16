#global private

using Core, Gui, Gui.Testing, Viewers

// A tab that reaches an explicit left stop gives the text before it the width up to that stop, so values align
// whatever the width of their labels. A stop from the style or past an indent applies and a cleared stop does not.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/tab-stops.docx"))
    var html     = String.from(document.html)
    html.replace("style=\"font-size:11.0pt;font-family:'Liberation Sans';font-weight:normal;font-style:normal;\"", "class=\"r\"")

    // A segment is the runs before a tab, which end with the run that holds the tab itself.
    func segment(width, label: string)->String
    {
        return Format.toString("<span style=\"display:inline-block;text-indent:0;min-width:%pt;\"><span class=\"r\">%</span><span class=\"r\"></span></span>",
                               width,
                               label)
    }

    func has(page, text: String)->bool => Utf8.contains(page.toString(), text.toString())

    Swag.require(has(html, Format.toString("%<span class=\"r\">TAB1A</span>", segment("155.95", "Jahrgang:"))), html)
    Swag.require(has(html, Format.toString("%<span class=\"r\">TAB1B</span>", segment("155.95", "Betreuer/in:"))), html)

    // Two stops: the second value starts where the second stop is, counted from the first one.
    var ort = segment("155.95", "Ort:")
    ort     += segment("144.05", "TAB1C")
    ort     += "<span class=\"r\">TAB1D</span>"
    Swag.require(has(html, ort), html)
    var datum = segment("155.95", "Datum und Zeit:")
    datum     += segment("144.05", "TAB1E")
    datum     += "<span class=\"r\">TAB1F</span>"
    Swag.require(has(html, datum), html)

    // The stop is measured from the text margin, not the paragraph indent, and a leading tab has an empty segment.
    Swag.require(has(html, Format.toString("%<span class=\"r\">TAB2A</span>", segment("119.95", "Indented 720:"))), html)
    Swag.require(Utf8.contains(html.toString(), "min-width:155.95pt;\"><span class=\"r\"></span></span><span class=\"r\">TAB3A"), html)

    // A stop of the paragraph style applies, and a `clear` stop replaces it.
    Swag.require(has(html, Format.toString("%<span class=\"r\">TAB4A</span>", segment("100.00", "Style stop:"))), html)
    Swag.require(has(html, Format.toString("%<span class=\"r\">TAB4B</span>", segment("200.00", "Cleared:"))), html)

    // Past the last explicit stop a tab keeps the fixed space.
    Swag.require(Utf8.contains(html.toString(), "TAB5A</span><span class=\"r\"></span>&emsp;<span class=\"r\">TAB5B"), html)
}
