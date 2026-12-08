#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

private func paintClipStateTransitionScene(painter: *Painter)
{
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)

    painter.pushState()
    painter.setClippingRect({2, 2, 10, 8})
    painter.fillRect({0, 0, 48, 32}, Argb.Red)
    painter.popState()
    painter.fillRect({0, 0, 1, 1}, Argb.Blue)

    painter.setClippingRect({16, 2, 12, 8})
    painter.fillRect({0, 0, 48, 32}, Argb.Green)
    painter.pushState()
    painter.translateTransform(0.25, 0)
    painter.popState()
    painter.fillRect({17, 3, 2, 2}, Argb.Yellow)

    painter.setClippingRect({28, 16, 8, 8})
    painter.fillRect({0, 0, 48, 32}, Argb.White)
    painter.pushState()
    painter.resetClippingRect()
    painter.popState()
    painter.fillRect({29, 17, 2, 2}, Argb.Cyan)

    painter.setClippingRect({36, 16, 8, 8})
    var layer: Layer
    layer.begin(painter, {width: 8, height: 8})
    painter.fillRect({0, 0, 8, 8}, Argb.Magenta)
    layer.end()
    var draw: LayerDrawInfo
    draw.dstRect = {36, 16, 8, 8}
    layer.draw(draw)
    painter.resetClippingRect()
}

private func hashClipStateImage(image: *Image)->u64
{
    var hash = 14695981039346656037_u64
    for y in image.height
    {
        for x in image.width
        {
            hash = (hash ^ cast(u64, image.pixelColor(cast(s32, x), cast(s32, y)).argb)) * #wrap 1099511628211_u64
        }
    }

    return hash
}

#[Swag.TestTag("functional.pixel.clip.state.parity")]
#test
{
    var cpu: RenderCpu
    cpu.begin(48, 32)
    let renderer: IRenderer = ref cpu
    var painter = Painter.create(renderer)
    painter.begin()
    paintClipStateTransitionScene(ref painter)
    painter.end()
    expect renderer.draw(ref painter)
    renderer.end()
    var image = cpu.surfaceImage()
    Swag.require(image.isValid())
    Swag.require(image.pixelColor(0, 0) == Color.fromArgb(Argb.Blue))
    Swag.require(image.pixelColor(2, 2) == Color.fromArgb(Argb.Red))
    Swag.require(image.pixelColor(16, 2) == Color.fromArgb(Argb.Green))
    Swag.require(image.pixelColor(17, 3) == Color.fromArgb(Argb.Yellow))
    Swag.require(image.pixelColor(28, 16) == Color.fromArgb(Argb.White))
    Swag.require(image.pixelColor(29, 17) == Color.fromArgb(Argb.Cyan))
    Swag.require(image.pixelColor(35, 16) == Color.fromArgb(Argb.White))
    Swag.require(image.pixelColor(36, 16) == Color.fromArgb(Argb.Magenta))
    Swag.require(image.pixelColor(43, 23) == Color.fromArgb(Argb.Magenta))
    Swag.require(image.pixelColor(44, 16) == Color.fromArgb(Argb.Black))
    Swag.require(hashClipStateImage(ref image) == 5481338247412532058_u64)
}
