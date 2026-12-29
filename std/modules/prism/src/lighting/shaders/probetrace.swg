#global internal
#global namespace Shading

// Traces the rays of the probes of a frame, one invocation for each, and stores what it brings back: the light that the hit
// surface sends to the probe, from its emission, from the lights of the scene and from the irradiance that the probes give it,
// which is every further bounce, or the surroundings for a miss.
//
// The pass runs twice, by the dispatches of the schedule: for the probes that trace every ray, then for those that are inactive
// and trace their fixed rays only, so that they wake up when the scene changes around them.
//
// A driver copies a function wherever it is called. One loop holds the only query for the nearest hit, and another one the only
// query to a light.

// The push constants of the passes.
struct ProbeTracePush
{
    scene:    TraceScene
    volume:   u32     // Volume constants.
    rays:     u32     // Results of the rays.
    data:     u32     // Data of the probes.
    isFixed:  u32     // Not zero for the probes that trace their fixed rays only.
    cache:    u32     // Persistent world-space radiance cache, zero for none.
    unboundedSamples: u32     // Maximum local samples of lights without a range. Zero keeps the exhaustive query.
    reserved: u32
    hits:     u32     // The hits whose light waits for the second pass, zero for none.
}

// The light that a surface sends back, or that it receives through its lobes.
private struct ProbeBounce
{
    direct:   F32x3     // From emitters, lights, and the surroundings that a second leg sees.
    indirect: F32x3     // From the probes, and from the surroundings beyond them.
}

// The lobes of a surface. The one of its back is diffuse, so that light from behind a curtain can reach a wall that does not see
// the lamp.
private struct ProbeLobes
{
    front: F32x3
    back:  F32x3
}

// What a leg asks of the sources of light. The lights of the frame always count.
private const LitFront    = 1_u32      // The probes over the surface,
private const LitBack     = 2_u32      // and those behind it.
private const LitMesh     = 4_u32      // The emitters, from the front alone: the leg behind a sheet brings the rest.
private const LitMeshBack = 8_u32      // From behind too.
private const LitSky      = 16_u32     // The surface is the start of a ray to the surroundings, and nothing else.

// The sources of a surface, in this order, then the lights.
private const SourceFront  = 0_u32
private const SourceBack   = 1_u32
private const SourceMesh   = 2_u32
private const SourceLights = 3_u32

// Of the deferred hits: the ray is a fixed one, whose second texel holds a sample of an emitter.
private const HitFixed = 1_u32 << 31

// A probe nearer to the eye than that sees it.
private const SightStart = 1e-4_f32

private const NoSheet: U32x2 = [TraceNone, TraceNone]

// Of the bounces that ask for the sources of a surface.
private struct BounceRequest
{
    position:  F32x3
    geometric: F32x3
    normal:    F32x3
    ray:       F32x3     // Direction to the surroundings, for `LitSky`.
    lobes:     ProbeLobes
    sheet:     U32x2     // Its instance and triangle, which a ray that leaves its back goes through.
    wanted:    u32
}

// A point drawn on an emitter.
private struct MeshSample
{
    light:     F32x3     // Over the density of the draws, before the visibility.
    start:     F32x3
    direction: F32x3
    reach:     f32
}

