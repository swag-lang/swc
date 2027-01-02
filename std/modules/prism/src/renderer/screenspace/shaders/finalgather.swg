#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Traces the prepared receivers of the gather. Each lane publishes one sector of a receiver. A second pass refreshes the cells of the
// world that the rays claimed, one claim for each lane.

private const OpenReach  = 1e27_f32
private const NoTarget   = 8_u32      // Every sector is as likely.
private const RowLanes   = 32_u32     // Of each of the three packets.
private const FirstCount = 8_u32      // Rays of a receiver in a packet.

// A ray of a receiver, with the light that it brings.
private struct GatherRay
{
    direction:      F32x3
    distance:       f32
    light:          F32x3
    inverseDensity: f32
}

// What the rays of a lane add to its sector.
private struct GatherSum
{
    light:     F32x3
    direction: F32x3
    nearest:   f32
    count:     u32
}

// What traces the rays of the gather.
private struct Gatherer!{Mode: TraceMode}
{
    using tracer: Tracer!{Mode}
    push:         *const GatherPush
    field:        ProbeField
    intensity:    f32      // Of the probes.
    hasEmitters:  bool     // A pass of its own lights the surfaces of the image with the emitters.
    isSparse:     bool     // Rays seldom find the small emitters: draw them, at the receiver and at its diffuse hits.
}

private impl GatherSum
{
    mtd add(direction: F32x3, distance: f32, light: F32x3, inverseDensity: f32)
    {
        .light     += light * inverseDensity
        .direction += direction * inverseDensity
        .count     += 1
        if distance > 0 and (.nearest == 0 or distance < .nearest)
        {
            .nearest = distance
        }
    }
}

private func fresnelOf(f0: F32x3, cosine: f32)->F32x3 => f0 + (1 - f0) * grazingOf(cosine)

impl Gatherer
{
    private const FactorOnly = (Mode & .CoverageFactors) != .None
    private const UnlitOnly  = (Mode & .UnlitScene) != .None
    private const GatherParts = SurfaceParts.Transmission | .SharedEmission | (UnlitOnly ? .BaseColorOnly : (FactorOnly ? .MaterialFactors : .None))

    private func of(push: *const GatherPush)->Gatherer!{Mode}
    {
        let scene    = push.traceScene()
        let field    = push.field()
        const SamplesMesh = not UnlitOnly and (not FactorOnly or (Mode & .FactorMeshEmitters) != .None)
        let isLit    = SamplesMesh and scene.hasLitEmitters()
        let isSparse = SamplesMesh and (scene.frame().counts.w & FrameSparseEmitters) != 0 and not isLit
        return {tracer: {scene: scene}, push: push, field: field, intensity: field.constants().params.z, hasEmitters: isLit or isSparse, isSparse: isSparse}
    }

    // Returns the nearest surface, and gives `light` the tint of the thin panes before it.
    private mtd closest(origin, direction: F32x3, light: *F32x3)->TraceHit
    {
        .tracer.beginPanes(OpenReach)
        let hit = .tracer.closest(origin, direction, OpenReach)
        .tracer.isThroughPanes = false
        deref light *= .tracer.panesTransmission(hit.distance, direction)
        return hit
    }

    // Returns the share of a light that goes along a segment: none behind an opaque surface, and the tint of the thin panes.
    private mtd shareTo(origin, direction: F32x3, reach: f32)->F32x3
    {
        .tracer.beginPanes(reach)
        let isBlocked = .tracer.isBlocked(origin, direction, reach)
        .tracer.isThroughPanes = false
        return isBlocked ? splat3(0) : .tracer.panesTransmission(reach, direction)
    }

