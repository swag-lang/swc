#global internal
#global namespace Shading

struct WaterConstants
{
    viewProjection:        Columns4x4
    inverseViewProjection: Columns4x4
    environmentRotation:   Columns4x4
    eye:                   F32x4     // World eye and reduced flow animation phase.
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
    viewport:              F32x4     // Extent, orthographic flag and reciprocal near plane for the mask.
    waves:                 [6] F32x4
    cascadeLengths:        F32x4
    cascadeOrigins:        [3] F32x4 // Periodic texture origin in each cascade.
    ripplePhases:          F32x4     // Periodic offsets for the two ripple bands.
    streamPhases:          F32x4     // Offsets for simulated strands and authored foam streaks.
    wind:                  F32x4
    shallowDomain:         F32x4
    shallowTexel:          F32x4     // Reciprocal grid dimensions and the elevation datum.
    breaker:               F32x4
    breakerFlow:           F32x4
    suspended:             F32x4
    breakerSections:       [9] F32x4
}

struct WaterPush
{
    constants:          ConstElements!{WaterConstants}
    scene:              Sampled
    depth:              u32
    sampler:            SamplerSlot
    firstLevel:         u32
    lastLevel:          u32
    environment:        SampledCube
    environmentSampler: SamplerSlot
    displacement:       [4] u32
    repeatSampler:      SamplerSlot
    detailMap:          Sampled
    simulation:         Sampled
    gridCells:          U32x2
    velocity:           Sampled
    waterlineMask:      Sampled
}

struct WaterVertex
{
    #[Swag.Shader.Position]
    position:    F32x4
    world:       F32x3
    normal:      F32x3
    coordinate:  F32x2
    compression: f32
    surf:        f32
}

private const WaterTau       = 6.28318530718_f32
private const AirToWater     = 1.0_f32 / 1.333_f32
private const UnresolvedPath = 80_f32     // Approximate sky or uncaptured depth.

