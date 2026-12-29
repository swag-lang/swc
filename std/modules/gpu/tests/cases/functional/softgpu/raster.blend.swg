#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core

// Draws a full-target rectangle of `source` over a target cleared to `destination`; returns the pixel.
func blendPixel(blend: Raster.BlendState, source, destination: Math.Vector4, class: AttachmentFormat = .Float32, constants: Math.Vector4 = {0, 0, 0, 0})->Math.Vector4
{
    var target = MemoryAttachment.create(2, 2, 1, class)
    Raster.clearColor(cast(IAttachment, target), {}, destination)
    var attachments = colorOnly(ref target)
    var state: RasterState
    state.blend[0]       = blend
    state.blendConstants = constants
    var runner = SolidRunner{color: source}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0), ref attachments, ref runner)
    return target.colors[target.slot(0, 0, 0)]
}

// Without blending the source color is written.
#test
{
    var blend: Raster.BlendState
    let out = blendPixel(blend, {0.5, 0.25, 0.75, 0.5}, {0.125, 0.25, 0.5, 1})
    Swag.require(out.x == 0.5 and out.y == 0.25 and out.z == 0.75 and out.w == 0.5)
}

// Premultiplied alpha: `src + dst * (1 - srcAlpha)`.
#test
{
    var blend: Raster.BlendState
    blend.enable   = true
    blend.srcColor = .One
    blend.dstColor = .OneMinusSrcAlpha
    blend.srcAlpha = .One
    blend.dstAlpha = .OneMinusSrcAlpha
    let out = blendPixel(blend, {0.25, 0.125, 0.5, 0.5}, {0.5, 0.25, 0.75, 1})
    Swag.require(out.x == 0.25 + 0.5 * 0.5)
    Swag.require(out.y == 0.125 + 0.25 * 0.5)
    Swag.require(out.z == 0.5 + 0.75 * 0.5)
    Swag.require(out.w == 0.5 + 1 * 0.5)
}

// Every factor with a distinct value per channel, source and destination terms evaluated separately.
#test
{
    let src = Math.Vector4{0.5, 0.25, 0.75, 0.5}
    let dst = Math.Vector4{0.125, 0.5, 0.25, 0.25}
    let cst = Math.Vector4{0.25, 0.75, 0.5, 0.125}

    // Color factor of each blend factor, in the order of the enum, written without the helper code.
    let colorFactors: [15] Math.Vector4 = [
        {0,         0,         0,         0},
        {1,         1,         1,         1},
        {src.x,     src.y,     src.z,     src.w},
        {1 - src.x, 1 - src.y, 1 - src.z, 1 - src.w},
        {dst.x,     dst.y,     dst.z,     dst.w},
        {1 - dst.x, 1 - dst.y, 1 - dst.z, 1 - dst.w},
        {src.w,     src.w,     src.w,     src.w},
        {1 - src.w, 1 - src.w, 1 - src.w, 1 - src.w},
        {dst.w,     dst.w,     dst.w,     dst.w},
        {1 - dst.w, 1 - dst.w, 1 - dst.w, 1 - dst.w},
        {cst.x,     cst.y,     cst.z,     cst.w},
        {1 - cst.x, 1 - cst.y, 1 - cst.z, 1 - cst.w},
        {cst.w,     cst.w,     cst.w,     cst.w},
        {1 - cst.w, 1 - cst.w, 1 - cst.w, 1 - cst.w},
        {0.5,       0.5,       0.5,       1}]     // SrcAlphaSaturate: min(0.5, 1 - 0.25)
    // Alpha factors: the alpha channel of the color factor, except the color forms that name a channel.
    let alphaFactors: [15] f32 = [0, 1, src.w, 1 - src.w, dst.w, 1 - dst.w, src.w, 1 - src.w, dst.w, 1 - dst.w, cst.w, 1 - cst.w, cst.w, 1 - cst.w, 1]
    let factors:      [15] Raster.BlendFactor = [
        .Zero, .One, .SrcColor, .OneMinusSrcColor, .DstColor, .OneMinusDstColor, .SrcAlpha, .OneMinusSrcAlpha,
        .DstAlpha, .OneMinusDstAlpha, .ConstantColor, .OneMinusConstantColor, .ConstantAlpha, .OneMinusConstantAlpha,
        .SrcAlphaSaturate]

    for f in 15
    {
        var blend: Raster.BlendState
        blend.enable   = true
        blend.srcColor = factors[f]
        blend.dstColor = .Zero
        blend.srcAlpha = factors[f]
        blend.dstAlpha = .Zero
        let out = blendPixel(blend, src, dst, .Float32, cst)
        Swag.require(out.x == src.x * colorFactors[f].x)
        Swag.require(out.y == src.y * colorFactors[f].y)
        Swag.require(out.z == src.z * colorFactors[f].z)
        Swag.require(out.w == src.w * alphaFactors[f])

        // The same factor on the destination side.
        blend.srcColor = .Zero
        blend.srcAlpha = .Zero
        blend.dstColor = factors[f]
        blend.dstAlpha = factors[f]
        let back = blendPixel(blend, src, dst, .Float32, cst)
        Swag.require(back.x == dst.x * colorFactors[f].x)
        Swag.require(back.w == dst.w * alphaFactors[f])
    }
}

