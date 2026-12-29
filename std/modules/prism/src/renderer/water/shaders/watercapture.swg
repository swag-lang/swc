#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct WaterCapturePush
{
    tables:     U32x4     // Scene color, depth, filtered caustics and MSAA sample count.
    background: F32x4
    guide:      F32x4     // Reciprocal caustic extent and orthographic depth tolerance.
    sampler:    u32
}

// Only the information the opaque receivers need from the water surfaces.
struct WaterCausticBody
{
    origin:        F32x4     // XZ center, elevation, and grid cell size (zero for a bounded body).
    bounds:        F32x4     // Half extent, clear-water extinction and simulation elevation datum.
    shore:         F32x4     // Offshore direction, depth at the center and slope.
    flow:          F32x4     // Fine capillary phase, turbidity and runup.
    capillary:     F32x4     // Broad capillary phase and ripple strength in W.
    shallowDomain: F32x4     // Minimum and reciprocal extent of the simulation.
    maps:          U32x4     // Surface state and velocity with curvature.
}

struct WaterCausticView
{
    inverseProjection: Columns4x4
    viewProjection:    Columns4x4
    sun:               F32x4     // Unit direction to the sun and normalized strength.
    screen:            F32x4     // Reciprocal viewport in XY.
    bodies:            u32
    count:             u32
    sampler:           u32
    repeatSampler:     u32
    curvature:         u32
    lightData:         u32
    lightSlot:         u32
}

private struct CausticProjection
{
    source: F32x3
    focus:  f32
}

private impl WaterCausticBody
{
    mtd const shallowWeight(uv: F32x2)->f32 => shallowWaterBlend(uv, .shallowDomain.zw).x

    mtd const coverage(world: F32x2, simulated: f32)->f32
    {
        let at  = world - .origin.xz
        var wet = 1.0_f32
        if .origin.w == 0
        {
            let edge = .bounds.xy - Swag.abs(at)
            wet = smoothstep(0.0, 0.12, Swag.min(edge.x, edge.y))
        }

        if .shore.w > 0 and simulated < 1
        {
            let depth = Swag.vecDot(.shore.xy, at) * .shore.w + .shore.z
            wet *= mix(smoothstep(-0.14 - .flow.w, 0.02, depth), 1.0_f32, simulated)
        }

        return wet
    }

