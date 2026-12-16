#global private

using Core, Gui, Viewers

// The master page's columns divide the text area by their relative widths, and an authored
// column break starts the next one.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/columns.odt"))
    let html     = document.html
    let second   = Utf8.indexOf(html, "width:25.000%;padding:0 7.087pt 0 14.173pt;")
    let third    = Utf8.indexOf(html, "width:24.999%;padding:0 0.000pt 0 7.087pt;")
    Swag.require(Utf8.contains(html, "display:flex;"))
    Swag.require(Utf8.contains(html, "width:50.001%;padding:0 14.173pt 0 0.000pt;"))
    Swag.require(Utf8.indexOf(html, "Heading one") < second and second < Utf8.indexOf(html, "Heading two"))
    Swag.require(Utf8.indexOf(html, "Second column 03") < third and third < Utf8.indexOf(html, "Heading three"))
    Swag.require(Utf8.indexOf(html, "First column 03") < second)
}

// Text that fills the last column of a page continues on the page that Writer saved the soft
// page break for, below a rule.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/columns.odt"))
    let html     = document.html
    let rule     = Utf8.indexOf(html, "<hr>")
    Swag.require(Utf8.indexOf(html, "Flow 16") < rule and rule < Utf8.indexOf(html, "Flow 17"))
    Swag.require(Utf8.indexOf(html, "<hr>", rule + 1) == Swag.U64.Max)
}

// A run-through frame covers its paragraph at the offsets the file records, ahead of the text.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/columns.odt"))
    let html     = document.html
    let overlay  = Utf8.indexOf(html, "position:absolute;left:14.173pt;top:7.087pt;")
    Swag.require(overlay != Swag.U64.Max)
    Swag.require(Utf8.indexOf(html, "Opening line") < overlay)
    Swag.require(overlay < Utf8.indexOf(html, "Covering label") and Utf8.indexOf(html, "Covering label") < Utf8.indexOf(html, "Heading one"))
}

// The text overflows from the first column of page two into the second without any saved break,
// so the page-anchored title sits above the paragraph that starts that second column.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/columns.odt"))
    let html     = document.html
    let title    = Utf8.indexOf(html, "Title of page two")
    Swag.require(title != Swag.U64.Max and Utf8.indexOf(html, "Title of page two", title + 1) == Swag.U64.Max)
    Swag.require(Utf8.indexOf(html, "Flow 36") < title and title < Utf8.indexOf(html, "Flow 37"))
    Swag.require(Utf8.indexOf(html, "Opening line") < Utf8.indexOf(html, "Heading one"))
    Swag.require(Utf8.contains(document.details(), "simplified"))
}

// Three columns and the covering heading label sit side by side on Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/columns.odt"), true, "viewer.odt.columns.paper", 1000, 780)
}
