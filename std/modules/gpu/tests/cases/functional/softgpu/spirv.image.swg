#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

// Image instructions of the interpreter, run on assembled SPIR-V fixtures (see tests/fixtures/spirv).
// Textures hold small integers and the sample points sit on texel centers or corners, so every
// expected value below is derived by hand and is exact in `f32`.

// A sampler that clamps to the edge and filters linearly, with a linear mip filter.
private func clampSampler()->Image.Sampler
{
    return {addressU: .ClampToEdge, addressV: .ClampToEdge, addressW: .ClampToEdge}
}

// Requires that the first three channels of an output equal `value` and the fourth `alpha`.
private func requireTexel(out: *const Gpu.SoftGpu.Spirv.FragmentOutputs, location: u32, value: f32, alpha: f32 = 1)
{
    Swag.require(colorF(out, location, 0) == value)
    Swag.require(colorF(out, location, 1) == value)
    Swag.require(colorF(out, location, 2) == value)
    Swag.require(colorF(out, location, 3) == alpha)
}

// Fetches and size queries reach the texture that the bindings return for the descriptor.
#test
{
    var texture = expect Image.Texture.create({format: .Rgba32Float, width: 4, height: 2})
    for y in 2
    {
        for x in 4
        {
            texture.storeFloat(x, y, 0, 0, 0, 0, {cast(f32, x), cast(f32, y), 0.5, 1.0})
        }
    }

    var module = loadModule("texfetch.spv")
    let entry  = unwrap module.entry("main")
    var binds  = TestBindings{}
    binds.boundTexture = ref texture
    var quad = Gpu.SoftGpu.Spirv.FragmentQuad{}
    for l in 4
    {
        quad.inputs[l].varyings[0] = cast(u32, l)
        quad.inputs[l].varyings[1] = cast(u32, l & 1)
        quad.inputs[l].varyings[2] = 3
    }

    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds
    module.runFragmentQuad(entry, itf, ref quad)
    for l in 4
    {
        let out = ref quad.outputs[l]
        Swag.require(colorF(out, 1, 0) == cast(f32, l))
        Swag.require(colorF(out, 1, 1) == cast(f32, l & 1))
        Swag.require(colorF(out, 1, 2) == 0.5)
        Swag.require(colorF(out, 1, 3) == 1.0)
        Swag.require(out.colors[8] == 4)
        Swag.require(out.colors[9] == 2)
        Swag.require(out.colors[10] == 1)
        Swag.require(out.colors[11] == 7)
    }
}

// A 2D image with four mip levels: level zero holds `x + 10 y`, level one `100 + x + 4 y`, level two
// 250 and level three 300.
private func mippedTexture()->Image.Texture
{
    var texture = expect Image.Texture.create({format: .Rgba32Float, width: 8, height: 8, levels: 4})
    for y in 8
    {
        for x in 8
        {
            let v = cast(f32, x) + 10 * cast(f32, y)
            texture.storeFloat(x, y, 0, 0, 0, 0, {v, v, v, 1})
        }
    }

    for y in 4
    {
        for x in 4
        {
            let v = 100 + cast(f32, x) + 4 * cast(f32, y)
            texture.storeFloat(x, y, 0, 1, 0, 0, {v, v, v, 1})
        }
    }

    texture.clear(2, 0, {250, 250, 250, 1})
    texture.clear(3, 0, {300, 300, 300, 1})
    return texture
}