    mtd const project(view: *const WaterCausticView, receiver: F32x3, lod, incoming: f32)->CausticProjection
    {
        if .origin.w == 0 and Swag.vecAny(Swag.abs(receiver.xz - .origin.xz) >= .bounds.xy)
        {
            return {}
        }

        const AirToWater = 1.0_f32 / 1.333_f32
        let sun        = view.sun.xyz
        let cosSun     = Swag.sqrt(1 - AirToWater * AirToWater * (1 - sun.y * sun.y))
        let lightSlope = sun.xz * (AirToWater / cosSun)
        let datum      = .bounds.w - .origin.y
        let receiverY  = receiver.y - .origin.y
        var level      = 0.0_f32
        var wet        = 1.0_f32
        var atWeight   = 0.0_f32
        if .maps.x != 0
        {
            let uv = (receiver.xz - .shallowDomain.xy) * .shallowDomain.zw
            atWeight = .shallowWeight(uv)
            if atWeight > 0
            {
                let field = sampleTexture(.maps.x, view.sampler, uv)
                level = (datum + field.x) * atWeight
                wet   = mix(1.0_f32, smoothstep(0.008, 0.07, field.y), atWeight)
            }
        }

        wet *= .coverage(receiver.xz, atWeight)
        let depth      = level - receiverY
        let extinction = (.bounds.z + .flow.z) / cosSun
        if wet <= 0 or depth <= 0.025 or depth * extinction >= 5.5
        {
            return {}
        }

        var visibility = incoming * wet * smoothstep(0.025, 0.28, depth) * Swag.exp(-extinction * depth)
        if visibility <= 0.004
        {
            return {}
        }

        // Back-project the light from the actual receiver onto the local water
        // level. The surface and the caustic sample share the wind/current phase.
        var source       = receiver.xz + lightSlope * depth
        var height       = level
        var slopeX, slopeZ: F32x2
        var sourceWeight = 0.0_f32
        if .maps.x != 0
        {
            let uv = (source - .shallowDomain.xy) * .shallowDomain.zw
            sourceWeight = .shallowWeight(uv)
            if sourceWeight > 0
            {
                let field = sampleTexture(.maps.x, view.sampler, uv)
                visibility *= mix(1.0_f32, smoothstep(0.008, 0.07, field.y), sourceWeight)
                height     = (datum + field.x) * sourceWeight
                source     += lightSlope * (height - level)
                if visibility <= 0.004
                {
                    return {}
                }

                // The solver stores the water level and its separation from the
                // bed. Reject a refracted path through a submerged ridge.
                let middle = (receiver.xz + source) * 0.5
                let bedUv  = (middle - .shallowDomain.xy) * .shallowDomain.zw
                let bed    = sampleTexture(.maps.x, view.sampler, bedUv)
                let gap    = (height + receiverY) * 0.5 - (datum + bed.x - bed.y)
                visibility *= mix(1.0_f32, smoothstep(0.02, 0.13, gap), Swag.min(atWeight, sourceWeight))

                let curvature = sampleTexture(.maps.y, view.sampler, uv).zw
                slopeX = cast(F32x2, [field.w, curvature.x]) * sourceWeight
                slopeZ = curvature * sourceWeight
            }
        }

        visibility *= .coverage(source, sourceWeight)
        if visibility <= 0.004
        {
            return {}
        }

        if .capillary.w > 0
        {
            let at        = source - .origin.xz
            let broad     = sampleTexture(view.curvature, view.repeatSampler, at / 3.2 + .capillary.xy, lod)
            var capillary = (broad * 255 - 128) * (128 * 0.21 / (255 * 3.2))

            // Short capillary waves give the focused light its narrow filaments.
            // Their detail is prefiltered away once the receiver can no longer resolve it.
            let fineWeight = 1 - smoothstep(0.65, 2.4, lod)
            if fineWeight > 0
            {
                let uv   = at / 1.47 + .flow.xy + cast(F32x2, [0.27, 0.49])
                let fine = sampleTexture(view.curvature, view.repeatSampler, uv, lod + 1.12)
                capillary += (fine * 255 - 128) * (128 * 0.24 / (255 * 1.47) * fineWeight)
            }

            slopeX += capillary.xy * .capillary.w
            slopeZ += capillary.zw * .capillary.w
        }

        // Linearize Snell's law about level water. An oblique sun stretches the
        // sensitivity along its projected direction.
        let bend       = (height - receiverY) * (AirToWater * sun.y / cosSun - 1)
        let projectedX = cast(F32x2, [1, 0]) + bend * (slopeX + Swag.vecDot(slopeX, lightSlope) * lightSlope)
        let projectedZ = cast(F32x2, [0, 1]) + bend * (slopeZ + Swag.vecDot(slopeZ, lightSlope) * lightSlope)
        let area       = projectedX.x * projectedZ.y - projectedX.y * projectedZ.x

        // A finite sun disk softens the ridge where rays converge. The
        // surrounding defocus stays broad and weak, preserving the bed color.
        let areaSize = Swag.abs(area)
        let ridge    = 1 - smoothstep(0.11, 0.74, areaSize)
        let contrast = 1.65 * ridge * ridge + 0.26 * clamp(1 - areaSize, -0.75, 0.18)
        return {[source.x, height + .origin.y, source.y], contrast * visibility}
    }
}

