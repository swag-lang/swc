#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel

// At 150% DPI, adding an independently converted width leaves the two tiles on
// opposite sides of a half-pixel rounding boundary at this scroll position.
#test
{
    var cpu: RenderCpu
    cpu.begin(18, 18)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    const Black: [4] u8 = [0, 0, 0, 255]
    let source  = Image.create(1, 1, .RGBA8, Black)
    var texture = renderer.addImage(source)
    defer renderer.removeTexture(ref texture)

    var painter: Painter
    painter.begin()
    painter.setContentScale(1.5)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.White))
    painter.setBlendingMode(.Copy)
    let origin = Math.Point{-5459, -5459}
    for row in [7168_f32, 8192_f32]
    {
        for column in [7168_f32, 8192_f32]
        {
            let rect = viewportTileDestination(ref painter, {column, row, 1024, 1024}, origin, {1.5, 1.5})
            painter.drawTexture(rect, texture)
        }
    }

    painter.end()
    expect renderer.draw(ref painter)
    let image = cpu.surfaceImage()
    for y in 18
    {
        for x in 18
        {
            Swag.require(image.pixelColor(x, y).argb == Argb.Black)
        }
    }
}

// The focus row can be rasterized before the rows above and below it.
#test
{
    let tiles: [7] Math.Rectangle = [
        {0, 0, 8, 8}, {8, 0, 8, 8}, {0, 8, 8, 8}, {8, 8, 8, 8},
        {0, 16, 8, 4}, {8, 16, 8, 4}, {24, 16, 8, 4}]
    let focus = Math.Point{9, 12}
    let row   = viewportPriorityRow(tiles, focus)
    Swag.require(row.first == 2 and row.end == 4)
    Swag.require(viewportTilePriority(tiles[3], focus) < viewportTilePriority(tiles[1], focus))

    let blocks = viewportTileBlocks(tiles)
    Swag.require(blocks.count == 2)
    Swag.require(blocks[0].first == 0 and blocks[0].end == 6 and blocks[0].bounds == Math.Rectangle{0, 0, 16, 20})
    Swag.require(blocks[1].first == 6 and blocks[1].end == 7 and blocks[1].bounds == tiles[6])

    let remaining: [5] Math.Rectangle = [tiles[0], tiles[1], tiles[4], tiles[5], tiles[6]]
    let separate = viewportTileBlocks(remaining)
    Swag.require(separate.count == 3)
    Swag.require(separate[0].bounds == Math.Rectangle{0, 0, 16, 8})
    Swag.require(separate[1].bounds == Math.Rectangle{0, 16, 16, 4})
    Swag.require(separate[2].bounds == tiles[6])
}