private impl WaterConstants
{
    mtd const shallowWeight(uv: F32x2)->f32 => shallowWaterBlend(uv, .shallowDomain.zw).x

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
        let station  = (lateral + 1) * 4
        let index    = Swag.min(cast(s32, station), 7)
        let blend    = smoothstep(0.0, 1.0, station - cast(f32, index))
        let profile  = mix(.breakerSections[index].xyz, .breakerSections[index + 1].xyz, blend)
        let height   = .breaker.w * (1 + profile.y)
        let halfSpan = Swag.max(0.94, 3.05 * height)
        let u        = (travel + profile.x) / halfSpan + 0.15 * lateral * lateral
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

#[Swag.Shader.Vertex]
func placeWater(push: WaterPush)->WaterVertex => waterGridVertex(push)

#[Swag.Shader.Vertex]
func placeWaterlineMask(push: WaterPush)->WaterVertex
{
    var vertex = waterGridVertex(push)

    // Project only the portion of the interface in front of the scene near
    // plane. Reversed depth makes the last crossing along the ray win.
    vertex.position.z = -vertex.position.w - (vertex.position.z + vertex.position.w) * (1.0_f32 / 256)
    return vertex
}

private func oceanMeshCell(baseCell: f32, p: F32x2)->f32
{
    return Swag.max(baseCell, Swag.max(Swag.abs(p.x), Swag.abs(p.y)) / 8)
}

private func waterGridVertex(push: WaterPush)->WaterVertex
{
    let cells       = cast(S32x2, push.gridCells)
    let half        = cells / 2
    let body        = push.constants.items()
    let id          = cast(s32, Swag.Shader.vertexIndex())
    var grid: S32x2 = [id % (cells.x + 1) - half.x, id / (cells.x + 1) - half.y]
    let level       = push.firstLevel + Swag.Shader.instanceIndex()
    var spacing     = body.origin.w * cast(f32, 1_u32 << level)
    var p           = cast(F32x2, grid) * body.bounds.xy / cast(F32x2, half)
    if body.origin.w > 0
    {
        if level < push.lastLevel
        {
            // Collapse alternate outer vertices onto the next ring's inner edge.
            grid.x -= Swag.abs(grid.y) == half.y ? grid.x & 1 : 0
            grid.y -= Swag.abs(grid.x) == half.x ? grid.y & 1 : 0
        }

        p = cast(F32x2, grid) * spacing
    }
    else
    {
        spacing = 2 * Swag.vecReduceMax(body.bounds.xy / cast(F32x2, push.gridCells))
    }

    let pixel = body.origin.w > 0 ? oceanMeshCell(body.origin.w, p) : spacing
    return waterVertexAt(body, push, p, pixel)
}

// Measures the tangent slopes at the same position as the sampled height. A one-sided
// difference moves the normals by half a simulation cell and offsets reflected highlights.
func shallowWaterSlope(height: Sampled, sampler: SamplerSlot, uv, texel, scale: F32x2)->F32x2
{
    let x = cast(F32x2, [0.5 * texel.x, 0])
    let z = cast(F32x2, [0, 0.5 * texel.y])
    let east  = height.sample(sampler, uv + x).x
    let west  = height.sample(sampler, uv - x).x
    let south = height.sample(sampler, uv + z).x
    let north = height.sample(sampler, uv - z).x
    return clamp(cast(F32x2, [east - west, south - north]) * scale / texel, splat2(-2), splat2(2))
}

private func waterBandMeshWeight(relativeCell: f32)->f32 => 1 - smoothstep(0.055, 0.13, relativeCell)

private func waterVertexAt(body: *const WaterConstants, push: WaterPush, p: F32x2, pixel: f32)->WaterVertex
{
    var shoreWeight = 0.0_f32
    var shoal       = 1.0_f32
    if body.shore.w > 0
    {
        let depth = body.shoreDepth(p)
        shoreWeight = 1 - smoothstep(0.7, 4.0, depth)
        shoal       = smoothstep(-0.15, 0.55, depth) * (1 + 0.45 * shoreWeight)
    }

    let simulationUV        = (p + body.origin.xz - body.shallowDomain.xy) * body.shallowDomain.zw
    let blend               = push.simulation.exists() ? shallowWaterBlend(simulationUV, body.shallowDomain.zw) : splat3(0)
    let simulated           = blend.x
    let analyticWeight      = 1 - simulated
    var analyticDisplacement: F32x3
    var dx:        F32x3    = [1, 0, 0]
    var dz:        F32x3    = [0, 0, 1]
    let spectral            = push.displacement[0] != 0
    var spectralCompression = 0.0_f32
    if spectral and analyticWeight > 0
    {
        for band in 3
        {
            let patch   = band == 0 ? body.cascadeLengths.x : (band == 1 ? body.cascadeLengths.y : body.cascadeLengths.z)
            let spacing = patch / 64
            let weight  = (1 - shoreWeight) * waterBandMeshWeight(pixel / patch)
            if weight <= 0
            {
                continue
            }

            let uv     = p / patch + body.cascadeOrigins[band].xy
            let image  = push.displacement[band]
            let value  = Sampled{image}.sample(push.repeatSampler, uv)
            let alongX = Sampled{image}.sample(push.repeatSampler, uv + cast(F32x2, [1.0 / 64, 0])).xyz
            let alongZ = Sampled{image}.sample(push.repeatSampler, uv + cast(F32x2, [0, 1.0 / 64])).xyz
            analyticDisplacement += value.xyz * weight
            let slopeWeight = weight * analyticWeight / spacing
            dx += (alongX - value.xyz) * slopeWeight
            dz += (alongZ - value.xyz) * slopeWeight
            spectralCompression += value.w * (weight * analyticWeight)
        }
    }

    let analytic = spectral ? shoreWeight : 1.0_f32
    for i in 6 where analytic > 0 and analyticWeight > 0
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
        let excursion: F32x3 = [-direction.x * Chop * sine, cosine, -direction.y * Chop * sine]
        analyticDisplacement += excursion * amplitude
        let derivative: F32x3 = [direction.x * Chop * cosine, sine, direction.y * Chop * cosine]
        let slopeAmplitude   = amplitude * analyticWeight
        dx -= derivative * (slopeAmplitude * wave.x)
        dz -= derivative * (slopeAmplitude * wave.y)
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
                          smoothstep(-0.15, 0.12, depth) * resolved
        let packet = surfWavelet(along, phase)
        analyticDisplacement.y += surge * packet.x
        let slope = (surge * analyticWeight) * packet.y * (phaseSlope * body.shore.xy + 0.10 * lateralAxis)
        dx.y += slope.x
        dz.y += slope.y

        let breaking = smoothstep(0.14, 0.49, potential / Swag.max(depth, 0.12))
        let wet      = smoothstep(-0.10, 0.13, depth + (surge * analyticWeight) * packet.x)
        surf = packet.z * breaking * wet * resolved * (1 - smoothstep(0.45, 2.9, depth))
    }