impl TraceScene
{
    // Returns the density of the directions drawn over the sphere, then that of the points drawn by their power, per steradian,
    // with how many of each.
    private mtd const probeDensities(light: u32, direction: F32x3, distance: f32, draws: U32x2)->F32x2
    {
        let emitter   = .emitter(light)
        let third     = emitter.ac
        var projected = -0.5 * Swag.vecDot(Swag.vecCross(emitter.ab.xyz, third.xyz), direction)
        if (cast #bit (u32, third.w) & MaterialDoubleSided) != 0
        {
            projected = Swag.abs(projected)
        }

        let density = projected > 0 ? emitter.place.w * distance * distance / projected : 0.0_f32
        return [cast(f32, draws.x) / (4 * Pi), cast(f32, draws.y) * density]
    }

    // Draws a point of an emitter by its power. The probes leave out the ones that a pose moves, which no ray of theirs meets.
    private mtd const drawMesh(position, geometric: F32x3, draws: U32x2, random: *TraceRandom)->MeshSample
    {
        var result  = MeshSample{start: position}
        let draw    = .drawEmitter(random, 0, 1)
        let emitter = .emitter(draw.light)
        let third   = emitter.ac
        if (cast #bit (u32, third.w) & (MaterialUnlit | EmitterDeforming)) != 0
        {
            return result
        }

        let offset = .emitterCorner(draw.light, position) + emitter.ab.xyz * draw.weights.y + third.xyz * draw.weights.z
        result.start = traceOffset(position, geometric, offset)
        let delta    = offset - (result.start - position)
        let distance = Swag.vecLength(delta)
        if distance <= 1e-6
        {
            return result
        }

        result.direction = delta / distance
        result.reach     = emitterReach(result.start, distance)
        let density = .probeDensities(draw.light, result.direction, distance, draws)
        if density.y > 0
        {
            result.light = .emitted(draw.light, draw.weights) / (density.x + density.y)
        }

        return result
    }

    // Returns the light that goes through a diffuse sheet.
    private mtd const sheetShare(sheet: *const TraceHit)->F32x3
    {
        let record    = .instance(sheet.instance)
        let primitive = .primitive(record.info.x)
        let vertices  = .triangle(sheet.triangle).xyz
        let w: F32x3  = [1 - sheet.weights.x - sheet.weights.y, sheet.weights.x, sheet.weights.y]
        let uv        = .firstUv(vertices.x) * w.x + .firstUv(vertices.y) * w.y + .firstUv(vertices.z) * w.z
        let at        = TraceCoordinates{vertices: vertices, extra: primitive.w, weights: w, uv: uv}
        let flags     = .materialFlags(primitive.z)
        let through   = .diffuseTransmission(primitive.z, flags, ref at)
        let material  = .material(primitive.z)
        var metallic  = material.surface.x
        let map       = material.textures.y
        if map != 0
        {
            metallic *= .sampleMap(map, material.samplers.y, ref at, primitive.z, flags, MapMetallicRoughness).z
        }

        return through.xyz * (through.w * (1 - clamp(metallic, 0.0_f32, 1.0_f32)))
    }
}

private struct ProbeTracer!{Mode: TraceMode}
{
    using tracer: Tracer!{Mode}
    field:        ProbeField
    push:         *const ProbeTracePush
    unboundedSamples: u32
}

impl ProbeTracer
{
    // The sheets, the panes and the emitters of a scene ask for more than an opaque and diffuse one.
    private const IsRich = (Mode & .Plain) == .None
    private const FactorsOnly = (Mode & .CoverageFactors) != .None

    // Returns the share of the light that crosses a segment.
    //
    // An opaque surface blocks it. Up to two clear panes filter it, and so does the nearest diffuse sheet other than `sheet`. That
    // one blocks it too when the segment ends on an emitter: the leg behind a sheet already brings that light.
    private mtd shareTo(origin, direction: F32x3, reach: f32, sheet: U32x2, isEmitter: bool)->F32x3
    {
        if (Mode & (.Panes | .Sheets)) == .None
        {
            return .tracer.isBlocked(origin, direction, reach) ? splat3(0) : splat3(1)
        }

        .tracer.leftSheet = sheet
        .tracer.sheet     = TraceHit.none(reach)
        .tracer.beginPanes(reach)
        let isBlocked = .tracer.isBlocked(origin, direction, reach)
        .tracer.isThroughPanes = false
        if isBlocked or isEmitter and .tracer.sheet.isFound()
        {
            return splat3(0)
        }

        let through = .tracer.panesTransmission(reach, direction)
        return .tracer.sheet.isFound() ? through * .tracer.scene.sheetShare(ref .tracer.sheet) : through
    }

    // Returns the light that a surface receives through its lobes.
    private mtd received(request: *const BounceRequest, random: *TraceRandom)->ProbeBounce
    {
        let scene    = .tracer.scene
        let position = request.position
        let isSky    = IsRich and request.wanted == LitSky
        var lamps: TraceLampCursor
        if not isSky
        {
            lamps = scene.lampsAt(.unboundedSamples)
        }

        // Keep lamp sampling independent of the other legs of the probe ray.
        var lampRandom: TraceRandom
        if lamps.sampleEnd
        {
            lampRandom.state = pcg(random.state ^ 0x79F0A329)
        }
        var result: ProbeBounce
        var lampVisibility: LampVisibility
        var source = 0_u32
        while not isSky or source == 0
        {
            let i = source
            if source < SourceLights
            {
                source += 1
            }

            var value: F32x3
            var origin     = position
            var direction  = request.ray
            var reach      = ProbeMissDistance
            var sheet      = NoSheet
            var isMesh     = false
            var isLamp     = false
            var isIndirect = false
            var inverseProbability = 1.0_f32
            if isSky
            {
                value  = scene.surroundings(direction)
                origin = traceOffset(position, request.geometric, direction)
            }
            else if i < SourceMesh
            {
                if (request.wanted & (1_u32 << i)) == 0
                {
                    continue
                }

                // Where no probe gives light, a ray by the cosine estimates the surroundings in sight. Its density cancels the
                // cosine and the 1 / Pi of the lobe.
                let side   = i == SourceFront ? 1.0_f32 : -1.0_f32
                let lobe   = i == SourceFront ? request.lobes.front : request.lobes.back
                let probes = .field.irradiance(position, request.geometric * side, request.normal * side)
                result.indirect += lobe * probes.xyz * (probes.w / Pi)
                if probes.w >= 1
                {
                    continue
                }

                let u = random.next()
                direction = cosineDirection(request.normal * side, u, 2 * Pi * random.next())
                if Swag.vecDot(direction, request.geometric) * side <= 0
                {
                    continue
                }

                value      = lobe * scene.surroundings(direction) * (1 - probes.w)
                origin     = traceOffset(position, request.geometric, direction)
                sheet      = i == SourceFront ? NoSheet : request.sheet
                isIndirect = true
            }
            else
            {
                if i == SourceMesh
                {
                    // The emissive pass gives the light of the emitters to the image. Sample it at the hit for the first bounce: the
                    // volume gives the others.
                    if not IsRich or FactorsOnly or (request.wanted & LitMesh) == 0
                    {
                        continue
                    }

                    let mesh = scene.drawMesh(position, request.geometric, [0, 1], random)
                    value     = mesh.light
                    origin    = mesh.start
                    direction = mesh.direction
                    reach     = mesh.reach
                    isMesh    = true
                }
                else
                {
                    let draw = lamps.draw(position, ref lampRandom)
                    if draw.index == TraceNone
                    {
                        break
                    }

                    let light = scene.lamp!{true}(draw.index, position)
                    value     = light.radiance
                    direction = light.direction
                    origin    = traceOffset(position, request.geometric, direction)
                    reach     = cast #bit (f32, cast #bit (u32, Swag.max(light.distance, 1e-8)) - 1)
                    isLamp    = true
                    inverseProbability = draw.inverseProbability
                }

                let isFront = Swag.vecDot(request.geometric, direction) > 0
                let cosine  = Swag.vecDot(request.normal, direction)
                if isMesh and not isFront and (request.wanted & LitMeshBack) == 0
                {
                    continue
                }

                value *= (isFront ? request.lobes.front : request.lobes.back) * (Swag.max(isFront ? cosine : -cosine, 0) / Pi)
                sheet = isFront ? NoSheet : request.sheet
            }

            if Swag.vecAll(value == 0)
            {
                continue
            }

            // For a lamp the sheet side, offset and reach depend only on this hit and ray.
            var share = lampVisibility.share
            if not isLamp or not lampVisibility.matches(direction, reach)
            {
                share = .shareTo(origin, direction, reach, sheet, isMesh)
                if isLamp
                {
                    lampVisibility = {direction, reach, share}
                }
            }

            value *= share
            value *= inverseProbability
            if isIndirect
            {
                result.indirect += value
            }
            else
            {
                result.direct += value
            }
        }

        return result
    }
}

// A texel whose words are written apart.
private struct ProbeTexel
{
    x, y, z, w: u32
}

private impl ProbeTexel
{
    mtd fill(value: U32x4)
    {
        .x = value.x
        .y = value.y
        .z = value.z
        .w = value.w
    }
}

// The path of a probe ray: to its hit, then from a polished metal along the mirrored direction, then from a diffuse sheet toward what
// lights it from behind, as a light box may have no probe between its diffuser and its emitter. The last two go no further.
private const LegFirst  = 0_u32
private const LegMirror = 1_u32
private const LegBehind = 2_u32

// What the first hit leaves to the next legs and to the end.
private struct ProbePath
{
    distance:  f32
    source:    U32x2     // The instance and the triangle of the hit.
    pane:      F32x3     // What the panes before it let through.
    emission:  F32x3     // The share of the light that does not come from the probes,
    bounced:   F32x3     // and the rest.
    position:  F32x3
    geometric: F32x3
    normal:    F32x3
    mirror:    F32x3
    through:   F32x3
    legs:      u32     // One bit for each one to follow.
}

// A ray of a probe.
private struct ProbeRay
{
    probe, index: u32
    counts:       U32x4     // Rays per probe, fixed rays, budget, frame.
    base:         u32       // Of its two texels in the results.
    origin:       F32x3
    isFixed:      bool
    isPlacing:    bool     // It only tells where the probe is.
    isMeshDirect: bool     // The emissive pass gives the emitters to the image: only their first bounce comes from here.
    hasEmitters:  bool     // The probe samples the emitters itself, beside its fixed rays.
}

private func packedNormal(normal: F32x3)->u32 => Swag.Shader.packSnorm2x16(probeEncode(normal))
private func unpackedNormal(word: u32)->F32x3 => probeDecode(Swag.Shader.unpackSnorm2x16(word))

impl ProbeTracer
{
    func of(push: *const ProbeTracePush)->ProbeTracer!{Mode}
    {
        // The square root hides the grid in the image. Repeated at each bounce, it would lose the bright samples of small emitters.
        let field = ProbeField{
            volume: push.volume,
            data: push.data,
            isTransport: true,
            isLinear: push.scene.frame().counts.x != 0,
            hasDirections: true,
            isWritten: (Mode & .Plain) == .None}
        return {{scene: push.scene}, field, push}
    }

    // Adds the light behind a sheet to its cell.
    //
    // Unrelated surfaces do not mix when their keys collide. The bounds of each component and of the number of additions keep the sum
    // from wrapping.
    private mtd const storeSheet(path: *const ProbePath, light: F32x3)
    {
        let rows   = .tracer.scene.instance(path.source.x).toWorld
        let place  = .field.sheetPlace(path.position, path.geometric, [rows.x.w, rows.y.w, rows.z.w])
        let key    = sheetKey(cast(S32x2, Swag.floor(place.at)), place.plane)
        let slot   = .field.sheetBase(SheetAdded) + (key % SheetCells) * 2
        let texels = writableAt!{ProbeTexel}(.push.data)
        let old    = Swag.Shader.atomicCompareExchange(ref texels[slot].x, 0, key)
        if old != 0 and old != key or Swag.Shader.atomicAdd(ref texels[slot].y, 1) >= 4096
        {
            return
        }

        let value = cast(U32x3, Swag.Shader.roundEven(clamp(light, splat3(0), splat3(1023)) * 1024))
        discard Swag.Shader.atomicAdd(ref texels[slot + 1].x, value.x)
        discard Swag.Shader.atomicAdd(ref texels[slot + 1].y, value.y)
        discard Swag.Shader.atomicAdd(ref texels[slot + 1].z, value.z)
    }

    // Leaves a hit to the second pass.
    //
    // The dispatch of that pass comes first, with their number in W, then three texels for each one. Lit in the trace, one hit makes
    // every lane of its subgroup wait, though most rays meet the surroundings or the back of a surface.
    private mtd const leave(request: *const BounceRequest, base, state: u32)
    {
        let hits = writableAt!{ProbeTexel}(.push.hits)
        let slot = Swag.Shader.atomicAdd(ref hits[0].w, 1)
        if slot % 32 == 0
        {
            discard Swag.Shader.atomicAdd(ref hits[0].x, 1)
        }

        let at    = slot * 3 + 1
        let place = cast #bit (U32x3, request.position)
        let front = request.lobes.front
        let back  = request.lobes.back
        hits[at].fill([place.x, place.y, place.z, base])
        hits[at + 1].fill([packedNormal(request.geometric), packedNormal(request.normal), request.sheet.x, request.sheet.y])
        hits[at + 2].fill([
            Swag.Shader.packHalf2x16(front.xy),
            Swag.Shader.packHalf2x16([front.z, back.x]),
            Swag.Shader.packHalf2x16(back.yz),
            (state & ~31_u32) | request.wanted])
    }

    // Returns what the first hit of a ray sends back, and leaves to the next legs what they need.
    private mtd const firstBounce(ray: *const ProbeRay, path: *ProbePath, hit: *const TraceHit, surface: *const TraceSurface, direction: F32x3, request: *BounceRequest)->ProbeBounce
    {
        let scene  = .tracer.scene
        let counts = scene.frame().counts
        var light  = ProbeBounce{direct: surface.emission}

        // The cache gives a bounce that another ray gathered nearby.
        let cached = .push.cache != 0 ? radianceCacheLookup(ref .field, .push.cache, radianceCacheCell(surface.position)) : splat4(0)
        if surface.irradiance.w > 0
        {
            light.indirect = request.lobes.front * (surface.irradiance.xyz / Pi)
        }
        else if cached.w > 0
        {
            light.indirect = request.lobes.front * cached.xyz
        }
        else
        {
            request.wanted = LitFront
        }

        if not IsRich
        {
            return light
        }

        if ray.isMeshDirect
        {
            light.direct   = splat3(0)
            request.wanted |= LitMesh
        }
        else if ray.hasEmitters and not ray.isFixed and Swag.vecAny(surface.emission > 0)
        {
            // The light of the triangle, whose first one is in the words of the placement.
            let first = scene.instance(hit.instance).info.w >> 1
            if first != 0
            {
                let density = scene.probeDensities(first - 1 + scene.triangle(hit.triangle).w, direction, hit.distance, [ray.counts.x - ray.counts.y, ray.counts.y])
                light.direct *= density.x / (density.x + density.y)
            }
        }

        path.position  = surface.position
        path.geometric = surface.geometric
        path.normal    = surface.normal
        path.through   = request.lobes.back

        // The approximation of the broad metallic lobe already counts the roughness. Fade the rest of the mirror as it grows.
        if surface.metallic > 0 and
           surface.roughness < 0.3 and
           Swag.vecDot(reflect(direction, surface.normal), surface.geometric) > 0
        {
            let polish = (1 - surface.roughness) * (1 - smoothstep(0.1, 0.3, surface.roughness))
            let edge   = grazingOf(-Swag.vecDot(direction, surface.normal))
            path.mirror = mix(surface.baseColor, splat3(1), edge) * (surface.metallic * polish)
            // A secondary hit can see an unlit surface even in a scene with no lights.
            if scene.frame().environment.x > 0 or counts.x != 0 or counts.y != 0 or (counts.w & FrameUnlitSurfaces) != 0
            {
                path.legs |= 1_u32 << LegMirror
            }
        }

        if Swag.vecAny(path.through > 0)
        {
            if counts.x != 0
            {
                path.legs |= 1_u32 << LegBehind
            }
            else
            {
                request.wanted |= LitBack
            }
        }

        return light
    }

    // Follows a leg of a path, and tells whether the path goes on.
    private mtd follow(ray: *const ProbeRay, path: *ProbePath, leg: u32, start: F32x3, direction: F32x3, contact: f32, random: *TraceRandom)->bool
    {
        let scene = .tracer.scene
        if IsRich
        {
            .tracer.beginPanes(ProbeMissDistance)
            .tracer.isThroughPanes = not ray.isPlacing
        }

        let hit  = .tracer.closest(start, direction, ProbeMissDistance)
        var tint = splat3(1)
        if IsRich
        {
            .tracer.isThroughPanes = false
            tint = .tracer.panesTransmission(hit.distance, direction)
        }

        let isFirst = leg == LegFirst
        if isFirst
        {
            path.pane = tint
        }

        var light: ProbeBounce
        if not hit.isFound()
        {
            light.direct = ray.isPlacing ? splat3(0) : scene.surroundings(direction)
        }
        else
        {
            const Parts = SurfaceParts.Transmission | .SharedEmission | .FrontOnly | (FactorsOnly ? .MaterialFactors : .None)
            let surface = scene.surface!{Parts}(hit, direction, 0.02 * hit.distance, ray.isPlacing)
            if isFirst
            {
                path.source   = [hit.instance, hit.triangle]
                path.distance = hit.distance - contact
                if ray.isPlacing and path.distance <= contact
                {
                    // Take the side that the probe is on when it is away from a surface with two sides. Exactly on a surface, its
                    // authored normal always gives the same side.
                    let isDouble = (scene.materialFlags(surface.material) & MaterialDoubleSided) != 0
                    let height   = Swag.vecDot(ray.origin - surface.position, surface.geometric)
                    path.emission = isDouble and height < -0.01 * contact ? -surface.geometric : surface.geometric
                    path.distance = 0
                    return false
                }

                // Shorter, as RTXGI does, so that the maps of the distances keep the probe off the wall.
                if surface.isRejected
                {
                    path.distance *= -0.2
                }

                // The place of a probe only needs the signed distances of its fixed rays.
                if surface.isRejected or ray.isPlacing
                {
                    return false
                }
            }

            var request = BounceRequest{position: surface.position, geometric: surface.geometric, normal: surface.normal, ray: direction, sheet: [hit.instance, hit.triangle]}
            if IsRich and not isFirst
            {
                // A diffuse sheet that emits nothing filters the surroundings behind it. Its shadow ray meets the panes again.
                let emission = scene.material(surface.material).emission
                if (cast #bit (u32, emission.w) & MaterialShadowFilter) != 0 and
                   Swag.vecAll(emission.xyz == 0) and
                   Swag.vecAny(scene.surroundings(direction) > 0)
                {
                    request.wanted    = LitSky
                    request.position  = path.position
                    request.geometric = path.geometric
                    tint = splat3(1)
                }
            }

            if request.wanted != LitSky and surface.isUnlit and not surface.isRejected
            {
                light.direct = surface.baseColor
            }
            else if request.wanted == LitSky or not surface.isRejected
            {
                if request.wanted != LitSky
                {
                    let through = surface.transmission
                    request.lobes.front = IsRich ? surface.baseColor * mix(1 - through.w, surface.roughness, surface.metallic) : surface.baseColor
                    request.lobes.back  = IsRich ? through.xyz * (through.w * (1 - surface.metallic)) : splat3(0)
                    if isFirst
                    {
                        light = .firstBounce(ray, path, ref hit, ref surface, direction, ref request)
                    }
                    else
                    {
                        // The atlas of the probes has the irradiance of the emitters. A later leg samples them instead, since what it
                        // sees of them changes within a cell in narrow places.
                        light.direct   = surface.emission
                        request.wanted = scene.frame().counts.x != 0 ? LitMesh | LitMeshBack : LitFront
                        if surface.irradiance.w > 0
                        {
                            light.indirect = request.lobes.front * (surface.irradiance.xyz / Pi)
                            request.wanted &= ~LitFront
                        }
                    }
                }

                if isFirst and .push.hits != 0
                {
                    // The panes of the first leg filter all that it brings back.
                    if request.wanted != 0 or scene.frame().counts.y != 0
                    {
                        request.lobes.front *= path.pane
                        request.lobes.back  *= path.pane
                        .leave(ref request, ray.base | (ray.isFixed ? HitFixed : 0), random.state)
                    }

                    random.state = pcg(random.state)
                }
                else
                {
                    let received = .received(ref request, random)
                    light.direct   += received.direct
                    light.indirect += received.indirect
                }
            }
        }

        if not isFirst
        {
            if leg == LegBehind
            {
                .storeSheet(path, tint * (light.direct + light.indirect))
            }

            tint           *= leg == LegMirror ? path.mirror : path.through
            light.direct   *= tint
            light.indirect *= tint
        }

        path.emission += light.direct
        path.bounced  += light.indirect
        return true
    }

    // Traces a ray, and stores what it brings back.
    mtd traceRay(ray: *const ProbeRay)
    {
        // A trace that starts exactly on a wall leaves that wall out. Start the rays of a placement behind their origin, so that they
        // also find a surface at the probe itself.
        let spacing   = .field.cascade(ray.probe / .field.storage().w).spacing
        let contact   = ray.isPlacing ? 0.002 * spacing : 0.0_f32
        var random    = TraceRandom.of([ray.probe, ray.index], ray.counts.w, 0)
        var path      = ProbePath{distance: ProbeMissDistance, source: NoSheet, pane: splat3(1), legs: 1}
        var direction = .field.rayDirection(ray.probe, ray.index)
        for leg in IsRich ? 3_u32 : 1_u32
        {
            var start   = ray.origin - direction * contact
            var follows = (path.legs & (1_u32 << leg)) != 0
            if follows and leg != LegFirst
            {
                if leg == LegMirror
                {
                    direction = reflect(direction, path.normal)
                }
                else
                {
                    let u = random.next()
                    direction = cosineDirection(-path.normal, u, 2 * Pi * random.next())
                    follows   = Swag.vecDot(direction, path.geometric) < 0
                }

                start = traceOffset(path.position, path.geometric, direction)
            }

            if follows and not .follow(ray, ref path, leg, start, direction, contact, ref random)
            {
                break
            }
        }

        // The emission and the direct light are whole from the first update: only the bounces that the probes give grow as they
        // converge. The offset of a hit on a simplified geometry goes beside the result, for the maps of the distances alone, since the
        // place of a probe needs that geometry where it is.
        let scene     = .tracer.scene
        let frame     = scene.frame()
        let isContact = ray.isPlacing and path.distance == 0
        let light     = isContact ? splat3(0) : (path.emission + path.bounced) * path.pane
        var offset    = ray.isFixed or path.source.x == TraceNone ? 0.0_f32 : cast #bit (f32, scene.instance(path.source.x).info.z)

        // A probe across a thin partition can see the sky even when every surface in sight is indoors. Look once an update whether it
        // sees the visible side of the cell. What blocks the view farther away has no part in the interpolation. The studio is a fill
        // light: its light would change as the camera passes a partition.
        if not FactorsOnly and ray.index == ray.counts.y and
           (frame.counts.w & FramePanorama) != 0 and
           frame.environment.x > 0
        {
            let eye   = frame.cameraPosition.xyz - ray.origin
            let reach = Swag.vecLength(eye)
            if reach > SightStart and .tracer.isBlocked(ray.origin, eye / reach, Swag.min(reach - SightStart, 2.52 * spacing))
            {
                offset = -Swag.max(offset, 1e-10)
            }
        }

        let results = writableAt!{F32x4}(.push.rays)
        results[ray.base] = [light.x, light.y, light.z, path.distance]

        // Only a contact of a fixed ray needs the second texel, for the relocation. Its offset of zero also tells the irradiance to leave
        // the normal out of the samples of light.
        if not ray.isFixed or isContact
        {
            let direct = path.emission * path.pane
            results[ray.base + 1] = [offset, direct.x, direct.y, direct.z]
        }
    }

    // Returns a sample of an emitter from the probe itself, beside the fixed ray of the same index.
    mtd emitterSample(ray: *const ProbeRay)->U32x4
    {
        var random = TraceRandom.of([ray.probe, ray.index], ray.counts.w, 1)
        let mesh   = .tracer.scene.drawMesh(ray.origin, splat3(0), [ray.counts.x - ray.counts.y, ray.counts.y], ref random)
        var light  = mesh.light
        if Swag.vecAny(light > 0)
        {
            light *= .shareTo(mesh.start, mesh.direction, mesh.reach, NoSheet, true)
        }

        if Swag.vecAll(light == 0)
        {
            return [0, 0, 0, 0]
        }

        let words = cast #bit (U32x3, light)
        return [Swag.max(packedNormal(mesh.direction), 1), words.x, words.y, words.z]
    }
}

#[Swag.Shader.Compute(32)]
func traceProbes!{Mode: TraceMode}(push: ProbeTracePush)
{
    const IsRich = (Mode & .Plain) == .None
    var tracer = ProbeTracer!{Mode}.of(ref push)
    let passes = ProbePasses{tracer.field, push.rays}
    let rays   = tracer.field.constants().rays
    let listed = passes.listed()
    let at     = Swag.Shader.globalInvocationId()
    let isPart = push.isFixed != 0
    let slot   = at.y + (isPart ? listed.x : 0)
    if at.x >= (isPart ? rays.y : rays.x) or slot >= listed.x + listed.y
    {
        return
    }

    let probe    = passes.probeOf(slot)
    let grid     = tracer.field.gridOf(probe)
    let hasMesh  = IsRich and (Mode & .CoverageFactors) == .None and push.scene.frame().counts.x != 0
    let isDirect = hasMesh and tracer.field.constants().schedule.z != 0
    let isFixed  = at.x < rays.y
    tracer.unboundedSamples = isFixed ? 0 : push.unboundedSamples
    let ray      = ProbeRay{
        probe: probe,
        index: at.x,
        counts: rays,
        base: (passes.rayBase(slot) + at.x) * 2,
        origin: tracer.field.position(probe, grid),
        isFixed: isFixed,
        isPlacing: isFixed and not tracer.field.isPlacementCurrent(probe, grid),
        isMeshDirect: isDirect,
        hasEmitters: hasMesh and not isPart and not isDirect}
    if isFixed
    {
        writableAt!{U32x4}(push.rays)[ray.base + 1] = ray.hasEmitters ? tracer.emitterSample(ref ray) : cast(U32x4, [0, 0, 0, 0])
    }

    // A probe that has its place only needs its fixed rays to fill the cache.
    if not isFixed or ray.isPlacing or push.cache != 0
    {
        tracer.traceRay(ref ray)
    }
}

// Lights the hits that the trace has left, and adds what they send to the probes to their rays.
#[Swag.Shader.Compute(32)]
func lightProbeHits!{Mode: TraceMode}(push: ProbeTracePush)
{
    let slot = Swag.Shader.globalInvocationId().x
    let hits = bufferAt!{U32x4}(push.hits)
    if slot >= hits[0].w
    {
        return
    }

    let place   = hits[slot * 3 + 1]
    let facing  = hits[slot * 3 + 2]
    let scatter = hits[slot * 3 + 3]
    let first   = Swag.Shader.unpackHalf2x16(scatter.x)
    let middle  = Swag.Shader.unpackHalf2x16(scatter.y)
    let last    = Swag.Shader.unpackHalf2x16(scatter.z)
    let request = BounceRequest{
        position: cast #bit (F32x3, place.xyz),
        geometric: unpackedNormal(facing.x),
        normal: unpackedNormal(facing.y),
        lobes: {[first.x, first.y, middle.x], [middle.y, last.x, last.y]},
        sheet: facing.zw,
        wanted: scatter.w & 31}
    var random  = TraceRandom{scatter.w}
    var tracer  = ProbeTracer!{Mode}.of(ref push)
    tracer.unboundedSamples = (place.w & HitFixed) != 0 ? 0 : push.unboundedSamples
    let light   = tracer.received(ref request, ref random)
    let sum     = light.direct + light.indirect
    let base    = place.w & ~HitFixed
    let results = writableAt!{F32x4}(push.rays)
    results[base] += [sum.x, sum.y, sum.z, 0]
    if (place.w & HitFixed) == 0
    {
        results[base + 1] += [0, light.direct.x, light.direct.y, light.direct.z]
    }
}
