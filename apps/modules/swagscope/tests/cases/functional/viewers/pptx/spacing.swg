#global private

using Core, Viewers

// Paragraph spacing and line spacing reach the slide canvas, from the paragraph and from the master.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/paragraph-spacing.pptx"))
    Swag.require(deck.slides.count == 6 and deck.width == 1280)

    // 24 pt of space above is 32 px of a 1280 px slide; the first paragraph never takes it.
    let direct = deck.slides[0].canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(direct, "<p style=\"padding-top:2.5000vw;\"><span style=\"font-size:1.8750vw;\">Before 24pt B</span></p>"))
    Swag.require(Utf8.contains(direct, "<p><span style=\"font-size:1.8750vw;\">Before 24pt A</span></p>"))
    Swag.require(Utf8.contains(direct, "padding-bottom:2.5000vw;\"><span style=\"font-size:1.8750vw;\">After 24pt C</span></p>"))

    // A percentage is a share of the font size: 100 percent of 18 pt is 24 px.
    Swag.require(Utf8.contains(direct, "padding-bottom:1.8750vw;\"><span style=\"font-size:1.8750vw;\">After 100 percent</span></p>"))

    // Line spacing is a multiple of the line height, or an absolute length measured against the font size.
    let lines = deck.slides[1].canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(lines, "line-height:1.8000;"))
    Swag.require(Utf8.contains(lines, "line-height:1.3333;"))
    Swag.require(Utf8.contains(lines, "line-height:2.0000;") and Utf8.contains(lines, "line-height:0.8400;"))
    Swag.require(Utf8.contains(lines, "line-height:1.0000;"))

    // An empty paragraph keeps the size of its paragraph mark.
    Swag.require(Utf8.contains(lines, "<p style=\"font-size:3.3333vw;\">&nbsp;</p>"))

    // The master's body style spaces the placeholder text; the text view keeps its own rhythm.
    let inherited = deck.slides[5].canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(inherited, "padding-top:"))
    let reading = deck.slides[5].readingHtml()
    Swag.require(not Utf8.contains(reading, "padding-top:") and not Utf8.contains(reading, "line-height:"))
}

// The paragraphs of a table cell are spaced on the canvas like those of a shape, and not in the text view.
#test
{
    let deck  = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/paragraph-spacing.pptx"))
    let table = deck.slides[4].canvasHtml(deck.width, deck.height)

    // 12 pt is 16 px of a 1280 px slide: none above the first paragraph of a cell or below its last.
    Swag.require(Utf8.contains(table, "<p><span style=\"font-size:1.4583vw;\">Before 12pt</span></p><p style=\"padding-top:1.2500vw;\">"), table)
    Swag.require(Utf8.contains(table, "<p style=\"padding-bottom:1.2500vw;\"><span style=\"font-size:1.4583vw;\">After 12pt</span></p><p>"), table)
    Swag.require(Utf8.contains(table, "<p style=\"line-height:2.4000;\"><span style=\"font-size:1.4583vw;\">Line 200 pct</span></p>"), table)

    let reading = deck.slides[4].readingHtml()
    Swag.require(not Utf8.contains(reading, "padding-top:") and not Utf8.contains(reading, "line-height:"), reading)
}