    var displaced = cast(F32x3, [p.x, 0, p.y]) + analyticDisplacement * analyticWeight
    if simulated > 0
    {
        let field = push.simulation.sample(push.sampler, simulationUV)
        let texel = body.shallowTexel.xy
        let slope = shallowWaterSlope(push.simulation, push.sampler, simulationUV, texel, body.shallowDomain.zw)
        var shallowDisplacement: F32x3 = [0, (body.shallowTexel.z - body.origin.y) + field.x, 0]
        dx.y += slope.x * simulated
        dz.y += slope.y * simulated
        if body.breaker.w > 0
        {
            let foldWeight = 1 - smoothstep(0.43, 0.84, pixel / Swag.max(0.94, 3.05 * body.breaker.w))
            let worldXZ    = p + body.origin.xz
            let folded     = body.foldBreaker(worldXZ)
            let stepSize   = 0.27 * texel / body.shallowDomain.zw
            let alongX     = body.foldBreaker(worldXZ + cast(F32x2, [stepSize.x, 0.0])).xyz
            let alongZ     = body.foldBreaker(worldXZ + cast(F32x2, [0.0, stepSize.y])).xyz
            shallowDisplacement += folded.xyz * foldWeight
            let slopeWeight = foldWeight * simulated
            dx   += (alongX - folded.xyz) * (slopeWeight / stepSize.x)
            dz   += (alongZ - folded.xyz) * (slopeWeight / stepSize.y)
            surf += folded.w * slopeWeight
        }

        displaced += shallowDisplacement * simulated
        let tangents = shallowWaterTangents(dx, dz, shallowDisplacement - analyticDisplacement, blend.yz)
        dx = tangents.x
        dz = tangents.z
    }

    let world = displaced + body.origin.xyz
    return {position: transform(body.viewProjection, [world, 1]), world: world,
            normal: normalize(Swag.vecCross(dz, dx)), coordinate: p, compression: Swag.max(spectralCompression, 1 - (dx.x * dz.z - dx.z * dz.x)), surf: surf}
}

private func invisibleWater(body: *const WaterConstants, p: F32x2, simulated, wetDepth: f32)->bool
{
    return (simulated >= 0.85 and wetDepth < 0.008) or
           (simulated <= 0.5 and body.shore.w > 0 and body.shoreDepth(p) < -0.14 - body.flow.w)
}

