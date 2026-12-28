#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

// Odd on both axes: a pixel centre then never maps exactly onto a texel boundary, whatever the
// size the picture is drawn at. Different samplers can resolve that tie differently, so a scene that
// contains one compares two arbitrary choices instead of two samplers.
const ScaledPictureWidth          = 47
const ScaledPictureHeight         = 31
internal const ScaledTargetWidth  = 160
internal const ScaledTargetHeight = 112

// The scales a viewer really draws a picture at: far and slightly below its own size, slightly
// and far above it, never a whole ratio. A whole ratio hides a sampler that rounds its
// footprint, because every destination pixel then lands on the same place of a texel.
internal const PictureScales: [5] f32 = [0.37, 0.75, 1.3, 2.7, 3.2]

// Returns the level of a picture made to expose a sampler: a one-pixel checker, a ramp, hard
// blocks and thin rules, so a wrong filter footprint or a shifted texel centre changes whole
// shapes rather than a rounding step.
func scaledPictureLevel(x, y: s32)->u8
{
    if x < 12
    {
        return (x + y) & 1 ? 235_u8 : 20_u8
    }

    if x < 24
    {
        return cast(u8, 20 + y * 7)
    }

    if x < 36
    {
        return (x / 4 + y / 4) & 1 ? 200_u8 : 40_u8
    }

    return y % 5 == 0 or x % 6 == 0 ? 245_u8 : 30_u8
}

func makeScaledPicture()->Image
{
    var result = Image.create(ScaledPictureWidth, ScaledPictureHeight, .BGRA8)
    for y in result.height
    {
        for x in result.width
        {
            let level = scaledPictureLevel(x, y)
            let pixel = result.pixels.storage() + cast(u64, ((result.height - y - 1) * result.rowStride + x * 4))
            pixel[0] = level
            pixel[1] = cast(u8, 255 - level)
            pixel[2] = cast(u8, (x * 5))
            pixel[3] = 255
        }
    }

    return result
}

// Draws one texture at `scale` of its size, the way an image view lays a picture out.
func drawScaledTexture(renderer: IRenderer, texture: Texture, scale: f32, mode: InterpolationMode)->Image
{
    var target = renderer.createRenderTarget(ScaledTargetWidth, ScaledTargetHeight)
    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Color.fromArgb(255_u8, 18_u8, 22_u8, 30_u8))
    painter.setInterpolationMode(mode)
    painter.drawTexture({3, 2, ScaledPictureWidth * scale, ScaledPictureHeight * scale}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, ScaledTargetWidth, ScaledTargetHeight)
}

internal func renderScaledPicture(renderer: IRenderer, scale: f32, mode: InterpolationMode)->Image
{
    var texture = renderer.addImage(makeScaledPicture())
    defer renderer.removeTexture(ref texture)
    return drawScaledTexture(renderer, texture, scale, mode)
}

// The same picture handed over as 4:2:0 planes, which is what every video frame is.
internal func renderScaledFrame(renderer: IRenderer, scale: f32, mode: InterpolationMode)->Image
{
    const Width        = cast(u64, ScaledPictureWidth)
    const Height       = cast(u64, ScaledPictureHeight)
    const ChromaWidth  = (Width + 1) / 2
    const ChromaHeight = (Height + 1) / 2

    var storage: Array!{u8}
    storage.resize(Width * Height + ChromaWidth * ChromaHeight * 2)
    let luma    = storage.toSlice()
    let chromaB = luma[Width * Height to]
    let chromaR = chromaB[ChromaWidth * ChromaHeight to]
    for y in Height
    {
        for x in Width
        {
            luma[y * Width + x] = scaledPictureLevel(cast(s32, x), cast(s32, y))
        }
    }

    for y in ChromaHeight
    {
        for x in ChromaWidth
        {
            chromaB[y * ChromaWidth + x] = cast(u8, 64 + x * 5)
            chromaR[y * ChromaWidth + x] = cast(u8, 200 - y * 6)
        }
    }

    let picture = YuvPlanarView{
        luma: luma,
        chromaB: chromaB,
        chromaR: chromaR,
        lumaStride: Width,
        chromaStride: ChromaWidth,
        width: ScaledPictureWidth,
        height: ScaledPictureHeight,
        matrix: .Bt709}
    var texture = renderer.addImage(ref picture)
    defer renderer.removeTexture(ref texture)
    return drawScaledTexture(renderer, texture, scale, mode)
}

const PhotoWidth  = 301
const PhotoHeight = 201

// A picture with detail at every frequency, the way a photograph has: a smooth ramp carrying
// fine grain. Reduced several times over, each destination pixel reads texels far apart, so a
// sampler that places its footprint differently shows over the whole surface.
func makePhoto()->Image
{
    var result = Image.create(PhotoWidth, PhotoHeight, .BGRA8)
    for y in result.height
    {
        for x in result.width
        {
            // Changes from one texel to the next on both axes, with no period a reduction hits.
            let grain = (x * 73 + y * 151 + (x * y) % 97) % 127 - 64
            let pixel = result.pixels.storage() + cast(u64, ((result.height - y - 1) * result.rowStride + x * 4))
            pixel[0] = cast(u8, Math.clamp(60 + x / 3 + grain, 0, 255))
            pixel[1] = cast(u8, Math.clamp(120 + y / 4 - grain, 0, 255))
            pixel[2] = cast(u8, Math.clamp(200 - x / 4 + grain / 2, 0, 255))
            pixel[3] = 255
        }
    }

    return result
}

internal func renderReducedPhoto(renderer: IRenderer, scale: f32)->Image
{
    var texture = renderer.addImage(makePhoto())
    defer renderer.removeTexture(ref texture)

    var target = renderer.createRenderTarget(ScaledTargetWidth, ScaledTargetHeight)
    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Color.fromArgb(255_u8, 18_u8, 22_u8, 30_u8))
    painter.setInterpolationMode(.Linear)
    painter.drawTexture({3, 2, PhotoWidth * scale, PhotoHeight * scale}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, ScaledTargetWidth, ScaledTargetHeight)
}
