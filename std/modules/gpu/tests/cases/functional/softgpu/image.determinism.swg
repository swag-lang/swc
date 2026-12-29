#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

// A fixed sweep of samples over pseudo-random textures, folded into one hash. The hash must be the
// same on every host and in every compiler configuration (release fuses a product and a sum unless
// `Math.mulAdd` is used, and the checked configuration does not, so this guards against both): it covers address modes, every filter,
// anisotropy, cubes, volumes, arrays, comparison, gather and the half-float and sRGB conversions.

private struct NoiseLcg
{
    state: u32
}

private impl NoiseLcg
{
    // The next value in [0, 1) with 24 bits: exact in `f32`.
    #[Swag.Safety(.Overflow, false)]
    mtd next()->f32
    {
        .state = .state * 1664525 + 1013904223
        return cast(f32, .state >> 8) / 16777216
    }
}

// A value in [offset, offset + scale), using Core.Math for the multiply-add.
private func span(random: *NoiseLcg, scale, offset: f32)->f32 => Math.mulAdd(random.next(), scale, offset)

private struct Fnv
{
    value: u32 = 2166136261
}

private impl Fnv
{
    #[Swag.Safety(.Overflow, false)]
    mtd add(bits: u32)
    {
        for byte in 4
        {
            .value = (.value ^ ((bits >> (8 * cast(u32, byte))) & 0xFF)) * 16777619
        }
    }

    mtd addFloat(value: f32) => .add(bits(value))

    // Quantize sampled values to tolerate small rounding and FMA differences.
    mtd addSample(value: f32) => .add(cast(u32, cast(s32, Math.roundEven(value * 16))))
}

private func fill(texture: *Image.Texture, random: *NoiseLcg)
{
    for layer in texture.layers
    {
        for level in texture.levels
        {
            for z in texture.levelDepth(level)
            {
                for y in texture.levelHeight(level)
                {
                    for x in texture.levelWidth(level)
                    {
                        texture.storeFloat(cast(s32, x), cast(s32, y), cast(s32, z), level, layer, 0, {random.next(), random.next(), random.next(), random.next()})
                    }
                }
            }
        }
    }
}

private const Addresses: [5] Image.AddressMode   = [.Repeat, .MirroredRepeat, .ClampToEdge, .ClampToBorder, .MirrorClampToEdge]
private const MipModes:  [3] Image.MipFilterMode = [.None, .Nearest, .Linear]
private const LodModes:  [3] LodMode = [.Implicit, .Explicit, .Gradient]

#test
{
    var random: NoiseLcg = {state: 12345}
    var hash:   Fnv

    var flat   = expect Image.Texture.create({format: .Rgba16Float, width: 16, height: 8, levels: 0})
    var srgb   = expect Image.Texture.create({format: .Rgba8Srgb, width: 8, height: 8, levels: 0})
    var cube   = expect Image.Texture.create({format: .Rgba32Float, dimension: .Cube, width: 4, height: 4, levels: 0})
    var volume = expect Image.Texture.create({format: .Rgba32Float, dimension: .Texture3D, width: 4, height: 4, depth: 4, levels: 0})
    var array  = expect Image.Texture.create({format: .Rgba32Float, dimension: .Array2D, width: 4, height: 4, layers: 3, levels: 0})
    var depth  = expect Image.Texture.create({format: .Depth32Float, width: 8, height: 8})
    fill(ref flat, ref random)
    fill(ref srgb, ref random)
    fill(ref cube, ref random)
    fill(ref volume, ref random)
    fill(ref array, ref random)
    fill(ref depth, ref random)

    let textures: [6] *Image.Texture = [ref flat, ref srgb, ref cube, ref volume, ref array, ref depth]
    for round in 1500
    {
        let pick = cast(u32, round) % 6
        var sampler: Image.Sampler
        sampler.addressU      = Addresses[cast(u32, random.next() * 5)]
        sampler.addressV      = Addresses[cast(u32, random.next() * 5)]
        sampler.addressW      = Addresses[cast(u32, random.next() * 5)]
        sampler.magFilter     = random.next() < 0.5 ? .Nearest : .Linear
        sampler.minFilter     = random.next() < 0.5 ? .Nearest : .Linear
        sampler.mipFilter     = MipModes[cast(u32, random.next() * 3)]
        sampler.maxAnisotropy = span(random, 15, 1)
        sampler.lodBias       = span(random, 2, -1)
        sampler.compare       = pick == 5

        var request: SampleRequest
        request.coord     = {span(random, 4, -1.5), span(random, 4, -1.5), span(random, 4, -1.5)}
        request.layer     = span(random, 4, -0.5)
        request.lodMode   = LodModes[cast(u32, random.next() * 3)]
        request.lod       = span(random, 6, -1)
        request.bias      = span(random, 1, -0.5)
        request.dPdx      = {span(random, 0.5, -0.25), span(random, 0.5, -0.25), span(random, 0.5, -0.25)}
        request.dPdy      = {span(random, 0.5, -0.25), span(random, 0.5, -0.25), span(random, 0.5, -0.25)}
        request.reference = random.next()
        request.offset    = [cast(s32, random.next() * 3) - 1, cast(s32, random.next() * 3) - 1, 0]
        request.component = cast(u32, random.next() * 4)
        let texture = textures[pick]
        let sampled = Sampling.sample(texture, ref sampler, request)
        hash.addSample(sampled.x)
        hash.addSample(sampled.y)
        hash.addSample(sampled.z)
        hash.addSample(sampled.w)
        if texture.dimension == .Texture2D or texture.dimension == .Array2D
        {
            let gathered = Sampling.gather(texture, ref sampler, request)
            hash.addSample(gathered.x)
            hash.addSample(gathered.y)
            hash.addSample(gathered.z)
            hash.addSample(gathered.w)
        }
    }

    // The conversions of the packing helpers.
    for index in 2000
    {
        let value = span(random, 6, -3)
        hash.add(floatToHalf(value))
        hash.add(packUnorm4x8({value, value * 0.5, value * 0.25, 1 - value}))
        hash.add(packSnorm2x16({value, -value}))
        hash.addFloat(halfToFloat(cast(u32, index) * 31))
    }

    Swag.require(hash.value == 2596145749)
}