#[Swag.Shader.Fragment]
func paintWaterlineMask(vertex: WaterVertex, push: WaterPush)->F32x4
{
    let body      = push.constants.items()
    var simulated = 0.0_f32
    var wetDepth  = 0.0_f32
    if push.simulation.exists()
    {
        let uv = (vertex.coordinate + body.origin.xz - body.shallowDomain.xy) * body.shallowDomain.zw
        simulated = body.shallowWeight(uv)
        if simulated >= 0.85
        {
            wetDepth = push.simulation.sample(push.sampler, uv).y
        }
    }

    if invisibleWater(body, vertex.coordinate, simulated, wetDepth)
    {
        Swag.Shader.discardFragment()
    }

    // Resolve entry distance with its coverage. Fragment W is reciprocal
    // clip W, so the distance fraction runs from the eye to the near plane.
    let entered  = Swag.Shader.isFrontFacing()
    let fraction = entered ? clamp(body.viewport.w / Swag.Shader.fragmentPosition().w, 0.0_f32, 1.0_f32) : 0.0_f32
    return [1, entered ? 1.0_f32 : 0.0_f32, fraction, 1]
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

private struct WaterOptics
{
    transmission: F32x3
    inScatter:    F32x3
}

private func waterOptics(body: *const WaterConstants, meters: f32)->WaterOptics
{
    let sigma        = body.absorption.xyz + body.scattering.xyz + splat3(body.suspended.w)
    let transmission = Swag.exp(-sigma * meters)
    let incident     = body.sky.xyz * 0.68 + body.sunlight.xyz * (0.026 * Swag.max(body.sunDirection.y, 0.0))
    let divisor      = Swag.vecSelect(sigma > 0, sigma, splat3(1))
    let scatter      = incident * (body.scattering.xyz + body.suspended.xyz) / divisor
    return {transmission, scatter * (1 - transmission)}
}

private func throughWater(body: *const WaterConstants, radiance: F32x3, meters: f32)->F32x3
{
    let optics = waterOptics(body, meters)
    return radiance * optics.transmission + optics.inScatter
}

struct WaterMediumVertex
{
    #[Swag.Shader.Position]
    position: F32x4
    surface:  F32x4     // Elevation, two slopes and wet coverage at the camera.
}

#[Swag.Shader.Vertex]
func coverWaterMedium(push: WaterPush)->WaterMediumVertex
{
    let index       = Swag.Shader.vertexIndex()
    let clip: F32x4 = [cast(f32, (index << 1) & 2) * 2 - 1, cast(f32, index & 2) * 2 - 1, 0, 1]
    let body        = push.constants.items()
    let eye         = body.eye.xz
    let at          = eye - body.origin.xz
    let uv          = (eye - body.shallowDomain.xy) * body.shallowDomain.zw
    let simulated   = push.simulation.exists() ? body.shallowWeight(uv) : 0.0_f32
    var wet         = 1.0_f32
    if simulated > 0.5
    {
        let water = push.simulation.sample(push.sampler, uv)
        wet = mix(1.0_f32, smoothstep(0.005, 0.022, water.y), smoothstep(0.5, 0.85, simulated))
    }
    else if body.shore.w > 0
    {
        wet = smoothstep(-0.14 - body.flow.w, 0.0, body.shoreDepth(at))
    }

    if wet <= 0 and not push.waterlineMask.exists()
    {
        return {[2, 2, 2, 1], [0, 0, 0, 0]}
    }

    let pixel = body.origin.w > 0 ? body.origin.w : 2 * Swag.vecReduceMax(body.bounds.xy / cast(F32x2, push.gridCells))
    let guess = waterVertexAt(body, push, at, pixel)

    // The surface is parametric. Undo its horizontal chop near the eye before
    // using the elevation and normal to approximate the local waterline.
    let top   = waterVertexAt(body, push, at - (guess.world.xz - eye), pixel)
    let slope = clamp(-top.normal.xz / Swag.max(top.normal.y, 0.32), splat2(-0.75), splat2(0.75))
    if body.eye.y > top.world.y and not push.waterlineMask.exists()
    {
        if body.viewport.z == 0
        {
            return {[2, 2, 2, 1], [0, 0, 0, 0]}
        }

        // Orthographic rays start at their own point on the near rectangle.
        var intersects = false
        for corner in 4
        {
            let uv   = cast(F32x2, [cast(f32, corner & 1), cast(f32, corner >> 1)])
            let near = body.toWorld(uv, 0)
            intersects = intersects or near.y <= top.world.y + Swag.vecDot(slope, near.xz - eye)
        }

        if not intersects
        {
            return {[2, 2, 2, 1], [0, 0, 0, 0]}
        }
    }

    return {clip, [top.world.y, slope.x, slope.y, wet]}
}

#[Swag.Shader.Fragment]
func paintWaterMedium(vertex: WaterMediumVertex, push: WaterPush)->F32x4
{
    if vertex.surface.w <= 0 and not push.waterlineMask.exists()
    {
        Swag.Shader.discardFragment()
    }

    let body   = push.constants.items()
    let raster = Swag.Shader.fragmentPosition()
    let uv     = raster.xy / body.viewport.xy
    let ortho  = body.viewport.z != 0
    var mask: F32x3
    if push.waterlineMask.exists()
    {
        mask = push.waterlineMask.fetch(cast(S32x2, raster.xy)).xyz
    }

    let near     = body.toWorld(uv, 0)
    let eye      = ortho ? near : body.eye.xyz
    let top      = vertex.surface.x + Swag.vecDot(vertex.surface.yz, eye.xz - body.eye.xz)
    let inside   = ortho ? top >= eye.y : vertex.surface.x >= eye.y
    let stayed   = inside ? (1 - mask.x) * vertex.surface.w : 0.0_f32
    let coverage = stayed + mask.y
    if coverage <= 0
    {
        Swag.Shader.discardFragment()
    }

    // Only the air segment before an entry is excluded, even when the
    // interface itself was clipped. Use the covered samples' mean entry.
    let entry   = mask.z / coverage
    let ray     = (ortho ? body.toWorld(uv, 1) : near) - eye
    let raySpan = Swag.vecLength(ray)
    let z       = waterDepth(body, push.depth, uv)
    var exit    = z < 1 ? Swag.vecLength(body.toWorld(uv, z) - eye) - raySpan * entry : UnresolvedPath

    if body.origin.w == 0
    {
        let at      = eye.xz - body.origin.xz + ray.xz * entry
        let inverse = raySpan / Swag.max(Swag.abs(ray.xz), splat2(0.00001 * raySpan))
        let sign    = Swag.vecSelect(ray.xz >= 0, splat2(1), splat2(-1))
        let sides   = (body.bounds.xy - at * sign) * inverse
        exit = Swag.min(exit, Swag.min(sides.x, sides.y))
        if Swag.vecAny(Swag.abs(at) >= body.bounds.xy)
        {
            Swag.Shader.discardFragment()
        }
    }

    if exit <= 0.001
    {
        Swag.Shader.discardFragment()
    }

    // If a ray exits before reaching the opaque receiver, the surface draw
    // replaces this background at the actual depth of that exit.
    let scene = push.scene.sample(push.sampler, uv).xyz
    return [mix(scene, throughWater(body, scene, exit), coverage), 1]
}

private func reflectedWaterLight(body: *const WaterConstants, push: WaterPush, origin: F32x3, raster: F32x4, lobe, direction: F32x3, roughness: f32, above: bool)->F32x3
{
    var incoming = mix(body.ground.xyz, body.sky.xyz, smoothstep(-0.15, 0.7, lobe.y))
    if push.environment.exists()
    {
        incoming = push.environment.sample(push.environmentSampler, turn(body.environmentRotation, lobe), roughness * body.sky.w).xyz * body.sunlight.w
    }

    if not above
    {
        incoming = throughWater(body, incoming, 4)
    }

    const Start = 0.057_f32
    let reach       = body.ground.w
    let orientation = above ? 1.0_f32 : -1.0_f32
    if push.depth == 0 or reach <= Start or roughness >= 0.32 or orientation * direction.y <= -0.04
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

            let hit    = (first + span * high).xy
            let margin = Swag.min(hit, 1 - hit) * body.viewport.xy
            let edge   = Swag.min(margin.x, margin.y)

            // Reconstruct from the center of the pixel that supplied the opaque depth.
            let center   = (Swag.floor(hit * body.viewport.xy) + 0.5) / body.viewport.xy
            let relative = body.toWorld(center, depth) - origin
            let distance = Swag.vecDot(relative, direction)
            let height   = relative.y * orientation
            if edge > 0.5 and distance > 0.08 and distance < reach and height > -0.20
            {
                let thickness    = 0.105 + 0.021 * distance
                let separation   = relative - direction * distance
                let errorSquared = Swag.vecDot(separation, separation)
                if errorSquared < thickness * thickness
                {
                    // Match horizontal and vertical margins in pixels. Give wider
                    // lobes a little more room where their support leaves the capture.
                    let shortSide  = Swag.min(body.viewport.x, body.viewport.y)
                    let fade       = Swag.max(2, shortSide * (0.055 + 0.12 * roughness))
                    let horizon    = smoothstep(-0.04, 0.08, direction.y * orientation)
                    let error      = Swag.sqrt(errorSquared)
                    let confidence = (1 - smoothstep(thickness * 0.30, thickness, error)) *
                                     smoothstep(0.5, fade, edge) *
                                     smoothstep(0.08, 0.27, distance) *
                                     (1 - smoothstep(0.72, 1, distance / reach)) *
                                     smoothstep(-0.20, 0.02, height) *
                                     (1 - smoothstep(0.15, 0.32, roughness)) * horizon
                    var radiance = push.scene.sample(push.sampler, center).xyz
                    if not above
                    {
                        radiance = throughWater(body, radiance, distance)
                    }

                    return mix(incoming, radiance, confidence)
                }
            }

            // A foreground depth jump can fake a crossing. Keep the remaining
            // ray budget available for a receiver farther along the ray.
        }

        front    = not crossed
        previous = t
    }

    return incoming
}