    // Returns the light that the punctual lights and the emitters send to a hit.
    //
    // At one that no cell holds yet, the probes bring the further bounces, and the sky beyond them. This function has two rays, and
    // is copied to every place that calls it: each pass calls it once, and the sky shares the shadow ray of the lights.
    private mtd directLight(s: *const TraceSurface, isAlone, isCorner: bool, random: *TraceRandom)->F32x3
    {
        let scene     = .tracer.scene
        var incident: F32x3
        var meshShare = 1.0_f32
        var lamps = scene.lampsAt()
        var visibility: LampVisibility
        var gatherSky = isAlone
        for
        {
            let fromSky = gatherSky
            gatherSky = false
            var light: LightSample
            var weight = .intensity
            if fromSky
            {
                let probes = isCorner ? splat4(0) : .field.irradiance(s.position, s.geometric, s.normal)
                incident = probes.xyz * probes.w

                // Only the separate pass of the emitters takes their light out of the volume. A sparse one already lights the share
                // that the probes cover.
                if not scene.hasLitEmitters()
                {
                    meshShare = 1 - probes.w
                }

                if probes.w >= 1
                {
                    continue
                }

                let u = random.next()
                light.direction = cosineDirection(s.normal, u, random.next() * 2 * Pi)
                light.distance  = OpenReach
                light.radiance  = scene.surroundings(light.direction)
                weight          *= Pi * (1 - probes.w)
            }
            else
            {
                let index = lamps.next(s.position)
                if index == TraceNone
                {
                    break
                }

                light  = scene.lamp!{true}(index, s.position)
                weight *= Swag.vecDot(s.normal, light.direction)
            }

            if weight <= 0 or
               Swag.vecDot(s.geometric, light.direction) <= 0 or
               Swag.vecAll(light.radiance == 0)
            {
                continue
            }

            var share = visibility.share
            if fromSky or not visibility.matches(light.direction, light.distance)
            {
                let direction = light.direction
                let origin    = traceOffset(s.position, s.geometric, direction)
                let reach     = fromSky ? light.distance : light.aim(s.position, origin)
                share = .shareTo(origin, light.direction, reach)
                if not fromSky
                {
                    visibility = {direction, light.distance, share}
                }
            }

            incident += light.radiance * weight * share
        }

        if .hasEmitters and meshShare > 0
        {
            let width = .isSparse ? .push.cellSize(s.position) : 0.0_f32
            incident += .tracer.emitterIrradiance(s.position, s.geometric, s.normal, 4, random, width * width) * (.intensity * meshShare)
        }

        return incident
    }

    // Returns the light that reaches a hit, from its cell. The first ray of a frame that meets the cell claims its refresh.
    private mtd incident(s: *const TraceSurface, point: *const GatherPoint, random: *TraceRandom)->F32x3
    {
        let slot = .push.find(.push.keyOf(s, random))
        var kept: GatherLight
        if slot.index != TraceNone
        {
            kept = .push.lightOf(slot.entry)
            if .push.age(slot.entry.y) != 0
            {
                .push.claim(ref slot, kept.count, s)
            }
        }

        if kept.count != 0
        {
            return kept.light
        }

        // In a crease, the probes interpolated at the hit can be behind the plane of the receiver. Trace the sky there until the cell
        // has light.
        let height   = Swag.vecDot(s.position - point.position, point.normal)
        let isCorner = .tracer.scene.frame().environment.x > 0 and
                       Swag.abs(Swag.vecDot(s.geometric, point.normal)) < 0.5 and
                       Swag.abs(height) < 1.5 * .field.cascade(0).spacing
        return .directLight(s, true, isCorner, random)
    }

