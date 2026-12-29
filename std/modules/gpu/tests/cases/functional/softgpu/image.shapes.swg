#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

private func near(a, b: f32, tolerance: f32 = 0.0001)->bool => Math.abs(a - b) <= tolerance

#test
{
    // 2x2x2 volume holding x + 2y + 4z.
    var volume = expect Image.Texture.create({dimension: .Texture3D, width: 2, height: 2, depth: 2, format: .R32Float})
    for z in 2_s32
    {
        for y in 2_s32
        {
            for x in 2_s32
            {
                let value = cast(f32, x + 2 * y + 4 * z)
                volume.storeFloat(x, y, z, 0, 0, 0, {value, 0, 0, 1})
            }
        }
    }

    var sampler: Image.Sampler = {mipFilter: .None}
    let center:  SampleRequest = {coord: {0.5, 0.5, 0.5}, lodMode: .Explicit}
    Swag.require(Sampling.sample(ref volume, ref sampler, center).x == 3.5)

    let corner: SampleRequest = {coord: {0.75, 0.75, 0.75}, lodMode: .Explicit}
    Swag.require(Sampling.sample(ref volume, ref sampler, corner).x == 7)
    let origin: SampleRequest = {coord: {0.25, 0.25, 0.25}, lodMode: .Explicit}
    Swag.require(Sampling.sample(ref volume, ref sampler, origin).x == 0)

    // At z = 0 the repeat mode blends the last slice (5.5 on average) with the first (1.5).
    let back: SampleRequest = {coord: {0.5, 0.5, 0}, lodMode: .Explicit}
    Swag.require(Sampling.sample(ref volume, ref sampler, back).x == 3.5)
    sampler.addressW = .ClampToEdge
    Swag.require(Sampling.sample(ref volume, ref sampler, back).x == 1.5)
    let third: SampleRequest = {coord: {0.5, 0.5, 0.375}, lodMode: .Explicit}
    Swag.require(Sampling.sample(ref volume, ref sampler, third).x == 1.5 + 4 * 0.25)

    // The footprint of a volume includes its depth: 2 slices per pixel along w is level one.
    Swag.require(Sampling.size(ref volume, 0) == [2, 2, 2, 0])
    Swag.require(volume.levels == 1)
}

#test
{
    var array = expect Image.Texture.create({dimension: .Array2D, width: 2, height: 2, layers: 3, format: .Rgba32Float})
    for layer in 3
    {
        let value = cast(f32, 10 * (layer + 1))
        array.clear(0, layer, {value, value, value, 1})
    }

    let sampler: Image.Sampler = {mipFilter: .None}

    func layerValue(array: *const Image.Texture, sampler: *const Image.Sampler, layer: f32)->f32
    {
        let request: SampleRequest = {coord: {0.5, 0.5, 0}, layer: layer, lodMode: .Explicit}
        return Sampling.sample(array, sampler, request).x
    }

    Swag.require(layerValue(ref array, ref sampler, 0) == 10)
    Swag.require(layerValue(ref array, ref sampler, 1.4) == 20)
    Swag.require(layerValue(ref array, ref sampler, 1.5) == 30)
    Swag.require(layerValue(ref array, ref sampler, 0.5) == 10)
    Swag.require(layerValue(ref array, ref sampler, 2.5) == 30)
    Swag.require(layerValue(ref array, ref sampler, 7) == 30)
    Swag.require(layerValue(ref array, ref sampler, -3) == 10)
    Swag.require(Sampling.size(ref array, 0) == [2, 2, 3, 0])
}

#test
{
    // 2x2 depth texture: [0.2 0.8] over [0.4 0.6].
    var depth = makeTexture2D(.Depth32Float, 2, 2)
    depth.storeFloat(0, 0, 0, 0, 0, 0, {0.2, 0, 0, 0})
    depth.storeFloat(1, 0, 0, 0, 0, 0, {0.8, 0, 0, 0})
    depth.storeFloat(0, 1, 0, 0, 0, 0, {0.4, 0, 0, 0})
    depth.storeFloat(1, 1, 0, 0, 0, 0, {0.6, 0, 0, 0})

    var shadow: Image.Sampler = {compare: true, mipFilter: .None, addressU: .ClampToEdge, addressV: .ClampToEdge}

    func lookup(depth: *const Image.Texture, shadow: *const Image.Sampler, u, v, reference: f32)->f32
    {
        let request: SampleRequest = {coord: {u, v, 0}, lodMode: .Explicit, reference: reference}
        return Sampling.sample(depth, shadow, request).x
    }

    // Bilinear weights of the pass/fail results: the percentage of lit texels.
    Swag.require(lookup(ref depth, ref shadow, 0.5, 0.5, 0.5) == 0.5)
    Swag.require(lookup(ref depth, ref shadow, 0.25, 0.5, 0.5) == 0)
    Swag.require(lookup(ref depth, ref shadow, 0.75, 0.5, 0.5) == 1)
    Swag.require(lookup(ref depth, ref shadow, 0.75, 0.25, 0.5) == 1)
    Swag.require(lookup(ref depth, ref shadow, 0.5, 0.25, 0.5) == 0.5)
    Swag.require(lookup(ref depth, ref shadow, 0.5, 0.25, 0.1) == 1)
    Swag.require(lookup(ref depth, ref shadow, 0.5, 0.25, 0.9) == 0)

    // Equal depths pass.
    Swag.require(lookup(ref depth, ref shadow, 0.75, 0.25, 0.8) == 1)
    Swag.require(lookup(ref depth, ref shadow, 0.75, 0.25, 0.8001) == 0)

    // Nearest filtering returns a single comparison.
    shadow.magFilter = .Nearest
    shadow.minFilter = .Nearest
    Swag.require(lookup(ref depth, ref shadow, 0.75, 0.25, 0.5) == 1)
    Swag.require(lookup(ref depth, ref shadow, 0.25, 0.75, 0.5) == 0)
}

#test
{
    var texture = makeRamp(4, 4, 1)

    // The four texels around (0.5, 0.5) from the bottom-left, going clockwise (row below first).
    let sampler: Image.Sampler = {}
    let request: SampleRequest = {coord: {0.5, 0.5, 0}}
    let texels = Sampling.gather(ref texture, ref sampler, request)
    Swag.require(texels.x == 21 and texels.y == 22 and texels.z == 12 and texels.w == 11)

    // Wrapping and a constant offset apply to the footprint.
    let wrapped = Sampling.gather(ref texture, ref sampler, {coord: {0, 0, 0}})
    Swag.require(wrapped.x == 3 + 0 and wrapped.y == 0 and wrapped.z == 30 and wrapped.w == 33)
    let shifted = Sampling.gather(ref texture, ref sampler, {coord: {0.5, 0.5, 0}, offset: [1, -1, 0]})
    Swag.require(shifted.x == 12 and shifted.y == 13 and shifted.z == 3 and shifted.w == 2)
}