// Coarse ocean rings can still cover many pixels through a long lens. Recover
// the slope of the resolved swell that the mesh has already faded.
private func distantSwellSlope(body: *const WaterConstants, push: *const WaterPush, p: F32x2, footprint, simulated: f32)->F32x2
{
    if body.origin.w <= 0 or push.displacement[0] == 0 or simulated >= 1
    {
        return splat2(0)
    }

    let patch  = body.cascadeLengths.x
    let mesh   = waterBandMeshWeight(oceanMeshCell(body.origin.w, p) / patch)
    // The dominant swell is near patch / 8. Keep its slope until the pixel
    // approaches half that wavelength, with a gradual fade for the shorter waves.
    let screen = 1 - smoothstep(0.018, 0.0625, footprint / patch)
    let extra  = (screen - mesh) * (1 - simulated)
    if extra <= 0
    {
        return splat2(0)
    }

    let openWater = body.shore.w > 0 ? smoothstep(0.7, 4.0, body.shoreDepth(p)) : 1.0_f32
    if openWater <= 0
    {
        return splat2(0)
    }

    const Texel = 1.0_f32 / 64
    let uv    = p / patch + body.cascadeOrigins[0].xy
    let swell = Sampled{push.displacement[0]}
    let here  = swell.sample(push.repeatSampler, uv).y
    let east  = swell.sample(push.repeatSampler, uv + cast(F32x2, [Texel, 0])).y
    let south = swell.sample(push.repeatSampler, uv + cast(F32x2, [0, Texel])).y
    return cast(F32x2, [east - here, south - here]) * (openWater * extra / (patch * Texel))
}

