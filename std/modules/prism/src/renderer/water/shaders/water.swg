#global internal
#global namespace Shading

struct WaterConstants
{
    viewProjection:        Columns4x4
    inverseViewProjection: Columns4x4
    environmentRotation:   Columns4x4
    eye:                   F32x4
    origin:                F32x4
    bounds:                F32x4
    flow:                  F32x4
    shore:                 F32x4
    absorption:            F32x4
    scattering:            F32x4
    sunDirection:          F32x4
    sunlight:              F32x4
    sky:                   F32x4
    ground:                F32x4
    viewport:              F32x4
    waves:                 [6] F32x4
    cascadeLengths:        F32x4
    wind:                  F32x4
    shallowDomain:         F32x4
    shallowTexel:          F32x4
    breaker:               F32x4
    breakerFlow:           F32x4
    suspended:             F32x4
    breakerSections:       [9] F32x4
}

struct WaterPush
{
    constants:          u32
    scene:              u32
    depth:              u32
    sampler:            u32
    firstLevel:         u32
    lastLevel:          u32
    environment:        u32
    environmentSampler: u32
    displacement:       [4] u32
    repeatSampler:      u32
    detailMap:          u32
    simulation:         u32
    gridCells:          u32
    velocity:           u32
    curvatureMap:       u32
}

struct WaterVertex
{
    #[Swag.ShaderField(.Position)]
    position:    F32x4
    world:       F32x3
    normal:      F32x3
    coordinate:  F32x2
    compression: f32
    surf:        f32
}

private const WaterTau   = 6.28318530718_f32
private const AirToWater = 1.0_f32 / 1.333_f32

private impl WaterConstants
{
    mtd const shallowWeight(uv: F32x2)->f32
    {
        let distance = Swag.min(uv, 1 - uv) / .shallowDomain.zw
        return smoothstep(0.0, 2.2, Swag.min(distance.x, distance.y))
    }

    // Remap the continuous surface around the moving hydraulic front.
    mtd const foldBreaker(world: F32x2)->F32x4
    {
        let inland  = -.breakerFlow.xy
        let across  = cast(F32x2, [inland.y, -inland.x])
        let delta   = world - .breaker.xy
        let lateral = Swag.vecDot(delta, across) / .breakerFlow.w
        let travel  = Swag.vecDot(delta, inland)
        let reach   = 0.8 + 1.15 * Swag.max(0.94, 3.965 * .breaker.w)
        if Swag.abs(lateral) >= 1 or Swag.abs(travel) >= reach
        {
            return [0, 0, 0, 0]
        }

        // Interpolate the solver's front in the same offshore/span basis as the foam source.
        let station = (lateral + 1) * 4
        let index   = Swag.min(cast(s32, station), 7)
        let blend   = smoothstep(0.0, 1.0, station - cast(f32, index))
        let profile = mix(.breakerSections[index].xyz, .breakerSections[index + 1].xyz, blend)
        let height  = .breaker.w * (1 + profile.y)
        let halfSpan = Swag.max(0.94, 3.05 * height)
        let u       = (travel + profile.x) / halfSpan + 0.15 * lateral * lateral
        if Swag.abs(u) >= 1
        {
            return [0, 0, 0, 0]
        }

        let taper    = 1 - smoothstep(0.50, 1.0, Swag.abs(lateral))
        let phase    = .breakerFlow.z + profile.z
        let plunge   = smoothstep(0.13, 0.60, phase)
        let falloff  = (1 - u * u) * (1 - u * u)
        let push     = falloff * ((0.25 + 0.20 * plunge) * height - u * halfSpan * 2.25 * plunge)
        let peak     = mix(-0.62_f32, -0.41_f32, plunge)
        let foot     = mix(0.82_f32, 0.68_f32, plunge)
        let shoulder = smoothstep(-1.0, peak, u) * (1 - smoothstep(peak, foot, u))
        let lift     = height * shoulder * (0.50 + 0.48 * plunge)
        let foam     = smoothstep(-0.34, -0.12, u) * (1 - smoothstep(0.12, 0.51, u)) * plunge
        return cast(F32x4, [inland.x * push, lift, inland.y * push, foam]) * taper
    }

    mtd const shoreDepth(p: F32x2)->f32 => Swag.vecDot(.shore.xy, p) * .shore.w + .shore.z

    // Integrate the shallow-water wavenumber along a linear beach.
    mtd const shorePhase(p: F32x2)->f32
    {
        let rising = 2 * Swag.sqrt(Swag.max(.shoreDepth(p), 0.02))
        return .bounds.z * rising + .bounds.w
    }

