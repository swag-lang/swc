#global private

using Core, Pixel, Viewers

// A saved table is drawn as a table: its cells keep their spans, fills and text, and its reading text is a table too
// (`odp/objects/objects.odp`, written by LibreOffice 24.2).
#test
{
    let deck = expect Odp.load(scopeTestFixturePath("odp/objects/objects.odp"))
    Swag.require(deck.slides.count == 4)
    let plain = ref deck.slides[0].shapes[0]
    Swag.require(plain.positioned and not plain.unsupported and not deck.slides[0].simplified)
    Swag.require(Utf8.contains(plain.html, "<table") and Utf8.contains(plain.html, "Region"), plain.html)

    let styled = ref deck.slides[1].shapes[0]
    Swag.require(styled.positioned and not styled.unsupported and not deck.slides[1].simplified)
    for part in ["colspan=\"4\"", "rowspan=\"2\"", "Quarterly plan", "31 000"]
    {
        Swag.require(Utf8.contains(styled.html, part), Format.toString("% in %", part, styled.html))
    }

    let reading = deck.slides[1].readingHtml()
    Swag.require(Utf8.contains(reading, "<table") and Utf8.contains(reading, "Ships first"), reading)
}

// A saved chart is drawn as a picture, and its values stay available in the reading text.
#test
{
    let deck = expect Odp.load(scopeTestFixturePath("odp/objects/objects.odp"))
    for page in 2 to 3
    {
        let slide = ref deck.slides[page]
        Swag.require(slide.shapes.count == 2 and not slide.simplified)
        for ref shape in slide.shapes
        {
            Swag.require(shape.positioned and
                         not shape.unsupported and
                         (Utf8.contains(shape.html, "data:image/png;base64,") or Utf8.contains(shape.html, "The pie stays")))
        }
    }

    let reading = deck.slides[2].readingHtml()
    Swag.require(Utf8.contains(reading, "Orders by quarter") and Utf8.contains(reading, "Trend"), reading)
}

// An outline takes the size, the color, the mark and the margins that its master page gives to each level
// (`odp/objects/outline.odp`, written by LibreOffice 24.2).
#test
{
    let deck = expect Odp.load(scopeTestFixturePath("odp/objects/outline.odp"))
    let html = deck.slides[0].shapes[1].html
    for part in ["color:#c0392b", "color:#202020", "color:#2e8b57", "color:#7a4fa3", "<i>", "margin-left:4.2857vw;text-indent:-3.2143vw"]
    {
        Swag.require(Utf8.contains(html, part), Format.toString("% in %", part, html))
    }

    let marks = Utf8.indexOf(html, "●")
    Swag.require(marks != Swag.U64.Max and Utf8.indexOf(html, "–") > marks and not Utf8.contains(html, "<li>"))

    let numbered = deck.slides[1].shapes[1].html
    var at       = 0_u64
    for label in ["1.", "Collect", "2.", "Label", "a)", "North", "b)", "South", "3.", "Write"]
    {
        let next = Utf8.indexOf(numbered, Format.toString(">%", label), at)
        Swag.require(next != Swag.U64.Max, Format.toString("% in %", label, numbered))
        at = next
    }

    // The larger of the spaces between two paragraphs applies, and the first paragraph starts at the top.
    let spaced = deck.slides[1].shapes[2].html
    Swag.require(Utf8.startsWith(spaced, "<p><span") and
                 Utf8.contains(spaced, "margin-top:2.1419vw") and
                 Utf8.contains(spaced, "line-height:1.8000"),
                 spaced)

    // The reading text keeps lists that assistive tools know.
    Swag.require(Utf8.contains(deck.slides[0].readingHtml(), "<li>"))
}
