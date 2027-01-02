#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[filterProbes]], [[projectProbes]] and [[filterGather]].
struct GatherFilterPush
{
    view:        ConstElements!{ScreenView}
    depth:       Sampled
    normals:     Sampled
    records:     Sampled
    source:      Sampled
    destination: Texels!{.Rgba16F}
    layout:      u32     // Scale of the signal, then the spacing of the probes.
    mirrored:    Texels!{.Rgba16F}     // Light that the surfaces mirror, when [[filterGather]] computes it.
    radiance:    Sampled                // Filtered light of each direction of the probes, for the mirrored light.
}

private const FilterDepthStrength = 1000.0_f32
private const FilterAngle         = 0.17453292_f32     // Ten degrees.

// A probe of a workgroup of 64 lanes, one for each direction.
private struct ProbeLane
{
    tile:  S32x2
    slot:  u32
    texel: S32x2
}

private func probeLane()->ProbeLane
{
    let group = Swag.Shader.workgroupId().xy
    return {cast(S32x2, group >> 1), (group.x & 1) | ((group.y & 1) << 1), cast(S32x2, Swag.Shader.localInvocationId().xy)}
}

// Averages each direction of a probe with that of the probes of the four tiles next to it.
//
// A neighbor counts when it is as deep, and when what it sees in the direction is within ten degrees of the direction from here. Its
// distance is that of the hit of this probe at most: light from far away cannot erase a contact shadow.
#[Swag.Shader.Compute(8, 8)]
func filterProbes(push: GatherFilterPush)
{
    let at          = probeLane()
    let destination = push.destination.image()
    let cell        = radianceCell(at.tile, at.slot) + at.texel
    let record      = recordCell(at.tile, at.slot)
    let position    = push.records.fetch(record)
    if position.w <= 0
    {
        Swag.Shader.store(destination, cell, [0, 0, 0, -1])
        return
    }

    let depth     = push.records.fetch(recordRow(record, GatherRecordPixel)).w
    let direction = gatherTexelDirection(at.texel)
    let own       = push.source.fetch(cell)
    let tiles     = cast(S32x2, Swag.Shader.workgroupCount().xy >> 1)
    var sum       = own.w >= 0 ? own.xyz : splat3(0)
    var total     = own.w >= 0 ? 1.0_f32 : 0.0_f32
    for i in 4_s32
    {
        let step          = (i & 1) * 2 - 1
        let offset: S32x2 = [i < 2 ? step : 0, i < 2 ? 0 : step]
        let tile          = at.tile + offset
        if Swag.vecAny(tile < 0) or Swag.vecAny(tile >= tiles)
        {
            continue
        }

        let other  = recordCell(tile, 0)
        let place  = push.records.fetch(other)
        let light  = push.source.fetch(radianceCell(tile, 0) + at.texel)
        if place.w <= 0 or light.w < 0
        {
            continue
        }

        let gap     = (push.records.fetch(recordRow(other, GatherRecordPixel)).w - depth) / depth
        let reach   = own.w >= 0 ? Swag.min(light.w, own.w) : light.w
        let toHit   = place.xyz + direction * reach - position.xyz
        let cosine  = Swag.vecDot(toHit, direction) / Swag.sqrt(Swag.max(Swag.vecDot(toHit, toHit), 1e-12))
        let angle   = Swag.sqrt(Swag.max(2 - 2 * cosine, 0))
        let weight  = Swag.exp2(-FilterDepthStrength * gap * gap) * (1 - clamp(angle / FilterAngle, 0, 1))
        sum   += light.xyz * weight
        total += weight
    }

    let light = sum / Swag.max(total, 1e-6)
    Swag.Shader.store(destination, cell, [light.x, light.y, light.z, own.w])
}

// Returns a function of the basis of the spherical harmonics, up to the second order.
private func harmonic(index: u32, d: F32x3)->f32
{
    switch index
    {
    case 0:  return 0.28209479
    case 1:  return 0.48860251 * d.y
    case 2:  return 0.48860251 * d.z
    case 3:  return 0.48860251 * d.x
    case 4:  return 1.09254843 * d.x * d.y
    case 5:  return 1.09254843 * d.y * d.z
    case 6:  return 0.31539157 * (3 * d.z * d.z - 1)
    case 7:  return 1.09254843 * d.x * d.z
    default: return 0.54627421 * (d.x * d.x - d.y * d.y)
    }
}

private groupshared var ProjectedLight:     [64] F32x4     // Whether a ray serves the direction in W.
private groupshared var ProjectedDirection: [64] F32x3

