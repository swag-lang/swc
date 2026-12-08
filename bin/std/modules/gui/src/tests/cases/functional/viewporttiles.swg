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
    let source = Image.create(1, 1, .RGBA8, Black)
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
