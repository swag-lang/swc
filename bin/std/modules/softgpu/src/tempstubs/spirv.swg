#global public

using Swag, Core

// TEMP stub: removed at integration. The real types come from SoftGpu.Image; only
// src/spirv/imageops.swg uses them, so the integrator rewires that file alone.

// TEMP stub: removed at integration.
enum FilterMode
{
    Nearest
    Linear
}

// TEMP stub: removed at integration.
enum AddressMode
{
    Repeat
    MirroredRepeat
    ClampToEdge
    ClampToBorder
}

// TEMP stub: removed at integration.
enum TextureDimension
{
    Texture2D
    Cube
    Texture3D
    Array2D
}

// TEMP stub: removed at integration. Stores every texel as four floats, level after level.
struct Texture
{
    dimension: TextureDimension
    width:     u32 = 1
    height:    u32 = 1
    depth:     u32 = 1
    layers:    u32 = 1
    levels:    u32 = 1
    samples:   u32 = 1
    texels:    Array!{u32}
}

// TEMP stub: removed at integration.
struct Sampler
{
    addressU:    AddressMode
    addressV:    AddressMode
    addressW:    AddressMode
    magFilter:   FilterMode
    minFilter:   FilterMode
    mipFilter:   FilterMode
    maxAnisotropy: f32 = 1
    lodBias:     f32
    minLod:      f32
    maxLod:      f32 = 1000
    borderColor: [4] f32
}

// TEMP stub: removed at integration.
enum LodMode
{
    Implicit
    ExplicitLod
    ExplicitGrad
}

// TEMP stub: removed at integration.
struct SampleRequest
{
    coord:      [3] f32
    layer:      f32
    lodMode:    LodMode
    lod:        f32
    dPdx:       [3] f32
    dPdy:       [3] f32
    useCompare: bool
    depthRef:   f32
    offset:     [3] s32
    bias:       f32
    gather:     s32 = -1
}

// TEMP stub: removed at integration.
impl Texture
{
    // Returns the index of the first word of a level.
    mtd const levelBase(level: u32)->u64
    {
        var base = 0_u64
        var w    = .width
        var h    = .height
        var d    = .depth
        for level
        {
            base += cast(u64, w) * h * d * .layers * .samples * 4
            w = Math.max(1, w / 2)
            h = Math.max(1, h / 2)
            d = Math.max(1, d / 2)
        }

        return base
    }

    // Returns the index of the first word of a texel.
    mtd const texelIndex(x, y, z, level, layer, sample: u32)->u64
    {
        var w = .width
        var h = .height
        var d = .depth
        for level
        {
            w = Math.max(1, w / 2)
            h = Math.max(1, h / 2)
            d = Math.max(1, d / 2)
        }

        let index = ((cast(u64, layer) * d + z) * h + y) * w + x
        return .levelBase(level) + (index * .samples + sample) * 4
    }

    // Returns the extent of a level.
    mtd const levelSize(level: u32)->[3] u32
    {
        var w = .width
        var h = .height
        var d = .depth
        for level
        {
            w = Math.max(1, w / 2)
            h = Math.max(1, h / 2)
            d = Math.max(1, d / 2)
        }

        return [w, h, d]
    }

    // Returns the four words of a texel as stored.
    mtd const fetchUint(x, y, z, level, layer, sample: u32)->[4] u32
    {
        let size = .levelSize(level)
        if x >= size[0] or y >= size[1] or z >= size[2] or layer >= .layers or sample >= .samples
        {
            return [0, 0, 0, 0]
        }

        let at = .texelIndex(x, y, z, level, layer, sample)
        return [.texels[at], .texels[at + 1], .texels[at + 2], .texels[at + 3]]
    }

    // Returns a texel as floats.
    mtd const fetchFloat(x, y, z, level, layer, sample: u32)->Math.Vector4
    {
        let w = .fetchUint(x, y, z, level, layer, sample)
        return {cast #bit (f32, w[0]), cast #bit (f32, w[1]), cast #bit (f32, w[2]), cast #bit (f32, w[3])}
    }

    // Stores four words.
    mtd storeUint(x, y, z, level, layer, sample: u32, value: [4] u32)
    {
        let size = .levelSize(level)
        if x >= size[0] or y >= size[1] or z >= size[2] or layer >= .layers or sample >= .samples
        {
            return
        }

        let at = .texelIndex(x, y, z, level, layer, sample)
        for i in 4
        {
            .texels[at + i] = value[i]
        }
    }

    // Stores a float texel.
    mtd storeFloat(x, y, z, level, layer, sample: u32, value: Math.Vector4)
    {
        .storeUint(x, y, z, level, layer, sample,
                   [cast #bit (u32, value.x), cast #bit (u32, value.y), cast #bit (u32, value.z), cast #bit (u32, value.w)])
    }

    // Allocates zeroed storage for every level.
    mtd allocate()
    {
        let total = .levelBase(.levels)
        .texels.resize(total)
    }
}

namespace Sampling
{
    // TEMP stub: removed at integration. Nearest-texel sampling of level `floor(lod)` with
    // normalized coordinates and clamping to the edge.
    func sample(texture: *const Texture, sampler: *const Sampler, request: SampleRequest)->Math.Vector4
    {
        discard sampler
        var level = 0_u32
        if request.lodMode == .ExplicitLod
        {
            level = cast(u32, Math.max(0.0, Swag.floor(request.lod)))
            level = Math.min(level, texture.levels - 1)
        }

        let size = texture.levelSize(level)
        let x    = Math.clamp(cast(s32, Swag.floor(request.coord[0] * cast(f32, size[0]))), 0, cast(s32, size[0]) - 1)
        let y    = Math.clamp(cast(s32, Swag.floor(request.coord[1] * cast(f32, size[1]))), 0, cast(s32, size[1]) - 1)
        let z    = Math.clamp(cast(s32, Swag.floor(request.coord[2] * cast(f32, size[2]))), 0, cast(s32, size[2]) - 1)
        let l    = Math.clamp(cast(s32, Swag.floor(request.layer + 0.5)), 0, cast(s32, texture.layers) - 1)
        return texture.fetchFloat(cast(u32, x), cast(u32, y), cast(u32, z), level, cast(u32, l), 0)
    }

    // TEMP stub: removed at integration.
    func size(texture: *const Texture, level: u32)->[4] u32
    {
        let s = texture.levelSize(level)
        return [s[0], s[1], s[2], texture.layers]
    }

    // TEMP stub: removed at integration.
    func levels(texture: *const Texture)->u32 => texture.levels

    // TEMP stub: removed at integration.
    func samples(texture: *const Texture)->u32 => texture.samples
}
