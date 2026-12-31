#global #[Swag.StrictSafety]
#global private

using Core, Gui, Gui.Testing, Viewers

// Searches continue forward from the last match, so checks follow the document order.
// Loads a fixture into a view wide enough for its page and returns the host that owns it.
func tabView(host: *Testing.HeadlessHost, fileName: string)->*HtmlView
{
    let document = expect Docx.Document.load(scopeTestFixturePath(fileName))
    host.setup(1000, 1400)
    let view = HtmlView.createText(ref host.root, document.html)
    view.resize(1000, 1400)
    view.applyLayout()
    return view
}

func boundsOf(view: *HtmlView, text: string)->Math.Rectangle
{
    Swag.require(view.findText(text), text)
    var result: #returntype
    Swag.require(view.searchMatchRect(ref result), text)
    return result
}

// The text margin of the page body: every stop is measured from there.
func marginOf(view: *HtmlView, firstText: string)->f32 => boundsOf(view, firstText).x

func near(value, expected: f32, tolerance = 2.0_f32)->bool => Math.abs(value - expected) <= tolerance

// A tab that reaches an explicit left stop puts the text after it at that stop, whatever the width of the label.
// A stop from the style or past an indent applies, a cleared stop does not, and a tab past the last stop goes to
// the next position of the default grid (709 twips, 35.45 pt, without a settings part).
#test
{
    var host: Testing.HeadlessHost
    let view   = tabView(ref host, "docx/tab-stops.docx")
    let margin = marginOf(view, "TABCAPTION")
    Swag.require(near(boundsOf(view, "TAB1A").x - margin, 207.93))
    Swag.require(near(boundsOf(view, "TAB1B").x - margin, 207.93))

    // Two stops: the second value starts at the second stop, 6000 twips from the margin.
    Swag.require(near(boundsOf(view, "TAB1C").x - margin, 207.93))
    Swag.require(near(boundsOf(view, "TAB1D").x - margin, 400))
    Swag.require(near(boundsOf(view, "TAB1F").x - margin, 400))

    // The stop is measured from the text margin, not the paragraph indent, and a leading tab has an empty segment.
    Swag.require(near(boundsOf(view, "TAB2A").x - margin, 207.93))
    Swag.require(near(boundsOf(view, "TAB3A").x - margin, 207.93))

    // A stop of the paragraph style applies, and a `clear` stop replaces it.
    Swag.require(near(boundsOf(view, "TAB4A").x - margin, 133.33))
    Swag.require(near(boundsOf(view, "TAB4B").x - margin, 266.67))

    // Past the last explicit stop the default grid takes over: TAB5A ends past 5 x 709 twips, so TAB5B takes the sixth.
    Swag.require(near(boundsOf(view, "TAB5A").x - margin, 207.93))
    Swag.require(near(boundsOf(view, "TAB5B").x - margin, 283.6))
}

// A label wider than its stop moves the value to the next stop, then the default grid (1000 twips in the settings
// part) takes over past the last stop. Hanging indents stop at the indent, and the grid counts from the margin.
#test
{
    var host: Testing.HeadlessHost
    let view   = tabView(ref host, "docx/tab-alignment.docx")
    let margin = marginOf(view, "TABALIGN")

    // The label ends past the 1440-twip stop, so the value goes to the grid at 5000 twips (333.33 px) as Writer does.
    Swag.require(near(boundsOf(view, "WIDE1A").x - margin, 333.33))
    Swag.require(near(boundsOf(view, "WIDE2A").x - margin, 333.33))
    Swag.require(near(boundsOf(view, "WIDE2B").x - margin, 400))

    // Without a stop the grid runs from the margin; with one, it starts past the last stop: E2 is at 1440 twips,
    // PAST on the next grid line.
    Swag.require(near(boundsOf(view, "D2").x - margin, 66.67))
    Swag.require(near(boundsOf(view, "D3").x - margin, 133.33))
    Swag.require(near(boundsOf(view, "D4").x - margin, 200))
    Swag.require(near(boundsOf(view, "D5").x - margin, 133.33))
    Swag.require(near(boundsOf(view, "E2").x - margin, 96))
    Swag.require(near(boundsOf(view, "PAST").x - margin, 133.33))

    // The first tab of a hanging indent stops at the indent, even before a later explicit stop.
    Swag.require(near(boundsOf(view, "Hanging text").x - margin, 96))
    Swag.require(near(boundsOf(view, "Hanging with").x - margin, 96))

    // The grid counts from the margin, not from the 720-twip indent.
    Swag.require(near(boundsOf(view, "IND1").x - margin, 200))
    Swag.require(near(boundsOf(view, "IND2").x - margin, 266.67))
    Swag.require(near(boundsOf(view, "IND3").x - margin, 333.33))
}