    mtd const toWorld(uv: F32x2, depth: f32)->F32x3
    {
        let q = transform(.inverseViewProjection, [uv * 2 - 1, depth * 2 - 1, 1])
        return q.xyz / q.w
    }
}

private func waterScreen(clip: F32x4)->F32x3 => clip.xyz / clip.w * 0.5 + 0.5

// A shore-parallel Gaussian window and a carrier moving with shallow-water
// travel time. The foam age follows the carrier behind each breaking crest.
private func surfWavelet(along, phase: f32)->F32x3
{
    const Span = 7.8_f32
    let cell = Swag.floor(along / Span)
    var profile: F32x3
    var weights: f32
    for neighbor in -1 to 1
    {
        let packet  = cell + cast(f32, neighbor)
        let seed    = Swag.sin(packet * 2.71 + 0.6)
        let lateral = (along - (packet + 0.5 + seed * 0.2) * Span) / Span
        let window  = Swag.exp(-3.2 * lateral * lateral) * (1 - smoothstep(0.75, 1.15, Swag.abs(lateral)))
        let carrier = phase + 1.12 * seed + 0.78 * lateral
        let group   = 0.68 + 0.32 * Swag.cos(phase * 0.25 + 2.4 * seed)
        let age     = fraction(carrier / WaterTau + 0.055)
        let foam    = smoothstep(0.0, 0.042, age) * Swag.exp(-4.2 * age) * (1 - smoothstep(0.40, 0.75, age))
        profile += cast(F32x3, [Swag.cos(carrier), -Swag.sin(carrier), foam]) * (window * group)
        weights += window
    }

    return profile / Swag.max(weights, 0.01)
}

