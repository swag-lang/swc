#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[resolveTracedReflections]].
struct TracedReflectionResolvePush
{
    view:        ConstElements!{ScreenView}     // Record of the view buffer.
    guide:       Sampled               // Guide of the rays' resolution.
    parameters:  ConstElements!{ReflectionParameters}     // Parameters of the traced reflections.
    rays:        Sampled               // Rays of the trace, sampled.
    radiance:    Sampled               // Light of the rays, sampled.
    destination: Texels!{.Rgba16F}     // Image of the result, at the resolution of the rays.
    hitDistance: Texels!{.R32F}        // Image of the weighted mean distance to the chosen hits.
}

// How many times the mean luminance of the other rays the brightest ray may reach.
private const FireflyBound = 16.0_f32

// How many times the white of the exposure the brightest ray may always reach.
private const FireflyWhite = 16.0_f32

private struct WeightedRay
{
    light:    F32x3
    weight:   f32
    distance: f32
}

// The sums of the light and of the distance of rays, by their weights.
private struct ReflectionSum
{
    light:    F32x3
    weight:   f32
    distance: f32
}

impl ReflectionSum
{
    mtd add(ray: WeightedRay)
    {
        .light    += ray.light * ray.weight
        .weight   += ray.weight
        .distance += ray.distance * ray.weight
    }
}

