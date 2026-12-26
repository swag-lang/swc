#global internal
#global namespace Shading

struct WaterCapturePush
{
    tables:     U32x4
    background: F32x4
}

// Only the information the opaque receivers need from the water surfaces.
struct WaterCausticBody
{
    origin:        F32x4    // XZ center, elevation, and grid cell size (zero for a bounded body).
    bounds:        F32x4    // Half extent in XY.
    shore:         F32x4    // Offshore direction, depth at the center and slope.
    flow:          F32x4    // Current, turbidity and runup.
    wind:          F32x4    // Wind direction in XY and ripple strength in W.
    shallowDomain: F32x4    // Minimum and reciprocal extent of the simulation.
    maps:          U32x4    // Surface state and velocity with curvature.
}

struct WaterCausticView
{
    inverseProjection: Columns4x4
    sun:               F32x4    // Unit direction to the sun and normalized strength.
    screen:            F32x4    // Reciprocal viewport, then the time.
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
    mtd const shallowWeight(uv: F32x2)->f32
    {
        let edge = Swag.min(uv, 1 - uv) / .shallowDomain.zw
        return smoothstep(0.0, 2.2, Swag.min(edge.x, edge.y))
    }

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
        let sun          = view.sun.xyz
        let cosSun       = Swag.sqrt(1 - AirToWater * AirToWater * (1 - sun.y * sun.y))
        let lightSlope   = sun.xz * (AirToWater / cosSun)
        var level        = .origin.y
        var wet          = 1.0_f32
        var atWeight     = 0.0_f32
        if .maps.x != 0
        {
            let uv = (receiver.xz - .shallowDomain.xy) * .shallowDomain.zw
            atWeight = .shallowWeight(uv)
            if atWeight > 0
            {
                let field = sampleTexture(.maps.x, view.sampler, uv)
                level = mix(level, field.x, atWeight)
                wet   = mix(1.0_f32, smoothstep(0.008, 0.07, field.y), atWeight)
            }
        }

        wet *= .coverage(receiver.xz, atWeight)
        let depth      = level - receiver.y
        let extinction = 0.54 + .flow.z / cosSun
        if wet <= 0 or depth <= 0.025 or depth * extinction >= 5.5
        {
            return {}
        }

        var visibility = incoming * wet * smoothstep(0.025, 0.32, depth) * Swag.exp(-extinction * depth)
        if visibility <= 0.004
        {
            return {}
        }

        // Back-project the light from the actual receiver onto the local water
        // level. The surface and the caustic sample share the wind/current phase.
        let source = receiver.xz + lightSlope * depth
        var height = level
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
                height = mix(.origin.y, field.x, sourceWeight)
                if visibility <= 0.004
                {
                    return {}
                }

                // The solver stores the water level and its separation from the
                // bed. Reject a refracted path through a submerged ridge.
                let middle = (receiver.xz + source) * 0.5
                let bedUv  = (middle - .shallowDomain.xy) * .shallowDomain.zw
                let bed    = sampleTexture(.maps.x, view.sampler, bedUv)
                let gap    = (height + receiver.y) * 0.5 - (bed.x - bed.y)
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

        if .wind.w > 0
        {
            let drift  = (.flow.xy + .wind.xy * 0.31) * view.screen.z
            let at     = source - drift
            let broad  = sampleTexture(view.curvature, view.repeatSampler, at / 3.2, lod)
            var capillary = (broad * 255 - 128) * (128 * 0.21 / (255 * 3.2))
            // Short capillary waves give the focused light its narrow filaments.
            // Their detail is prefiltered away once the receiver can no longer resolve it.
            let fineWeight = 1 - smoothstep(0.65, 2.4, lod)
            if fineWeight > 0
            {
                let uv   = (at + .wind.xy * (0.18 * view.screen.z)) / 1.47 + cast(F32x2, [0.27, 0.49])
                let fine = sampleTexture(view.curvature, view.repeatSampler, uv, lod + 1.12)
                capillary += (fine * 255 - 128) * (128 * 0.24 / (255 * 1.47) * fineWeight)
            }

            slopeX += capillary.xy * .wind.w
            slopeZ += capillary.zw * .wind.w
        }

