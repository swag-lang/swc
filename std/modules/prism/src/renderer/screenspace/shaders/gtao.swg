#global internal
#global namespace Shading

// The push constants of the ambient occlusion.
struct GtaoPush
{
    view:        ConstElements!{ScreenView}     // Record of the view buffer.
    depth:       Sampled     // Depth of the G-buffer.
    normals:     Sampled     // Normals and roughness of the G-buffer.
    destination: Texels!{.Rgba16F}     // Image of the output.
    size:        U32x2       // Texels of the output.
    scale:       u32         // Full-resolution texels per output texel along each axis: 1 or 2.
    slices:      u32         // Slices per texel.
    steps:       u32         // Steps per side of a slice.
    radius:      f32         // World radius searched for occluders.
    falloff:     f32         // Part of the radius over which occluders fade out.
    power:       f32         // Exponent applied to the visibility, one for none.
}

private const HalfPi = 1.5707963268_f32

private func fastAcos(x: f32)->f32
{
    let a = Swag.min(Swag.abs(x), 1)
    let r = (-0.156583 * a + HalfPi) * Swag.sqrt(1 - a)
    return x >= 0 ? r : Pi - r
}

// Returns the index of a texel along a Hilbert curve that fills a 64 by 64 tile.
private func hilbertIndex(texel: U32x2)->u32
{
    var p      = texel
    var result = 0_u32
    var level  = 32_u32
    while level > 0
    {
        let rx = (p.x & level) != 0 ? 1_u32 : 0
        let ry = (p.y & level) != 0 ? 1_u32 : 0
        result += level * level * ((3 * rx) ^ ry)
        if ry == 0
        {
            if rx == 1
            {
                p = 63 - p
            }

            p = p.yx
        }

        level >>= 1
    }

    return result
}

// Returns two numbers from 0 to 1 for a texel at a frame.
//
// The R2 sequence is indexed along a Hilbert curve and advanced each frame, so that neighbors and successive frames both draw
// well-spread pairs, as in Intel's XeGTAO.
private func spatioTemporalNoise(p: U32x2, frame: u32)->F32x2
{
    const Step: F32x2 = [0.7548776662, 0.5698402910]
    let index = hilbertIndex(p & 63) + 288 * (frame & 63)
    return fraction(0.5 + cast(f32, index) * Step)
}

// Returns the cosine-weighted integral from the view axis to one signed horizon.
//
// The first two lanes are the angular moment; the third is the visibility.
func integrateHorizon(horizon, sinN, cosN: f32)->F32x3
{
    let s          = Swag.sin(horizon)
    let c          = Swag.cos(horizon)
    let s3         = s * s * s
    let c3         = c * c * c
    let visibility = 0.5 * (cosN * s * s + sinN * (horizon - s * c))
    let tangent    = (cosN * s3 + sinN * (2 - 3 * c + c3)) / 3
    let alongView  = (cosN * (1 - c3) + sinN * s3) / 3
    return [tangent, alongView, visibility]
}