// Samples with bilinear and trilinear filtering, an implicit level of detail from the quad, explicit
// levels, gradients, offsets, projection and bias, and reads the sizes and levels.
//
// The lanes sit one quarter apart, so the footprint is two texels and the level of detail is one: each
// lane reads a texel center of level one, and the corner of four texels of level zero.
#test
{
    var texture = mippedTexture()
    var sampler = clampSampler()
    var binds   = TestBindings{}
    binds.addTexture(0, 0, 0, ref texture)
    binds.addSampler(0, 0, 0, ref sampler)
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds

    var words: [4] [8] u32
    for l in 4
    {
        words[l][0] = bits(0.125 + 0.25 * cast(f32, l & 1))
        words[l][1] = bits(0.125 + 0.25 * cast(f32, l >> 1))
    }

    let quad = runShading("image-sample-2d.spv", itf, words)
    for l in 4
    {
        let a   = cast(f32, l & 1)
        let b   = cast(f32, l >> 1)
        let out = ref quad.outputs[l]
        let one = 100 + a + 4 * b
        requireTexel(out, 0, one)
        requireTexel(out, 1, 5.5 + 2 * a + 20 * b)
        requireTexel(out, 2, one)
        Swag.require(colorF(out, 3, 0) == 1.0)
        Swag.require(colorF(out, 3, 1) == 1.0)
        Swag.require(colorF(out, 3, 2) == 4.0)
        requireTexel(out, 4, 106)
        Swag.require(out.colors[20] == 8)
        Swag.require(out.colors[21] == 8)
        Swag.require(out.colors[22] == 4)
        Swag.require(out.colors[23] == 4)
        requireTexel(out, 6, 7.5 + 2 * a + 20 * b)
        requireTexel(out, 7, one)
        requireTexel(out, 8, 250)
        requireTexel(out, 9, 0.5 * one + 125)
    }
}

// The level of detail query reports the level and the clamped level of detail.
#test
{
    var texture = mippedTexture()
    var sampler = clampSampler()
    var binds   = TestBindings{}
    binds.boundTexture = ref texture
    binds.boundSampler = ref sampler
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds

    // Lanes half a texture apart: a footprint of four texels, a level of detail of two.
    var words: [4] [8] u32
    for l in 4
    {
        words[l][0] = bits(0.25 + 0.5 * cast(f32, l & 1))
        words[l][1] = bits(0.25 + 0.5 * cast(f32, l >> 1))
    }

    var quad = runShading("image-sample-2d.spv", itf, words)
    for l in 4
    {
        Swag.require(colorF(quad.outputs[l], 3, 0) == 2.0)
        Swag.require(colorF(quad.outputs[l], 3, 1) == 2.0)
        Swag.require(colorF(quad.outputs[l], 3, 2) == 4.0)
    }

    // Without a mip filter the sampler only reads level zero.
    sampler.mipFilter = .None
    quad = runShading("image-sample-2d.spv", itf, words)
    for l in 4
    {
        Swag.require(colorF(quad.outputs[l], 3, 0) == 0.0)
        Swag.require(colorF(quad.outputs[l], 3, 1) == 2.0)
    }

    // A footprint beyond the last level clamps the level read, not the level of detail.
    for l in 4
    {
        words[l][0] = bits(0.125 + 4.0 * cast(f32, l & 1))
        words[l][1] = bits(0.125 + 4.0 * cast(f32, l >> 1))
    }

    sampler.mipFilter = .Linear
    quad = runShading("image-sample-2d.spv", itf, words)
    for l in 4
    {
        Swag.require(colorF(quad.outputs[l], 3, 0) == 3.0)
        Swag.require(colorF(quad.outputs[l], 3, 1) == 5.0)
    }
}

// A cube map: each face is read through its center direction, and an off-center direction on the
// +X face reads the corner of four texels.
#test
{
    var texture = expect Image.Texture.create({format: .Rgba32Float, dimension: .Cube, width: 4, height: 4})
    for face in 6
    {
        for y in 4
        {
            for x in 4
            {
                let v = 100 * cast(f32, face) + cast(f32, x) + 4 * cast(f32, y)
                texture.storeFloat(x, y, 0, 0, cast(u32, face), 0, {v, v, v, 1})
            }
        }
    }

    var sampler = clampSampler()
    var binds   = TestBindings{}
    binds.boundTexture = ref texture
    binds.boundSampler = ref sampler
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds

    let directions: [8] [3] f32 = [
        [1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0],
        [0, 0, 1], [0, 0, -1], [1, 0.5, 0], [-1, 0, 0]]
    let expected: [8] f32 = [7.5, 107.5, 207.5, 307.5, 407.5, 507.5, 3.5, 107.5]
    for run in 2
    {
        var words: [4] [8] u32
        for l in 4
        {
            for c in 3
            {
                words[l][c] = bits(directions[run * 4 + l][c])
            }
        }

        let quad = runShading("image-cube.spv", itf, words)
        for l in 4
        {
            let out = ref quad.outputs[l]
            requireTexel(out, 0, expected[run * 4 + l])
            requireTexel(out, 1, expected[run * 4 + l])
            Swag.require(out.colors[8] == 4)
            Swag.require(out.colors[9] == 4)
            Swag.require(out.colors[10] == 1)
        }
    }
}

