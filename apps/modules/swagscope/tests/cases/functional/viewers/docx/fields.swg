#global #[Swag.StrictSafety]
#global private

using Core, Gui, Gui.Testing, Viewers

// Fields keep the result Word saved and never act on their instruction: a date, a page number and an include
// field show their cached text, a cross-reference with the `\h` switch links to its bookmark, a field without a
// saved result says so, and the details name that omission.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/fields.docx"))
    let html     = document.html.toString()
    var page     = String.from(html)
    page.replace("style=\"font-size:11.0pt;font-family:'Liberation Sans';font-weight:normal;font-style:normal;\"", "class=\"r\"")
    func has(page, text: String)->bool => Utf8.contains(page.toString(), text.toString())

    for text in ["FLDDATE 1 January 2020", "FLDPAGE 7", "FLDPAGES 12", "FLDTOCPAGE 3", "FLDINERT cached value", "FLDNEST2"]
    {
        Swag.require(Utf8.contains(html, text), text)
    }

    for text in ["secret", "INCLUDETEXT", "NUMPAGES", "PAGEREF", "FLDNEST1"]
    {
        Swag.require(not Utf8.contains(html, text), text)
    }

    // A cross-reference link wraps the saved result, and the page reference of a contents line keeps the link of its
    // hyperlink instead of opening a second one.
    Swag.require(has(page, "<a href=\"#docx-bookmark-_Ref100\"><span class=\"r\">FLDREF Target heading</span><span class=\"r\"></span></a>"), page)
    Swag.require(Utf8.contains(html, "<a href=\"#docx-bookmark-_Ref100\"><span"), html)
    Swag.require(not Utf8.contains(html, "<a href=\"#docx-bookmark-_Ref100\"><a"), html)

    // An AUTHOR field that has no saved result is named.
    Swag.require(Utf8.contains(html, "[Field result not saved]"), html)
    Swag.require(Utf8.contains(document.details(), "some fields have no saved result"), document.details())

    // A content control that shows its placeholder draws it gray, and one that holds a value does not.
    Swag.require(Utf8.contains(html, "color:#808080;"), html)
    let placeholder = Utf8.indexOf(html, "SDTPLACEHOLDER")
    let gray        = Utf8.lastIndexOf(html[0 until placeholder], "color:#808080;")
    Swag.require(gray != Swag.U64.Max and placeholder - gray < 200, html)
    let drop = Utf8.indexOf(html, "SDTDROP")
    Swag.require(Utf8.lastIndexOf(html[0 until drop], "color:#808080;") == gray, html)
}
