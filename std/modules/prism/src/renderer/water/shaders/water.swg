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
    breakerMotion:         F32x4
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
    lip:                u32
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

    mtd const breakerShoulder(p: F32x2)->f32
    {
        if .breaker.w == 0
        {
            return 0
        }

        let inland = -.breakerFlow.xy
        let delta  = p - .breaker.xy
        let a      = Swag.vecDot(delta, inland) / .breaker.w
        if a <= -3.5 or a >= 0.24
        {
            return 0
        }

        let side       = Swag.abs(Swag.vecDot(delta, cast(F32x2, [-inland.y, inland.x]))) / .breakerFlow.w
        let alongFront = 1 - smoothstep(0.52, 1.0, side)
        let swell      = smoothstep(-3.5, -1.04, a) * (1 - smoothstep(-1.04, 0.24, a))
        return (0.50 * .breaker.w) * alongFront * swell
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
        let field    = sampleTexture(push.simulation, push.sampler, simulationUV)
        let texel    = body.shallowTexel.xy
        let east     = sampleTexture(push.simulation, push.sampler, simulationUV + cast(F32x2, [texel.x, 0])).x
        let north    = sampleTexture(push.simulation, push.sampler, simulationUV + cast(F32x2, [0, texel.y])).x
        let worldXZ  = p + body.origin.xz
        let stepSize = texel / body.shallowDomain.zw
        let shoulder = body.breakerShoulder(worldXZ)
        let eastY    = east + body.breakerShoulder(worldXZ + cast(F32x2, [stepSize.x, 0.0]))
        let northY   = north + body.breakerShoulder(worldXZ + cast(F32x2, [0.0, stepSize.y]))
        let slope    = clamp((cast(F32x2, [eastY, northY]) - (field.x + shoulder)) / stepSize, splat2(-2), splat2(2))
        displaced.y += (field.x + shoulder - body.origin.y) * simulated
        dx.y        += slope.x * simulated
        dz.y        += slope.y * simulated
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

private func reflectedWaterLight(body: *const WaterConstants, push: WaterPush, origin, direction: F32x3, roughness: f32)->F32x3
{
    var incoming = mix(body.ground.xyz, body.sky.xyz, smoothstep(-0.15, 0.7, direction.y))
    if push.environment != 0
    {
        incoming = sampleCube(push.environment, push.environmentSampler, turn(body.environmentRotation, direction), roughness * body.sky.w).xyz * body.sunlight.w
    }

    let reach = body.ground.w
    if push.depth == 0 or reach <= 0 or roughness >= 0.32 or direction.y <= 0.015
    {
        return incoming
    }

    // Spend a fixed budget on smooth water, with a far-probe fallback.
    var distance = 0.24_f32
    var previous = 0.0_f32
    for _ in 8
    {
        if distance >= reach
        {
            break
        }

        let clip = transform(body.viewProjection, [origin + direction * distance, 1])
        if clip.w <= 0
        {
            break
        }

        let p = waterScreen(clip)
        if not insideWaterView(p)
        {
            break
        }

        if waterDepth(body, push.depth, p.xy) < p.z
        {
            var high = distance
            for _ in 3
            {
                let middle    = (previous + high) * 0.5
                let candidate = waterScreen(transform(body.viewProjection, [origin + direction * middle, 1]))
                if waterDepth(body, push.depth, candidate.xy) < candidate.z
                {
                    high = middle
                }
                else
                {
                    previous = middle
                }
            }

            let hit        = waterScreen(transform(body.viewProjection, [origin + direction * high, 1]))
            let surface    = body.toWorld(hit.xy, waterDepth(body, push.depth, hit.xy))
            let separation = Swag.vecLength(surface - (origin + direction * high))
            let edge       = Swag.min(Swag.min(hit.x, hit.y), 1 - Swag.max(hit.x, hit.y))
            let confidence = smoothstep(0.0, 0.08, edge) *
                             (1 - smoothstep(0.24, 0.9 + high * 0.035, separation)) *
                             (1 - smoothstep(0.15, 0.32, roughness)) * smoothstep(0.015, 0.085, direction.y)
            return mix(incoming, sampleTexture(push.scene, push.sampler, hit.xy).xyz, confidence)
        }

        previous = distance
        distance = distance * 1.75 + 0.35
    }

    return incoming
}

private func waterCaustic(body: *const WaterConstants, p: F32x2, depth, footprint: f32)->f32
{
    let altitude   = Swag.max(body.sunDirection.y, 0.0) * body.sunDirection.w
    let visibility = altitude * (1 - smoothstep(0.13, 0.62, footprint)) *
                     smoothstep(0.025, 0.32, depth) * Swag.exp(-0.54 * depth)
    if visibility <= 0.004
    {
        return 0
    }

    // Project the focusing pattern from the bottom toward the refracted sun.
    let cosWaterSun = Swag.sqrt(1 - AirToWater * AirToWater * (1 - altitude * altitude))
    let q           = p + body.sunDirection.xz * (depth * AirToWater / cosWaterSun)
    let t           = body.eye.w
    let warp        = Swag.sin(Swag.vecDot(q, cast(F32x2, [0.82, -0.57])) - 0.5 * t)
    let a           = Swag.vecDot(q, cast(F32x2, [3.21, 1.86])) + 1.4 * t + 0.76 * warp
    let b           = Swag.vecDot(q, cast(F32x2, [-1.27, 3.74])) - 1.13 * t - 0.68 * warp
    let c           = Swag.vecDot(q, cast(F32x2, [2.42, -4.11])) + 0.83 * t
    let folds       = Swag.min(Swag.abs(Swag.sin(a + 0.65 * Swag.sin(b))), Swag.abs(Swag.sin(b + 0.62 * Swag.cos(c))))
    return (0.50 * Swag.exp(-15 * folds) - 0.065) * visibility
}

#[Swag.Shader(.Fragment)]
func paintWater(vertex: WaterVertex, push: WaterPush)->F32x4
{
    let body            = bufferAt!{WaterConstants}(push.constants)
    let uv              = Swag.Gpu.fragmentPosition().xy / body.viewport.xy
    let p               = vertex.coordinate
    let worldCoordinate = p + body.origin.xz
    let footprint       = Swag.max(Swag.vecLength(Swag.Gpu.dFdx(p)), Swag.vecLength(Swag.Gpu.dFdy(p)))
    let signedDepth     = body.shoreDepth(p)
    let lip             = push.lip != 0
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

        if not lip and simulated >= 0.85 and field.y < 0.008
        {
            Swag.Gpu.discardFragment()
        }
    }

    if not lip and simulated <= 0.5 and body.shore.w > 0 and signedDepth < -0.14 - body.flow.w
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

    let frontFace = Swag.vecDot(v, vertex.normal) >= 0
    let above     = lip or frontFace
    var n         = normalize(vertex.normal + cast(F32x3, [ripples.x, 0, ripples.y]) * (detail * body.wind.w))
    n = frontFace ? n : -n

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
    var causticPoint  = worldCoordinate
    if push.depth != 0 and fresnel < 0.999
    {
        let stored = waterDepth(body, push.depth, uv)
        if stored < 1
        {
            let bottom = body.toWorld(uv, stored)
            verticalDepth = Swag.abs(bottom.y - vertex.world.y)
            causticPoint  = bottom.xz
            path          = Swag.min(Swag.vecLength(bottom - vertex.world), path)
            let travel = Swag.min(0.9 * verticalDepth / Swag.max(Swag.abs(direction.y), 0.15), 4.0)
            let clip   = transform(body.viewProjection, [vertex.world + direction * travel, 1])
            if clip.w > 0
            {
                let candidate = waterScreen(clip)
                if insideWaterView(candidate)
                {
                    let sampled = waterDepth(body, push.depth, candidate.xy)
                    if sampled < 1
                    {
                        let receiver = body.toWorld(candidate.xy, sampled)
                        if Swag.vecDot(receiver - vertex.world, n) < -0.004
                        {
                            let border     = Swag.min(Swag.min(candidate.x, candidate.y), 1 - Swag.max(candidate.x, candidate.y))
                            let gap        = Swag.vecDot(receiver - vertex.world, direction) - travel
                            let continuity = smoothstep(-0.14, 0.10, gap) * (1 - smoothstep(0.23, 1.35, gap))
                            let weight     = smoothstep(0.0, 0.025, border) * smoothstep(0.018, 0.16, verticalDepth) * continuity
                            sampleUv     = mix(uv, candidate.xy, weight)
                            causticPoint = mix(causticPoint, receiver.xz, weight)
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

    let sigma         = Swag.max(body.absorption.xyz + body.scattering.xyz, splat3(0.0001))
    var opticalLength = above ? path : Swag.min(Swag.vecLength(body.eye.xyz - vertex.world), body.absorption.w)
    if lip
    {
        opticalLength = mix(opticalLength, Swag.min(opticalLength, (0.25 + 0.53 * body.breaker.w) / Swag.max(nv, 0.22)), vertex.surf)
    }

    let transmission = Swag.exp(-sigma * opticalLength)
    let scattered    = (body.sky.xyz * 0.68 + body.sunlight.xyz * (0.026 * Swag.max(body.sunDirection.y, 0.0))) * body.scattering.xyz / sigma
    var refracted    = scattered * (1 - transmission)
    if fresnel < 0.999
    {
        let focus = above and not lip ? waterCaustic(body, causticPoint, verticalDepth, footprint) : 0.0_f32
        refracted += sampleTexture(push.scene, push.sampler, sampleUv).xyz * transmission * (1 + focus)
    }

    if lip
    {
        let backlight = smoothstep(-0.15, 0.95, Swag.vecDot(-v, body.sunDirection.xyz))
        refracted += body.sunlight.xyz * cast(F32x3, [0.020, 0.068, 0.052]) * backlight * vertex.compression * (1 - 0.60 * vertex.surf)
    }

    let rapids     = simulated * smoothstep(0.32, 2.4, speed)
    let roughness  = clamp(body.flow.z + 0.075 * (1 - detail) + 0.042 * rapids, 0.025, 0.8)
    let reflection = reflectedWaterLight(body, push, vertex.world, -v + 2 * Swag.vecDot(v, n) * n, roughness)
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
        let contact       = smoothstep(0.008, 0.048, verticalDepth) * (1 - smoothstep(0.065, 0.24, verticalDepth))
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
        let clumps      = (grain - 0.50) * (0.32 + 1.18 * detail)
        let sheet       = smoothstep(0.46, 0.85, density + clumps)
        let threads     = smoothstep(0.49, 0.87, cellular + 0.33 * density + clumps)
        let sparse      = smoothstep(0.055, 0.40, density)
        let openCells   = sheet * (0.23 + 0.57 * threads) + (1 - sheet) * (0.76 * sparse * threads)
        let coverage    = mix(0.36 * sparse, openCells, detail)
        let transported = coverage * smoothstep(0.01, 0.050, field.y)
        let fallback    = clamp((crest + 0.48 * contact + front + current) * lace * body.scattering.w, 0.0, 1.0)
        var foam        = mix(fallback, transported, simulated)
        if lip
        {
            foam = clamp(vertex.surf * (0.71 + 0.85 * smoothstep(0.20, 0.80, 0.55 * micro.z + 0.45 * rough.z)), 0.0, 0.96)
        }

        let light     = body.sky.xyz * 0.9 + body.sunlight.xyz * (0.24 * Swag.max(body.sunDirection.y, 0.0))
        var foamLight = light * mix(0.76_f32, 1.13 + 0.22 * cellular, simulated)
        if lip
        {
            foamLight = body.sky.xyz * 1.08 + body.sunlight.xyz * (0.24 + 0.19 * nl)
        }

        lit = mix(lit, foamLight, foam)
    }

    // A sub-centimeter film approaches the color of the lit bed at a wet edge.
    if not lip and above and verticalDepth < 0.072
    {
        lit = mix(sampleTexture(push.scene, push.sampler, uv).xyz, lit, smoothstep(0.0, mix(0.072_f32, 0.028_f32, simulated), verticalDepth))
    }

    return [lit, 1]
}

private const CrestCorners: [6] F32x2 = [[0, 0], [1, 0], [0, 1], [0, 1], [1, 0], [1, 1]]

#[Swag.Shader(.Vertex)]
func placeBreaker(push: WaterPush)->WaterVertex
{
    const Along   = 40_u32
    const Profile = 20_u32
    let body      = bufferAt!{WaterConstants}(push.constants)
    let id        = Swag.Gpu.vertexIndex()
    let quad      = id / 6
    let corner    = CrestCorners[id % 6]
    let lateral   = (cast(f32, quad % Along) + corner.x) * (2.0 / Along) - 1
    let t         = (cast(f32, quad / Along) + corner.y) / Profile
    let phase     = clamp(body.breakerFlow.z + 0.12 * Swag.sin(13 * lateral - 2 * body.eye.w), 0.0, 1.0)
    let inland    = -body.breakerFlow.xy
    let side      = cast(F32x2, [-inland.y, inland.x])
    let ragged    = 0.88 + 0.08 * Swag.sin(11 * lateral + 1.7 * body.eye.w) + 0.04 * Swag.sin(29 * lateral - body.eye.w * 1.8)
    let envelope  = (1 - smoothstep(0.52, 1.0, Swag.abs(lateral))) * ragged
    let h         = body.breaker.w * envelope
    let a: F32x2  = [-2.20, -0.07]
    let b: F32x2  = [-0.54, 1.65]
    let c: F32x2  = [1.70, 1.21]
    let d: F32x2  = [mix(1.18_f32, 0.78_f32, phase), mix(0.46_f32, -0.35_f32, phase)]
    let s         = 1 - t
    let path      = a * (s * s * s) + b * (3 * s * s * t) + c * (3 * s * t * t) + d * (t * t * t)
    let tangent   = (b - a) * (s * s) + (c - b) * (2 * s * t) + (d - c) * (t * t)
    let middle    = body.breaker.xy + side * (lateral * body.breakerFlow.w) + inland * (body.breaker.w * (-0.55 * lateral - 0.45 * lateral * lateral))
    let xz        = middle + inland * (path.x * h)
    var elevation = body.breaker.z + h * path.y
    var normal    = normalize(cast(F32x3, [-inland.x * tangent.y, tangent.x, -inland.y * tangent.y]))
    if push.simulation != 0
    {
        let wetUV     = (xz - body.shallowDomain.xy) * body.shallowDomain.zw
        let texel     = body.shallowTexel.xy
        let stepSize  = texel / body.shallowDomain.zw
        let wet       = sampleTexture(push.simulation, push.sampler, wetUV).x + body.breakerShoulder(xz)
        let east      = sampleTexture(push.simulation, push.sampler, wetUV + cast(F32x2, [texel.x, 0.0])).x + body.breakerShoulder(xz + cast(F32x2, [stepSize.x, 0.0]))
        let north     = sampleTexture(push.simulation, push.sampler, wetUV + cast(F32x2, [0.0, texel.y])).x + body.breakerShoulder(xz + cast(F32x2, [0.0, stepSize.y]))
        let slope     = (cast(F32x2, [east, north]) - wet) * body.shallowDomain.zw / texel
        let wetNormal = normalize(cast(F32x3, [-slope.x, 1, -slope.y]))
        let root      = 1 - smoothstep(0.0, 0.39, t)
        let impact    = smoothstep(0.82, 1.0, t) * smoothstep(0.56, 0.90, phase)
        elevation = mix(elevation, wet - 0.018, Swag.max(root, impact))
        normal    = normalize(mix(normal, wetNormal, root))
    }

    let world: F32x3 = [xz.x, elevation, xz.y]
    let torn         = 0.80 + 0.14 * Swag.sin(31 * lateral + 6 * t) + 0.06 * Swag.sin(69 * lateral - body.eye.w * 1.9)
    let foam         = smoothstep(0.34, 0.72, t) * envelope * mix(0.78_f32, 1.0_f32, phase) * torn

    return {transform(body.viewProjection, [world, 1]), world, normal, xz - body.origin.xz, envelope, foam}
}

struct WaterSprayVertex
{
    #[Swag.ShaderField(.Position)]
    position:   F32x4
    coordinate: F32x2
    light:      F32x4
}

private func sprayRandom(id: u32)->f32
{
    let a = (id ^ (id >> 16)) * 0x7FEB352D_u32
    let b = (a ^ (a >> 15)) * 0x846CA68B_u32
    return cast(f32, (b ^ (b >> 16)) >> 8) * (1.0 / 16777216.0)
}

#[Swag.Shader(.Vertex)]
func placeWaterSpray(push: WaterPush)->WaterSprayVertex
{
    let body     = bufferAt!{WaterConstants}(push.constants)
    let vertex   = Swag.Gpu.vertexIndex()
    let id       = vertex / 6 * 11 + 1
    let lateral  = 2 * sprayRandom(id) - 1
    let mist     = smoothstep(0.69, 0.92, sprayRandom(id + 1))
    let lifetime = mix(0.34_f32, 0.91_f32, sprayRandom(id + 2))
    let clock    = body.breakerMotion.y / lifetime + sprayRandom(id + 3)
    let episode  = Swag.floor(clock)
    let age01    = clock - episode
    let age      = lifetime * age01
    let jitter   = sprayRandom(id + 5 + cast(u32, episode) * 277)
    let envelope = 1 - smoothstep(0.50, 1.0, Swag.abs(lateral))
    let h        = body.breaker.w * envelope
    let inland   = -body.breakerFlow.xy
    let side     = cast(F32x2, [-inland.y, inland.x])
    let lift     = mix(0.78_f32, 4.30_f32, sprayRandom(id + 4)) * Swag.sqrt(Swag.max(h, 0.0_f32))
    let xz       = body.breaker.xy + side * (lateral * body.breakerFlow.w + (jitter - 0.5) * age * 1.45) +
                   inland * (h * (0.50 + 0.43 * jitter) + (0.34 + 1.45 * jitter) * age - body.breakerMotion.x * age * 0.46)
    let elevation     = body.breaker.z + h * mix(0.40_f32, 0.96_f32, jitter) + lift * age - mix(4.90_f32, 1.65_f32, mist) * age * age
    let origin: F32x3 = [xz.x, elevation, xz.y]
    var clip          = transform(body.viewProjection, [origin, 1])
    let radius        = mix(0.006_f32, 0.027_f32, jitter) + mist * mix(0.018_f32, 0.099_f32, age01)
    let distance      = Swag.max(Swag.vecLength(body.eye.xyz - origin), 0.8)
    let size          = clamp(radius / distance * 1.7, 0.9 / body.viewport.y, 0.075)
    let q             = CrestCorners[vertex % 6] * 2 - 1
    clip.xy += q * cast(F32x2, [body.viewport.y / body.viewport.x, 1.0]) * (clip.w * size)
    let fade      = smoothstep(0.0, 0.09, age01) * (1 - smoothstep(0.55, 1.0, age01))
    let strength  = smoothstep(0.12, 0.64, body.breakerFlow.z) * smoothstep(0.07, 0.49, h)
    let alpha     = fade * strength * mix(0.76_f32, 0.079_f32, mist) * smoothstep(-0.055, 0.12, elevation - body.breaker.z)
    let towardEye = normalize(body.eye.xyz - origin)
    let backlight = smoothstep(0.0, 0.98, Swag.vecDot(-towardEye, body.sunDirection.xyz))
    let light     = body.sky.xyz * 0.71 + body.sunlight.xyz * (0.24 + 0.63 * backlight)
    return {clip, q, [light, alpha]}
}

#[Swag.Shader(.Fragment)]
func paintWaterSpray(vertex: WaterSprayVertex)->F32x4
{
    let r2    = Swag.vecDot(vertex.coordinate, vertex.coordinate)
    let alpha = vertex.light.w * (1 - smoothstep(0.16, 1.0, r2))
    return [vertex.light.xyz * alpha, alpha]
}
