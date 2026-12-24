#global internal

using Swag, Core

// Paints one clipped rectangle per kind of transition the clip state cache must notice.
func paintClipStateTransitionScene(painter: *Painter)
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

// Requires bit-identical coordinates.
func requireSamePoint(actual, expected: Math.Vector2)
{
    Swag.require(cast #bit (u32, actual.x) == cast #bit (u32, expected.x))
    Swag.require(cast #bit (u32, actual.y) == cast #bit (u32, expected.y))
}

// Describes a texture no renderer owns, for tests that only inspect the recorded commands.
func makeTestTexture(handle: u64, w, h: s32)->Texture
{
    var result: #returntype
    result.attach(cast(TextureHandle, handle), .BGRA8, w, h)
    return result
}
