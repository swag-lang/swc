#global internal
#global namespace Shading

private const PlaceLanes = 32_u32
private groupshared var GatherCandidates: [16] GatherPoint
private groupshared var GatherSelections: [4] u32     // Priority of the candidate of each probe, then its lane in four bits.
private groupshared var PlaceGuides:      [4] ProbeGuide
private groupshared var PlaceHistory:     [PlaceLanes] F32x4

// Each lane checks two previous receivers. Their geometric weights are shared across the eight directions, independent of ray
// noise.
private groupshared var PreviousCells:   [2 * PlaceLanes] S32x2
private groupshared var PreviousWeights: [2 * PlaceLanes] f32

// A single coherent receiver for all angular bins, and how many frames stand behind it.
private groupshared var PriorCounts: [4] f32
private groupshared var PriorCells:  [4] S32x2

// Returns the receiver at a pixel, or one with a negative light.
private func receiverAt(push: *const GatherPush, view: *const ScreenView, pixel: S32x2)->GatherPoint
{
    let stored = fetchTexel(push.pass.y, pixel).x
    if stored >= 1
    {
        return {light: -1}
    }

    let position = view.worldPosition(texelCenter(pixel, view.viewport.xy), stored)
    let normal   = readGBuffer({push.pass.z}, pixel).normal
    let depth    = view.linearDepth(stored)
    let probes   = push.field().gather({position: position, normal: normal, diffuse: normal, specular: normal, hasDiffuse: true})

    // Even an unobstructed corner can dominate a cell when most of the other directions are blocked. Use mean visibility as well as
    // interpolation weight to identify such receivers.
    let known   = probes.diagnostics
    let support = smoothstep(0.025, 0.15, known.y) * smoothstep(0.1, 0.6, known.z)

    // Bound the offset by the uncertainty of the stored depth.
    let next = view.linearDepth(cast #bit (f32, cast #bit (u32, stored) + 1))
    return {
        position: position + view.towardCamera(position) * (4 * Swag.max(next - depth, 0) / view.spread(depth)),
        normal: normal,
        pixel: pixel,
        footprint: Swag.max(2 * view.spread(depth) / (Swag.abs(view.projection.y) * view.viewport.y), 1e-6),
        error: 1 - probes.coverage * known.x * support,
        light: Swag.vecDot(probes.irradiance, Luminance)}
}

// Selects the receivers of the tile that starts at `tile`, from a grid of 16 pixels.
//
// Start near the center. Fill the largest hole left by previous probes first, including a poorly supported estimate of the probe
// volume on an otherwise continuous plane.
private func placeGatherPoints(push: *const GatherPush, view: *const ScreenView, tile: S32x2, lane: u32)
{
    if lane < 4
    {
        GatherSelections[lane] = 0
    }

    var point: GatherPoint
    var isValid = false
    if lane < 16
    {
        let place: S32x2 = [cast(s32, lane & 3), cast(s32, lane >> 2)]
        let pixel        = Swag.min(Swag.max(tile + place * 4 + 2, 0), cast(S32x2, view.viewport.xy) - 1)
        point   = receiverAt(push, view, pixel)
        isValid = point.light >= 0
        GatherCandidates[lane] = point
    }

    Swag.Shader.workgroupBarrier()
    var priority = 1.0_f32
    for i in 4_u32
    {
        if isValid
        {
            if i == 0
            {
                priority = 1 - Swag.vecLength(cast(F32x2, point.pixel - tile - 8)) / 24
            }
            else
            {
                let other    = GatherCandidates[GatherSelections[i - 1] & 15]
                let contrast = Swag.abs(point.light - other.light) / Swag.max(point.light + other.light, 1e-5)
                let detail   = Swag.max(Swag.max(point.error, other.error), contrast)
                let distance = Swag.vecLength(cast(F32x2, point.pixel - other.pixel))
                let likeness = planeSupport(point.position, point.normal, other.position, other.normal, other.footprint)
                let need     = Swag.max(1 - likeness, detail * smoothstep(3, 10, distance))
                priority = Swag.min(i == 1 ? 1.0_f32 : priority, need)
            }

            if priority > 0.25
            {
                discard Swag.Shader.atomicMax(ref GatherSelections[i], (cast(u32, priority * 65535) << 4) | lane)
            }
        }

        Swag.Shader.workgroupBarrier()
        if i < 3 and GatherSelections[i] == 0
        {
            isValid = false
        }
    }
}

// Gives the second probe the place of the first one where the light varies.
//
// Spend spare ray packets where local irradiance varies. Retain the geometric coverage even when all candidate luminances are
// identical.
private func reuseFirstReceiver()
{
    var count   = 0.0_f32
    var sum     = 0.0_f32
    var squares = 0.0_f32
    for i in 16_u32
    {
        let light = GatherCandidates[i].light
        if light >= 0
        {
            count   += 1
            sum     += light
            squares += light * light
        }
    }

    let variance = Swag.max(0, count * squares - sum * sum) / Swag.max(sum * sum, 1e-8)
    if variance > 0.000001 or GatherCandidates[GatherSelections[0] & 15].error > 0.1
    {
        GatherSelections[1] = GatherSelections[0]
    }
}

// A point in the previous frame.
private struct PreviousPoint
{
    isSeen: bool
    uv:     F32x2
    depth:  f32
}

private func previousPoint(push: *const GatherPush, view: *const ScreenView, position: F32x3)->PreviousPoint
{
    if not push.hasHistory()
    {
        return {}
    }

    let clip = view.previousClip(position)
    if clip.w <= 0
    {
        return {}
    }

    let uv = (clip.xy / clip.w + view.jitter.zw) * 0.5 + 0.5
    return {Swag.vecAll(uv >= 0) and Swag.vecAll(uv < 1), uv, view.previousClipDepth(clip)}
}

// Weighs the previous receivers around `point` that this lane checks.
private func matchProbes(push: *const GatherPush, view: *const ScreenView, point: *const GatherPoint, frame: u32, span: s32, lane: u32)
{
    PreviousWeights[lane * 2]     = 0
    PreviousWeights[lane * 2 + 1] = 0
    let before = previousPoint(push, view, point.position)
    if not before.isSeen
    {
        return
    }

    let offset        = Swag.floor(sampleNoise([0, 0], frame - #wrap 1, 0) * cast(f32, span))
    let size          = cast(F32x2, Sampled{push.params.w}.extent())
    let atlas         = Sampled{push.history.x}.extent()
    let tiles:  S32x2 = [atlas.x / GatherTileProbes, atlas.y / GatherRows]
    let corner: S32x2 = [cast(s32, lane & 1), cast(s32, (lane >> 1) & 1)]
    let tile          = cast(S32x2, Swag.floor(before.uv * size / 16 + offset / cast(f32, span) - 0.5)) + corner
    if Swag.vecAny(tile < 0) or Swag.vecAny(tile >= tiles)
    {
        return
    }

    let place = point.place()
    for i in 2_u32
    {
        let cell     = atlasCell(tile, ((lane & 4) >> 1) + i)
        let receiver = fetchTexel(push.history.x, cell)
        if receiver.w <= 0
        {
            break
        }

        let surface = fetchTexel(push.history.x, atlasRow(cell, GatherRowSurface))
        PreviousCells[lane * 2 + i]   = cell
        PreviousWeights[lane * 2 + i] = probeSupport(ref place, receiver.xyz, surface, 6) * receiver.w
    }
}

// Picks a single coherent receiver for all the angular bins of a probe.
private func selectReceiver(push: *const GatherPush, slot: u32)
{
    var best = 0.001_f32
    var cell: S32x2
    for i in slot * 16 until slot * 16 + 16
    {
        if PreviousWeights[i] > best
        {
            best = PreviousWeights[i]
            cell = PreviousCells[i]
        }
    }

    PriorCells[slot]  = cell
    PriorCounts[slot] = best > 0.001 ? Swag.min(best, 1.5) * smoothstep(16, 32, cast(f32, push.history.w >> 2)) : 0.0_f32
}

private func luminanceOf(light: F32x4)->f32 => Swag.max(0, Swag.vecDot(light.xyz, Luminance))

// Returns the density of the rays in each quadrant around the normal.
private func quadrantDensity(slot: u32, normal: F32x3)->F32x4
{
    const Across: F32x4 = [1, -1, -1, 1]
    const Along:  F32x4 = [1, 1, -1, -1]
    let axis  = TangentFrame.of(normal).toLocal(PlaceGuides[slot].direction)
    let side  = Swag.abs(axis.x) >= Swag.abs(axis.y) ? Across * axis.x : Along * axis.y
    let world = 0.25 + side * (0.11 * PlaceGuides[slot].contrast)

    // Both bands store integrated energy. Leave a uniform component even for a black history sector so newly lit paths remain
    // visible.
    var energy: F32x4
    for i in 4_u32
    {
        let place = slot * 8 + (i ^ (i >> 1))
        energy[i] = luminanceOf(PlaceHistory[place] + PlaceHistory[place + 4])
    }

    let total = Swag.vecDot(energy, splat4(1))
    let trust = smoothstep(0, 1.5, PriorCounts[slot]) * smoothstep(0, 1e-4, total)
    return mix(world, 0.15 + 0.40 * (energy + 1e-6) / (total + 4e-6), trust * 0.65)
}

// Returns the depth-tested accumulation age of a receiver.
//
// A geometrically compatible atlas probe on a neighboring pixel does not prove that this pixel was visible.
private func priorRadianceLength(push: *const GatherPush, view: *const ScreenView, position: F32x3)->f32
{
    if push.history.y == 0 or push.params.w == 0
    {
        return 0
    }

    let before = previousPoint(push, view, position)
    if not before.isSeen
    {
        return 0
    }

    let size      = Sampled{push.history.y}.extent()
    let address   = before.uv * cast(F32x2, size) - 0.5
    let base      = cast(S32x2, Swag.floor(address))
    let f         = fraction(address)
    let tolerance = cast #bit (f32, push.extra.w) * before.depth
    var total     = 0.0_f32
    var samples   = 0.0_f32
    for i in 4_s32
    {
        let offset: S32x2 = [i & 1, i >> 1]
        let cell = Swag.min(Swag.max(base + offset, 0), size - 1)
        if Swag.abs(fetchTexel(push.history.y, cell).x - before.depth) > tolerance
        {
            continue
        }

        let tent = Swag.vecSelect(offset == 1, f, 1 - f)
        total   += tent.x * tent.y
        samples += tent.x * tent.y * fetchTexel(push.params.w, cell).x
    }

    return total >= 0.25 ? samples / total : 0.0_f32
}

// The probabilities of the eight sectors: the four around the normal, then the four near the horizon.
private struct SectorProbabilities
{
    lower, upper: F32x4
    support:      f32
}

// Returns the distribution of the light of the world cache around a receiver.
//
// Blend normalized distributions, so a bright coarse receiver cannot overwhelm a darker fine one. This guides rays, never the
// displayed color.
private func worldGatherGuide(push: *const GatherPush, point: *const GatherPoint)->SectorProbabilities
{
    var result: SectorProbabilities
    if push.extra.x == 0
    {
        return result
    }

    let entries = bufferAt!{WorldGatherEntry}(push.extra.x)
    let clock   = WorldGatherClock{push.extra.y, push.extra.z}
    let lod     = worldGatherLod(point.footprint)
    let blend   = smoothstep(0.25, 0.75, fraction(lod))
    for i in 2_s32
    {
        let share = i == 0 ? 1 - blend : blend
        if share <= 0
        {
            continue
        }

        let prior  = worldGatherPrior(entries, clock, point.position, point.normal, cast(s32, Swag.floor(lod)) + i)
        let weight = share * prior.weight
        if weight <= 0
        {
            continue
        }

        let light        = ref entries[prior.index]
        let lower: F32x4 = [luminanceOf(light.radiance[0]), luminanceOf(light.radiance[1]), luminanceOf(light.radiance[2]), luminanceOf(light.radiance[3])]
        let upper: F32x4 = [luminanceOf(light.radiance[4]), luminanceOf(light.radiance[5]), luminanceOf(light.radiance[6]), luminanceOf(light.radiance[7])]
        let energy       = Swag.vecDot(lower + upper, splat4(1))
        if energy > 1e-5
        {
            result.lower   += lower * (weight / energy)
            result.upper   += upper * (weight / energy)
            result.support += weight
        }
    }

    return result
}

// Returns the probabilities of the sectors of a probe, with a support of zero when nothing guides them.
//
// A nearby atlas match only describes geometry. Let the cached direction fade once the depth-tested screen history has accumulated
// enough lighting samples.
private func guideProbabilities(push: *const GatherPush, view: *const ScreenView, point: *const GatherPoint, slot: u32)->SectorProbabilities
{
    let isWeak     = PriorCounts[slot] < 0.75
    var transition = isWeak ? 1.0_f32 : 0.0_f32
    if not isWeak and push.extra.x != 0
    {
        transition = 1 - smoothstep(3, 12, priorRadianceLength(push, view, point.position))
    }

    if transition <= 0
    {
        return {}
    }

    let cached  = worldGatherGuide(push, point)
    let isKnown = cached.support > 0.03
    if not isWeak and not isKnown
    {
        return {}
    }

    // The cosines of the directions of the sectors with the guide.
    const Diagonal         = 0.70710678_f32
    const Signs: [2] F32x4 = [[1, -1, 1, -1], [1, 1, -1, -1]]
    let axis      = TangentFrame.of(point.normal).toLocal(PlaceGuides[slot].direction)
    let side      = Signs[0] * axis.x + Signs[1] * axis.y
    let low       = Swag.max(side * (0.5 * Diagonal) + axis.z * 0.8660254_f32, 0.0_f32)
    let high      = Swag.max(side * (0.86 * Diagonal) + axis.z * 0.51029403_f32, 0.0_f32)
    var lower     = low * low
    var upper     = high * high
    let total     = Swag.vecDot(lower + upper, splat4(1))
    let direction = total > 1e-5 ? smoothstep(0.04, 0.35, PlaceGuides[slot].contrast) : 0.0_f32
    lower = mix(splat4(0.125), lower / Swag.max(total, 1e-5), direction)
    upper = mix(splat4(0.125), upper / Swag.max(total, 1e-5), direction)
    if isKnown
    {
        let trust = smoothstep(0.03, 0.45, cached.support)
        lower = mix(lower, cached.lower / cached.support, trust)
        upper = mix(upper, cached.upper / cached.support, trust)
    }

    // Fade back toward an even allocation as the depth-matched history matures.
    let guided = 0.68 * transition
    return {mix(splat4(0.125), lower, guided), mix(splat4(0.125), upper, guided), isKnown or direction > 0 ? 1.0_f32 : 0.0_f32}
}

// Writes what the trace needs of a probe.
private func storeProposal(push: *const GatherPush, view: *const ScreenView, point: *const GatherPoint, slot: u32)
{
    let destination = imageAt!{.Rgba32F}(push.params.x)
    let cell        = proposalCell(cast(S32x2, Swag.Shader.workgroupId().xy), slot)
    let position    = point.position
    let normal      = point.normal
    let pixel       = cast(F32x2, point.pixel)
    Swag.Shader.store(destination, cell, [position.x, position.y, position.z, 1])
    Swag.Shader.store(destination, atlasRow(cell, ProposalSurface), [normal.x, normal.y, normal.z, point.light])
    Swag.Shader.store(destination, atlasRow(cell, ProposalPixel), [pixel.x, pixel.y, point.footprint, point.error])

    let guided = guideProbabilities(push, view, point, slot)
    let prior  = cast(F32x2, PriorCells[slot])
    Swag.Shader.store(destination, atlasRow(cell, ProposalHistory), [prior.x, prior.y, PriorCounts[slot], guided.support])
    if guided.support > 0
    {
        Swag.Shader.store(destination, atlasRow(cell, ProposalProbabilities), guided.lower)
        Swag.Shader.store(destination, atlasRow(cell, ProposalProbabilities + 1), guided.upper)
    }

    Swag.Shader.store(destination, atlasRow(cell, ProposalDensity), quadrantDensity(slot, normal))
    for i in 3_u32
    {
        let moment = PlaceGuides[slot].moments[i]
        Swag.Shader.store(destination, atlasRow(cell, ProposalMoments + cast(s32, i)), [moment.x, moment.y, moment.z, 0])
    }
}

// Selects receivers and builds a sampling distribution before tracing.
#[Swag.Shader.Compute(PlaceLanes)]
func placeGather(push: GatherPush)
{
    let view   = screenView({push.pass.x})
    let frame  = cast(u32, view.camera.w)
    let scale  = cast(s32, push.params.y)
    let size   = (cast(S32x2, view.viewport.xy) + scale - 1) / scale
    let span   = 16 / scale
    let tile   = cast(S32x2, Swag.Shader.workgroupId().xy)
    let origin = tile * span - cast(S32x2, sampleNoise([0, 0], frame, 0) * cast(f32, span))
    let lane   = Swag.Shader.localInvocationId().x
    if Swag.vecAny(origin >= size)
    {
        // Clear the validity of slots outside this frame's jittered grid.
        if lane < 4
        {
            Swag.Shader.store(imageAt!{.Rgba32F}(push.params.x), proposalCell(tile, lane), splat4(0))
        }

        return
    }

    let slot   = lane / 8
    let sector = lane % 8
    placeGatherPoints(ref push, ref view, origin * scale, lane)
    if lane == 0 and GatherSelections[0] != 0 and GatherSelections[1] == 0
    {
        reuseFirstReceiver()
    }

    Swag.Shader.workgroupBarrier()
    let selection = GatherSelections[slot]
    let isPlaced  = selection != 0
    if sector == 0 and isPlaced
    {
        let source = GatherCandidates[selection & 15]
        PlaceGuides[slot] = push.field().guide(source.position, source.normal)
    }

    if sector == 0 and not isPlaced
    {
        Swag.Shader.store(imageAt!{.Rgba32F}(push.params.x), proposalCell(tile, slot), splat4(0))
    }

    var point: GatherPoint
    if isPlaced
    {
        point = GatherCandidates[selection & 15]
        matchProbes(ref push, ref view, ref point, frame, span, lane)
    }

    Swag.Shader.workgroupBarrier()
    if sector == 0 and isPlaced
    {
        selectReceiver(ref push, slot)
    }

    // Read the eight sectors of the receiver here to guide the next packet of rays.
    Swag.Shader.workgroupBarrier()
    var history: F32x4
    if isPlaced and PriorCounts[slot] > 0
    {
        history = fetchTexel(push.history.x, atlasRow(PriorCells[slot], GatherRowSectors + cast(s32, sector)))
    }

    PlaceHistory[lane] = history
    Swag.Shader.workgroupBarrier()
    if sector == 0 and isPlaced
    {
        storeProposal(ref push, ref view, ref point, slot)
    }
}
