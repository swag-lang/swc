#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

private func nearest(mode: Image.AddressMode)->Image.Sampler
{
    return {addressU: mode, addressV: mode, magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None}
}

#test
{
    var texture = makeRamp(4, 4, 1)
    let repeat  = nearest(.Repeat)

    // Texel (1, 2) holds 1 + 20.
    Swag.require(sampleLod(ref texture, ref repeat, 0.3, 0.6) == 21)
    Swag.require(sampleLod(ref texture, ref repeat, 0, 0) == 0)
    Swag.require(sampleLod(ref texture, ref repeat, 0.99, 0.99) == 33)

    // The edge between texels belongs to the next texel.
    Swag.require(sampleLod(ref texture, ref repeat, 0.25, 0.5) == 21)
}

#test
{
    var texture = makeRamp(4, 4, 1)

    // u = 1.25 selects index 5 of 4 texels, u = -0.125 selects index -1.
    let tiled       = nearest(.Repeat)
    let mirrored    = nearest(.MirroredRepeat)
    let clamped     = nearest(.ClampToEdge)
    let mirrorClamp = nearest(.MirrorClampToEdge)
    Swag.require(sampleLod(ref texture, ref tiled, 1.25, 0) == 1)
    Swag.require(sampleLod(ref texture, ref mirrored, 1.25, 0) == 2)
    Swag.require(sampleLod(ref texture, ref clamped, 1.25, 0) == 3)
    Swag.require(sampleLod(ref texture, ref mirrorClamp, 1.25, 0) == 3)
    Swag.require(sampleLod(ref texture, ref tiled, -0.125, 0) == 3)
    Swag.require(sampleLod(ref texture, ref mirrored, -0.125, 0) == 0)
    Swag.require(sampleLod(ref texture, ref clamped, -0.125, 0) == 0)
    Swag.require(sampleLod(ref texture, ref mirrorClamp, -0.125, 0) == 0)
    Swag.require(sampleLod(ref texture, ref mirrorClamp, -1.125, 0) == 3)

    // The mirrored period is twice the size: index 7 is texel 0 and index 8 is texel 0 again of a repeat.
    Swag.require(sampleLod(ref texture, ref mirrored, 1.875, 0) == 0)
    Swag.require(sampleLod(ref texture, ref mirrored, 2.125, 0) == 0)
    Swag.require(sampleLod(ref texture, ref mirrored, 2.625, 0) == 2)

    var border = nearest(.ClampToBorder)
    Swag.require(sampleLod(ref texture, ref border, 1.25, 0) == 0)
    border.borderColor = .OpaqueWhite
    Swag.require(sampleLod(ref texture, ref border, 1.25, 0) == 1)
    Swag.require(sampleLod(ref texture, ref border, 0.6, 0.6) == 22)
    let request: SampleRequest = {coord: {1.25, 0, 0}, lodMode: .Explicit}
    let color = Sampling.sample(ref texture, ref border, request)
    Swag.require(color.x == 1 and color.y == 1 and color.z == 1 and color.w == 1)
    border.borderColor = .OpaqueBlack
    Swag.require(Sampling.sample(ref texture, ref border, request).w == 1)
}

#test
{
    var texture = makeRamp(4, 4, 1)
    var linear: Image.Sampler = {mipFilter: .None}

    // Half-way between texel centers: the average of the four texels around.
    Swag.require(sampleLod(ref texture, ref linear, 0.5, 0.5) == 16.5)
    Swag.require(sampleLod(ref texture, ref linear, 0.375, 0.125) == 1)
    Swag.require(sampleLod(ref texture, ref linear, 0.4375, 0.125) == 1.25)
    Swag.require(sampleLod(ref texture, ref linear, 0.375, 0.1875) == 3.5)

    // u = 0 is half a texel before the first center: the last texel and the first are blended.
    Swag.require(sampleLod(ref texture, ref linear, 0, 0.125) == 1.5)
    linear.addressU = .ClampToEdge
    Swag.require(sampleLod(ref texture, ref linear, 0, 0.125) == 0)
    linear.addressU = .MirroredRepeat
    Swag.require(sampleLod(ref texture, ref linear, 0, 0.125) == 0)
    linear.addressU    = .ClampToBorder
    linear.borderColor = .OpaqueWhite
    Swag.require(sampleLod(ref texture, ref linear, 0, 0.125) == 0.5)
}

