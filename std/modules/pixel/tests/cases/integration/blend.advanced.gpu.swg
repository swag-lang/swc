#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

const CompositeModes: [19] BlendingMode = [
    .Multiply, .Screen, .Overlay, .Darken, .Lighten, .ColorDodge, .ColorBurn, .HardLight,
    .SoftLight, .Difference, .Exclusion, .Hue, .Saturation, .Color, .Luminosity, .Sub, .SubDst, .Min, .DstIn]
const CompositeWidth  = 19 * 8
const CompositeHeight = 24

func blendModeScene(renderer: IRenderer)->Image
{
    var target = renderer.createRenderTarget(CompositeWidth, CompositeHeight)
    defer renderer.deleteRenderTarget(ref target)
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Zero)

    const Opaque      = Color.fromArgb(255_u8, 64_u8, 128_u8, 192_u8)
    const Translucent = Color.fromArgb(140_u8, 32_u8, 70_u8, 100_u8)
    const Source      = Color.fromArgb(128_u8, 192_u8, 64_u8, 128_u8)
    const Overlay     = Color.fromArgb(170_u8, 66_u8, 155_u8, 45_u8)
    for mode, index in CompositeModes
    {
        let x = cast(f32, index * 8)
        painter.setColorMaskFull()
        painter.setBlendingMode(.Copy)
        painter.fillRect(x, 0, 8, 8, Opaque)
        painter.fillRect(x, 8, 8, 16, Translucent)
        painter.setBlendingMode(mode)
        painter.fillRect(x + 1, 1, 6, 14, Source)
        painter.fillRect(x + 2, 4, 4, 14, Overlay)

        // If alpha is disabled, the low stored alpha does not reduce the backdrop color.
        painter.setColorMaskColor()
        painter.fillRect(x + 1, 19, 6, 4, Source)
    }

    painter.setColorMask(true, false, true, true)
    painter.setBlendingMode(.Screen)
    painter.startClippingRegion()
    painter.fillRect({0, 0, CompositeWidth, CompositeHeight}, Argb.White)
    painter.setClippingRegionMode(.Clear)
    painter.fillRect({35, 18, 30, 5}, Argb.White)
    painter.endClippingRegion()
    painter.fillRect({4, 19, CompositeWidth - 8, 3}, Overlay)
    painter.resetClippingRegion()
    painter.unbindRenderTarget()
    painter.end()

    var current = BlendingMode.Copy
    var sawOverlappingBatch = false
    for command in painter.commandBuffer
    {
        if command.op is .SetBlendingMode
        {
            current = command.blendingMode.mode
        }
        else if command.op is .DrawTriangles and
                current.usesAdvancedBlending() and
                command.drawTriangles.count == 12
        {
            sawOverlappingBatch = true
        }
    }

    Swag.require(sawOverlappingBatch, "the layer must blend multiple primitives from the same batch in sequence")
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, CompositeWidth, CompositeHeight)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    assertVulkanSceneParity(ref blendModeScene, "blend.programmable.cpu-vulkan", CompositeWidth, CompositeHeight, {maxChannelDelta: 2})
}