// Projects the light of a probe, and the directions that its rays served, on the spherical harmonics.
#[Swag.Shader.Compute(8, 8)]
func projectProbes(push: GatherFilterPush)
{
    let at    = probeLane()
    let lane  = Swag.Shader.localInvocationIndex()
    let light = push.source.fetch(radianceCell(at.tile, at.slot) + at.texel)
    ProjectedLight[lane]     = light.w >= 0 ? cast(F32x4, [light.x, light.y, light.z, 1]) : splat4(0)
    ProjectedDirection[lane] = gatherTexelDirection(at.texel)
    Swag.Shader.workgroupBarrier()
    if lane >= 9
    {
        return
    }

    var sum: F32x4
    for i in 64_u32
    {
        sum += ProjectedLight[i] * harmonic(lane, ProjectedDirection[i])
    }

    let texel: S32x2 = [cast(s32, lane % 3), cast(s32, lane / 3)]
    Swag.Shader.store(push.destination.image(), irradianceCell(at.tile, at.slot) + texel, sum)
}

// The four probes that light a pixel.
private struct GatherProbes
{
    cells:    [4] S32x2     // Of their irradiance.
    maps:     [4] S32x2     // Of their light.
    weights:  F32x4
    fallback: F32x4
}

// Finds the probes around a pixel. Where one of the grid is out of the plane of the pixel, takes the best other probe of its tile.
private func probesAround(push: *const GatherFilterPush, view: *const ScreenView, world, normal: F32x3, depth: f32, pixel, shifted: F32x2)->GatherProbes
{
    let grid  = GatherGrid.of(push.layout, cast(u32, view.camera.w))
    let base  = grid.corner(shifted)
    let tiles = push.records.extent()
    let last: S32x2 = [tiles.x / GatherTileProbes - 1, tiles.y / GatherRecordRows - 1]
    var result: GatherProbes
    for i in 4_u32
    {
        let offset: S32x2 = [cast(s32, i & 1), cast(s32, i >> 1)]
        let tile          = Swag.min(base.tile + offset, last)
        let tent          = base.weight(offset)
        result.cells[i] = irradianceCell(tile, 0)
        result.maps[i]  = radianceCell(tile, 0)
        for slot in 4_u32
        {
            if slot != 0 and result.weights[i] >= GatherLeastWeight
            {
                break
            }

            let cell     = recordCell(tile, slot)
            let position = push.records.fetch(cell)
            if position.w <= 0
            {
                // The grid can miss the surface of the other probes.
                if slot == 0
                {
                    continue
                }

                break
            }

            var near = tent
            if slot != 0
            {
                near = extraProbeWeight(push.records.fetch(recordRow(cell, GatherRecordPixel)).xy - pixel, cast(f32, grid.spacing))
            }

            let weight = near * planeWeight(world, normal, position.xyz, depth, GatherPlaneStrength)
            if slot == 0 or weight > result.weights[i]
            {
                result.cells[i]    = irradianceCell(tile, slot)
                result.maps[i]     = radianceCell(tile, slot)
                result.weights[i]  = weight
                result.fallback[i] = near * planeWeight(world, normal, position.xyz, depth, GatherFallbackStrength)
            }
        }
    }

    return result
}

// The light that a pixel receives and the light that it mirrors, each with its support in W.
private struct PixelLight
{
    diffuse:  F32x4
    mirrored: F32x4
}

private const MirrorSamples   = 4_u32
private const MirrorRoughness = 0.28_f32     // Below it, a lobe is narrower than two texels of the map of a probe.
private const DiffuseRoughness: F32x2 = [0.7, 0.8]     // Between them, the mirrored light becomes the received one.

// Returns the light that a surface mirrors: the mean of what its probes have in directions of its lobe.
//
// The harmonics cannot give it: around a grazing direction they read what is under the surface. Strong lights are compressed before the
// mean, as one of them in few samples would flicker. `received` stands for a lobe as wide as the hemisphere.
private func mirroredLight(push: *const GatherFilterPush, view: *const ScreenView, surface: *const GBufferSample, pixel: S32x2, world: F32x3,
                           probes: *const GatherProbes, weights: F32x4, received: F32x3)->F32x3
{
    let share = clamp((surface.roughness - DiffuseRoughness.x) / (DiffuseRoughness.y - DiffuseRoughness.x), 0.0_f32, 1.0_f32)
    if share == 1
    {
        return received
    }

    let normal    = surface.normal
    let toward    = normalize(view.towardCamera(world))
    let basis     = TangentFrame.of(normal)
    var local     = basis.toLocal(toward)
    local.z       = Swag.max(local.z, 0.01)     // The normal of a map can face away from the view.
    local         = normalize(local)
    let roughness = Swag.max(surface.roughness, MirrorRoughness)
    var sum:   F32x3
    var total: f32
    for i in MirrorSamples
    {
        let half      = sampleVisibleNormal(local, roughness * roughness, sampleNoise(pixel, cast(u32, view.camera.w) * MirrorSamples, i))
        let direction = reflect(-local, half)
        if direction.z <= 0
        {
            continue
        }

        let point = gatherMapPoint(basis.toWorld(direction)) * cast(f32, GatherProbeTexels)
        let texel = Swag.min(Swag.max(cast(S32x2, point), 0), GatherProbeTexels - 1)
        var light:  F32x3
        var served: f32
        for probe in 4_u32
        {
            if weights[probe] > 0
            {
                let value = push.radiance.fetch(probes.maps[probe] + texel)
                if value.w >= 0
                {
                    // An infinite light would give no number, which the history would keep.
                    light  += Swag.min(Swag.max(value.xyz, 0.0_f32), 65504.0_f32) * weights[probe]
                    served += weights[probe]
                }
            }
        }

        if served > 0
        {
            light /= served
            sum   += light / (1 + Swag.vecDot(light, Luminance) * view.exposure.x)
            total += 1
        }
    }

    if total == 0
    {
        return received
    }

    let mean = sum / total
    let back = mean / Swag.max(1 - Swag.vecDot(mean, Luminance) * view.exposure.x, 1e-4)
    return mix(back, received, share)
}