#[Swag.Shader(.Vertex)]
func placeWater(push: WaterPush)->WaterVertex
{
    let Cells       = cast(s32, push.gridCells)
    let Half        = Cells / 2
    let body        = bufferAt!{WaterConstants}(push.constants)
    let id          = cast(s32, Swag.Gpu.vertexIndex())
    var grid: S32x2 = [id % (Cells + 1) - Half, id / (Cells + 1) - Half]
    let level       = push.firstLevel + Swag.Gpu.instanceIndex()
    var spacing     = body.origin.w * cast(f32, 1_u32 << level)
    var p           = cast(F32x2, grid) * body.bounds.xy / Half
    if body.origin.w > 0
    {
        if level < push.lastLevel
        {
            // Collapse alternate outer vertices onto the next ring's inner edge.
            grid.x -= Swag.abs(grid.y) == Half ? grid.x & 1 : 0
            grid.y -= Swag.abs(grid.x) == Half ? grid.y & 1 : 0
        }

        p = cast(F32x2, grid) * spacing
    }
    else
    {
        spacing = Swag.max(body.bounds.x, body.bounds.y) / Half
    }

    var shoreWeight = 0.0_f32
    var shoal       = 1.0_f32
    if body.shore.w > 0
    {
        let depth = body.shoreDepth(p)
        shoreWeight = 1 - smoothstep(0.7, 4.0, depth)
        shoal       = smoothstep(-0.15, 0.55, depth) * (1 + 0.45 * shoreWeight)
    }

    let simulationUV        = (p + body.origin.xz - body.shallowDomain.xy) * body.shallowDomain.zw
    let simulated           = push.simulation != 0 ? body.shallowWeight(simulationUV) : 0.0_f32
    let analyticWeight      = 1 - simulated
    var displaced: F32x3    = [p.x, 0, p.y]
    var dx:        F32x3    = [1, 0, 0]
    var dz:        F32x3    = [0, 0, 1]
    let radius              = Swag.max(Swag.abs(p.x), Swag.abs(p.y))
    let pixel               = body.origin.w > 0 ? Swag.max(body.origin.w, radius / 8) : spacing
    let spectral            = push.displacement[0] != 0
    var spectralCompression = 0.0_f32
    if spectral and analyticWeight > 0
    {
        let coordinate = p + body.origin.xz
        for band in 3
        {
            let patch   = band == 0 ? body.cascadeLengths.x : (band == 1 ? body.cascadeLengths.y : body.cascadeLengths.z)
            let spacing = patch / 64
            let weight  = analyticWeight * (1 - shoreWeight) * (1 - smoothstep(0.055, 0.13, pixel / patch))
            if weight <= 0
            {
                continue
            }

            let uv     = coordinate / patch
            let image  = push.displacement[band]
            let value  = sampleTexture(image, push.repeatSampler, uv)
            let alongX = sampleTexture(image, push.repeatSampler, uv + cast(F32x2, [1.0 / 64, 0])).xyz
            let alongZ = sampleTexture(image, push.repeatSampler, uv + cast(F32x2, [0, 1.0 / 64])).xyz
            displaced += value.xyz * weight
            dx        += (alongX - value.xyz) * (weight / spacing)
            dz        += (alongZ - value.xyz) * (weight / spacing)
            spectralCompression += value.w * weight
        }
    }

    let analytic = (spectral ? shoreWeight : 1.0_f32) * analyticWeight
    for i in 6 where analytic > 0
    {
        let wave = body.waves[i]
        let k    = Swag.vecLength(wave.xy)
        if wave.z == 0 or k * pixel >= 2.65
        {
            continue
        }

        let amplitude = wave.z * shoal * analytic * (1 - smoothstep(1.15, 2.65, k * pixel))
        let angle     = Swag.vecDot(wave.xy, p) + wave.w
        let sine      = Swag.sin(angle)
        let cosine    = Swag.cos(angle)
        let direction = wave.xy / Swag.max(k, 1e-5)
        const Chop = 0.72_f32
        displaced -= cast(F32x3, [direction.x * Chop * sine, -cosine, direction.y * Chop * sine]) * amplitude
        let derivative: F32x3 = [direction.x * Chop * cosine, sine, direction.y * Chop * cosine]
        dx -= derivative * (amplitude * wave.x)
        dz -= derivative * (amplitude * wave.y)
    }

    var surf = 0.0_f32
    if body.shore.w > 0 and shoreWeight > 0 and analyticWeight > 0
    {
        let phase       = body.shorePhase(p)
        let depth       = body.shoreDepth(p)
        let lateralAxis = cast(F32x2, [-body.shore.y, body.shore.x])
        let along       = Swag.vecDot(p + body.origin.xz, lateralAxis)
        let phaseSlope  = body.bounds.z * body.shore.w / Swag.sqrt(Swag.max(depth, 0.02))
        let resolved    = 1 - smoothstep(1.0, 2.9, pixel * phaseSlope)
        let potential   = body.flow.w * (0.74 + 0.26 * shoreWeight)
        let surge       = Swag.min(potential, 0.14 + Swag.max(depth, 0.0) * 0.39) * shoreWeight *
                          smoothstep(-0.15, 0.12, depth) * resolved * analyticWeight
        let packet = surfWavelet(along, phase)
        displaced.y += surge * packet.x
        let slope = surge * packet.y * (phaseSlope * body.shore.xy + 0.10 * lateralAxis)
        dx.y += slope.x
        dz.y += slope.y

        let breaking = smoothstep(0.14, 0.49, potential / Swag.max(depth, 0.12))
        let wet      = smoothstep(-0.10, 0.13, depth + surge * packet.x)
        surf = packet.z * breaking * wet * resolved * (1 - smoothstep(0.45, 2.9, depth))
    }

    if simulated > 0
    {
        let field = sampleTexture(push.simulation, push.sampler, simulationUV)
        let texel = body.shallowTexel.xy
        let east  = sampleTexture(push.simulation, push.sampler, simulationUV + cast(F32x2, [texel.x, 0])).x
        let north = sampleTexture(push.simulation, push.sampler, simulationUV + cast(F32x2, [0, texel.y])).x
        let slope = clamp((cast(F32x2, [east, north]) - field.x) * body.shallowDomain.zw / texel, splat2(-2), splat2(2))
        displaced.y += (field.x - body.origin.y) * simulated
        dx.y        += slope.x * simulated
        dz.y        += slope.y * simulated
        if body.breaker.w > 0
        {
            let foldWeight = simulated * (1 - smoothstep(0.43, 0.84, pixel / Swag.max(0.94, 3.05 * body.breaker.w)))
            let worldXZ    = p + body.origin.xz
            let folded     = body.foldBreaker(worldXZ)
            let stepSize   = 0.27 * texel / body.shallowDomain.zw
            let alongX     = body.foldBreaker(worldXZ + cast(F32x2, [stepSize.x, 0.0])).xyz
            let alongZ     = body.foldBreaker(worldXZ + cast(F32x2, [0.0, stepSize.y])).xyz
            displaced += folded.xyz * foldWeight
            dx        += (alongX - folded.xyz) * (foldWeight / stepSize.x)
            dz        += (alongZ - folded.xyz) * (foldWeight / stepSize.y)
            surf      += folded.w * foldWeight
        }
    }

    let world = displaced + body.origin.xyz
    return {position: transform(body.viewProjection, [world, 1]), world: world,
            normal: normalize(Swag.vecCross(dz, dx)), coordinate: p, compression: Swag.max(spectralCompression, 1 - (dx.x * dz.z - dx.z * dz.x)), surf: surf}
}

