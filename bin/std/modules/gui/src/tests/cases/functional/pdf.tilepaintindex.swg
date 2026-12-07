#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Pdf

// Tile queries merge the shared and local marks in document order, with texture slots from
// the original page. Marks crossing an edge belong to both tiles, even if a run is unmeasured.
#test
{
    var page = Page.create(1200, 800)
    let art  = Image.create(4, 4, .BGRA8)
    page.addText("Shared first", 20, 20, 16)
    page.addImage(art, 250, 20, 20, 20)
    page.itemAt(1).refreshPaintBounds()
    page.addText("Clipped", 410, 20, 16)
    let clipped = page.itemAt(2)
    clipped.hasClip = true
    clipped.clip    = {400, 10, 100, 40}
    page.addImage(art, 620, 20, 20, 20)
    page.itemAt(3).refreshPaintBounds()
    page.addText("Shared last", 90, 20, 16)

    var fonts: RenderFontCache
    var index: TilePaintIndex
    index.build(ref page, ref fonts, {1200, 800}, 1, 1, 256)

    var left = index.selection(0, 0)
    Swag.require(left.count() == 3)
    Swag.require(left.take().index == 0)
    Swag.require(left.take().index == 1)
    Swag.require(left.take().index == 4)

    var middle = index.selection(1, 0)
    Swag.require(middle.count() == 4)
    Swag.require(middle.take().index == 0)
    Swag.require(middle.take().textureSlot == 0)
    Swag.require(middle.take().index == 2)
    Swag.require(middle.take().index == 4)

    var right = index.selection(2, 0)
    Swag.require(right.count() == 3)
    Swag.require(right.take().index == 0)
    let image = right.take()
    Swag.require(image.index == 3 and image.textureSlot == 1)
    Swag.require(right.take().index == 4)
}