// An array texture: a float layer rounds to nearest even when sampled and an integer layer is
// fetched as it is.
#test
{
    var texture = expect Image.Texture.create({format: .Rgba32Float, dimension: .Array2D, width: 4, height: 4, layers: 4})
    for layer in 4
    {
        for y in 4
        {
            for x in 4
            {
                let v = 1000 * cast(f32, layer) + cast(f32, x) + 10 * cast(f32, y)
                texture.storeFloat(x, y, 0, 0, cast(u32, layer), 0, {v, v, v, 1})
            }
        }
    }

    var sampler = clampSampler()
    var binds   = TestBindings{}
    binds.boundTexture = ref texture
    binds.boundSampler = ref sampler
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds

    let layers:  [4] f32 = [0.0, 1.5, 2.5, 3.2]
    let rounded: [4] f32 = [0, 2, 2, 3]
    var words:   [4] [8] u32
    for l in 4
    {
        words[l][0] = bits(0.5 + 0.25 * cast(f32, l & 1))
        words[l][1] = bits(0.5 + 0.25 * cast(f32, l >> 1))
        words[l][2] = bits(layers[l])
    }

    let quad = runShading("image-array.spv", itf, words)
    for l in 4
    {
        let out = ref quad.outputs[l]
        requireTexel(out, 0, 1000 * rounded[l] + (1.5 + cast(f32, l & 1)) + 10 * (1.5 + cast(f32, l >> 1)))
        requireTexel(out, 1, 1000 * cast(f32, l) + 21)
        Swag.require(out.colors[8] == 4)
        Swag.require(out.colors[9] == 4)
        Swag.require(out.colors[10] == 4)
        Swag.require(out.colors[11] == 1)
    }
}

// A 3D texture: eight texels blend at a corner, level one is fetched, and both sizes are reported.
#test
{
    var texture = expect Image.Texture.create({format: .Rgba32Float, dimension: .Texture3D, width: 4, height: 4, depth: 4, levels: 2})
    for z in 4
    {
        for y in 4
        {
            for x in 4
            {
                let v = cast(f32, x) + 10 * cast(f32, y) + 100 * cast(f32, z)
                texture.storeFloat(x, y, z, 0, 0, 0, {v, v, v, 1})
            }
        }
    }

    for z in 2
    {
        for y in 2
        {
            for x in 2
            {
                let v = 1000 + cast(f32, x) + 2 * cast(f32, y) + 4 * cast(f32, z)
                texture.storeFloat(x, y, z, 1, 0, 0, {v, v, v, 1})
            }
        }
    }

    var sampler = clampSampler()
    var binds   = TestBindings{}
    binds.boundTexture = ref texture
    binds.boundSampler = ref sampler
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds

    var words: [4] [8] u32
    for l in 4
    {
        words[l][0] = bits(0.5 + 0.25 * cast(f32, l & 1))
        words[l][1] = bits(0.5 + 0.25 * cast(f32, l >> 1))
        words[l][2] = bits(0.5)
    }

    let quad = runShading("image-volume.spv", itf, words)
    for l in 4
    {
        let out      = ref quad.outputs[l]
        let expected = (1.5 + cast(f32, l & 1)) + 10 * (1.5 + cast(f32, l >> 1)) + 150
        requireTexel(out, 0, expected)
        requireTexel(out, 1, expected)
        Swag.require(out.colors[8] == 4)
        Swag.require(out.colors[9] == 4)
        Swag.require(out.colors[10] == 4)
        Swag.require(out.colors[11] == 2)
        Swag.require(out.colors[12] == 2)
        Swag.require(out.colors[13] == 2)
        Swag.require(out.colors[14] == 2)
        requireTexel(out, 4, 1005)
    }
}