private func insideWaterView(p: F32x3)->bool
{
    return Swag.vecAll(p > splat3(0)) and Swag.vecAll(p < splat3(1))
}

private func waterDepth(body: *const WaterConstants, depth: u32, uv: F32x2)->f32
{
    let size = cast(S32x2, body.viewport.xy)
    let at   = clamp(cast(S32x2, uv * body.viewport.xy), cast(S32x2, [0, 0]), size - 1)
    return fetchTexel(depth, at).x
}

private func reflectedWaterLight(body: *const WaterConstants, push: WaterPush,
                                 origin: F32x3, raster: F32x4, direction: F32x3,
                                 roughness: f32)->F32x3
{
    var incoming = mix(body.ground.xyz, body.sky.xyz, smoothstep(-0.15, 0.7, direction.y))
    if push.environment != 0
    {
        incoming = sampleCube(push.environment, push.environmentSampler,
                              turn(body.environmentRotation, direction), roughness * body.sky.w).xyz * body.sunlight.w
    }

    const Start = 0.12_f32
    let reach   = body.ground.w
    if push.depth == 0 or reach <= Start or roughness >= 0.32 or direction.y <= -0.025
    {
        return incoming
    }

    // Reuse the rasterized origin and project the direction once.
    // NDC depth is affine along the projected segment.
    // Clip the segment before allocating samples so a ray near a border spends
    // its search on the visible part of the ray.
    let delta = transform(body.viewProjection, [direction, 0])
    let ndc   = cast(F32x3, [raster.xy / body.viewport.xy, raster.z]) * 2 - 1
    let start = cast(F32x4, [ndc, 1]) / raster.w + delta * Start
    if start.w <= 0
    {
        return incoming
    }

    var end = reach
    if delta.w < 0
    {
        end = Swag.min(end, Start + (start.w - Swag.max(start.w * 0.02, 0.001)) / -delta.w)
    }

    if end <= Start
    {
        return incoming
    }

    let first = waterScreen(start)
    if not insideWaterView(first)
    {
        return incoming
    }

    var span   = waterScreen(start + delta * (end - Start)) - first
    let border = Swag.vecSelect(span >= 0, 1 - first, first) / Swag.max(Swag.abs(span), splat3(0.00001))
    let last   = Swag.min(1, Swag.min(border.x, Swag.min(border.y, border.z)))
    span *= last
    let pixels = span.xy * body.viewport.xy
    if Swag.vecDot(pixels, pixels) < 1
    {
        return incoming
    }

    var previous = 0.0_f32
    var front    = waterDepth(body, push.depth, first.xy) >= first.z
    for step in 8
    {
        let fraction = cast(f32, step + 1) * 0.125
        let t        = fraction * fraction
        let p        = first + span * t
        var depth    = waterDepth(body, push.depth, p.xy)
        let crossed  = depth < p.z
        if front and crossed
        {
            // Refine only a bracketed crossing, and keep its last opaque sample.
            var high = t
            for _ in 3
            {
                let middle      = (previous + high) * 0.5
                let candidate   = first + span * middle
                let sampleDepth = waterDepth(body, push.depth, candidate.xy)
                if sampleDepth < candidate.z
                {
                    high  = middle
                    depth = sampleDepth
                }
                else
                {
                    previous = middle
                }
            }

            let hit  = (first + span * high).xy
            let edge = Swag.min(Swag.min(hit.x, hit.y), 1 - Swag.max(hit.x, hit.y))
            if edge <= 0.012
            {
                return incoming
            }

            let relative = body.toWorld(hit, depth) - origin
            let distance = Swag.vecDot(relative, direction)
            if distance <= 0.08 or distance >= reach or relative.y <= -0.19
            {
                return incoming
            }

            // A depth jump can mimic a crossing in the image. Reject it in world space.
            let thickness    = 0.11 + 0.020 * distance
            let separation   = relative - direction * distance
            let errorSquared = Swag.vecDot(separation, separation)
            if errorSquared >= thickness * thickness
            {
                return incoming
            }

            let error      = Swag.sqrt(errorSquared)
            let horizon    = smoothstep(-0.025, 0.065, direction.y)
            let confidence = (1 - smoothstep(thickness * 0.36, thickness, error)) *
                             smoothstep(0.012, 0.11, edge) *
                             smoothstep(0.08, 0.25, distance) *
                             (1 - smoothstep(0.78, 1, distance / reach)) *
                             smoothstep(-0.19, 0.0, relative.y) *
                             (1 - smoothstep(0.15, 0.32, roughness)) * horizon
            return mix(incoming, sampleTexture(push.scene, push.sampler, hit).xyz, confidence)
        }

        front    = not crossed
        previous = t
    }

    return incoming
}

