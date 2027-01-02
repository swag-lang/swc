#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Traces the 64 rays of each probe of the gather, one for each lane. A second pass refreshes the cells of the world that the rays
// claimed, one claim for each lane.

private const OpenReach = 1e27_f32

// A ray of a receiver, with the light that it brings.
private struct GatherRay
{
    distance: f32
    light:    F32x3
    isBack:   bool     // It meets the back of a surface first.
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
    private mtd closest(origin, direction: F32x3, reach: f32, light: *F32x3)->TraceHit
    {
        .tracer.beginPanes(reach)
        let hit = .tracer.closest(origin, direction, reach)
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
                       point.depth > 0 and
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
            //
            // The passes of a frame go along parts of the sequence far from each other. A step of several places between two frames
            // could come close to a whole number of turns.
            const Step: F32x2 = [-0.5698402910, 0.7548776662]
            let u         = fraction(turn + Step * cast(f32, (frame + #wrap .push.refreshTurn() * (4096 / GatherTurns)) & 4095))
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
                let hit = .closest(traceOffset(s.position, s.geometric, direction), direction, OpenReach, ref tint)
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

    if push.refreshTurn() != 0 and push.lightOf(push.cell(claim.index)).count >= GatherYoung
    {
        return
    }

    // The place in the queue follows the order of the atomic operations. The key of the surface stays the same when the queue or the
    // table change their order.
    var gatherer = Gatherer!{Mode}.of(ref push)
    var random   = TraceRandom.of([claim.key & 65535, claim.key >> 16], push.extra.z, 5 + push.refreshTurn())
    gatherer.refresh(claim.index, ref claim.surface, ref random)
}

impl Gatherer
{
    // Returns the light that the surface at a hit scatters, without its emission where another pass adds it.
    private mtd scattered(surface: *const TraceSurface, probe: U32x2, frame, index, stream: u32, point: *const GatherPoint)->F32x3
    {
        // The light can come from the other side of a sheet. The caller keeps its own.
        var s = deref surface

        var random   = TraceRandom.of(probe, frame, index * 2 + stream)
        let emission = .hasEmitters ? splat3(0) : s.emission * .intensity
        let scatter  = s.scatter(ref random)
        return scatter * .incident(ref s, point, ref random) / Pi + emission
    }

    // Follows a ray of a receiver to the first surface, through the thin panes on its way.
    //
    // A polished metal also mirrors light toward the receiver, through one more ray. No other pass brings an emitter to the receiver
    // that way. Both rays run the same code, in a loop, since each copy of the functions that they call takes time to compile. A
    // surface is read and lit under a condition, and not after a `break`: see [[GatherPush.find]]. Past the reach of `beyond`, the far
    // probes bring the light.
    private mtd follow(view: *const ScreenView, point: *const GatherPoint, probe: U32x2, frame, index: u32, first: F32x3, beyond: *const FarLight)->GatherRay
    {
        var origin   = traceOffset(point.position, point.normal, first)
        var segment  = first
        var weight   = splat3(1)
        var light: F32x3
        var distance = 0.0_f32
        var isBack   = false
        for bounce in 2_u32
        {
            // The queries of the device already go through the scene fast. A walk of the depth before each of them mostly adds work on
            // open surfaces: keep it for the other walk.
            var s: TraceSurface
            var isMet  = true
            let isSeen = (Mode & .TopOnly) == .None and
                         bounce == 0 and
                         point.depth > 0 and
                         .screenHit(view, origin, first, ref s, ref distance)
            if not isSeen
            {
                .tracer.guard = bounce == 0 and point.depth > 0 ? cast(F32x4, [point.normal.x, point.normal.y, point.normal.z, 1]) : splat4(0)
                let isShort = bounce == 0 and beyond.reach > 0
                let hit     = .closest(origin, segment, isShort ? beyond.reach : OpenReach, ref weight)
                .tracer.guard = splat4(0)
                isMet         = hit.isFound()
                if bounce == 0
                {
                    distance = isMet ? hit.distance : beyond.distance
                }

                if isMet
                {
                    s = .tracer.scene.surface!{GatherParts}(hit, segment, Swag.max(bounce == 0 ? point.footprint : 0.0_f32, 0.02 * hit.distance))
                    isBack = bounce == 0 ? not s.isFront : isBack
                }
                else if isShort
                {
                    light += weight * beyond.light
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
                light += weight * .scattered(ref s, probe, frame, index, bounce, point)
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

        return {distance, light, isBack}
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

// The rays of a probe, and what the lanes share to aim them and to gather their light.
//
// Each of the 64 directions starts with a ray over a texel of the map. The directions behind the receiver, or too close to its horizon,
// bring nothing: three of them give their rays to one of the directions that matter most, whose texel is then cut in four.
private const ProbeRays       = 64_u32
private const LeastDensity    = 0.1_f32      // Under it, a direction can give its ray.
private const MaxRayIntensity = 10.0_f32     // Most light of a ray, once the meter has exposed it.
private const FineRay         = 256_u32      // The ray covers a quarter of its texel.
private const NoRay           = 0xFFFF_u32

private groupshared var RayDensity:    [ProbeRays] f32
private groupshared var SortedDensity: [ProbeRays] f32
private groupshared var SortedTexel:   [ProbeRays] u32
private groupshared var RayLight:      [ProbeRays] F32x4     // Distance in W.
private groupshared var RayTexel:      [ProbeRays] u32       // Texel that the ray lights, with [[FineRay]].
private groupshared var DirectLight:   F32x3
private groupshared var FarAround:     [8] u32           // Far probes around the receiver.

private func texelOf(index: u32)->S32x2 => [cast(s32, index & 7), cast(s32, index >> 3)]

// Returns the luminance that comes from a direction, as the probes of the previous frame around the receiver saw it.
//
// The probe volume stands for those that are missing or off the plane of the receiver.
private func expectedLight(push: *const GatherPush, view: *const ScreenView, point: *const GatherPoint, guide: *const ProbeGuide, texel: S32x2, direction: F32x3)->f32
{
    let world = Swag.max(point.light, 0) / Pi * Swag.max(1 + 3 * guide.contrast * Swag.vecDot(guide.direction, direction), 0)
    if not push.hasHistory()
    {
        return world
    }

    let clip = view.previousClip(point.position)
    if clip.w <= 0
    {
        return world
    }

    let uv = (clip.xy / clip.w + view.jitter.zw) * 0.5 + 0.5
    if Swag.vecAny(uv < 0) or Swag.vecAny(uv >= 1)
    {
        return world
    }

    let grid    = GatherGrid.of(push.params.y, cast(u32, view.camera.w) - #wrap 1)
    let base    = grid.corner(uv * view.viewport.xy)
    let records = Sampled{push.params.w}
    let light   = Sampled{push.history.x}
    let extent  = records.extent()
    let last: S32x2 = [extent.x / GatherTileProbes - 1, extent.y / GatherRecordRows - 1]
    var sum     = 0.0_f32
    var total   = 0.0_f32
    for i in 4_s32
    {
        let offset: S32x2 = [i & 1, i >> 1]
        let tile          = Swag.min(base.tile + offset, last)
        let position      = records.fetch(recordCell(tile, 0))
        if position.w <= 0 or planeWeight(point.position, point.normal, position.xyz, point.depth, GatherPlaneStrength) <= 0.1
        {
            continue
        }

        sum   += Swag.vecDot(light.fetch(radianceCell(tile, 0) + texel).xyz, Luminance)
        total += 1
    }

    return (sum + (4 - total) * world) * 0.25
}

// Traces the rays of a probe. Each group of 64 lanes takes one, or a tile of a far probe: the same shader serves both, since each copy
// of what lights a hit takes time to compile.
#[Swag.Shader.Compute(8, 8)]
func traceGather!{Mode: TraceMode}(push: GatherPush)
{
    let view     = screenView({push.pass.x})
    let frame    = cast(u32, view.camera.w)
    let group    = Swag.Shader.workgroupId().xy
    let lane     = Swag.Shader.localInvocationIndex()
    let tile:    S32x2 = [cast(s32, group.x >> 2), cast(s32, group.y)]
    let slot     = group.x & 3
    let records  = push.params.x
    let record   = recordCell(tile, slot)
    let isFar    = push.isFarTrace()
    var receiver: F32x4
    if not isFar
    {
        receiver = fetchTexel(records, record)
    }

    let isPlaced = receiver.w > 0
    let texel    = texelOf(lane)
    let center   = gatherTexelDirection(texel)
    var gatherer = Gatherer!{Mode}.of(ref push)
    var point:    GatherPoint
    var expected = 0.0_f32
    if isPlaced
    {
        let surface = fetchTexel(records, recordRow(record, GatherRecordSurface))
        let data    = fetchTexel(records, recordRow(record, GatherRecordPixel))
        point = {receiver.xyz, surface.xyz, cast(S32x2, data.xy), data.z, data.w, surface.w}
        let guide = push.field().guide(point.position, point.normal)
        expected = expectedLight(ref push, ref view, ref point, ref guide, texel, center)
    }

    // The rays of a probe all start from the same place, between the same far probes.
    let dither = gatherRayPlace(group.xy, frame).x
    if lane < 8
    {
        var slot = FarNone
        if isPlaced and push.hasFarProbes()
        {
            slot = push.farProbes().around(point.position, view.camera.xyz, dither, cast(s32, lane))
        }

        FarAround[lane] = slot
    }

    RayDensity[lane] = expected
    Swag.Shader.workgroupBarrier()

    // The density of a direction is its cosine, scaled by its light over the mean of them all. A lack of light alone never takes the
    // ray of a direction: what the last frame did not see must stay visible.
    var mean = 0.0_f32
    for i in ProbeRays
    {
        mean += RayDensity[i]
    }

    mean /= cast(f32, ProbeRays)
    var density = isPlaced ? Swag.max(Swag.vecDot(center, point.normal), 0) : 0.0_f32
    if density >= LeastDensity and mean > 1e-6
    {
        density = Swag.max(density * expected / mean, LeastDensity)
    }

    Swag.Shader.workgroupBarrier()
    RayDensity[lane] = density
    Swag.Shader.workgroupBarrier()
    var rank = 0_u32
    for i in ProbeRays
    {
        let other = RayDensity[i]
        rank += other < density or (other == density and i > lane) ? 1 : 0
    }

    SortedDensity[rank] = density
    SortedTexel[rank]   = lane

    // No lane of the group uses the probes of the emitters as it aims: draw them here, for the scenes whose rays seldom find them.
    if isPlaced and gatherer.isSparse and lane == 0
    {
        var random = TraceRandom.of([group.x, group.y], frame, 255)
        DirectLight = gatherer.tracer.emitterIrradiance(point.position, point.normal, point.normal, 4, ref random) * (gatherer.intensity / Pi)
    }

    Swag.Shader.workgroupBarrier()

    // Three rays from the start of the order go to one direction from its end, which keeps its own ray for the first quarter.
    var source  = SortedTexel[lane]
    var quarter = 4_u32
    let taken   = lane / 3
    let kept    = ProbeRays - 1 - lane
    if taken * 3 + 2 < ProbeRays - 1 - taken and SortedDensity[taken * 3 + 2] < LeastDensity
    {
        source  = SortedTexel[ProbeRays - 1 - taken]
        quarter = lane % 3 + 1
    }
    else if kept * 3 + 2 < lane and SortedDensity[kept * 3 + 2] < LeastDensity
    {
        quarter = 0
    }

    var light: F32x4
    var lit = NoRay
    var direction: F32x3
    var beyond:    FarLight
    var farTile     = FarTile{slot: FarNone}
    var isTraced   = false
    if isFar
    {
        let far = push.farProbes()
        farTile = far.tile(group.y * FarGroups + group.x, view.camera.xyz)
        if farTile.slot != FarNone
        {
            let at = cast(F32x2, far.laneTexel(ref farTile, lane)) + farTile.inside * cast(f32, farTile.step)
            direction = gatherDirection(at / cast(f32, far.texels))
            point     = {position: farTile.position + direction * farTile.start, depth: -1}
            isTraced  = true
        }
    }
    else if isPlaced
    {
        // The rays of a probe keep the same place in their texels: one texel then never takes the rays of two.
        let inside = gatherRayPlace(group.xy, frame)
        var at     = cast(F32x2, texelOf(source)) + inside
        if quarter < 4
        {
            at = cast(F32x2, texelOf(source)) + (cast(F32x2, [cast(f32, quarter & 1), cast(f32, quarter >> 1)]) + inside) * 0.5
        }

        direction = gatherDirection(at / cast(f32, GatherProbeTexels))
        isTraced  = Swag.vecDot(direction, point.normal) > 0
        if isTraced and push.hasFarProbes()
        {
            beyond = push.farProbes().lightFrom(FarAround, point.position, point.normal, direction, view.camera.xyz, dither)
        }
    }

    if isTraced
    {
        let ray      = gatherer.follow(ref view, ref point, [group.x, group.y], frame, lane, direction, ref beyond)
        let distance = ray.distance > 0 ? Swag.min(ray.distance, GatherMissDistance) : GatherMissDistance
        light = [ray.light.x, ray.light.y, ray.light.z, distance]
        lit   = source | (quarter < 4 ? FineRay : 0)
        if isFar
        {
            let far   = push.farProbes()
            let maps  = far.maps()
            let first = far.laneTexel(ref farTile, lane)
            let word  = packLight(ray.light, unitOf(mixBits(group.x * 64 + lane + #wrap mixBits(frame))))
            let away  = ray.isBack ? 0.0_f32 : Swag.min(farTile.start + distance, GatherMissDistance)
            let share = far.share(ref farTile)
            for i in farTile.step * farTile.step
            {
                let texel = (first.y + i / farTile.step) * far.texels + first.x + i % farTile.step
                maps[far.texelAt(0, farTile.slot, texel)] = word

                // What a new probe holds is not a distance.
                let mapped = far.texelAt(2, farTile.slot, texel)
                maps[mapped] = cast #bit (u32, share >= 1 ? away : mix(cast #bit (f32, maps[mapped]), away, share))
            }
        }
    }

    RayLight[lane] = light
    RayTexel[lane] = lit
    Swag.Shader.workgroupBarrier()
    if isFar
    {
        return
    }

    // Gather the light of the rays of each texel. A bright ray brings at most the same light whatever its share of the texel.
    let limit   = push.meter.x != 0 ? MaxRayIntensity / Swag.max(view.exposure.x * bufferAt!{F32x4}(push.meter.x)[0].y, 1e-20) : 1e30_f32
    var sum:    F32x3
    var total   = 0.0_f32
    var nearest = GatherMissDistance
    for i in ProbeRays
    {
        let served = RayTexel[i]
        if served != NoRay and (served & 255) == lane
        {
            let share = (served & FineRay) != 0 ? 0.25_f32 : 1.0_f32
            let ray   = RayLight[i]
            let value = ray.xyz * share
            sum     += value * Swag.min(1, limit / Swag.max(Swag.max(value.x, Swag.max(value.y, value.z)), 1e-8))
            total   += share
            nearest = Swag.min(nearest, ray.w)
        }
    }

    var result: F32x4 = [0, 0, 0, -1]
    if total > 0
    {
        sum    = sum / total + (gatherer.isSparse ? DirectLight : splat3(0))
        result = [sum.x, sum.y, sum.z, nearest]
    }

    Swag.Shader.store(imageAt!{.Rgba16F}(push.history.y), radianceCell(tile, slot) + texel, result)
}