    // Refreshes a claimed cell, where a ray met `first`: lights it again and follows one more ray, which brings the light of the cell
    // that it meets and may refresh that one too.
    private mtd refresh(claimed: u32, first: *const TraceSurface, random: *TraceRandom)
    {
        let cells  = .push.cells()
        let frame  = .push.extra.z
        let now    = .push.stateOf(0)
        let stamps = .push.stamps()
        var indexes:     [GatherChain] u32
        var kept:        [GatherChain] F32x4     // Light and count of frames of each cell before this one.
        var received:    [GatherChain] F32x3     // Light that reaches it without the next cell.
        var reflectance: [GatherChain] F32x3     // Share of the light of the next cell that it receives.
        var links  = 0_u32
        var light:       F32x3
        var s      = deref first
        for
        {
            // A surface without a cell, or whose cell is empty, ends the path with the light of the probes.
            var slot      = GatherSlot{index: claimed}
            var isAlone   = false
            var isPassing = false
            var count     = 0.0_f32
            if links == 0
            {
                slot.entry = .push.cell(claimed)
            }
            else
            {
                slot    = .push.find(.push.keyOf(ref s, random))
                isAlone = slot.index == TraceNone
            }

            var age = 0_u32
            if not isAlone
            {
                let held = .push.lightOf(slot.entry)
                age   = .push.age(slot.entry.y)
                light = held.light
                count = held.count
            }

            if links != 0 and not isAlone
            {
                let hasMore = links < GatherChain
                let isDue   = hasMore and age != 0 and (count < GatherFew or age >= GatherRest)
                let old     = slot.entry.y
                if not isDue or Swag.Shader.atomicCompareExchange(ref cells[slot.index].state, old, now | cast(u32, count)) != old
                {
                    // A young cell does not hold its light yet: the cells that read it would settle only after it, a bounce at a
                    // time, over hundreds of frames. The path goes on through its surface, and leaves the cell to its own refresh.
                    isPassing = hasMore and count < GatherFew
                    if not isPassing and count != 0
                    {
                        break
                    }

                    isAlone = not isPassing
                }
            }

            let direct = .directLight(ref s, isAlone, false, random)
            if isAlone
            {
                light = direct
                break
            }

            if ((slot.entry.w ^ stamps) >> 16) != 0
            {
                count = Swag.min(count, GatherRelit)
            }
            else if slot.entry.w != stamps
            {
                count = Swag.min(count, GatherMoved)
            }

            let link = links
            links             += 1
            indexes[link]     = isPassing ? TraceNone : slot.index
            kept[link]        = [light.x, light.y, light.z, count]
            received[link]    = direct
            reflectance[link] = splat3(0)
            light             = splat3(0)

            // The key already mixes the cell of the world and both normals. Turn the R2 step against the first rays and the grid of
            // the placement, so that their two offsets do not advance together.
            let turn = cast(F32x2, cast(U32x2, [slot.entry.x & 65535, slot.entry.x >> 16])) / 65536
            const Step: F32x2 = [-0.5698402910, 0.7548776662]
            let u         = fraction(turn + Step * cast(f32, frame & 4095))
            var direction = cosineDirection(s.normal, u.x, u.y * 2 * Pi)
            if Swag.vecDot(direction, s.geometric) <= 0
            {
                break
            }

            // A polished metal mirrors the ray in proportion to the light that it mirrors. The ray then also brings the emission that
            // it meets, which no direct light holds.
            var tint       = splat3(1)
            var polish     = 0.0_f32
            var isMirrored = false
            var isEnded    = false
            for leg in 2_u32
            {
                let hit = .closest(traceOffset(s.position, s.geometric, direction), direction, ref tint)
                isEnded = not hit.isFound()
                if isEnded
                {
                    received[link] += tint * .tracer.scene.surroundings(direction) * (Pi * .intensity)
                }
                else
                {
                    s = .tracer.scene.surface!{GatherParts}(hit, direction, 0.02 * hit.distance)
                }

                if isEnded or leg != 0
                {
                    break
                }

                polish     = UnlitOnly or s.isUnlit ? 0.0_f32 : s.polish()
                isMirrored = polish > 0 and random.next() < polish
                if not isMirrored
                {
                    break
                }

                // The metal emits before its Fresnel tint and the next hit. The points drawn on the emitters already count this first
                // leg.
                if not .hasEmitters
                {
                    received[link] += tint * s.emission * (Pi * .intensity)
                }

                tint      *= fresnelOf(s.baseColor, Swag.vecDot(-direction, s.normal))
                direction = reflect(direction, s.normal)
                isEnded   = Swag.vecDot(direction, s.geometric) <= 0
                if isEnded
                {
                    break
                }
            }

            if isEnded
            {
                break
            }

            if UnlitOnly or s.isUnlit
            {
                received[link] += tint * s.baseColor * Pi
                break
            }

            if isMirrored or not .hasEmitters
            {
                received[link] += tint * s.emission * (Pi * .intensity)
            }

            reflectance[link] = tint * s.scatter(random) / (isMirrored ? 1.0_f32 : 1 - polish)
        }

        while links > 0
        {
            links -= 1
            let sum = received[links] + reflectance[links] * light
            if indexes[links] == TraceNone
            {
                light = sum
                continue
            }

            let count = kept[links].w
            let cell  = ref cells[indexes[links]]
            light       = mix(kept[links].xyz, sum, 2 / (count + 2))
            cell.light  = packLight(light, random.next())
            cell.stamps = stamps
            cell.state  = now | cast(u32, Swag.min(count + 1, GatherFrames - 1))
        }
    }
}