// A comparing sampler: the depth reference is compared with the four texels of a corner, passing with
// less or equal, and the share that passes is returned; the gather returns the four results.
#test
{
    var texture = expect Image.Texture.create({format: .Depth32Float, width: 2, height: 2})
    texture.storeFloat(0, 0, 0, 0, 0, 0, {0.25, 0, 0, 1})
    texture.storeFloat(1, 0, 0, 0, 0, 0, {0.5, 0, 0, 1})
    texture.storeFloat(0, 1, 0, 0, 0, 0, {0.75, 0, 0, 1})
    texture.storeFloat(1, 1, 0, 0, 0, 0, {1.0, 0, 0, 1})

    var sampler = clampSampler()
    sampler.compare = true
    var binds = TestBindings{}
    binds.boundTexture = ref texture
    binds.boundSampler = ref sampler
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds

    let refs:    [4] f32     = [0.0, 0.5, 0.6, 1.0]
    let shares:  [4] f32     = [1.0, 0.75, 0.5, 0.25]
    let gathers: [4] [4] f32 = [[1, 1, 1, 1], [1, 1, 1, 0], [1, 1, 0, 0], [0, 1, 0, 0]]
    var words:   [4] [8] u32
    for l in 4
    {
        words[l][0] = bits(0.5)
        words[l][1] = bits(0.5)
        words[l][2] = bits(refs[l])
    }

    let quad = runShading("image-shadow.spv", itf, words)
    for l in 4
    {
        let out = ref quad.outputs[l]
        Swag.require(colorF(out, 0, 0) == shares[l])
        Swag.require(colorF(out, 1, 0) == shares[l])
        for c in 4
        {
            Swag.require(colorF(out, 2, c) == gathers[l][c])
        }
    }
}

// Gathers return one channel of the four texels of a corner, bottom-left first as the specification
// orders them, with or without a constant offset.
#test
{
    var texture = expect Image.Texture.create({format: .Rgba32Float, width: 4, height: 4})
    for y in 4
    {
        for x in 4
        {
            let v = cast(f32, x) + 10 * cast(f32, y)
            texture.storeFloat(x, y, 0, 0, 0, 0, {v, v + 100, v + 200, v + 300})
        }
    }

    var sampler = clampSampler()
    var binds   = TestBindings{}
    binds.boundTexture = ref texture
    binds.boundSampler = ref sampler
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds

    var words: [4] [8] u32
    for l in 4
    {
        words[l][0] = bits(0.5)
        words[l][1] = bits(0.5)
    }

    let quad = runShading("image-gather.spv", itf, words)
    let base:  [4] f32 = [21, 22, 12, 11]
    let moved: [4] f32 = [32, 33, 23, 22]
    for l in 4
    {
        let out = ref quad.outputs[l]
        for channel in 4
        {
            for c in 4
            {
                Swag.require(colorF(out, cast(u32, channel), cast(u32, c)) == base[c] + 100 * cast(f32, channel))
            }
        }

        for c in 4
        {
            Swag.require(colorF(out, 4, cast(u32, c)) == moved[c] + 200)
        }
    }
}

// A multisampled image: one sample is fetched and the size and sample count are reported.
#test
{
    var texture = expect Image.Texture.create({format: .Rgba32Float, width: 4, height: 2, samples: 4})
    for s in 4
    {
        texture.storeFloat(1, 0, 0, 0, 0, cast(u32, s), {cast(f32, s + 1), 10, 100, 1000})
    }

    var binds = TestBindings{}
    binds.boundTexture = ref texture
    let itf:   Gpu.SoftGpu.Spirv.IBindings = ref binds
    var words: [4] [8] u32
    for l in 4
    {
        words[l][0] = cast(u32, l)
    }

    let quad = runShading("image-multisample.spv", itf, words)
    for l in 4
    {
        let out = ref quad.outputs[l]
        Swag.require(colorF(out, 0, 0) == cast(f32, l + 1))
        Swag.require(colorF(out, 0, 1) == 10)
        Swag.require(colorF(out, 0, 2) == 100)
        Swag.require(colorF(out, 0, 3) == 1000)
        Swag.require(out.colors[4] == 4)
        Swag.require(out.colors[5] == 2)
        Swag.require(out.colors[6] == 4)
        Swag.require(out.colors[7] == 0)
    }
}

