#global namespace SoftGpu

using Swag, Core

// Writes the same unsigned integer output in every lane.
struct UintRunner {}

impl IFragmentRunner for UintRunner
{
    mtd impl shade(quad: *FragmentQuad, result: *FragmentResult)
    {
        discard quad
        for lane in 4
        {
            result.lanes[lane].colorsUint[0] = [100, 200, 300, 400]
        }
    }
}

#[Swag.NoInline]
func multiplyAdd(a, b, c: f32)->f32 => Math.mulAdd(a, b, c)

// `Math.mulAdd` rounds the product before the add whatever the build configuration: the rasterizer
// uses it for every sum of products, because a contracted multiply-add (the release preset allows
// it, a plain `a * b + c` may become one) would give 2^-24 here and change rendered pixels.
#test
{
    let a: f32 = 1.0 + 1.0 / 4096.0
    let c: f32 = -(1.0 + 1.0 / 2048.0)
    Swag.require(multiplyAdd(a, a, c) == 0)
}

// Clears honour the rectangle and the channel write mask, for every sample.
#test
{
    var target = MemoryAttachment.create(4, 4, 2)
    let itf    = cast(IAttachment, target)
    Raster.clearColor(itf, {}, Math.Vector4{1, 2, 3, 4})
    Raster.clearColor(itf, Raster.Rect{1, 1, 2, 2}, Math.Vector4{5, 6, 7, 8}, Raster.MaskR | Raster.MaskB)
    let inside = target.colors[target.slot(1, 1, 1)]
    Swag.require(inside.x == 5 and inside.y == 2 and inside.z == 7 and inside.w == 4)
    let outside = target.colors[target.slot(0, 0, 1)]
    Swag.require(outside.x == 1 and outside.w == 4)
    let edge = target.colors[target.slot(3, 3, 0)]
    Swag.require(edge.x == 1)
}

// Depth and stencil clears.
#test
{
    var target = MemoryAttachment.create(4, 4, 1)
    let itf    = cast(IAttachment, target)
    Raster.clearDepth(itf, {}, 0.75)
    Raster.clearStencil(itf, {}, 0xAB)
    Raster.clearStencil(itf, Raster.Rect{0, 0, 2, 2}, 0x05, 0x0F)
    Swag.require(target.depths[target.slot(3, 3, 0)] == 0.75)
    Swag.require(target.stencil[target.slot(3, 3, 0)] == 0xAB)
    Swag.require(target.stencil[target.slot(0, 0, 0)] == 0xA5)
}

// Integer attachments take the unsigned outputs, are not blended, and honour the write mask.
#test
{
    var target = MemoryAttachment.create(2, 2, 1, .Uint32)
    let itf    = cast(IAttachment, target)
    Raster.clearColorUint(itf, {}, [7, 8, 9, 10])
    var attachments = colorOnly(ref target)
    var state: RasterState
    state.blend[0] = countingBlend()
    state.blend[0].writeMask = Raster.MaskG | Raster.MaskA

    var runner: UintRunner
    expect Raster.draw(ref state, rectangle(2, 0, 0, 2, 2, 0), ref attachments, cast(IFragmentRunner, runner))
    let texel = itf.loadUint(1, 1, 0)
    Swag.require(texel[0] == 7 and texel[1] == 200 and texel[2] == 9 and texel[3] == 400)

    var resolved = MemoryAttachment.create(2, 2, 1, .Uint32)
    Raster.resolveColor(itf, cast(IAttachment, resolved))
    Swag.require(resolved.uints[resolved.slot(1, 1, 0) * 4 + 1] == 200)
}

// The same draw twice gives the same bytes, and the CRC of the resolved image is pinned: it must be
// identical in every program configuration and on every host.
#test
{
    func scene()->Hash.Crc32
    {
        var color       = MemoryAttachment.create(64, 64, 4)
        var depth       = depthTarget(64, 4)
        var attachments = colorAndDepth(ref color, ref depth)
        var state: RasterState
        state.samples           = 4
        state.depthTest         = true
        state.depthWrite        = true
        state.cullMode          = .None
        state.varyingCount      = 2
        state.centroidMask      = 2
        state.blend[0].enable   = true
        state.blend[0].srcColor = .SrcAlpha
        state.blend[0].dstColor = .OneMinusSrcAlpha
        state.blend[0].srcAlpha = .One
        state.blend[0].dstAlpha = .OneMinusSrcAlpha

        // Overlapping translucent triangles at irregular positions with varying colors and depths.
        var vertices: Array!{VertexOutput}
        for i in 9
        {
            // Sums of products go through mulAdd so that the inputs do not depend on contraction.
            let fi     = cast(f32, i)
            let x0     = Math.mulAdd(fi, 5.3, 3.7)
            let y0     = Math.mulAdd(fi, 3.9, 6.1)
            let color0 = Math.Vector4{0.1 * fi, Math.mulAdd(fi, -0.1, 1), 0.5, 0.75}
            let color1 = Math.Vector4{1, 0.2 * fi, 0.3, 0.75}
            let color2 = Math.Vector4{0.3, 0.6, Math.mulAdd(fi, -0.1, 1), 0.75}
            var a      = pixelVertex(x0, y0, 64, 0.1 * fi, color0)
            var b      = pixelVertex(x0 + 31.3, y0 + 4.7, 64, Math.mulAdd(fi, -0.08, 0.9), color1)
            var c      = pixelVertex(x0 + 9.1, y0 + 33.9, 64, 0.5, color2)
            a.varyings[1] = color0
            b.varyings[1] = color1
            c.varyings[1] = color2
            vertices.add(a)
            vertices.add(b)
            vertices.add(c)
        }

        var runner = SolidRunner{fromVarying: true}
        drawChecked(ref state, vertices.toSlice(), ref attachments, ref runner)
        var resolved = MemoryAttachment.create(64, 64, 1)
        Raster.resolveColor(cast(IAttachment, color), cast(IAttachment, resolved))
        var crc: Hash.Crc32
        crc.reset()
        let bytes = resolved.colors.count * #sizeof(Math.Vector4)
        crc.update(Swag.makeSlice(cast([*] const u8, unwrap resolved.colors.buffer), bytes))

        return crc
    }

    var first  = scene()
    var second = scene()
    Swag.require(first.value() == second.value())
    Swag.require(first.value() == 2610737228)
}
