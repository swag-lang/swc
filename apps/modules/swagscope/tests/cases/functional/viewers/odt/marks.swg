#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// A picture marks the items of a list, and the tab after a wide label ends at a default stop
// (`odt/marks/marks.odt`, written by LibreOffice 24.2).
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/marks/marks.odt"))
    let html     = document.html
    let first    = Utf8.indexOf(html, "data:image/png;base64,")
    let lamp     = Utf8.indexOf(html, "Amber lamp")
    let second   = Utf8.indexOf(html, "data:image/png;base64,", lamp)
    Swag.require(first < lamp and lamp < second and second < Utf8.indexOf(html, "Amber flag"))
    Swag.require(not document.simplified)

    // The label starts 17 points before the margin of its text, and the first stop is 42.5 points after it.
    Swag.require(Utf8.contains(html, "min-width:59.5"), html)
}

// A frame anchored to a character starts below the lines that its offset passes, and those keep the full width.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/marks/marks.odt"))
    let html     = document.html
    let start    = Utf8.indexOf(html, "The caption sits")
    let frame    = Utf8.indexOf(html, "From the paragraph")
    Swag.require(start < frame and Utf8.indexOf(html, "float:right") < frame, html)
}