// An unsigned integer image: fetches return the integers and read zeros out of range, and a sample
// without filtering returns the same integers.
#test
{
    var texture = expect Image.Texture.create({format: .R32Uint, width: 4, height: 2})
    for y in 2
    {
        for x in 4
        {
            texture.storeUint(x, y, 0, 0, 0, 0, [cast(u32, x + 10 * y), 0, 0, 1])
        }
    }

    var sampler: Image.Sampler = {addressU: .ClampToEdge, addressV: .ClampToEdge, magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None}
    var binds = TestBindings{}
    binds.boundTexture = ref texture
    binds.boundSampler = ref sampler
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds

    let texels: [4] [2] u32 = [[0, 0], [3, 1], [5, 0], [1, 7]]
    var words:  [4] [8] u32
    for l in 4
    {
        words[l][0] = texels[l][0]
        words[l][1] = texels[l][1]
        words[l][4] = bits((cast(f32, texels[l][0]) + 0.5) / 4)
        words[l][5] = bits((cast(f32, texels[l][1]) + 0.5) / 2)
    }

    let quad = runShading("image-uint.spv", itf, words)
    for l in 4
    {
        let out    = ref quad.outputs[l]
        let inside = texels[l][0] < 4 and texels[l][1] < 2
        Swag.require(out.colors[0] == (inside ? texels[l][0] + 10 * texels[l][1] : 0))
        Swag.require(out.colors[1] == 0)
        Swag.require(out.colors[2] == 0)
        Swag.require(out.colors[3] == (inside ? 1 : 0))

        // The sample clamps to the edge texel.
        let x = Math.min(texels[l][0], 3)
        let y = Math.min(texels[l][1], 1)
        Swag.require(out.colors[4] == x + 10 * y)
        Swag.require(out.colors[7] == 1)
        Swag.require(out.colors[8] == 4)
        Swag.require(out.colors[9] == 2)
        Swag.require(out.colors[10] == 1)
    }
}

// A table of textures indexed with a non-uniform index: each lane reads its own texture, and an unbound
// descriptor reads zeros and reports zero sizes.
#test
{
    var first  = expect Image.Texture.create({format: .Rgba32Float, width: 2, height: 2})
    var second = expect Image.Texture.create({format: .Rgba32Float, width: 4, height: 4, levels: 3})
    var third  = expect Image.Texture.create({format: .Rgba32Float, width: 1, height: 1})
    first.clear(0, 0, {1, 2, 3, 4})
    second.clear(0, 0, {5, 6, 7, 8})
    third.clear(0, 0, {9, 10, 11, 12})

    var sampler = clampSampler()
    var binds   = TestBindings{}
    binds.addTexture(0, 0, 0, ref first)
    binds.addTexture(0, 0, 1, ref second)
    binds.addTexture(0, 0, 2, ref third)
    binds.addSampler(0, 1, 0, ref sampler)
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds

    let indices: [4] u32     = [2, 0, 1, 3]
    let colors:  [4] [4] f32 = [[9, 10, 11, 12], [1, 2, 3, 4], [5, 6, 7, 8], [0, 0, 0, 0]]
    let sizes:   [4] [4] u32 = [[1, 1, 1, 0], [2, 2, 1, 0], [4, 4, 3, 0], [0, 0, 0, 0]]
    var words:   [4] [8] u32
    for l in 4
    {
        words[l][0] = indices[l]
        words[l][4] = bits(0.3)
        words[l][5] = bits(0.6)
    }

    let quad = runShading("image-bindless.spv", itf, words)
    for l in 4
    {
        for c in 4
        {
            Swag.require(colorF(quad.outputs[l], 0, cast(u32, c)) == colors[l][c])
            Swag.require(quad.outputs[l].colors[4 + c] == sizes[l][c])
        }
    }
}