// Right and center stops end and center the text after the tab on the stop, a decimal stop puts the separator on it.
#test
{
    var host: Testing.HeadlessHost
    let view   = tabView(ref host, "docx/tab-alignment.docx")
    let margin = marginOf(view, "TABALIGN")
    Swag.require(near(boundsOf(view, "1234.50").right() - margin, 333.33))
    Swag.require(near(boundsOf(view, "9.5").right() - margin, 333.33))
    Swag.require(near(boundsOf(view, "MID").horzCenter() - margin, 266.67))
    Swag.require(near(boundsOf(view, "END").right() - margin, 533.33))
    Swag.require(near(boundsOf(view, "58").right() - margin, 266.67))
    Swag.require(near(boundsOf(view, "7731").right() - margin, 266.67))
    Swag.require(near(boundsOf(view, "905").right() - margin, 266.67))
}

// The label and the text after the tab share a baseline: a label is not an inline block any more.
#test
{
    var host: Testing.HeadlessHost
    let view  = tabView(ref host, "docx/tab-stops.docx")
    let label = boundsOf(view, "Jahrgang:")
    let value = boundsOf(view, "TAB1A")
    Swag.require(Math.abs(label.bottom() - value.bottom()) < 0.5)
    Swag.require(Math.abs(label.y - value.y) < 0.5)
}

// A stop keeps the leader that fills its tab (dot, hyphen or underscore), whatever the kind of the stop, in
// headings, list paragraphs, header and footer paragraphs and notes; a bar stop is a rule on every line and
// not a tab position (`docx/tab-leaders.docx`, whose tab positions LibreOffice 24.2 places within 2 px).
#test
{
    var host: Testing.HeadlessHost
    let view   = tabView(ref host, "docx/tab-leaders.docx")
    let margin = marginOf(view, "Chapter one")
    Swag.require(near(boundsOf(view, "p12").right() - margin, 600))
    Swag.require(near(boundsOf(view, "p128").right() - margin, 600))
    Swag.require(near(boundsOf(view, "Value after hyphens").x - margin, 266.67))
    Swag.require(near(boundsOf(view, "end of the line").x - margin, 333.33))

    // The bar at 3000 twips is no stop: the tab goes to the left stop at 4000 twips.
    Swag.require(near(boundsOf(view, "Bar two").x - margin, 266.67))

    // The list item's stop measures from the text margin.
    Swag.require(near(boundsOf(view, "list value").x - margin, 288))

    // The header's center and right stops, the footer's right stop and the note's left stop.
    Swag.require(near(boundsOf(view, "Center").horzCenter() - margin, 312))
    Swag.require(near(boundsOf(view, "Right").right() - margin, 624))
    Swag.require(near(boundsOf(view, "F7").right() - margin, 624))
    Swag.require(near(boundsOf(view, "text after the tab").x - margin, 133.33))
}

// The leaders and the bar reach the engine as parts of the ruler, and the heading takes the ruler of its style.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/tab-leaders.docx"))
    let html     = document.html
    Swag.require(Utf8.contains(html, "-swc-tab-stops:450.00pt right dot;"), html)
    Swag.require(Utf8.contains(html, "-swc-tab-stops:200.00pt left hyphen;"), html)
    Swag.require(Utf8.contains(html, "-swc-tab-stops:250.00pt left underscore;"), html)
    Swag.require(Utf8.contains(html, "-swc-tab-stops:150.00pt bar,200.00pt left;"), html)
    Swag.require(Utf8.contains(html, "-swc-tab-stops:150.00pt left dot;"), html)
    Swag.require(Utf8.contains(html, "-swc-tab-stops:216.00pt left dot;"), html)
    Swag.require(Utf8.contains(html, "-swc-tab-stops:100.00pt left hyphen;"), html)
    Swag.require(Utf8.contains(html, "-swc-tab-stops:468.00pt right underscore;"), html)
}
