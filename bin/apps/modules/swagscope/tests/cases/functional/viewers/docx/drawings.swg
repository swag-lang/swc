#global private

using Core, Gui, Viewers

// The text of an anchored rectangle is read once, from the branch that carries it, and the rectangle is drawn
// at its anchor with its fill opacity, its text insets and the paragraphs of its text box; the title keeps its text flow.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/anchored-text-box.docx"))
    let html     = document.html.toString()
    Swag.require(document.omittedImages == 0, html)
    Swag.require(not Utf8.contains(html, "FALLBACKTEXT"), html)

    // R1: behind the text, from the page's left edge, at a paragraph offset of -175895 EMU, 25 percent of #4472C4.
    Swag.require(Utf8.contains(html, "position:absolute;display:block;box-sizing:border-box;z-index:-1;width:600.00px;height:96.00px;left:0px;margin-top:-18.47px;background-color:rgba(68,114,196,0.25);padding:4.80px 9.60px 4.80px 9.60px;"), html)

    // The names of the text box's table are read once, at the table's indent, and the title stays in its paragraph.
    let first = Utf8.indexOf(html, "Alpha Institute (AI)")
    Swag.require(first < html.count, html)
    Swag.require(Utf8.indexOf(html, "Alpha Institute (AI)", first + 1) >= html.count, html)
    Swag.require(Utf8.contains(html, "<div style=\"margin-left:266.67px;\">"), html)
    Swag.require(Utf8.contains(html, "T1 Title over a translucent box behind it"), html)

    // R2: in front of the text, 48 px right of the margin, an outline, no insets and no fill opacity.
    Swag.require(Utf8.contains(html, "z-index:1;width:288.00px;height:67.00px;margin-left:48.00px;margin-top:0.00px;background-color:rgba(255,192,0,1.00);border:2.00px solid #C00000;padding:0.00px 0.00px 0.00px 0.00px;"), html)
    Swag.require(Utf8.contains(html, "Gamma Lab"), html)
    Swag.require(Utf8.contains(html, "Delta Group"), html)
}