private impl WaterCausticView
{
    // Test four points along the visible refracted path against the opaque
    // depth used to find the receiver. Require a blocker to be near the path
    // in world space so that unrelated foreground does not block the beam.
    mtd const pathVisibility!{Multisampled: bool}(push: WaterCausticPush, at: F32x2, depth: f32, receiverHomogeneous: F32x4, source: F32x3, receiverSlope: F32x2)->f32
    {
        let clip = transform(.viewProjection, withAlpha(source, 1))
        if clip.w <= 0
        {
            return 1
        }

        let inverseW = 1 / clip.w
        let entry    = clip.xyz * inverseW * 0.5 + 0.5
        let extent   = cast(F32x2, push.extent)
        let span     = entry.xy * extent - at
        if Swag.vecDot(span, span) < 9
        {
            return 1
        }

        let origin         = receiverHomogeneous.xyz / receiverHomogeneous.w
        let ray            = source - origin
        let lengthSquared  = Swag.vecDot(ray, ray)
        let radiusSquared  = clamp(0.012 * lengthSquared, 0.0025_f32, 0.04_f32)
        let planeTolerance = Swag.max(Swag.abs(receiverSlope.x) + Swag.abs(receiverSlope.y), 2e-6)
        let entryHomogeneous = withAlpha(source, 1) * inverseW
        var visible = 1.0_f32
        for i in 1 to 4
        {
            let step     = cast(f32, i) * 0.2
            let sampleAt = at + span * step
            if Swag.vecAny(sampleAt < 0) or Swag.vecAny(sampleAt >= extent)
            {
                continue
            }

            let texel = cast(S32x2, sampleAt)
            // Interior blocker tests need a single sample even with MSAA.
            let opaque = waterSceneDepth!{Multisampled}(push.depth, 1, texel)
            if opaque >= 1
            {
                continue
            }

            // A planar receiver projects to an affine depth plane. Skip it
            // before reconstructing world positions for nonplanar samples.
            let pixel = cast(F32x2, texel) + 0.5
            let plane = depth + Swag.vecDot(receiverSlope, pixel - at)
            if Swag.abs(opaque - plane) <= planeTolerance
            {
                continue
            }

            let rayDepth = mix(depth, entry.z, step)
            let hit      = mix(receiverHomogeneous, entryHomogeneous, step) + .inverseProjection[2] * (2 * (opaque - rayDepth))
            if hit.w <= 0 or hit.y <= (origin.y + 0.035) * hit.w or hit.y >= source.y * hit.w
            {
                continue
            }

            let fromOrigin = hit.xyz / hit.w - origin
            let along      = Swag.vecDot(fromOrigin, ray) / lengthSquared
            if along <= 0.08 or along >= 0.94
            {
                continue
            }

            let gap = fromOrigin - ray * along
            visible = Swag.min(visible, smoothstep(0.20 * radiusSquared, radiusSquared, Swag.vecDot(gap, gap)))
            if visible <= 0
            {
                break
            }
        }

        return visible
    }

    mtd const lightReceivers!{Multisampled: bool}(push: WaterCausticPush, at: F32x2, depth: f32)->f32
    {
        let q         = transform(.inverseProjection, [at * .screen.xy * 2 - 1, (depth < 1 ? depth : 0.99999) * 2 - 1, 1])
        let receiver  = q.xyz / q.w
        let dx        = Swag.Shader.dFdx(receiver.xz)
        let dy        = Swag.Shader.dFdy(receiver.xz)
        let footprint = Swag.max(Swag.vecLength(dx), Swag.vecLength(dy))
        let incoming  = .sun.y * .sun.w * (1 - smoothstep(0.26, 1.24, footprint))
        // Half-resolution invocations span two opaque-depth pixels.
        let receiverSlope = cast(F32x2, [Swag.Shader.dFdx(depth), Swag.Shader.dFdy(depth)]) * 0.5
        if depth >= 1 or incoming <= 0.004
        {
            return 0
        }

        let lod    = Swag.max(Swag.log2(Swag.max(40 * footprint, 0.25)), 0.0_f32)
        let bodies = bufferAt!{WaterCausticBody}(.bodies)
        var selected: CausticProjection
        for i in .count
        {
            let patch = bodies[i].project(me, receiver, lod, incoming)
            if Swag.abs(patch.focus) > Swag.abs(selected.focus)
            {
                selected = patch
            }
        }

        if Swag.abs(selected.focus) < 0.0025
        {
            return 0
        }

        var visible = 1.0_f32
        if .lightData != 0
        {
            let lights = SceneLights{descriptor: .lightData}
            visible = lights.directionalPointVisibility(.lightSlot, selected.source)
        }

        if Swag.abs(selected.focus * visible) >= 0.0025
        {
            visible *= .pathVisibility!{Multisampled}(push, at, depth, q, selected.source, receiverSlope)
        }

        return selected.focus * visible
    }
}