// Refreshes the cells of the world that the rays of the frame claimed.
#[Swag.Shader.Compute(64)]
func refreshGather!{Mode: TraceMode}(push: GatherPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index == 0
    {
        // The rays of the next frame count their claims on the other side.
        let counts = ref push.cells()[GatherCells]
        if push.areClaimsOdd()
        {
            counts.key = 0
        }
        else
        {
            counts.state = 0
        }
    }

    if index >= push.claimCount()
    {
        return
    }

    let claim = push.claimed(index)
    if claim.index == TraceNone
    {
        return
    }

    // The place in the queue follows the order of the atomic operations. The key of the surface stays the same when the queue or the
    // table change their order.
    var gatherer = Gatherer!{Mode}.of(ref push)
    var random   = TraceRandom.of([claim.key & 65535, claim.key >> 16], push.extra.z, 5)
    gatherer.refresh(claim.index, ref claim.surface, ref random)
}

// The receiver of a lane.
//
// Groups take the same receivers of four tiles next to each other. A tile with few receivers then leaves whole waves without work, not
// most lanes of every wave. The last block of tiles, which is not whole, keeps the order of the lanes.
private struct GatherLane
{
    tile: S32x2
    slot: u32
}

private func gatherLane(lane: u32)->GatherLane
{
    let group = Swag.Shader.workgroupId().xy
    if (group.x | 3) < Swag.Shader.workgroupCount().x
    {
        return {[cast(s32, (group.x & ~3_u32) + lane / 8), cast(s32, group.y)], group.x & 3}
    }

    return {cast(S32x2, group), lane / 8}
}

impl Gatherer
{
    // Returns the light that the surface at a hit scatters, without its emission where another pass adds it.
    private mtd scattered(surface: *const TraceSurface, at: *const GatherLane, frame, index, stream: u32, point: *const GatherPoint)->F32x3
    {
        // The light can come from the other side of a sheet. The caller keeps its own.
        var s = deref surface

        // The stream is that of the lane before the tiles are grouped.
        let lane     = at.slot * 8 + Swag.Shader.localInvocationId().x % 8
        var random   = TraceRandom.of(cast(U32x2, at.tile), frame, lane * 64 + index * 2 + stream)
        let emission = .hasEmitters ? splat3(0) : s.emission * .intensity
        let scatter  = s.scatter(ref random)
        return scatter * .incident(ref s, point, ref random) / Pi + emission
    }