#[Swag.Shader.Fragment]
func paintWater(vertex: WaterVertex, push: WaterPush)->F32x4
{
    let body            = push.constants.items()
    let raster          = Swag.Shader.fragmentPosition()
    let uv              = raster.xy / body.viewport.xy
    let p               = vertex.coordinate
    let worldCoordinate = p + body.origin.xz
    let footprint       = Swag.max(Swag.vecLength(Swag.Shader.dFdx(p)), Swag.vecLength(Swag.Shader.dFdy(p)))
    var field:    F32x4
    var simulated       = 0.0_f32
    var velocity: F32x2
    if push.simulation.exists()
    {
        let flowUV = (worldCoordinate - body.shallowDomain.xy) * body.shallowDomain.zw
        simulated = body.shallowWeight(flowUV)
        if simulated > 0
        {
            field    = push.simulation.sample(push.sampler, flowUV)
            velocity = push.velocity.sample(push.sampler, flowUV).xy
        }
    }

    if invisibleWater(body, p, simulated, field.y)
    {
        Swag.Shader.discardFragment()
    }

    var v = normalize(body.eye.xyz - vertex.world)
    if body.viewport.z != 0
    {
        v = normalize(body.toWorld(uv, 0) - body.toWorld(uv, 0.5))
    }

    // Two filtered, decorrelated bands travel with the wind and the current.
    let rippleUv       = p / 3.2 + body.ripplePhases.xy
    let rotated: F32x2 = [Swag.vecDot(p, cast(F32x2, [0.61, 0.79])), Swag.vecDot(p, cast(F32x2, [-0.79, 0.61]))]
    let secondUv       = rotated / 5.3 + body.ripplePhases.zw
    let lod            = Swag.max(Swag.log2(Swag.max(40 * footprint, 0.25)), 0.0_f32)
    let detail         = 1 - smoothstep(0.075, 0.68, footprint)
    let micro          = push.detailMap.sample(push.repeatSampler, rippleUv, lod)
    let rough          = push.detailMap.sample(push.repeatSampler, secondUv, Swag.max(lod - 0.65, 0.0_f32))
    var ripples        = (micro.xy * 2 - 1) * 0.21 + (rough.yx * 2 - 1) * 0.135

    // Two short backtraces in world space keep the phase continuous through bends.
    // Suppress slopes along the current to stretch highlights downstream.
    let speed    = Swag.vecLength(velocity)
    let streamed = simulated * smoothstep(0.05, 0.85, speed)
    var strands  = rough
    if streamed > 0 and detail > 0
    {
        let along     = velocity / Swag.max(speed, 0.01)
        let lanes     = p * 0.76 + body.streamPhases.xy
        let phase     = body.eye.w
        let alternate = phase + 0.5 - Swag.floor(phase + 0.5)
        let blend     = 1 - Swag.abs(2 * phase - 1)
        let travel    = velocity * (0.76 / 0.62)
        let strandLod = Swag.max(Swag.log2(Swag.max(footprint * 128.0 * 0.76, 0.25)), 0.0_f32)
        let first     = push.detailMap.sample(push.repeatSampler, lanes - phase * travel, strandLod)
        let second    = push.detailMap.sample(push.repeatSampler, lanes + cast(F32x2, [0.41, 0.29]) - alternate * travel, strandLod)
        strands = mix(second, first, blend)
        let slope     = strands.xy * 2 - 1
        let stretched = slope - along * (0.78 * Swag.vecDot(slope, along))
        ripples = mix(ripples, ripples * 0.53 + 0.28 * stretched, streamed)
    }

    let above  = Swag.Shader.isFrontFacing()
    let face   = above ? vertex.normal : -vertex.normal
    let swell  = distantSwellSlope(body, ref push, p, footprint, simulated)
    let bump   = ripples * (detail * body.wind.w) - swell
    let facing = normalize(face + cast(F32x3, [bump.x, 0, bump.y]) * (above ? 1.0_f32 : -1.0_f32))
    let n      = normalize(mix(face, facing, smoothstep(0.0, 0.12, Swag.vecDot(facing, v))))

    let nv              = clamp(Swag.vecDot(n, v), 0.0_f32, 1.0_f32)
    let eta             = above ? AirToWater : 1.333
    let sinTransmitted2 = eta * eta * (1 - nv * nv)
    let ct              = Swag.sqrt(Swag.max(1 - sinTransmitted2, 0.0_f32))
    let direction       = -eta * v + (eta * nv - ct) * n
    let a               = (eta * nv - ct) / Swag.max(eta * nv + ct, 0.001)
    let b               = (nv - eta * ct) / Swag.max(nv + eta * ct, 0.001)
    let fresnel         = sinTransmitted2 >= 1 ? 1.0_f32 : 0.5 * (a * a + b * b)

    var sampleUv      = uv
    var sampleWeight  = 0.0_f32
    var path          = UnresolvedPath
    var verticalDepth = path
    var solidDistance = path
    if push.depth != 0 and (above or fresnel < 0.999)
    {
        let stored = waterDepth(body, push.depth, uv)
        if stored < 1
        {
            let bottom     = body.toWorld(uv, stored)
            let separation = vertex.world.y - bottom.y
            verticalDepth = above ? Swag.max(separation, 0.0_f32) : Swag.abs(separation)
            solidDistance = Swag.vecLength(bottom - vertex.world)
            path = solidDistance
            if fresnel < 0.999 and verticalDepth > 0.018
            {
                let travel    = Swag.min(verticalDepth / Swag.max(Swag.abs(direction.y), 0.15), 4.0)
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
                            // A hit on the estimated receiver plane has full depth confidence.
                            let continuity = smoothstep(-0.19, -0.025, gap) * (1 - smoothstep(0.23, 1.35, gap))
                            var weight     = smoothstep(0.0, 0.025, border) * smoothstep(0.018, 0.16, verticalDepth) * continuity
                            if above
                            {
                                weight *= smoothstep(0.0, 0.09, beneath)
                            }

                            sampleUv     = candidate.xy
                            sampleWeight = weight
                            path         = mix(path, Swag.vecLength(receiver - vertex.world), weight)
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

    var refracted: F32x3
    if fresnel < 0.999
    {
        refracted = push.scene.sample(push.sampler, uv).xyz
        if sampleWeight > 0
        {
            // Blend the two validated samples. Interpolating their UVs instead
            // can drag the lookup across an unrelated foreground silhouette.
            let shifted = push.scene.sample(push.sampler, sampleUv).xyz
            refracted = mix(refracted, shifted, sampleWeight)
        }
    }

    if above
    {
        refracted = throughWater(body, refracted, path)
    }

    let rapids    = simulated * smoothstep(0.32, 2.4, speed)
    let roughness = clamp(body.flow.z + 0.075 * (1 - detail) + 0.042 * rapids, 0.025, 0.8)
    let reflected = -v + 2 * Swag.vecDot(v, n) * n

    // Fine waves still move the Fresnel response and sun glints. At grazing
    // angles they span many screen pixels, so trace the center of the lobe.
    let grazing     = 1 - smoothstep(0.04, 0.31, Swag.abs(Swag.vecDot(face, v)))
    let traceNormal = normalize(mix(n, face, 0.82 * grazing))
    let ray         = -v + 2 * Swag.vecDot(v, traceNormal) * traceNormal
    let reflection  = reflectedWaterLight(body, push, vertex.world, raster, reflected, ray, roughness, above)
    var lit         = mix(refracted, reflection, fresnel)
    if not above
    {
        let eye = body.viewport.z != 0 ? body.toWorld(uv, 0) : body.eye.xyz
        lit = throughWater(body, lit, Swag.vecLength(eye - vertex.world))
    }

    let nl = Swag.max(Swag.vecDot(n, body.sunDirection.xyz), 0.0_f32)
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
        let crest   = smoothstep(0.14, 0.44, vertex.compression)
        let contact = smoothstep(0.008, 0.048, verticalDepth) * (1 - smoothstep(0.065, 0.24, verticalDepth)) *
                      (1 - smoothstep(0.18, 0.65, solidDistance))
        let authoredSpeed = Swag.vecLength(body.flow.xy)
        let downstream    = body.flow.xy / Swag.max(authoredSpeed, 0.01)
        let lateral       = cast(F32x2, [-downstream.y, downstream.x])
        let trail = cast(F32x2, [Swag.vecDot(p, lateral) * 0.42, Swag.vecDot(p, downstream) * 0.11]) + body.streamPhases.zw
        let streaks       = authoredSpeed > 0.4 ? push.detailMap.sample(push.repeatSampler, trail, Swag.max(lod - 0.6, 0.0_f32)) : rough
        let current       = smoothstep(0.45, 2.4, authoredSpeed) * smoothstep(0.22, 0.58, streaks.w) *
                            (0.16 + 0.40 * contact) * (1 - smoothstep(0.14, 0.75, footprint))

        let bubbles  = smoothstep(0.14, 0.86, micro.z)
        let holes    = smoothstep(0.26, 0.60, rough.w)
        let lace     = mix(0.33 + 0.31 * bubbles + 0.36 * holes, 0.58, 1 - detail)
        let front    = vertex.surf * mix(0.55_f32, 1.65_f32, holes)
        let density  = 1 - Swag.exp(-field.z * body.scattering.w)
        let cellular = mix(micro.z, strands.z, streamed * 0.78)
        let grain    = mix(rough.w, strands.w, streamed)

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
        lit = mix(push.scene.sample(push.sampler, uv).xyz, lit, smoothstep(0.0, mix(0.072_f32, 0.028_f32, simulated), filmDepth))
    }

    return [lit, 1]
}
