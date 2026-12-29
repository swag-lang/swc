#global internal
#global namespace Shading

struct VirtualTextureBinding
{
    sources: U32x4    // Atlas, sampler, page-table buffer, and optional BC4 normal Z atlas.
    image:   U32x4    // Base width, height, mip count, and gutter on each side.
    tiles:   U32x4    // Atlas layer width and height, then the wrap mode on each axis.
}

const VirtualTextureCacheWord = 2_u32
const VirtualTextureCacheLayer = 0x80000000_u32
const VirtualTexturePackedTail = 0x40000000_u32
const VirtualTextureTailHeightWord = 12_u32
const VirtualTextureHeaderWords = 13_u32
const VirtualTextureMipWords = 32_u32
const VirtualTextureFirstPageWord = VirtualTextureHeaderWords + VirtualTextureMipWords

impl VirtualTextureBinding
{
    func fromTable(descriptor: u32)->VirtualTextureBinding
    {
        let header = bufferAt!{u32}(descriptor)
        return {[header[0], header[1], descriptor, header[3]],
                [header[4], header[5], header[6], header[7]],
                [header[8], header[9], header[10], header[11]]}
    }

    mtd const sampleGradients!{Feedback: bool = false}(uv, dx, dy: F32x2, bias: f32, feedback = 0_u32, partition = 0_u32, pageBase = 0_u32)->F32x4
    {
        let dims: F32x2 = [cast(f32, .image.x), cast(f32, .image.y)]
        let sx = dx * dims
        let sy = dy * dims
        let footprint = Swag.max(Swag.vecDot(sx, sx), Swag.vecDot(sy, sy))
        return .sample!{Feedback}(uv, 0.5 * Swag.log2(Swag.max(1e-20, footprint)) + bias, feedback, partition, pageBase)
    }

    mtd const sample!{Feedback: bool = false}(uv: F32x2, lod: f32, feedback = 0_u32, partition = 0_u32, pageBase = 0_u32)->F32x4
    {
        let wrapped: F32x2 = [virtualWrap(uv.x, .tiles.z), virtualWrap(uv.y, .tiles.w)]
        let at = Swag.min(Swag.max(lod, 0), cast(f32, .image.z - 1))
        let first = cast(u32, at)
        let weight = at - cast(f32, first)
        let fine = .sampleMip!{Feedback}(wrapped, first, feedback, partition, pageBase)
        if weight == 0
        {
            return fine
        }

        let coarse = .sampleMip!{Feedback}(wrapped, first + 1, feedback, partition, pageBase)
        return fine + (coarse - fine) * weight
    }

    private mtd const sampleMip!{Feedback: bool}(uv: F32x2, wanted, feedback, partition, pageBase: u32)->F32x4
    {
        let table = bufferAt!{u32}(.sources.z)
        for mip in wanted until .image.z
        {
            let width  = Swag.max(.image.x >> mip, 1)
            let height = Swag.max(.image.y >> mip, 1)
            let x = uv.x * cast(f32, width)
            let y = uv.y * cast(f32, height)
            let columns = (width - 1) / 128 + 1
            let column = Swag.min(cast(u32, x) / 128, columns - 1)
            let row = Swag.min(cast(u32, y) / 128, (height - 1) / 128)
            let word = table[VirtualTextureHeaderWords + mip] + row * columns + column
            let layer = table[word]
            if layer == 0
            {
                #static if Feedback
                {
                    if feedback and pageBase and mip == wanted
                    {
                        recordVirtualPage(feedback, pageBase + (word - VirtualTextureFirstPageWord), partition)
                    }
                }

                continue
            }

            let gutter = cast(f32, .image.w)
            var tileX = x - cast(f32, column * 128) + gutter
            var tileY = y - cast(f32, row * 128) + gutter
            if .image.w == 0
            {
                tileX = Swag.min(Swag.max(tileX, 0.5), cast(f32, Swag.min(width - column * 128, 128)) - 0.5)
                tileY = Swag.min(Swag.max(tileY, 0.5), cast(f32, Swag.min(height - row * 128, 128)) - 0.5)
            }

            let shared = (layer & VirtualTextureCacheLayer) != 0
            var physicalLayer = (layer & ~(VirtualTextureCacheLayer | VirtualTexturePackedTail)) - 1
            var atlasHeight = .tiles.y
            if (layer & VirtualTexturePackedTail) != 0
            {
                tileY += cast(f32, physicalLayer)
                physicalLayer = 0
                atlasHeight = table[VirtualTextureTailHeightWord]
            }

            let at: F32x3 = [tileX / cast(f32, .tiles.x), tileY / cast(f32, atlasHeight), cast(f32, physicalLayer)]
            let atlas = Swag.Shader.texture2DArray(TableSet, TextureTable, shared ? table[VirtualTextureCacheWord] : .sources.x)
            let sampler = samplerAt(.sources.y)
            var value = Swag.Shader.sampleLevel(atlas, sampler, at, 0)
            if .sources.w
            {
                let blue = Swag.Shader.texture2DArray(TableSet, TextureTable, .sources.w)
                value.z = Swag.Shader.sampleLevel(blue, sampler, at, 0).x
            }

            return value
        }

        return splat4(0)
    }
}

private func virtualWrap(value: f32, wrap: u32)->f32
{
    if wrap == 1
    {
        return Swag.min(Swag.max(value, 0), 1)
    }

    let tile = Swag.floor(value)
    let fraction = value - tile
    return wrap == 2 and tile - Swag.floor(tile * 0.5) * 2 != 0 ? 1 - fraction : fraction
}