    // Follows a ray of a receiver to the first surface, through the thin panes on its way.
    //
    // A polished metal also mirrors light toward the receiver, through one more ray. No other pass brings an emitter to the receiver
    // that way. Both rays run the same code, in a loop, since each copy of the functions that they call takes time to compile. A
    // surface is read and lit under a condition, and not after a `break`: see [[GatherPush.find]].
    private mtd follow(view: *const ScreenView, point: *const GatherPoint, at: *const GatherLane, frame, index, target: u32)->GatherRay
    {
        // The bits of the signs give the quadrants around the circle in the order of a Gray code.
        let sample       = index & 7
        let isGuided     = target < NoTarget
        let sector       = isGuided ? target : sample
        let quadrant     = (sector & 3) ^ ((sector & 3) >> 1)
        let along        = cast(f32, sample)
        let slot         = cast(f32, at.slot)
        let layer: F32x2 = index >= 16 ? cast(F32x2, [0.25, 0.75]) : splat2(index >= 8 ? 0.5 : 0)
        var u            = fraction(sampleNoise(at.tile, frame, 0) + cast(F32x2, [along * 0.375 + slot * 0.28125, along * 0.625 + slot * 0.0625]) + layer)
        var density      = 1.0_f32
        if not isGuided
        {
            let odds  = fetchTexel(.push.params.x, atlasRow(proposalCell(at.tile, at.slot), ProposalDensity))
            let left  = odds[(quadrant + 3) & 3] + odds[quadrant]
            let right = odds[(quadrant + 1) & 3] + odds[quadrant]
            let share = clamp(left / (left + right), 0.35_f32, 0.65_f32)
            if u.y < share
            {
                density = 0.5 / share
                u.y     *= density
            }
            else
            {
                density = 0.5 / (1 - share)
                u.y     = 0.5 + (u.y - share) * density
            }
        }

        u = [(u.x + (sector >= 4 ? 1.0_f32 : 0.0_f32)) * 0.5, (cast(f32, quadrant) + u.y) * 0.25]
        let first    = TangentFrame.of(point.normal).toWorld(sampleCosine(u))
        var origin   = traceOffset(point.position, point.normal, first)
        var segment  = first
        var weight   = splat3(1)
        var light: F32x3
        var distance = 0.0_f32
        for bounce in 2_u32
        {
            // The queries of the device already go through the scene fast. A walk of the depth before each of them mostly adds work on
            // open surfaces: keep it for the other walk.
            var s: TraceSurface
            var isMet  = true
            let isSeen = (Mode & .TopOnly) == .None and
                         bounce == 0 and
                         .screenHit(view, origin, first, ref s, ref distance)
            if not isSeen
            {
                .tracer.guard = bounce == 0 ? cast(F32x4, [point.normal.x, point.normal.y, point.normal.z, 1]) : splat4(0)
                let hit = .closest(origin, segment, ref weight)
                .tracer.guard = splat4(0)
                isMet         = hit.isFound()
                if bounce == 0
                {
                    distance = isMet ? hit.distance : 0.0_f32
                }

                if isMet
                {
                    s = .tracer.scene.surface!{GatherParts}(hit, segment, Swag.max(bounce == 0 ? point.footprint : 0.0_f32, 0.02 * hit.distance))
                }
                else
                {
                    light += weight * .tracer.scene.surroundings(segment) * .intensity
                }
            }

            // A software screen hit can see a lit receiver outside the traced scene.
            let isLit = isMet and (isSeen or not UnlitOnly) and not s.isUnlit
            if isLit
            {
                light += weight * .scattered(ref s, at, frame, index, bounce, point)
            }
            else if isMet
            {
                light += weight * s.baseColor
            }

            if not isLit
            {
                break
            }

            if bounce != 0
            {
                if .hasEmitters
                {
                    light += weight * s.emission * .intensity
                }

                break
            }

            let polish = s.polish()
            segment = reflect(first, s.normal)
            if polish <= 0 or Swag.vecDot(segment, s.geometric) <= 0
            {
                break
            }

            weight *= fresnelOf(s.baseColor, Swag.vecDot(-first, s.normal)) * polish
            origin = traceOffset(s.position, s.geometric, segment)
        }

        // Among panels and bright lamps, a rare path can light a whole tile, even when it reaches the lamp through a cell. Give one
        // sample the energy of a packet of eight rays at most, where the mean radiance is the irradiance of the probes at the receiver
        // over Pi. Keep the hue, and leave a receiver without a guide alone.
        if (.tracer.scene.frame().counts.w & FrameMixedEmitters) != 0 and point.light > 0
        {
            let peak  = Swag.max(light.x, Swag.max(light.y, light.z))
            let limit = (8 / Pi) * point.light
            if peak > limit
            {
                light *= limit / peak
            }
        }

        return {first, distance, light, density}
    }

