#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// Large one-to-one texture blends keep exact pixels after an integer model translation.
#[Swag.TestTag("stress")]
#test
{
    const Size = 1024
    var source = Image.create(Size, Size, .BGRA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel = source.pixels.storage() + cast(u64, y * source.rowStride + x * 4)
            pixel[0] = cast(u8, (x * 13 + y * 7) & 255)
            pixel[1] = cast(u8, (x * 5 + y * 19) & 255)
            pixel[2] = cast(u8, (x * 23 + y * 3) & 255)
            pixel[3] = cast(u8, (x * 17 + y * 29) & 255)
        }
    }

    var renderer: RenderCpu
    renderer.begin(Size + 2, Size)
    let render: IRenderer = ref renderer
    var texture = render.addImage(source)
    defer render.removeTexture(ref texture)
    defer render.end()

    var images: [2] Image
    for index in images.count
    {
        var painter = Painter.create(render)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromArgb(255_u8, 31_u8, 47_u8, 59_u8))
        painter.setColorMaskColor()
        painter.setInterpolationMode(.Pixel)
        if index == 0
        {
            painter.translateTransform(1, 0)
            painter.drawTexture({0, 0, Size, Size}, texture)
        }
        else
        {
            painter.drawTexture({1, 0, Size, Size}, texture)
        }

        painter.end()
        expect render.draw(ref painter)
        images[index] = renderer.surfaceImage()
    }

    for y in Size
    {
        for x in Size + 2
        {
            Swag.require(images[0].pixelColor(x, y) == images[1].pixelColor(x, y))
        }
    }
}