private func waterCaustic(body: *const WaterConstants, push: WaterPush, receiver: F32x2,
                         depth: f32, rippleUv, surface: F32x2, footprint, lod, transmittedLight: f32)->f32
{
    let sun         = body.sunDirection.xyz
    let altitude    = Swag.max(sun.y, 0.0_f32) * body.sunDirection.w
    let cosWaterSun = Swag.sqrt(1 - AirToWater * AirToWater * (1 - altitude * altitude))
    let incoming    = (0.54 + body.suspended.w / cosWaterSun) * depth
    var visibility  = altitude * (1 - smoothstep(0.13, 0.62, footprint)) *
                      smoothstep(0.025, 0.32, depth) * Swag.exp(-incoming)
    // The projected detail can only modulate the transmitted scene.
    let accepted = smoothstep(0.0015, 0.004, visibility * transmittedLight)
    if visibility <= 0.004 or accepted <= 0
    {
        return 0
    }

    // Locate the refracting patch by tracing from the receiver toward the sun.
    let lightSlope = sun.xz * (AirToWater / cosWaterSun)
    let source     = receiver + lightSlope * depth
    var slopeX, slopeZ: F32x2
    if push.simulation != 0
    {
        let uv     = (source - body.shallowDomain.xy) * body.shallowDomain.zw
        let weight = body.shallowWeight(uv)
        if weight > 0
        {
            let center = sampleTexture(push.simulation, push.sampler, uv)
            visibility *= mix(1, smoothstep(0.008, 0.07, center.y), weight)
            if visibility <= 0.004
            {
                return 0
            }

            let curvature = sampleTexture(push.velocity, push.sampler, uv).zw
            slopeX = cast(F32x2, [center.w, curvature.x]) * weight
            slopeZ = curvature * weight
        }
    }

    // Use the prefiltered slope derivatives of the same capillary detail band.
    let uv        = rippleUv + (source - surface) / 3.2
    let stored    = sampleTexture(push.curvatureMap, push.repeatSampler, uv, lod)
    let capillary = (stored * 255 - 128) * (128 * 0.21 / (255 * 3.2) * body.wind.w)
    slopeX += capillary.xy
    slopeZ += capillary.zw

    // Linearize Snell's law about level water. An oblique sun stretches the
    // sensitivity along its projected direction.
    let bend = depth * (AirToWater * altitude / cosWaterSun - 1)
    let projectedX = cast(F32x2, [1, 0]) + bend * (slopeX + Swag.vecDot(slopeX, lightSlope) * lightSlope)
    let projectedZ = cast(F32x2, [0, 1]) + bend * (slopeZ + Swag.vecDot(slopeZ, lightSlope) * lightSlope)
    let area = projectedX.x * projectedZ.y - projectedX.y * projectedZ.x

    // A finite angular spread caps the gain at a fold of the projected patch.
    const Spread2 = 0.16_f32
    let focus = 1 / Swag.sqrt(area * area + Spread2) - 1 / Swag.sqrt(1 + Spread2)
    return clamp(focus, -0.22, 1.35) * visibility * accepted
}