    // Finds the near part of a diffuse ray in the G-buffer of this frame.
    //
    // A miss, an uncertain crossing or a material that the G-buffer does not hold leaves the whole ray to the scene. Both light their
    // hit with the same probes of the world.
    private mtd const screenHit(view: *const ScreenView, origin, direction: F32x3, surface: *TraceSurface, distance: *f32)->bool
    {
        let albedo = .push.extra.x
        if albedo == 0
        {
            return false
        }

        let depths   = Sampled{.push.pass.y}
        let normals  = Sampled{.push.pass.z}
        let start    = transform(view.viewProjection, [origin.x, origin.y, origin.z, 1])
        let delta    = transform(view.viewProjection, [direction.x, direction.y, direction.z, 0])
        let size     = cast(S32x2, view.viewport.xy)
        let pixel    = 2 * start.w / (Swag.abs(view.projection.y) * view.viewport.y)
        var previous = 0.0_f32
        var travel   = 3 * pixel
        for _ in 6
        {
            let clip = start + delta * travel
            if clip.w <= 0 or Swag.vecAny(Swag.abs(clip.xyz) >= clip.w)
            {
                return false
            }

            let place = clip.xyz / clip.w * 0.5 + 0.5
            let p     = Swag.min(cast(S32x2, place.xy * view.viewport.xy), size - 1)
            let depth = depths.fetch(p).x
            if place.z < depth
            {
                previous = travel
                travel   *= 2
                continue
            }

            // The outline of a nearer object can cross the ray too. Meet the plane of the texel, then check the depth and the normal
            // there. Ask for an open part before the hit, to leave out the receiver itself.
            if previous == 0
            {
                return false
            }

            let normal = readGBuffer(normals, p).normal
            let facing = -Swag.vecDot(normal, direction)
            if facing < 0.2
            {
                return false
            }

            let point = view.worldPosition(texelCenter(p, view.viewport.xy), depth)
            let far   = Swag.vecDot(origin - point, normal) / facing
            deref distance = far
            if not (far >= previous and far <= travel)
            {
                return false
            }

            let position = origin + direction * far
            let seen     = view.projectWorld(position)
            if Swag.vecAny(seen <= 0) or Swag.vecAny(seen >= 1)
            {
                return false
            }

            let q      = Swag.min(cast(S32x2, seen.xy * view.viewport.xy), size - 1)
            let stored = depths.fetch(q).x
            if stored >= 1 or Swag.abs(view.linearDepth(stored) - view.linearDepth(seen.z)) > 1.5 * pixel
            {
                return false
            }

            let material = readGBuffer(normals, q)
            if Swag.vecDot(material.normal, normal) < 0.95 or -Swag.vecDot(material.normal, direction) < 0.2
            {
                return false
            }

            // The alpha leaves out the materials without light, those that emit and those that light goes through. The reflectance
            // already has the diffuse share.
            let reflectance = fetchTexel(albedo, q)
            if reflectance.w < 253.5 / 255
            {
                return false
            }

            surface.position  = position
            surface.normal    = material.normal
            surface.geometric = normal
            surface.isFront   = true
            surface.material  = TraceNone
            surface.baseColor = reflectance.xyz
            surface.roughness = material.roughness
            return true
        }

        return false
    }
}

// The packets after the first one follow the distribution of the guides. A workgroup shares what they bring with the lanes of the
// sectors that they chose.
private groupshared var GuidedLight:     [2 * RowLanes] F32x4
private groupshared var GuidedDirection: [2 * RowLanes] F32x4     // Distance in W.
private groupshared var DirectLight:     [4] F32x3
private groupshared var Ranges:          [RowLanes] f32

// Returns the sector where the sum of the odds passes `place`.
private func sectorAt(lower, upper: F32x4, place: f32)->u32
{
    var rest = place
    for sector in 7_u32
    {
        rest -= sector < 4 ? lower[sector] : upper[sector - 4]
        if rest < 0
        {
            return sector
        }
    }

    return 7
}

