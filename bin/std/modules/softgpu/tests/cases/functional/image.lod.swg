using Swag, Core, SoftGpu.Image

private func implicit(u, v, dudx, dvdy: f32, bias: f32 = 0)->SampleRequest
{
    return {coord: {u, v, 0}, dPdx: {dudx, 0, 0}, dPdy: {0, dvdy, 0}, bias: bias}
}

private func near(a, b: f32, tolerance: f32 = 0.0001)->bool => Math.abs(a - b) <= tolerance

#test
{
    // Level k of this 8x8 texture holds 100 * (k + 1), and the footprint picks the level.
    var texture = makeRamp(8, 8, 4)
    let sampler: Sampler = {}
    let center  = 0.4375

    // One texel per pixel reads level zero at a texel center.
    Swag.require(Sampling.sample(ref texture, ref sampler, implicit(center, center, 1.0 / 8, 1.0 / 8)).x == 3 + 30)

    // Two, four and eight texels per pixel read levels one, two and three; the larger axis wins.
    Swag.require(Sampling.sample(ref texture, ref sampler, implicit(0.5, 0.5, 2.0 / 8, 1.0 / 8)).x == 200)
    Swag.require(Sampling.sample(ref texture, ref sampler, implicit(0.5, 0.5, 1.0 / 8, 4.0 / 8)).x == 300)
    Swag.require(Sampling.sample(ref texture, ref sampler, implicit(0.5, 0.5, 8.0 / 8, 4.0 / 8)).x == 400)
    Swag.require(Sampling.sample(ref texture, ref sampler, implicit(0.5, 0.5, 64.0 / 8, 4.0 / 8)).x == 400)

    // Magnification and zero derivatives stay on level zero.
    Swag.require(Sampling.sample(ref texture, ref sampler, implicit(center, center, 0.5 / 8, 0.25 / 8)).x == 33)
    Swag.require(Sampling.sample(ref texture, ref sampler, implicit(center, center, 0, 0)).x == 33)

    // Three texels per pixel is lod log2(3), 1.5849625: a blend of levels one and two.
    let blended = Sampling.sample(ref texture, ref sampler, implicit(0.5, 0.5, 3.0 / 8, 1.0 / 8)).x
    Swag.require(near(blended, 200 + 100 * 0.5849625))

    // The request bias moves the level, the Gradient mode ignores it, an explicit lod does not need derivatives.
    Swag.require(Sampling.sample(ref texture, ref sampler, implicit(0.5, 0.5, 1.0 / 8, 1.0 / 8, 2)).x == 300)
    var gradient = implicit(0.5, 0.5, 1.0 / 8, 1.0 / 8, 2)
    gradient.lodMode = .Gradient
    Swag.require(near(Sampling.sample(ref texture, ref sampler, gradient).x, 38.5))
    let explicit: SampleRequest = {coord: {0.5, 0.5, 0}, lodMode: .Explicit, lod: 2, bias: 5}
    Swag.require(Sampling.sample(ref texture, ref sampler, explicit).x == 300)
}

#test
{
    // A shorter derivative on one axis does not matter: only the larger one is the footprint.
    var texture = makeRamp(8, 8, 4)
    let sampler: Sampler = {}
    var request = implicit(0.5, 0.5, 0, 0)
    request.dPdx = {0.25, 0.25, 0}
    request.dPdy = {-0.125, 0.125, 0}

    // |dPdx| in texels is 2 * sqrt(2): lod 1.5.
    Swag.require(near(Sampling.sample(ref texture, ref sampler, request).x, 250, 0.01))
}

#test
{
    // The ramp holds x + 10 * y; with a horizontal footprint of four texels the four taps of an
    // anisotropic sample average the ramp along x and stay on level zero.
    var texture = makeRamp(8, 8, 4)
    var sampler: Sampler = {maxAnisotropy: 8}
    let request = implicit(0.5, 0.5, 4.0 / 8, 1.0 / 8)
    let sharp   = Sampling.sample(ref texture, ref sampler, request).x
    Swag.require(near(sharp, 3.5 + 35, 0.0002))

    // Without anisotropy the same footprint reads level two.
    sampler.maxAnisotropy = 1
    Swag.require(Sampling.sample(ref texture, ref sampler, request).x == 300)

    // Two taps are all that is allowed: the level of detail is log2(4 / 2) = 1.
    sampler.maxAnisotropy = 2
    Swag.require(Sampling.sample(ref texture, ref sampler, request).x == 200)
}

#test
{
    // Where the footprint is long on y it is y that is spread.
    var texture = makeRamp(8, 8, 4)
    let sampler: Sampler = {maxAnisotropy: 8}
    let request = implicit(0.5, 0.5, 1.0 / 8, 4.0 / 8)
    Swag.require(near(Sampling.sample(ref texture, ref sampler, request).x, 3.5 + 35, 0.0002))
}

#test
{
    var texture                = makeRamp(8, 8, 4)
    let sampler: Sampler       = {}
    let request: SampleRequest = {coord: {0.5, 0.5, 0}, dPdx: {0.25, 0, 0}, dPdy: {0, 0.25, 0}}
    let lod                    = Sampling.queryLod(ref texture, ref sampler, request)
    Swag.require(lod.x == 1 and lod.y == 1)

    var biased: Sampler = {lodBias: 0.5, mipFilter: .Nearest}
    let nearestLod      = Sampling.queryLod(ref texture, ref biased, request)
    Swag.require(nearestLod.x == 1 and nearestLod.y == 1.5)
    biased.mipFilter = .None
    Swag.require(Sampling.queryLod(ref texture, ref biased, request).x == 0)

    // Level 3 is the last: the first value stops there, the second does not.
    let far: SampleRequest = {coord: {0.5, 0.5, 0}, dPdx: {64, 0, 0}, dPdy: {0, 8, 0}}
    let beyond = Sampling.queryLod(ref texture, ref sampler, far)
    Swag.require(beyond.x == 3 and beyond.y == 9)
}

#test
{
    // The logarithm and exponential match numpy float32 results within a few ulp and are monotonic.
    const Inputs: [8] f32 = [1, 1.5, 3, 0.1, 100, 1e-20, 12345.678, 0.99999994]
    const Logs:   [8] f32 = [0, 0.5849625, 1.5849625, -3.3219281, 6.6438562, -66.4385619, 13.5917184, -8.6e-8]
    for value, index in Inputs
    {
        Swag.require(near(log2F(value), Logs[index], 0.0001))
    }

    Swag.require(log2F(8) == 3 and log2F(0.25) == -2 and log2F(0) == -1000 and log2F(-1) == -1000)
    Swag.require(exp2F(0) == 1 and exp2F(3) == 8 and exp2F(-2) == 0.25 and exp2F(10) == 1024)
    Swag.require(near(exp2F(0.5), 1.41421356, 0.000001) and near(exp2F(-0.5), 0.70710678, 0.000001))
    Swag.require(exp2F(-200) == 0 and exp2F(200) == Swag.F32.Max)
    var last = log2F(1.0)
    for step in 1 until 2000
    {
        let current = log2F(1 + cast(f32, step) * 0.001)
        Swag.require(current > last)
        last = current
    }
}