// Computes the ground-truth ambient occlusion (Jimenez, Wu, Pesce and Jarabo 2016), with its bent normal.
//
// For each texel, a few slices of the hemisphere around the view direction are each searched for their two horizons in the
// depth of the G-buffer; the cosine-weighted visibility between the horizons is integrated in closed form over the normal
// projected into the slice. Slices turn and steps shift with the texel and the frame, so a small blur and temporal
// accumulation converge to the full integral. Occluders fade out over the last part of the radius, so that distant geometry
// does not shade a surface. The output holds the bent normal, the mean direction of the unoccluded light, in the world, and
// the visibility in the last channel.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func traceAmbientOcclusion(push: GtaoPush)
{
    let id = Swag.Gpu.globalInvocationId().xy
    if Swag.vecAny(id >= push.size)
    {
        return
    }

    let output = push.destination.image()
    let cell   = cast(S32x2, id)
    let view   = screenView(push.view)
    let frame  = cast(u32, view.camera.w)
    let size   = view.viewport.xy

    // A half-resolution output takes each frame another texel of its two by two block.
    let p      = view.signalPixel(cell, push.scale, view.signalOffset(push.scale))
    let stored = push.depth.fetch(p).x
    if stored >= 1
    {
        Swag.Gpu.store(output, cell, [0, 0, 0, 1])
        return
    }

    const Forward: F32x3 = [0, 0, 1]
    let origin = view.viewPosition(texelCenter(p, size), stored)
    let v      = view.isOrthographic() ? Forward : normalize(-origin)
    let n      = normalize(turn(view.view, readGBuffer(push.normals, p).normal))

    // A close-up can project the world radius many screens away. Limit the search to a third of the frame height so the
    // quadratic steps still resolve nearby contacts. Use the same world distance for the falloff.
    let pixelsPerUnit = 0.5 * size.y * view.projection.y / view.spread(-origin.z)
    let radius        = Swag.min(push.radius, size.y / (3 * pixelsPerUnit))
    let screenRadius  = radius * pixelsPerUnit
    if screenRadius < 1
    {
        let world = turn(view.inverseView, n)
        Swag.Gpu.store(output, cell, [world.x, world.y, world.z, 1])
        return
    }

    // With compressed steps, a distant silhouette across a gap can otherwise fill the entire horizon. Each empty sample halves
    // the remaining weight in the extreme close-up limit. Unclipped searches retain full weight.
    let gapWeight    = mix(0.5_f32, 1.0_f32, radius / push.radius)
    let falloffRange = Swag.max(push.falloff * radius, 1e-4)
    let falloffMul   = -1 / falloffRange
    let falloffAdd   = (radius - falloffRange) / falloffRange + 1

    let noise   = spatioTemporalNoise(id, frame)
    let count   = cast(f32, push.slices)
    let bounds  = cast(S32x2, size)
    var blocked = 0.0_f32
    var blockedDirection: F32x3
    for slice in push.slices
    {
        let phi = (cast(f32, slice) + noise.x) / count * Pi
        let omega: F32x2 = [Swag.cos(phi), Swag.sin(phi)]

        // The slice plane holds the view direction and the screen direction omega.
        let direction:   F32x3   = [omega.x, omega.y, 0]
        let orthoDirection       = direction - Swag.vecDot(direction, v) * v
        let axis                 = normalize(Swag.vecCross(orthoDirection, v))
        let projectedNormal      = n - axis * Swag.vecDot(n, axis)
        let projectedLength      = Swag.vecLength(projectedNormal)
        let side                 = Swag.vecDot(orthoDirection, projectedNormal)
        let signN                = side > 0 ? 1.0_f32 : side < 0 ? -1.0_f32 : 0.0_f32
        let cosN                 = clamp(Swag.vecDot(projectedNormal, v) / Swag.max(projectedLength, 1e-6), 0.0_f32, 1.0_f32)
        let angleN               = signN * fastAcos(cosN)
        let sinN                 = Swag.sin(angleN)
        let lowHorizons: [2] f32 = [-sinN, sinN]
        var horizons:    [2] f32 = [-sinN, sinN]
        var continuity:  [2] f32 = [1, 1]
        for s in push.steps
        {
            // Steps crowd near the center, where occlusion matters most.
            let t     = (cast(f32, s) + noise.y) / cast(f32, push.steps)
            let delta = Swag.Gpu.roundEven(omega * Swag.max(t * t * screenRadius, cast(f32, s + 1)))
            for i in 2_u32
            {
                let q = p + cast(S32x2, i == 0 ? delta : -delta)
                if Swag.vecAny(q < 0) or Swag.vecAny(q >= bounds)
                {
                    continue
                }

                let sampleDepth = push.depth.fetch(q).x
                if sampleDepth >= 1
                {
                    continuity[i] *= gapWeight
                    continue
                }

                // Rounding a slice step to a texel can tilt its apparent horizon even on the same plane. It must lie above the
                // receiver to occlude it.
                let offset   = view.viewPosition(texelCenter(q, size), sampleDepth) - origin
                let distance = Swag.vecLength(offset)
                if Swag.vecDot(offset, n) <= 0.001 * distance
                {
                    continue
                }

                let cosHorizon = Swag.vecDot(offset, v) / Swag.max(distance, 1e-6)
                let weight     = continuity[i] * clamp(distance * falloffMul + falloffAdd, 0.0_f32, 1.0_f32)
                horizons[i] = Swag.max(horizons[i], mix(lowHorizons[i], cosHorizon, weight))
            }
        }

        // A few rotated slices would estimate a different full hemisphere each frame at a grazing view. Integrate the part blocked
        // by the horizons and subtract it from the exact open hemisphere instead.
        if horizons[0] <= lowHorizons[0] and horizons[1] <= lowHorizons[1]
        {
            continue
        }

        let openMin = angleN - HalfPi
        let openMax = angleN + HalfPi
        let h0      = Swag.max(-fastAcos(horizons[1]), openMin)
        let h1      = Swag.min(fastAcos(horizons[0]), openMax)
        let open    = integrateHorizon(openMin, sinN, cosN) + integrateHorizon(openMax, sinN, cosN)
        let visible = integrateHorizon(h0, sinN, cosN) + integrateHorizon(h1, sinN, cosN)
        let loss    = (open - visible) * projectedLength
        blocked += Swag.max(loss.z, 0)
        blockedDirection += normalize(orthoDirection) * loss.x + v * loss.y
    }

    let visibility = Swag.pow(clamp(1 - blocked / count, 0.0_f32, 1.0_f32), push.power)
    let bent       = 0.6666667 * n - blockedDirection / count
    let world      = turn(view.inverseView, Swag.vecLength(bent) > 1e-5 ? normalize(bent) : n)
    Swag.Gpu.store(output, cell, [world.x, world.y, world.z, visibility])
}