        // Linearize Snell's law about level water. An oblique sun stretches the
        // sensitivity along its projected direction.
        let bend       = depth * (AirToWater * sun.y / cosSun - 1)
        let projectedX = cast(F32x2, [1, 0]) + bend * (slopeX + Swag.vecDot(slopeX, lightSlope) * lightSlope)
        let projectedZ = cast(F32x2, [0, 1]) + bend * (slopeZ + Swag.vecDot(slopeZ, lightSlope) * lightSlope)
        let area       = projectedX.x * projectedZ.y - projectedX.y * projectedZ.x
        // A finite source blurs the folds. Preserve the bright core of the
        // focused patch against the broader defocused region around it.
        const Spread2  = 0.055_f32
        let focus      = 1 / Swag.sqrt(area * area + Spread2) - 1 / Swag.sqrt(1 + Spread2)
        let bright     = Swag.max(focus - 0.035, 0.0_f32)
        let contrast   = clamp(focus, -0.29, 0.0_f32) + 2.6 * bright / (1 + 0.45 * bright)
        return {[source.x, height, source.y], contrast * visibility}
    }
}

private impl WaterCausticView
{
    mtd const lightReceivers(at: F32x2, depth: f32, radiance: F32x3)->F32x3
    {
        let q         = transform(.inverseProjection, [at * .screen.xy * 2 - 1, (depth < 1 ? depth : 0.99999) * 2 - 1, 1])
        let receiver  = q.xyz / q.w
        let dx        = Swag.Gpu.dFdx(receiver.xz)
        let dy        = Swag.Gpu.dFdy(receiver.xz)
        let footprint = Swag.max(Swag.vecLength(dx), Swag.vecLength(dy))
        let incoming  = .sun.y * .sun.w * (1 - smoothstep(0.13, 0.62, footprint))
        if depth >= 1 or incoming <= 0.004 or Swag.vecAll(radiance <= 0)
        {
            return radiance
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

        if Swag.abs(selected.focus) < 0.0015
        {
            return radiance
        }

        var visible = 1.0_f32
        if .lightData != 0
        {
            let lights = SceneLights{descriptor: .lightData}
            visible = lights.directionalPointVisibility(.lightSlot, selected.source)
        }

        return Swag.min(radiance * (1 + selected.focus * visible), splat3(65504))
    }
}

struct WaterCaptureOutput
{
    radiance: F32x4
    depth:    f32
}

#[Swag.Shader(.Fragment)]
func captureWaterScene!{Multisampled: bool, HasCaustics: bool}(push: WaterCapturePush)->WaterCaptureOutput
{
    let pixel = Swag.Gpu.fragmentPosition().xy
    let at    = cast(S32x2, pixel)
    let scene = fetchTexel(push.tables.x, at)
    var depth = 1.0_f32
    if push.tables.y != 0
    {
        if Multisampled
        {
            let samples = Swag.Gpu.texture2DMultisampled(TableSet, TextureTable, push.tables.y)
            for i in cast(s32, push.tables.w)
            {
                depth = Swag.min(depth, Swag.Gpu.fetch(samples, at, i).x)
            }
        }
        else
        {
            depth = fetchTexel(push.tables.y, at).x
        }
    }

    var color = scene.xyz
    #static if HasCaustics
    {
        let view = bufferAt!{WaterCausticView}(push.tables.z)
        color = view.lightReceivers(pixel, depth, color)
    }

    color += push.background.xyz * (1 - clamp(scene.w, 0.0_f32, 1.0_f32))
    return {radiance: [color, 1], depth: depth}
}
