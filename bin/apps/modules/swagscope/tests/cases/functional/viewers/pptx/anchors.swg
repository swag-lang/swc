#global private

using Core, Viewers

// Text boxes and shapes read their authored anchor, and an explicit fill or outline wins over the shape style.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/text-anchor.pptx"))
    Swag.require(deck.slides.count == 3)
    let page = ref deck.slides[2]
    Swag.require(page.shapes.count == 7)
    for column in 3
    {
        let box   = ref page.shapes[column * 2]
        let shape = ref page.shapes[column * 2 + 1]
        Swag.require(box.centered == (column == 1) and box.bottomed == (column == 2))
        Swag.require(shape.centered == (column == 1) and shape.bottomed == (column == 2))

        // The explicit fills replace the theme's accent from the shape style, and the outline stays off.
        Swag.require(shape.fill != "4F81BD" and shape.line.isEmpty())
    }

    Swag.require(page.shapes[1].fill == "7A4FA3" and
                 page.shapes[3].fill == "D8A21F" and
                 page.shapes[5].fill == "2A9DA3")
    Swag.require(not page.shapes[6].centered and not page.shapes[6].bottomed)
}

// Placeholders take the anchor of their layout and master.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/text-anchor.pptx"))
    for slide in 2
    {
        Swag.require(deck.slides[slide].shapes[0].centered)
        Swag.require(not deck.slides[slide].shapes[1].centered and not deck.slides[slide].shapes[1].bottomed)
    }
}