// Turns the traced reflection rays into the light of each ray texel's lobe, at the resolution of the rays, with the ratio
// estimator of stochastic reflections (Stachowiak 2015), as the screen-space resolve does with its rays; the accumulation
// upsamples the result.
//
// Each ray texel stands for the pixel of its block this frame, and reuses the rays of a few neighboring ray texels: a ray
// counts by this texel's BRDF in its direction (from this texel to the hit, or the direction of a miss) over the density its
// own texel drew it with, times the closeness in depth and normal of the two texels, which the guide of the rays' resolution
// holds. The preset controls how many ray samples each texel can reuse.
//
// A firefly is one ray much brighter than the others and than the display: the brightest ray is bounded by sixteen times the
// weighted mean luminance of the other rays, but never below the second brightest, so that a lobe whose rays find a bright
// surface more than once keeps all of its light, nor below sixteen times the white of the exposure, so that sunlit hits among
// shaded ones keep theirs. Only an isolated ray far above white is bounded, and the mean of what the display shows is kept,
// where weights that favor dark rays (Karis) darken every lobe that mixes sunlit and shaded hits. The output is RGB radiance,
// with A set to 1 where rays were found, 0 for an uncovered screen lobe and -1 for a receiver without an observation.
#[Swag.Shader.Compute(8, 8)]
func resolveTracedReflections(push: TracedReflectionResolvePush)
{
    let parameters  = reflectionParameters(push.parameters)
    let at          = Swag.Shader.globalInvocationId().xy
    let cell        = cast(S32x2, at)
    let destination = push.destination.image()
    let distances   = push.hitDistance.image()
    if Swag.vecAny(at >= parameters.raySize)
    {
        return
    }

    let surface   = readGuide(push.guide, cell)
    let isSkipped = push.rays.fetch(cell).w < -1.5
    if surface.depth <= 0 or
       surface.roughness > Swag.max(parameters.maxRoughness, parameters.screenRoughness) or
       isSkipped
    {
        Swag.Shader.store(destination, cell, [0, 0, 0, -1])
        Swag.Shader.store(distances, cell, splat4(0))
        return
    }

    let view         = screenView(push.view)
    let size         = view.viewport.xy
    let offset       = view.signalOffset(parameters.scale)
    let depth        = surface.depth
    let position     = view.worldFromLinearDepth(texelCenter(view.signalPixel(cell, parameters.scale, offset), size), depth)
    let v            = normalize(view.towardCamera(position))
    let n            = surface.normal
    let nv           = Swag.max(Swag.vecDot(n, v), 1e-4)
    let alpha        = Swag.max(surface.roughness * surface.roughness, TracedMinAlpha)
    let broad        = smoothstep(0.10, 0.25, surface.roughness)
    let angle        = interleavedGradientNoise(cast(F32x2, cell), cast(u32, view.camera.w)) * 2 * Pi
    let turnX: F32x2 = [Swag.cos(angle), Swag.sin(angle)]
    let turnY: F32x2 = [-turnX.y, turnX.x]
    let last         = cast(S32x2, parameters.raySize) - 1

    // Hold back only the brightest ray. Summing the others directly avoids losing dim neighbors to cancellation when a single
    // specular hit dominates the lobe.
    var others: ReflectionSum
    var peak:   WeightedRay

    // Rotating the unit-spread disk can round two taps to the same address.
    var visited: [2] u32
    var brightest      = -1.0_f32
    var second         = 0.0_f32
    var sum            = 0.0_f32
    var centerWeight   = 0.0_f32
    var reactiveWeight = 0.0_f32
    for k in parameters.samples
    {
        // Repeating a border ray would let a lone firefly count as two bright hits.
        let place = ReuseDisk[k]
        let shift = cast(S32x2, Swag.Shader.roundEven(turnX * place.x + turnY * place.y))
        let other = cell + shift
        if Swag.vecAny(other < 0) or Swag.vecAny(other > last)
        {
            continue
        }

        let index = cast(u32, (shift.y + 3) * 7 + shift.x + 3)
        let bit   = 1_u32 << (index & 31)
        if (visited[index >> 5] & bit) != 0
        {
            continue
        }

        visited[index >> 5] |= bit
        let ray = push.rays.fetch(other)
        if ray.w < 0
        {
            continue
        }

        // The texel that drew the ray, and how alike it is to this one.
        let source = readGuide(push.guide, other)
        if source.depth <= 0
        {
            continue
        }

        let similarity = geometricSimilarity(depth, n, source.depth, source.normal, 0.05)
        if similarity < 1e-3
        {
            continue
        }

        let sourcePosition = view.worldFromLinearDepth(texelCenter(view.signalPixel(other, parameters.scale, offset), size), source.depth)
        let isHit          = ray.w > 0.5
        let sourceL        = isHit ? normalize(ray.xyz - sourcePosition) : ray.xyz
        let l              = isHit ? normalize(ray.xyz - position) : ray.xyz
        let nl             = Swag.vecDot(n, l)
        if nl <= 0
        {
            continue
        }

        // This texel's BRDF times the cosine, over the density of the ray where it was drawn.
        let sourceV      = normalize(view.towardCamera(sourcePosition))
        let sourceAlpha  = Swag.max(source.roughness * source.roughness, TracedMinAlpha)
        let sourceNv     = Swag.max(Swag.vecDot(source.normal, sourceV), 1e-4)
        let sourceNh     = Swag.max(Swag.vecDot(source.normal, normalize(sourceV + sourceL)), 0)
        let drawn        = Swag.max(visibleNormalDensity(sourceNv, sourceNh, sourceAlpha), 1e-4)
        let nh           = Swag.max(Swag.vecDot(n, normalize(v + l)), 0)
        let distribution = ggxDistribution(nh, alpha)
        let value        = distribution * smithVisibility(nl, nv, alpha) * nl

        // A ray borrowed from a differently tilted lobe can have arbitrarily small source density. Limit its weight to two local GGX
        // samples.
        let density = Swag.max(drawn, 0.5 * value)

        // The preset's floor stabilizes sampling within a lobe. Keep the geometric rejection even when the floor equals the center
        // weight.
        var weight = value / density
        if k == 0
        {
            centerWeight = weight
        }
        else
        {
            weight = Swag.max(weight, parameters.minWeight * centerWeight)
        }

        // A miss in the tail of a broad lobe can see bright sky behind a nearby occluder. The PDF division and the reuse floor give it
        // as much say as a local hit. Bias these misses by D(N.H) / D(1) after the floor. Normalization preserves a uniform sky and the
        // fade keeps polished reflections at their original weights.
        if not isHit
        {
            weight *= mix(1.0_f32, Swag.min(distribution * (Pi * alpha * alpha), 1), broad)
        }

        let radiance = push.radiance.fetch(other)
        var kept     = WeightedRay{radiance.xyz, similarity * weight, isHit ? Swag.vecLength(ray.xyz - position) : parameters.distance}
        reactiveWeight += (1 - radiance.w) * kept.weight
        var luminance = Swag.vecDot(radiance.xyz, Luminance)
        if luminance > brightest
        {
            let previous = peak
            let prior    = brightest
            peak      = kept
            brightest = luminance
            kept      = previous
            luminance = prior
        }

        second = Swag.max(second, luminance)
        sum    += luminance * kept.weight
        others.add(kept)
    }

    if others.weight > 1e-6 * (others.weight + peak.weight)
    {
        let white = FireflyWhite / Swag.max(view.exposure.x, 1e-12)
        let bound = Swag.max(FireflyBound * sum / others.weight, Swag.max(second, white))
        if brightest > bound
        {
            peak.light *= bound / brightest
        }
    }

    others.add(peak)

    // A world ray reaching the environment still has radiance. No usable direction here means no sample, whereas a screen-only
    // miss is real.
    var result: F32x4 = [0, 0, 0, surface.roughness <= parameters.maxRoughness ? -1.0_f32 : 0.0_f32]
    var distance      = 0.0_f32
    if others.weight > 0
    {
        let light = others.light / others.weight
        result   = [light.x, light.y, light.z, 1]
        distance = others.distance / others.weight

        // The shared reflection filter reads the sign as hit reactivity.
        if reactiveWeight > 0.2 * others.weight
        {
            distance = -distance
        }
    }

    Swag.Shader.store(destination, cell, result)
    Swag.Shader.store(distances, cell, splat4(distance))
}