// The reference must not move when the coordinate is exactly a texel center.
#test
{
    var texture = makeRamp(8, 2, 1)
    let linear: Image.Sampler = {mipFilter: .None}
    for x in 8
    {
        let center = (cast(f32, x) + 0.5) / 8
        Swag.require(sampleLod(ref texture, ref linear, center, 0.25) == cast(f32, x))
    }
}

#test
{
    var texture = makeRamp(4, 4, 3)
    var trilinear: Image.Sampler = {}

    Swag.require(sampleLod(ref texture, ref trilinear, 0.375, 0.125, 0) == 1)
    Swag.require(sampleLod(ref texture, ref trilinear, 0.375, 0.125, 1) == 200)
    Swag.require(sampleLod(ref texture, ref trilinear, 0.375, 0.125, 2) == 300)
    Swag.require(sampleLod(ref texture, ref trilinear, 0.375, 0.125, 0.25) == 0.75 * 1 + 0.25 * 200)
    Swag.require(sampleLod(ref texture, ref trilinear, 0.375, 0.125, 1.5) == 250)
    Swag.require(sampleLod(ref texture, ref trilinear, 0.375, 0.125, 5) == 300)
    Swag.require(sampleLod(ref texture, ref trilinear, 0.375, 0.125, -3) == 1)

    // Level of detail clamps and biases of the sampler.
    trilinear.minLod = 1
    Swag.require(sampleLod(ref texture, ref trilinear, 0.375, 0.125, 0) == 200)
    trilinear.minLod = 0
    trilinear.maxLod = 1.5
    Swag.require(sampleLod(ref texture, ref trilinear, 0.375, 0.125, 2) == 250)
    trilinear.maxLod  = 1000
    trilinear.lodBias = 1
    Swag.require(sampleLod(ref texture, ref trilinear, 0.375, 0.125, 0) == 200)

    // Without a mip filter only level zero is read, whatever the level of detail.
    let flat: Image.Sampler = {mipFilter: .None}
    Swag.require(sampleLod(ref texture, ref flat, 0.375, 0.125, 1.5) == 1)

    // A nearest mip filter takes ceil(lod + 1/2) - 1 above one half.
    let stepped: Image.Sampler = {mipFilter: .Nearest}
    Swag.require(sampleLod(ref texture, ref stepped, 0.375, 0.125, 0.5) == 1)
    Swag.require(sampleLod(ref texture, ref stepped, 0.375, 0.125, 0.5001) == 200)
    Swag.require(sampleLod(ref texture, ref stepped, 0.375, 0.125, 1.5) == 200)
    Swag.require(sampleLod(ref texture, ref stepped, 0.375, 0.125, 1.5001) == 300)
    Swag.require(sampleLod(ref texture, ref stepped, 0.375, 0.125, 9) == 300)
}

// Magnification and minification filters are told apart by the sign of the level of detail.
#test
{
    var texture = makeRamp(4, 4, 2)
    let sampler: Image.Sampler = {magFilter: .Nearest, minFilter: .Linear, mipFilter: .None}
    Swag.require(sampleLod(ref texture, ref sampler, 0.5, 0.5, 0) == 22)
    Swag.require(sampleLod(ref texture, ref sampler, 0.5, 0.5, 0.0001) == 16.5)
}

// Blending four components together gives the bits of `Math.lerp` on each. The values blend without
// rounding, since a build may round the product of the formula or not.
#test
{
    const Values:  [8] f32 = [0, -0.0, 1, -1, 0.125, -3.75, 65504, -1024]
    const Factors: [6] f32 = [0, 1, 0.5, 0.25, -0.5, 1.5]
    for from in Values
    {
        for target in Values
        {
            for t in Factors
            {
                let a: Math.Vector4 = {from, 0.375, from, 0.75}
                let b: Math.Vector4 = {target, 0.875, from, target}
                let blend = mix4(a, b, t)
                Swag.require(cast #bit (u32, blend.x) == cast #bit (u32, Math.lerp(from, target, t)))
                Swag.require(cast #bit (u32, blend.y) == cast #bit (u32, Math.lerp(0.375, 0.875, t)))
                Swag.require(cast #bit (u32, blend.z) == cast #bit (u32, Math.lerp(from, from, t)))
                Swag.require(cast #bit (u32, blend.w) == cast #bit (u32, Math.lerp(0.75, target, t)))
            }
        }
    }
}