// Returns the light of a pixel, from the four probes around it, read with its own normal and over the lobe that it mirrors.
private func resolvePixel(push: *const GatherFilterPush, view: *const ScreenView, pixel: S32x2)->PixelLight
{
    let stored = push.depth.fetch(pixel).x
    if stored >= 1
    {
        return {}
    }

    let size    = view.viewport.xy
    let world   = view.worldPosition(texelCenter(pixel, size), stored)
    let depth   = view.reach(view.linearDepth(stored))
    let surface = readGBuffer(push.normals, pixel)
    let normal  = surface.normal
    let spacing = cast(f32, push.layout >> 8)

    // Move each pixel at random over the grid, as long as it stays on its plane: the frames then average the cells of the grid.
    let noise   = sampleNoise(pixel, cast(u32, view.camera.w), 3) * 2 - 1
    let center  = cast(F32x2, pixel)
    var shifted = Swag.min(Swag.max(center + noise * spacing, 0.0_f32), size - 1)
    let moved   = cast(S32x2, shifted)
    let other   = push.depth.fetch(moved).x
    if other >= 1 or planeWeight(world, normal, view.worldPosition(texelCenter(moved, size), other), depth, 1000000) < 0.01
    {
        shifted = center
    }

    let probes  = probesAround(push, view, world, normal, depth, center, shifted)
    var weights = probes.weights
    if Swag.vecDot(weights, splat4(1)) < GatherLeastWeight
    {
        weights = probes.fallback
    }

    let total = Swag.vecDot(weights, splat4(1))
    if total < GatherLeastWeight
    {
        return {}
    }

    var sum: F32x4
    for index in 9_u32
    {
        let texel: S32x2 = [cast(s32, index % 3), cast(s32, index / 3)]
        var value:       F32x4
        for i in 4_u32
        {
            if weights[i] > 0
            {
                value += push.source.fetch(probes.cells[i] + texel) * weights[i]
            }
        }

        // The cosine of the receiver, in each order.
        let lobe = index == 0 ? 1.0_f32 : (index < 4 ? 2.0_f32 / 3 : 0.25_f32)
        sum += value * (lobe * harmonic(index, normal))
    }

    // Divide by the share of the cosine that the rays served. It is 16 over a whole hemisphere of 32 directions.
    let light = Swag.min(Swag.max(sum.xyz / Swag.max(sum.w / total, 4) / total, 0.0_f32), 65504.0_f32)

    if push.mirrored.descriptor == 0
    {
        return {diffuse: [light.x, light.y, light.z, 1]}
    }

    let gloss = Swag.min(Swag.max(mirroredLight(push, view, ref surface, pixel, world, ref probes, weights, light), 0.0_f32), 65504.0_f32)
    return {[light.x, light.y, light.z, 1], [gloss.x, gloss.y, gloss.z, 1]}
}

// Lights the pixels from the probes around them.
#[Swag.Shader.Compute(8, 8)]
func filterGather(push: GatherFilterPush)
{
    let view  = screenView(push.view)
    let scale = push.layout & 255
    let size  = (cast(S32x2, view.viewport.xy) + cast(s32, scale) - 1) / cast(s32, scale)
    let at    = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    if Swag.vecAny(at >= size)
    {
        return
    }

    let pixel = view.signalPixel(at, scale, view.signalOffset(scale))
    let light = resolvePixel(ref push, ref view, pixel)
    Swag.Shader.store(push.destination.image(), at, light.diffuse)
    if push.mirrored.descriptor != 0
    {
        Swag.Shader.store(push.mirrored.image(), at, light.mirrored)
    }
}