// Returns the mean of the light of a sector and of what a guide knows of it.
//
// Each sector covers a quadrant and half of the square of the radius. This takes the mean of the square root over that half, and that
// of the cosine and the sine over the quadrant. Center the rays before the visibility and the history give the sectors their weights.
private func sectorLight(push: *const GatherPush, base: S32x2, point: *const GatherPoint, index: u32, sum: *const GatherSum)->F32x3
{
    const Inner = 0.4714045208_f32     // The square root of two, over three.
    const Outer = 4.0_f32 / 3 - Inner
    let isInner         = index < 4
    let radius          = (isInner ? Inner : Outer) * (2 / Pi)
    let local:    F32x3 = [(index & 1) == 0 ? radius : -radius, (index & 2) == 0 ? radius : -radius, isInner ? Outer : Inner]
    let count           = cast(f32, sum.count)
    let rest            = TangentFrame.of(point.normal).toWorld(local) - sum.direction / count
    let x               = fetchTexel(push.params.x, atlasRow(base, ProposalMoments)).xyz
    let y               = fetchTexel(push.params.x, atlasRow(base, ProposalMoments + 1)).xyz
    let z               = fetchTexel(push.params.x, atlasRow(base, ProposalMoments + 2)).xyz
    let residual: F32x3 = [Swag.vecDot(rest, x), Swag.vecDot(rest, y), Swag.vecDot(rest, z)]
    return (sum.light / count + residual * 0.6) * 0.125
}

