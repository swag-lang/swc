#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

// A sampler that clamps to the edge and filters linearly, with a linear mip filter.
private func clampSampler()->Image.Sampler
{
    return {addressU: .ClampToEdge, addressV: .ClampToEdge, addressW: .ClampToEdge}
}

// Requires the exact four channels of an output.
func requireOutput(quad: *const Gpu.SoftGpu.Spirv.FragmentQuad, location: u32, expected: [4] f32, loc: Swag.SourceCodeLocation = #callerlocation)
{
    for l in 4
    {
        for c in 4_u32
        {
            let got = colorF(quad.outputs[l], location, c)
            if got != expected[c]
            {
                Console.println(Format.toString("lane %, output %, channel %: got %, expected % (line %)", l, location, c, got, expected[c], loc.lineStart))
                Swag.require(false)
            }
        }
    }
}

// Runs a fragment fixture whose four lanes read the same input, so that no derivative matters.
private func runWhere(name: string, binds: *TestBindings, at: [4] f32, loc: Swag.SourceCodeLocation = #callerlocation)->Gpu.SoftGpu.Spirv.FragmentQuad
{
    var words: [4] [8] u32
    for l in 4
    {
        for c in 4
        {
            words[l][c] = bits(at[c])
        }
    }

    return runShading(name, binds, words, loc)
}

// A cube array of two cubes whose first channel is the number of the face among the twelve, plus one hundred at the
// second level, and whose second channel counts the texels of the face.
func numberedCubes()->Image.Texture
{
    var cubes = expect Image.Texture.create({format: .Rgba32Float, dimension: .CubeArray, width: 2, height: 2, layers: 2, levels: 2})
    for layer in 12_u32
    {
        for i in 4_s32
        {
            cubes.storeFloat(i & 1, i >> 1, 0, 0, layer, 0, {cast(f32, layer), cast(f32, i), 0, 1})
        }

        cubes.storeFloat(0, 0, 0, 1, layer, 0, {cast(f32, layer) + 100, 0, 0, 1})
    }

    return cubes
}

// The fourth coordinate of a cube array names a cube: it is rounded and clamped, and a filter crosses the edges of
// that cube only.
#test
{
    var cubes  = numberedCubes()
    var depths = expect Image.Texture.create({format: .Depth32Float, dimension: .CubeArray, width: 2, height: 2, layers: 2})
    for layer in 12_u32
    {
        depths.clear(0, layer, {layer < 6 ? 0.25 : 0.75, 0, 0, 0})
    }

    Swag.require(cubes.layers == 12)
    var sampler = Image.Sampler{}
    var binds   = TestBindings{}
    binds.addTexture(0, 0, 0, ref cubes)
    binds.addTexture(0, 1, 0, ref depths)
    binds.boundSampler = ref sampler

    let second = runWhere("image-cube-array.spv", ref binds, [1, 0, 0, 1])
    requireOutput(ref second, 0, [6, 1.5, 0, 1])
    requireOutput(ref second, 1, [106, 0, 0, 1])
    requireOutput(ref second, 2, [2, 2, 2, 2])
    requireOutput(ref second, 3, [2, 3, 1, 0])

    // Below one half the first cube, and beyond the last cube the last one.
    let first = runWhere("image-cube-array.spv", ref binds, [0, 0, -1, 0.25])
    requireOutput(ref first, 0, [5, 1.5, 0, 1])
    requireOutput(ref first, 3, [2, 3, 0, 0])
    let last = runWhere("image-cube-array.spv", ref binds, [0, 0, -1, 9])
    requireOutput(ref last, 0, [11, 1.5, 0, 1])

    // The edge between +X and +Y of the second cube, faces 6 and 8.
    let edge = runWhere("image-cube-array.spv", ref binds, [1, 1, 0, 1])
    for l in 4
    {
        Swag.require(colorF(edge.outputs[l], 0, 0) == 7)
        Swag.require(colorF(edge.outputs[l], 1, 0) == 107)
    }
}

// The shape of a cube array is checked when it is created.
#test
{
    var failure: Swag.Error
    discard catch Image.Texture.create({dimension: .CubeArray, width: 4, height: 2, layers: 2}) into failure
    Swag.require(failure.value() != null)
    var several: Swag.Error
    discard catch Image.Texture.create({dimension: .Cube, width: 4, height: 4, layers: 2}) into several
    Swag.require(several.value() != null)
}

// An image of one dimension is a texture of height one: the border above and below its row is never read.
#test
{
    var line   = expect Image.Texture.create({format: .R32Float, width: 4, height: 1, levels: 2})
    var lines  = expect Image.Texture.create({format: .R32Float, dimension: .Array2D, width: 4, height: 1, layers: 2})
    var depths = expect Image.Texture.create({format: .Depth32Float, width: 4, height: 1})
    for x in 4_s32
    {
        line.storeFloat(x, 0, 0, 0, 0, 0, {cast(f32, x + 1) * 10, 0, 0, 1})
        lines.storeFloat(x, 0, 0, 0, 1, 0, {cast(f32, x + 1), 0, 0, 1})
        depths.storeFloat(x, 0, 0, 0, 0, 0, {x < 2 ? 0.25 : 0.75, 0, 0, 1})
    }

    line.storeFloat(0, 0, 0, 1, 0, 0, {100, 0, 0, 1})
    line.storeFloat(1, 0, 0, 1, 0, 0, {200, 0, 0, 1})
    var sampler = Image.Sampler{addressU: .ClampToEdge, addressV: .ClampToBorder, borderColor: .OpaqueWhite}
    var binds   = TestBindings{}
    binds.addTexture(0, 0, 0, ref line)
    binds.addTexture(0, 1, 0, ref lines)
    binds.addTexture(0, 2, 0, ref depths)
    binds.boundSampler = ref sampler
    let quad = runWhere("image-line.spv", ref binds, [0.5, 0, 0, 0])
    requireOutput(ref quad, 0, [25, 2.5, 35, 25])
    requireOutput(ref quad, 1, [150, 150, 0.5, 0])
    requireOutput(ref quad, 2, [30, 4, 200, 0])
    requireOutput(ref quad, 3, [4, 4, 2, 2])
}

// Runs `image-clamp.frag` with the smallest level of detail `smallest` over levels of 10, 20 and 30.
func runClamp(smallest: f32, sampler: *Image.Sampler)->Gpu.SoftGpu.Spirv.FragmentQuad
{
    var image = expect Image.Texture.create({format: .R32Float, width: 4, height: 4, levels: 3})
    image.clear(0, 0, {10, 0, 0, 1})
    image.clear(1, 0, {20, 0, 0, 1})
    image.clear(2, 0, {30, 0, 0, 1})
    var binds = TestBindings{}
    binds.addTexture(0, 0, 0, ref image)
    binds.boundSampler = sampler
    binds.setPush([bits(smallest)])
    return runWhere("image-clamp.spv", ref binds, [0.5, 0.5, 0, 0])
}

// The operand `MinLod` raises the level of detail, whatever gives it, and never lowers it.
#test
{
    var sampler = clampSampler()
    requireOutput(runClamp(-5, ref sampler), 0, [10, 10, 10, 30])
    requireOutput(runClamp(0, ref sampler), 0, [10, 10, 10, 30])
    requireOutput(runClamp(1, ref sampler), 0, [20, 20, 20, 30])
    requireOutput(runClamp(1.5, ref sampler), 0, [25, 25, 25, 30])
    requireOutput(runClamp(9, ref sampler), 0, [30, 30, 30, 30])

    // Above the largest level of the sampler, the operand wins.
    sampler.maxLod = 1
    requireOutput(runClamp(1.5, ref sampler), 0, [25, 25, 25, 25])
    requireOutput(runClamp(0, ref sampler), 0, [10, 10, 10, 20])
}

// `textureGatherOffsets` reads the first texel of the footprint at each of its offsets.
#test
{
    var image = expect Image.Texture.create({format: .R32Float, width: 4, height: 4})
    for i in 16_s32
    {
        image.storeFloat(i & 3, i >> 2, 0, 0, 0, 0, {cast(f32, i), 0, 0, 1})
    }

    var sampler = clampSampler()
    var binds   = TestBindings{}
    binds.addTexture(0, 0, 0, ref image)
    binds.boundSampler = ref sampler
    binds.setPush([0_u32])
    requireOutput(runWhere("image-clamp.spv", ref binds, [0.5, 0.5, 0, 0]), 1, [5, 6, 9, 0])
}

// The coordinates of a rectangle image count texels.
#test
{
    var image = expect Image.Texture.create({format: .R32Float, width: 4, height: 2})
    for i in 8_s32
    {
        image.storeFloat(i & 3, i >> 2, 0, 0, 0, 0, {cast(f32, (i & 3) + 10 * (i >> 2)), 0, 0, 1})
    }

    var sampler = clampSampler()
    var binds   = TestBindings{}
    binds.addTexture(0, 0, 0, ref image)
    binds.boundSampler = ref sampler
    let quad = runWhere("image-rect.spv", ref binds, [1.5, 0.5, 0, 0])
    requireOutput(ref quad, 0, [1, 1.5, 1, 12])
    requireOutput(ref quad, 1, [12, 4, 2, 0])
}

// The sparse instructions read what the ordinary ones do, and say that every texel is resident.
#test
{
    var image  = expect Image.Texture.create({format: .R32Float, width: 4, height: 4, levels: 2})
    var depths = expect Image.Texture.create({format: .Depth32Float, width: 4, height: 4})
    var stored = expect Image.Texture.create({format: .R32Uint, width: 4, height: 4})
    var whole  = expect Image.Texture.create({format: .R32Uint, width: 4, height: 4})
    for i in 16_s32
    {
        image.storeFloat(i & 3, i >> 2, 0, 0, 0, 0, {cast(f32, i), 0, 0, 1})
    }

    image.clear(1, 0, {100, 0, 0, 1})
    depths.clear(0, 0, {0.75, 0, 0, 0})
    stored.storeUint(1, 1, 0, 0, 0, 0, [42, 0, 0, 0])
    whole.storeUint(1, 0, 0, 0, 0, 0, [17, 0, 0, 0])
    var sampler = clampSampler()
    var binds   = TestBindings{}
    binds.addTexture(0, 0, 0, ref image)
    binds.addTexture(0, 1, 0, ref depths)
    binds.addTexture(0, 2, 0, ref stored)
    binds.addTexture(0, 3, 0, ref whole)
    binds.boundSampler = ref sampler
    let quad = runWhere("image-sparse.spv", ref binds, [0.5, 0.5, 0, 0])
    requireOutput(ref quad, 0, [7.5, 100, 11, 100])
    requireOutput(ref quad, 1, [9, 10, 6, 5])
    requireOutput(ref quad, 3, [8, 1, 0, 1])
    for l in 4
    {
        Swag.require(quad.outputs[l].colors[8] == 42)
        Swag.require(quad.outputs[l].colors[9] == 17)
        Swag.require(quad.outputs[l].colors[10] == 1)
        Swag.require(quad.outputs[l].colors[11] == 9)
    }
}