struct WaterCaptureOutput
{
    radiance: F32x4
    depth:    f32
}

#[Swag.Shader.Fragment]
func captureWaterScene!{Multisampled: bool, HasCaustics: bool}(push: WaterCapturePush)->WaterCaptureOutput
{
    let pixel = Swag.Shader.fragmentPosition().xy
    let at    = cast(S32x2, pixel)
    let scene = fetchTexel(push.tables.x, at)
    let depth = waterSceneDepth!{Multisampled}(push.tables.y, push.tables.w, at)
    var color = scene.xyz
    #static if HasCaustics
    {
        let coverage = projectedCaustic(push, pixel, depth)
        color = Swag.min(color * (1 + coverage), splat3(65504))
    }

    color += push.background.xyz * (1 - clamp(scene.w, 0.0_f32, 1.0_f32))
    return {radiance: [color, 1], depth: depth}
}

private func waterSceneDepth!{Multisampled: bool}(descriptor, count: u32, at: S32x2)->f32
{
    var depth = 1.0_f32
    if descriptor != 0
    {
        #static if Multisampled
        {
            let samples = Swag.Shader.texture2DMultisampled(TableSet, TextureTable, descriptor)
            for i in cast(s32, count)
            {
                depth = Swag.min(depth, Swag.Shader.fetch(samples, at, i).x)
            }
        }
        else
        {
            depth = fetchTexel(descriptor, at).x
        }
    }

    return depth
}

private func projectedCaustic(push: WaterCapturePush, pixel: F32x2, depth: f32)->f32
{
    let guide = 1 - depth
    let slope = cast(F32x2, [Swag.Shader.dFdx(guide), Swag.Shader.dFdy(guide)])
    if depth >= 1
    {
        return 0
    }

    // Each low-resolution texel represents the lower-right sample of its
    // 2x2 quad. Compare depth before blending so a rock cannot borrow its
    // neighbor's caustic. One minus depth preserves half-float precision near 1.
    let limit   = push.guide.z > 0 ? push.guide.z : Swag.max(0.024 * guide, 1e-6)
    let pixelLo = 0.5 * (pixel - 0.5)
    let uv      = pixelLo * push.guide.xy
    let field   = textureAt(push.tables.z)
    let sampler = samplerAt(push.sampler)
    let depths  = Swag.Shader.gather(field, sampler, uv, 1)

    // A continuous surface keeps the bilinear filter. Depth weighting is only
    // needed where the footprint can contain several surfaces.
    if Swag.vecAll(depths > 0) and Swag.vecAll(Swag.abs(depths - guide) <= limit)
    {
        return sampleTexture(push.tables.z, push.sampler, uv, 0).x
    }

    let f        = fraction(pixelLo - 0.5)
    let gradient = clamp(slope, splat2(-0.65 * limit), splat2(0.65 * limit)) * 2
    let first    = guide - Swag.vecDot(f, gradient)
    let expected = first + cast(F32x4, [gradient.y, gradient.x + gradient.y, gradient.x, 0])
    let valid    = Swag.vecSelect(depths > 0, clamp(1 - Swag.abs(depths - expected) / limit, splat4(0), splat4(1)), splat4(0))
    let weights  = tapWeights(f) * valid
    let support  = Swag.vecReduceAdd(weights)
    if support <= 0.04
    {
        return 0
    }

    let focus = Swag.Shader.gather(field, sampler, uv)
    return Swag.vecDot(focus, weights) / Swag.max(support, 0.25)
}

struct WaterCausticPush
{
    extent:  U32x2
    depth:   u32
    samples: u32
    view:    ConstElements!{WaterCausticView}
}

#[Swag.Shader.Fragment]
func projectWaterCaustics!{Multisampled: bool}(push: WaterCausticPush)->F32x2
{
    let p     = cast(S32x2, Swag.Shader.fragmentPosition().xy) * 2 + 1
    let at    = Swag.min(p, cast(S32x2, push.extent) - 1)
    let depth = waterSceneDepth!{Multisampled}(push.depth, push.samples, at)
    let view  = push.view.items()
    return [view.lightReceivers!{Multisampled}(push, cast(F32x2, at) + 0.5, depth), 1 - depth]
}