// Storage images: loads and stores use the mip level that the descriptor names, accesses outside the
// level are ignored, and a layered integer image is read and written by layer.
#test
{
    for level in 2
    {
        var image = expect Image.Texture.create({format: .Rgba32Float, width: 4, height: 4, levels: 2})
        for y in 4
        {
            for x in 4
            {
                image.storeFloat(x, y, 0, 0, 0, 0, {cast(f32, x + 10 * y), 5, 0, 1})
            }
        }

        for y in 2
        {
            for x in 2
            {
                image.storeFloat(x, y, 0, 1, 0, 0, {1000 + cast(f32, x + 2 * y), 5, 0, 1})
            }
        }

        var layered = expect Image.Texture.create({format: .R32Uint, dimension: .Array2D, width: 4, height: 4, layers: 2})
        for y in 4
        {
            for x in 4
            {
                layered.storeUint(x, y, 0, 0, 1, 0, [cast(u32, x + 10 * y), 0, 0, 1])
            }
        }

        var module = loadModule("image-storage.spv")
        let entry  = unwrap module.entry("main")
        var binds  = TestBindings{}
        binds.addTexture(0, 0, 0, ref image, cast(u32, level))
        binds.addTexture(0, 1, 0, ref layered)
        let out = binds.addZeroBuffer(0, 2, 0, 4)
        let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds
        module.runCompute(entry, itf, [1, 1, 1])

        let extent = level == 0 ? 4 : 2
        for y in 4
        {
            for x in 4
            {
                // The level named by the descriptor is rewritten where it exists, the other is untouched.
                let level0 = image.fetchFloat(x, y, 0, 0, 0, 0)
                let level1 = image.fetchFloat(x, y, 0, 1, 0, 0)
                if level == 0
                {
                    let v = cast(f32, x + 10 * y)
                    Swag.require(level0.x == 2 * v + 1)
                    Swag.require(level0.y == 11)
                    Swag.require(level0.z == 1)
                    Swag.require(level0.w == 3)
                }
                else
                {
                    Swag.require(level0.x == cast(f32, x + 10 * y))
                    Swag.require(level0.y == 5)
                    if x < extent and y < extent
                    {
                        let v = 1000 + cast(f32, x + 2 * y)
                        Swag.require(level1.x == 2 * v + 1)
                        Swag.require(level1.y == 11)
                    }
                }

                let layer0 = layered.fetchUint(x, y, 0, 0, 0, 0)
                let layer1 = layered.fetchUint(x, y, 0, 0, 1, 0)
                Swag.require(layer0[0] == 100 + cast(u32, y))
                Swag.require(layer1[0] == cast(u32, x + 10 * y) + 7 + cast(u32, x))
            }
        }

        Swag.require(binds.word(out, 0) == cast(u32, extent))
        Swag.require(binds.word(out, 1) == cast(u32, extent))
        Swag.require(binds.word(out, 2) == 2)
    }
}

// A storage image descriptor left null reads zeros and ignores writes.
#test
{
    var image = expect Image.Texture.create({format: .Rgba32Float, width: 4, height: 4})
    image.clear(0, 0, {3, 0, 0, 1})
    var module = loadModule("image-storage.spv")
    let entry  = unwrap module.entry("main")
    var binds  = TestBindings{}
    binds.addTexture(0, 0, 0, ref image)
    let out = binds.addZeroBuffer(0, 2, 0, 4)
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds
    module.runCompute(entry, itf, [1, 1, 1])
    Swag.require(image.fetchFloat(2, 3, 0, 0, 0, 0).x == 7)
    Swag.require(binds.word(out, 0) == 4)
    Swag.require(binds.word(out, 1) == 4)
    Swag.require(binds.word(out, 2) == 0)
}