// Traces the rays of the receivers. Each row of lanes traces one packet, and the first one reduces the packets in the order of their
// samples.
#[Swag.Shader.Compute(RowLanes, 3)]
func traceGather!{Mode: TraceMode}(push: GatherPush)
{
    let view     = screenView({push.pass.x})
    let frame    = cast(u32, view.camera.w)
    let proposal = push.params.x
    let local    = Swag.Shader.localInvocationId()
    let lane     = local.x
    let packet   = local.y
    let index    = lane % FirstCount
    let at       = gatherLane(lane)
    let base     = proposalCell(at.tile, at.slot)
    let cell     = atlasCell(at.tile, at.slot)
    let atlas    = imageAt!{.Rgba32F}(push.history.y)
    let receiver = fetchTexel(proposal, base)
    var gatherer = Gatherer!{Mode}.of(ref push)
    var sum:   GatherSum
    var point: GatherPoint
    var prior: F32x4
    var packets  = 0_u32
    var shares   = 0.0_f32     // How much of its neighbors the filter takes: see [[sharedSupport]].
    if receiver.w == 0
    {
        if index == 0 and packet == 0
        {
            Swag.Shader.store(atlas, cell, splat4(0))
        }
    }
    else
    {
        let surface = fetchTexel(proposal, atlasRow(base, ProposalSurface))
        let data    = fetchTexel(proposal, atlasRow(base, ProposalPixel))
        point = {receiver.xyz, surface.xyz, cast(S32x2, data.xy), data.z, data.w, surface.w}

        // The third row is free after the two packets of the hemisphere. Each group of eight lanes has a receiver, even when the tiles
        // are grouped.
        if gatherer.isSparse and packet == 2 and index == 0
        {
            var random = TraceRandom.of([cast(u32, at.tile.x) * 4 + at.slot, cast(u32, at.tile.y) * 4], frame, 17)
            DirectLight[lane / FirstCount] = gatherer.tracer.emitterIrradiance(point.position, point.normal, point.normal, 4, ref random) * (gatherer.intensity / Pi)
        }

        let uv       = texelCenter(point.pixel, view.viewport.xy)
        let previous = view.previousClip(point.position)
        let current  = uv * 2 - 1 - view.jitter.xy
        let travel   = (previous.xy - current * previous.w) * (view.viewport.xy * 0.5)
        let isMoving = Swag.vecLength(travel) > Swag.max(previous.w, 0)
        let state    = push.params.w != 0 ? Sampled{push.params.w}.sample(view.nearest(), uv) : splat4(0)
        prior = fetchTexel(proposal, atlasRow(base, ProposalHistory))

        // The first packet still sees the eight sectors. At rest, save the others only on a receiver with a long and settled history. On
        // screen, a probe that moves shares the rays of the eight tiles around it: one packet then does, and a second one where a surface
        // has just appeared and has no history to share.
        let isSettled = prior.z >= 0.75 and Swag.abs(state.z) < 0.2 and state.x >= 48 and state.w < 0.05
        shares  = isMoving ? 1.0_f32 : smoothstep(0.05, 0.25, state.w)
        packets = (shares > 0.5 ? state.x >= 12 : isSettled) ? 1_u32 : 2_u32

        // After a cut, or where a surface has just appeared, a still probe has few rays of its own to average: it shares as a moving one
        // does until the screen history has accumulated.
        shares = Swag.max(shares, 1 - smoothstep(8, 32, state.x))
        if packet < packets
        {
            // Another stream of random numbers chooses the sector. The eight lanes spread over the sum of the odds, with an offset that
            // the packet shares.
            let isGuided = prior.w > 0
            let isDrawn  = isGuided and packet > 0
            var target   = isGuided ? index : NoTarget
            if isDrawn
            {
                let lower  = fetchTexel(proposal, atlasRow(base, ProposalProbabilities))
                let upper  = fetchTexel(proposal, atlasRow(base, ProposalProbabilities + 1))
                var random = TraceRandom.of([cast(u32, at.tile.x) * 4 + at.slot, cast(u32, at.tile.y) * 4 + packet], frame, 29)
                target = sectorAt(lower, upper, (cast(f32, index) + random.next()) * 0.125)
            }

            let ray = gatherer.follow(ref view, ref point, ref at, frame, index + packet * FirstCount, target)
            if packet != 0
            {
                let place = lane + (packet - 1) * RowLanes
                GuidedLight[place]     = [ray.light.x, ray.light.y, ray.light.z, isDrawn ? cast(f32, target) : ray.inverseDensity]
                GuidedDirection[place] = [ray.direction.x, ray.direction.y, ray.direction.z, ray.distance]
            }
            else
            {
                sum.add(ray.direction, ray.distance, ray.light, ray.inverseDensity)
            }
        }
    }

    Swag.Shader.workgroupBarrier()
    let first     = lane & ~7_u32
    let isReduced = packet == 0 and receiver.w != 0
    if isReduced
    {
        if prior.w > 0
        {
            for row in 1_u32 until packets
            {
                for i in FirstCount
                {
                    let place = first + i + (row - 1) * RowLanes
                    let value = GuidedLight[place]
                    if cast(u32, value.w) == index
                    {
                        let ray = GuidedDirection[place]
                        sum.add(ray.xyz, ray.w, value.xyz, 1)
                    }
                }
            }
        }
        else
        {
            for row in 1_u32 until packets
            {
                let place = lane + (row - 1) * RowLanes
                let value = GuidedLight[place]
                let ray   = GuidedDirection[place]
                sum.add(ray.xyz, ray.w, value.xyz, value.w)
            }
        }

        var light = sectorLight(ref push, base, ref point, index, ref sum)
        if gatherer.isSparse
        {
            light += DirectLight[lane / FirstCount] * 0.125
        }

        var sector: F32x4 = [light.x, light.y, light.z, 0.125]
        let count         = prior.z
        let row           = GatherRowSectors + cast(s32, index)
        if count > 0
        {
            let old = fetchTexel(push.history.x, atlasRow(cast(S32x2, prior.xy), row))
            sector = mix(sector, old, count / (1 + count))
        }

        Swag.Shader.store(atlas, atlasRow(cell, row), sector)
        switch index
        {
        case 0:  Swag.Shader.store(atlas, cell, [point.position.x, point.position.y, point.position.z, 1 + count])
        case 1:  Swag.Shader.store(atlas, atlasRow(cell, GatherRowSurface), [point.normal.x, point.normal.y, point.normal.z, point.light])
        case 2:  Swag.Shader.store(atlas, atlasRow(cell, GatherRowReceiver), [cast(f32, point.pixel.x), cast(f32, point.pixel.y), point.footprint, shares])
        default: break
        }

        Ranges[lane] = sum.nearest
    }

    Swag.Shader.workgroupBarrier()
    if isReduced and index < 2
    {
        let place = first + index * 4
        Swag.Shader.store(atlas, atlasRow(cell, GatherRowHits + cast(s32, index)), [Ranges[place], Ranges[place + 1], Ranges[place + 2], Ranges[place + 3]])
    }
}
