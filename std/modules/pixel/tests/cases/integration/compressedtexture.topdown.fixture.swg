#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

// Returns a DDS file of one level holding `blocks`: legacy under `fourCc` with alpha pixels, or
// DX10 when `dxgi` is set.
internal func topDownBlocksDds(fourCc: u32, width, height: u32, blocks: [..] const u8, dxgi: u32 = 0)->Array!{u8}
{
    var header: [32] u32
    header[0]  = 0x20534444
    header[1]  = 124
    header[2]  = 0x00081007
    header[3]  = height
    header[4]  = width
    header[5]  = cast(u32, blocks.count)
    header[19] = 32
    header[20] = 5
    header[21] = dxgi ? 0x30315844 : fourCc
    header[27] = 0x1000

    var result: #returntype
    result.add(Swag.makeSlice(cast([*] const u8, header.buffer), 128))
    if dxgi
    {
        let dx10: [5] u32 = [dxgi, 3, 0, 1, 0]
        result.add(Swag.makeSlice(cast([*] const u8, dx10.buffer), 20))
    }

    result.add(blocks)
    return result
}

// Draws `texture` over a `width` by `height` target, texel for pixel, and reads it back.
internal func drawTopDownTexture(renderer: IRenderer, texture: Texture, width, height: s32)->Image fail
{
    var target = renderer.createRenderTarget(width, height)
    if not target.colorBuffer.isValid()
    {
        fail RenderResourceError{"could not allocate the top-down texture test target"}
    }

    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.setInterpolationMode(.Pixel)
    painter.clear(Argb.Zero)
    painter.drawTexture({0, 0, cast(f32, width), cast(f32, height)}, {0, 0, cast(f32, width), cast(f32, height)}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, width, height)
}

// Draws the decoded blocks with the CPU renderer, the reference for direct upload.
internal func drawDecodedBlocks(source: *const CompressedTextureSource)->Image fail
{
    var decoded = try source.decode()
    var cpu:         RenderCpu
    let cpuRenderer: IRenderer = ref cpu
    cpuRenderer.init()
    var texture = cpuRenderer.addImage(#move decoded)
    defer cpuRenderer.removeTexture(ref texture)
    return try drawTopDownTexture(cpuRenderer, texture, source.width, source.height)
}

// Top-down blocks that cannot turn go up as they are, such as BC1 with a partial last row of blocks.
// The texture draws and reads back as the decoded image does, bottom row first. BC6H holds linear
// light, so its texture is made from the decoded image encoded for display.