// Blend operations, with separate color and alpha operations.
#test
{
    let src = Math.Vector4{0.5, 0.25, 0.75, 0.5}
    let dst = Math.Vector4{0.125, 0.5, 0.25, 0.25}
    var blend: Raster.BlendState
    blend.enable   = true
    blend.srcColor = .One
    blend.dstColor = .One
    blend.srcAlpha = .One
    blend.dstAlpha = .One

    blend.colorOp = .Subtract
    blend.alphaOp = .ReverseSubtract
    var out = blendPixel(blend, src, dst)
    Swag.require(out.x == 0.5 - 0.125 and out.y == 0.25 - 0.5 and out.z == 0.75 - 0.25)
    Swag.require(out.w == 0.25 - 0.5)

    blend.colorOp = .Min
    blend.alphaOp = .Max

    // Min and Max ignore the factors.
    blend.srcColor = .Zero
    blend.dstColor = .Zero
    out = blendPixel(blend, src, dst)
    Swag.require(out.x == 0.125 and out.y == 0.25 and out.z == 0.25)
    Swag.require(out.w == 0.5)
}

// The write mask keeps the channels it does not name.
#test
{
    var blend: Raster.BlendState
    blend.writeMask = Raster.MaskG | Raster.MaskA
    let out = blendPixel(blend, {0.5, 0.25, 0.75, 0.5}, {0.125, 0.5, 0.25, 1})
    Swag.require(out.x == 0.125 and out.y == 0.25 and out.z == 0.25 and out.w == 0.5)

    var none: Raster.BlendState
    none.writeMask = 0
    let kept = blendPixel(none, {0.5, 0.25, 0.75, 0.5}, {0.125, 0.5, 0.25, 1})
    Swag.require(kept.x == 0.125 and kept.w == 1)
}

// A normalized attachment clamps the source before blending and quantizes with round to nearest even.
#test
{
    var blend: Raster.BlendState
    blend.enable   = true
    blend.srcColor = .One
    blend.dstColor = .One
    blend.srcAlpha = .One
    blend.dstAlpha = .One

    // 2.0 clamps to 1 before the sum; the destination 0.5 was stored as 128 / 255.
    let out = blendPixel(blend, {2, 0.25, -1, 0}, {0, 0.5, 0.75, 0}, .Unorm8)
    Swag.require(out.x == 1)
    Swag.require(out.y == quantize(0.25 + 128.0 / 255.0))
    Swag.require(out.z == quantize(0.75))
}

// Each color attachment has its own blend and write mask.
#test
{
    var first  = MemoryAttachment.create(2, 2, 1)
    var second = MemoryAttachment.create(2, 2, 1)
    Raster.clearColor(cast(IAttachment, first), {}, Math.Vector4{0.5, 0.5, 0.5, 0.5})
    Raster.clearColor(cast(IAttachment, second), {}, Math.Vector4{0.5, 0.5, 0.5, 0.5})
    var attachments: Attachments
    attachments.colors[0]  = cast(IAttachment, first)
    attachments.colors[1]  = cast(IAttachment, second)
    attachments.colorCount = 2
    var state: RasterState
    state.blend[0] = countingBlend()
    state.blend[1].writeMask = Raster.MaskR

    var runner = SolidRunner{color: {0.25, 0.25, 0.25, 0.25}}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0), ref attachments, ref runner)
    Swag.require(first.colors[first.slot(0, 0, 0)].x == 0.75)
    Swag.require(second.colors[second.slot(0, 0, 0)].x == 0.25)
    Swag.require(second.colors[second.slot(0, 0, 0)].y == 0.5)
}
