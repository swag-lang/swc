#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    let image = renderCpu(ref renderSvgParityScene)
    assertImage(image, RenderSvgWidth, RenderSvgHeight, .BGRA8)

    // Outside every shape, and inside the hole of the last path: transparent, and white.
    let white = Color.fromArgb(0_u8, 255_u8, 255_u8, 255_u8)
    assertPixel(image, 2, 2, white)
    assertPixel(image, 27, 48, white)

    // Flat interiors: the rounded rect, the ring around the hole, and the stroke of the
    // path that has no fill at all.
    assertSvgPixel(ref image, 16, 16, Color.fromArgb(255_u8, 0x2E_u8, 0x86_u8, 0xDE_u8))
    assertSvgPixel(ref image, 14, 41, Color.fromArgb(255_u8, 0x06_u8, 0xD6_u8, 0xA0_u8))
    assertSvgPixel(ref image, 70, 8, Color.fromArgb(255_u8, 0xFF_u8, 0xD1_u8, 0x66_u8))

    // The half-transparent circle over the rounded rect resolves to a blend of the two,
    // opaque because the rect below it is.
    let blended = image.pixelColor(38, 24)
    Swag.require(blended.a == 255)
    Swag.require(blended.r > 0x2E and blended.r < 0xEF)
    Swag.require(blended.b > 0x6F and blended.b < 0xDE)
}

#test
{
    var expected = Image.create(2, 1, .BGRA8)
    expected.clear()
    var actual = expected

    let pixels = actual.pixels.storage()
    pixels[2] = 4
    Testing.assertImagesNear(ref expected, ref actual, "render.parity.tolerance.delta", {maxChannelDelta: 4})

    pixels[2] = 255
    Testing.assertImagesNear(ref expected, ref actual, "render.parity.tolerance.outlier", {maxDifferentPixels: 1})
}

#test
{
    var storage: Array!{u8}
    let picture = makeRenderPlanarPicture(ref storage)
    let image   = renderCpu(ref renderPlanarParityScene)
    assertPlanarCornersUpright(ref image, ref picture)
}

#test
{
    let expected = renderCpu(ref renderClipRegionParityScene)
    let blue     = Color.fromArgb(Argb.DodgerBlue)
    let white    = Color.fromArgb(Argb.White)
    Swag.require(expected.pixelColor(144, 64) == blue)
    Swag.require(expected.pixelColor(48, 64) != blue and expected.pixelColor(48, 64) != white)
    Swag.require(expected.pixelColor(96, 8) == white)

    // The circle's edge, where it runs diagonally, is a ramp rather than a staircase.
    Swag.require(hasSoftEdge(ref expected, 172, 36, blue))
}

#test
{
    let expected = renderCpu(ref renderOpaqueBackdropParityScene)
    for idx in ArtisticBlendModes.count
    {
        let x       = cast(s32, idx) * 12 + 6
        let scratch = expected.pixelColor(x, 12)
        let opaque  = expected.pixelColor(x, 36)
        Swag.require(Math.abs(cast(s32, scratch.r) - cast(s32, opaque.r)) <= 1)
        Swag.require(Math.abs(cast(s32, scratch.g) - cast(s32, opaque.g)) <= 1)
        Swag.require(Math.abs(cast(s32, scratch.b) - cast(s32, opaque.b)) <= 1)
    }
}

#test
{
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()
    let font   = makeRenderParityFont(renderer, 40, .Msdf)
    var target = renderer.createRenderTarget(RenderTextWidth, RenderTextHeight)
    defer renderer.deleteRenderTarget(ref target)

    var effect: TextEffect
    effect.outlineColor = Color.fromArgb(Argb.Zero)
    effect.glowColor    = Color.fromArgb(150_u8, Argb.Gold)
    effect.glowInner    = 0.04
    effect.glowOuter    = 0.42
    effect.glowPower    = 1.4
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.drawString(12, 82, "Outline + glow", font, Color.fromArgb(Argb.Zero), effect)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)

    let image = renderer.readRenderTarget(ref target, 0, 0, RenderTextWidth, RenderTextHeight)
    var fractional: u32
    for y in image.height
    {
        for x in image.width
        {
            let color = image.pixelColor(x, y)
            if color.a == 0
            {
                continue
            }

            Swag.require(color.r == effect.glowColor.r and
                         color.g == effect.glowColor.g and
                         color.b == effect.glowColor.b)
            Swag.require(color.a <= effect.glowColor.a)
            if color.a < effect.glowColor.a
            {
                fractional += 1
            }
        }
    }

    Swag.require(fractional != 0)
}