#[Swag.Shader(.Fragment)]
func paintWater(vertex: WaterVertex, push: WaterPush)->F32x4
{
    let body            = bufferAt!{WaterConstants}(push.constants)
    let raster          = Swag.Gpu.fragmentPosition()
    let uv              = raster.xy / body.viewport.xy
    let p               = vertex.coordinate
    let worldCoordinate = p + body.origin.xz
    let footprint       = Swag.max(Swag.vecLength(Swag.Gpu.dFdx(p)), Swag.vecLength(Swag.Gpu.dFdy(p)))
    let signedDepth     = body.shoreDepth(p)
    var field:    F32x4
    var simulated       = 0.0_f32
    var velocity: F32x2
    if push.simulation != 0
    {
        let flowUV = (worldCoordinate - body.shallowDomain.xy) * body.shallowDomain.zw
        simulated = body.shallowWeight(flowUV)
        if simulated > 0
        {
            field    = sampleTexture(push.simulation, push.sampler, flowUV)
            velocity = sampleTexture(push.velocity, push.sampler, flowUV).xy
        }

        if simulated >= 0.85 and field.y < 0.008
        {
            Swag.Gpu.discardFragment()
        }
    }

    if simulated <= 0.5 and body.shore.w > 0 and signedDepth < -0.14 - body.flow.w
    {
        Swag.Gpu.discardFragment()
    }

    var v = normalize(body.eye.xyz - vertex.world)
    if body.viewport.z != 0
    {
        v = normalize(body.toWorld(uv, 0) - body.toWorld(uv, 0.5))
    }

    // Two filtered, decorrelated bands travel with the wind and the current.
    let advected       = worldCoordinate - body.flow.xy * body.eye.w
    let rippleUv       = (advected - body.wind.xy * (0.31 * body.eye.w)) / 3.2
    let rotated: F32x2 = [Swag.vecDot(advected, cast(F32x2, [0.61, 0.79])), Swag.vecDot(advected, cast(F32x2, [-0.79, 0.61]))]
    let secondUv       = rotated / 5.3 + body.wind.yx * (0.035 * body.eye.w)
    let lod            = Swag.max(Swag.log2(Swag.max(40 * footprint, 0.25)), 0.0_f32)
    let detail         = 1 - smoothstep(0.075, 0.68, footprint)
    let micro          = sampleTexture(push.detailMap, push.repeatSampler, rippleUv, lod)
    let rough          = sampleTexture(push.detailMap, push.repeatSampler, secondUv, Swag.max(lod - 0.65, 0.0_f32))
    var ripples        = (micro.xy * 2 - 1) * 0.21 + (rough.yx * 2 - 1) * 0.135

    // Two short backtraces in world space keep the phase continuous through bends.
    // Suppress slopes along the current to stretch highlights downstream.
    let speed    = Swag.vecLength(velocity)
    let streamed = simulated * smoothstep(0.05, 0.85, speed)
    var strands  = rough
    if streamed > 0 and detail > 0
    {
        let along     = velocity / Swag.max(speed, 0.01)
        let lanes     = worldCoordinate * 0.76
        let clock     = body.eye.w * 0.62
        let phase     = clock - Swag.floor(clock)
        let alternate = phase + 0.5 - Swag.floor(phase + 0.5)
        let blend     = 1 - Swag.abs(2 * phase - 1)
        let travel    = velocity * (0.76 / 0.62)
        let strandLod = Swag.max(Swag.log2(Swag.max(footprint * 128.0 * 0.76, 0.25)), 0.0_f32)
        let first     = sampleTexture(push.detailMap, push.repeatSampler, lanes - phase * travel, strandLod)
        let second    = sampleTexture(push.detailMap, push.repeatSampler, lanes + cast(F32x2, [0.41, 0.29]) - alternate * travel, strandLod)
        strands = mix(second, first, blend)
        let slope     = strands.xy * 2 - 1
        let stretched = slope - along * (0.78 * Swag.vecDot(slope, along))
        ripples = mix(ripples, ripples * 0.53 + 0.28 * stretched, streamed)
    }

    let above = Swag.vecDot(v, vertex.normal) >= 0
    var n     = normalize(vertex.normal + cast(F32x3, [ripples.x, 0, ripples.y]) * (detail * body.wind.w))
    n = above ? n : -n

    let nv              = clamp(Swag.vecDot(n, v), 0.0_f32, 1.0_f32)
    let eta             = above ? AirToWater : 1.333
    let sinTransmitted2 = eta * eta * (1 - nv * nv)
    let ct              = Swag.sqrt(Swag.max(1 - sinTransmitted2, 0.0_f32))
    let direction       = -eta * v + (eta * nv - ct) * n
    let a               = (eta * nv - ct) / Swag.max(eta * nv + ct, 0.001)
    let b               = (nv - eta * ct) / Swag.max(nv + eta * ct, 0.001)
    let fresnel         = sinTransmitted2 >= 1 ? 1.0_f32 : 0.5 * (a * a + b * b)

    var sampleUv      = uv
    var path          = body.absorption.w
    var verticalDepth = path
    var solidDistance = path
    var causticPoint  = worldCoordinate
    var causticDepth  = 0.0_f32
    if push.depth != 0 and (above or fresnel < 0.999)
    {
        let stored = waterDepth(body, push.depth, uv)
        if stored < 1
        {
            let bottom     = body.toWorld(uv, stored)
            let separation = vertex.world.y - bottom.y
            verticalDepth = above ? Swag.max(separation, 0.0_f32) : Swag.abs(separation)
            causticPoint  = bottom.xz
            causticDepth  = Swag.max(separation, 0.0_f32)
            solidDistance = Swag.vecLength(bottom - vertex.world)
            path          = Swag.min(solidDistance, path)
            if fresnel < 0.999 and verticalDepth > 0.018
            {
                let travel    = Swag.min(0.9 * verticalDepth / Swag.max(Swag.abs(direction.y), 0.15), 4.0)
                let clip      = transform(body.viewProjection, [vertex.world + direction * travel, 1])
                let candidate = clip.w > 0 ? waterScreen(clip) : splat3(-1.0)
                if insideWaterView(candidate)
                {
                    let sampled = waterDepth(body, push.depth, candidate.xy)
                    if sampled < 1
                    {
                        let receiver = body.toWorld(candidate.xy, sampled)
                        let beneath  = vertex.world.y - receiver.y
                        if (not above or beneath > 0) and Swag.vecDot(receiver - vertex.world, n) < -0.004
                        {
                            let border     = Swag.min(Swag.min(candidate.x, candidate.y), 1 - Swag.max(candidate.x, candidate.y))
                            let gap        = Swag.vecDot(receiver - vertex.world, direction) - travel
                            let continuity = smoothstep(-0.14, 0.10, gap) * (1 - smoothstep(0.23, 1.35, gap))
                            var weight     = smoothstep(0.0, 0.025, border) * smoothstep(0.018, 0.16, verticalDepth) * continuity
                            if above
                            {
                                weight *= smoothstep(0.0, 0.09, beneath)
                            }

                            sampleUv     = mix(uv, candidate.xy, weight)
                            causticPoint = mix(causticPoint, receiver.xz, weight)
                            causticDepth = mix(causticDepth, Swag.max(beneath, 0.0_f32), weight)
                            path         = mix(path, Swag.min(body.absorption.w, Swag.vecLength(receiver - vertex.world)), weight)
                        }
                    }
                }
            }
        }
    }

    if simulated > 0 and above
    {
        verticalDepth = mix(verticalDepth, Swag.min(verticalDepth, field.y), simulated)
    }

    let sigma         = Swag.max(body.absorption.xyz + body.scattering.xyz + splat3(body.suspended.w), splat3(0.0001))
    let opticalLength = above ? path : Swag.min(Swag.vecLength(body.eye.xyz - vertex.world), body.absorption.w)
    let transmission  = Swag.exp(-sigma * opticalLength)
    let scattered     = (body.sky.xyz * 0.68 + body.sunlight.xyz * (0.026 * Swag.max(body.sunDirection.y, 0.0))) *
                         (body.scattering.xyz + body.suspended.xyz) / sigma
    var refracted     = scattered * (1 - transmission)
    if fresnel < 0.999
    {
        let transmitted = sampleTexture(push.scene, push.sampler, sampleUv).xyz * transmission
        var focus       = 0.0_f32
        if above and causticDepth > 0.025
        {
            let energy = Swag.max(Swag.max(transmitted.x, transmitted.y), transmitted.z)
            focus = waterCaustic(body, push, causticPoint, causticDepth, rippleUv,
                                 vertex.world.xz, footprint, lod, energy * (1 - fresnel))
        }

        refracted += transmitted * (1 + focus)
    }

    let rapids     = simulated * smoothstep(0.32, 2.4, speed)
    let roughness  = clamp(body.flow.z + 0.075 * (1 - detail) + 0.042 * rapids, 0.025, 0.8)
    let reflected  = -v + 2 * Swag.vecDot(v, n) * n
    let reflection = reflectedWaterLight(body, push, vertex.world, raster, reflected, roughness)
    var lit        = mix(refracted, reflection, fresnel)
    let nl         = Swag.max(Swag.vecDot(n, body.sunDirection.xyz), 0.0_f32)
    if nl > 0 and above
    {
        let h          = normalize(v + body.sunDirection.xyz)
        let nh         = Swag.max(Swag.vecDot(n, h), 0.0_f32)
        let r2         = roughness * roughness
        let alpha2     = r2 * r2 + 0.000015
        let d          = nh * nh * (alpha2 - 1) + 1
        let visibility = 0.5 / Swag.max(nl * Swag.sqrt(nv * nv * (1 - alpha2) + alpha2) +
                                        nv * Swag.sqrt(nl * nl * (1 - alpha2) + alpha2),
                                        0.0001)
        let hv = 1 - Swag.max(Swag.vecDot(h, v), 0.0_f32)
        let f  = 0.02037 + 0.97963 * hv * hv * hv * hv * hv
        lit += body.sunlight.xyz * (nl * f * visibility * alpha2 / (3.14159265 * d * d))
    }

    if above and body.scattering.w > 0
    {
        let crest         = smoothstep(0.14, 0.44, vertex.compression)
        let contact       = smoothstep(0.008, 0.048, verticalDepth) * (1 - smoothstep(0.065, 0.24, verticalDepth)) *
                            (1 - smoothstep(0.18, 0.65, solidDistance))
        let authoredSpeed = Swag.vecLength(body.flow.xy)
        let downstream    = body.flow.xy / Swag.max(authoredSpeed, 0.01)
        let lateral       = cast(F32x2, [-downstream.y, downstream.x])
        let trail: F32x2  = [Swag.vecDot(advected, lateral) * 0.42, Swag.vecDot(advected, downstream) * 0.11]
        let streaks       = authoredSpeed > 0.4 ? sampleTexture(push.detailMap, push.repeatSampler, trail, Swag.max(lod - 0.6, 0.0_f32)) : rough
        let current       = smoothstep(0.45, 2.4, authoredSpeed) * smoothstep(0.22, 0.58, streaks.w) *
                            (0.16 + 0.40 * contact) * (1 - smoothstep(0.14, 0.75, footprint))

        let bubbles     = smoothstep(0.14, 0.86, micro.z)
        let holes       = smoothstep(0.26, 0.60, rough.w)
        let lace        = mix(0.33 + 0.31 * bubbles + 0.36 * holes, 0.58, 1 - detail)
        let front       = vertex.surf * mix(0.55_f32, 1.65_f32, holes)
        let density     = 1 - Swag.exp(-field.z * body.scattering.w)
        let cellular    = mix(micro.z, strands.z, streamed * 0.78)
        let grain       = mix(rough.w, strands.w, streamed)
        // Loose bubbles leave most of the water visible. Only a higher
        // transported concentration can form a continuous sheet.
        let envelope      = smoothstep(0.055, 0.60, density)
        let packed        = smoothstep(0.48, 0.86, density)
        let flecks        = smoothstep(0.56, 0.91, cellular + 0.31 * density + (grain - 0.50) * (0.12 + 0.46 * detail))
        let closeCoverage = mix(0.58 * flecks, 0.23 + 0.57 * flecks, packed)
        let coverage      = envelope * mix(0.075 + 0.25 * packed, closeCoverage, detail)
        // Open small gaps in the lip where its air coverage is thin.
        let pores       = smoothstep(0.28, 0.72, cellular * 0.77 + grain * 0.23)
        let breaking    = vertex.surf * mix(0.58_f32, 0.24 + 0.72 * pores, detail)
        let transported = Swag.max(coverage, breaking) * smoothstep(0.01, 0.050, field.y)
        let contactFoam = 0.48 * contact * Swag.max(crest, smoothstep(0.45, 1.8, authoredSpeed))
        let fallback    = clamp((crest + contactFoam + front + current) * lace * body.scattering.w, 0.0, 1.0)
        let foam        = mix(fallback, transported, simulated)
        let light       = body.sky.xyz * 0.9 + body.sunlight.xyz * (0.24 * Swag.max(body.sunDirection.y, 0.0))
        let foamLight   = light * mix(0.76_f32, 0.98 + 0.16 * cellular, simulated)
        lit = mix(lit, foamLight, foam)
    }

    // At a real intersection, the optical film thins into the solid. A low
    // viewing angle can see a shallow bed through a long stretch of water.
    let filmDepth = Swag.max(verticalDepth, 0.20 * solidDistance)
    if above and filmDepth < 0.072
    {
        lit = mix(sampleTexture(push.scene, push.sampler, uv).xyz, lit, smoothstep(0.0, mix(0.072_f32, 0.028_f32, simulated), filmDepth))
    }

    return [lit, 1]
}
