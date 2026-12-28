#global internal
#global namespace Shading

// The push constants of [[traceGlassReflections]].
struct GlassTracePush
{
    scene:        TraceScene
    destination:  Texels!{.Rgba16F}
    reach:        f32
    maxRoughness: f32
    high:         u32       // End of the rays that the glass covers, X in the low half.
    size:         U32x2     // Of the whole grid.
    probeVolume:  u32       // Zero for none.
    low:          u32       // Their start. The image starts at the workgroup that holds it.
    lamps:        ConstElements!{F32x4}     // The hierarchy of the lights with a place, zero for none.
    frame:        u32
    view:         ConstElements!{ScreenView}
    motion:       Texels!{.Rgba32F}     // The image of the motion and of the name of the reflected surface, zero for none.
}

private struct PendingLamps
{
    node:  u32
    bound: f32
}

private const LampVisits  = 24_u32
private const LampPending = 8_u32

// A mirror takes a single ray. A wider lobe draws one, and tells the filters what it reflects.
private const GlossyRoughness = 0.1_f32

// The hierarchy of the lights with a place: the place of its list, then three texels for each node.
//
// They are its box, with the bits of the first child or of the first light in the first W and of the number of lights in the other
// one, zero for an inner node, then the largest radiance of its lights and the largest square of their ranges.
private struct LampTree
{
    texels: [*] const F32x4
}

impl LampTree
{
    // Returns a bound of what the lights of a node can send to a point.
    //
    // The distance is that to the nearest place that a light of the node can have. The range, the cone and the cosine only reduce it.
    mtd const bound(node: u32, position: F32x3)->f32
    {
        let at     = 1 + 3 * node
        let offset = position - clamp(position, .texels[at].xyz, .texels[at + 1].xyz)
        let square = Swag.vecDot(offset, offset)
        let limits = .texels[at + 2].xy
        return square <= limits.y ? limits.x / Swag.max(square, 1e-12) : 0
    }
}

// The two lights with a place that send the most to a surface, among those that a bounded search meets.
private struct NearLamps
{
    samples: [2] LightSample
    count:   u32
}

private func nearLamps(push: *const GlassTracePush, surface: *const TraceSurface)->NearLamps
{
    var result: NearLamps
    if not push.lamps.exists()
    {
        return result
    }

    let tree       = LampTree{push.lamps.items()}
    let list       = cast #bit (u32, tree.texels[0].x)
    let directions = push.scene.frame().counts.z
    let position   = surface.position
    var pending: [LampPending] PendingLamps
    var waiting    = 1_u32
    var best       = 0.0_f32
    var next       = 0.0_f32
    pending[0] = {0, tree.bound(0, position)}
    for _ in LampVisits
    {
        if waiting == 0
        {
            break
        }

        waiting -= 1
        let node = pending[waiting]
        if node.bound <= next
        {
            continue
        }

        let first = cast #bit (u32, tree.texels[1 + 3 * node.node].w)
        let count = cast #bit (u32, tree.texels[2 + 3 * node.node].w)
        if count == 0
        {
            let left    = tree.bound(first, position)
            let right   = tree.bound(first + 1, position)
            let isLeft  = left >= right
            let isRight = left < right
            if Swag.min(left, right) > next and waiting + 1 < LampPending
            {
                pending[waiting] = {isRight ? first : first + 1, isRight ? left : right}
                waiting += 1
            }

            if Swag.max(left, right) > next
            {
                pending[waiting] = {isLeft ? first : first + 1, isLeft ? left : right}
                waiting += 1
            }

            continue
        }

        for i in Swag.min(count, 4)
        {
            let index = directions + cast #bit (u32, tree.texels[list + first + i].x)
            let light = push.scene.lamp!{false}(index, position)
            let score = (light.radiance.x + light.radiance.y + light.radiance.z) * Swag.max(Swag.vecDot(surface.normal, light.direction), 0)
            if score > best
            {
                if best > 0
                {
                    result.samples[1] = result.samples[0]
                }

                next = best
                best = score
                result.samples[0] = light
            }
            else if score > next
            {
                next = score
                result.samples[1] = light
            }
        }
    }

    result.count = next > 0 ? 2_u32 : best > 0 ? 1_u32 : 0_u32
    return result
}

// What a texel of the glass reflects, and how it moves for the filters.
private struct GlassSample
{
    light:  F32x4     // Then the depth of the glass, negative for a wide lobe.
    motion: F32x4     // In texels, then the previous depth of the glass, and the name of the glass and of what it reflects.
}

// Returns the motion of what a glass reflects, `image` being its place behind the glass, or a direction.
private func reflectedMotion(push: *const GlassTracePush, receiver: *const TraceSurface, image: F32x4, name: f32, target: u32)->F32x4
{
    if name <= 0
    {
        return splat4(0)
    }

    let view  = screenView(push.view)
    let p     = receiver.position
    let glass = transform(view.previousViewProjection, [p.x, p.y, p.z, 1])
    let now   = transform(view.viewProjection, image)
    let old   = transform(view.previousViewProjection, image)
    if Swag.min(Swag.min(now.w, old.w), glass.w) <= 0
    {
        return splat4(0)
    }

    // Keep the 24 bits of the name of the glass, and put a print of what it reflects in the upper seven. The exponents from 2 to 253
    // are those of finite numbers.
    let motion = (old.xy / old.w + view.jitter.zw - now.xy / now.w) * 0.5 * cast(F32x2, push.size)
    let mark   = target == TraceNone ? 1_u32 : 2 + cast(u32, Swag.abs(push.scene.placementName(target, false))) % 125
    return [motion.x, motion.y, encodeGuideDepth(glass.w), cast #bit (f32, (mark << 24) | cast(u32, name))]
}

// Returns where a mirror shows a point.
private func imageBehind(receiver: *const TraceSurface, position: F32x3)->F32x4
{
    let point = position - receiver.normal * (2 * Swag.vecDot(position - receiver.position, receiver.normal))
    return [point.x, point.y, point.z, 1]
}

private struct FilmLight
{
    radiance: F32x3
    through:  F32x3     // What the panes and the layers let through.
}

impl Tracer
{
    // Tells whether a layer is in front of what the ray has hit, which can be the last layer itself.
    private mtd const isFilmSeen(film: *const TraceFilm, target: *const TraceHit, isTail: bool)->bool
    {
        return film.hit.isFound() and (film.hit.distance < target.distance or isTail and film.hit.distance == target.distance)
    }

    // Returns the light of the layers in front of what a ray has hit.
    //
    // Each one has the tint of the panes before it. What is behind goes through every pane, and through what each layer leaves open.
    private mtd const filmLight(target: *const TraceHit, isTail: bool, direction: F32x3)->FilmLight
    {
        if not .isFilmSeen(ref .films.first, target, isTail)
        {
            return {splat3(0), .panesTransmission(target.distance, direction)}
        }

        let tint       = .pane.isFound() and .pane.distance < target.distance ? .sheetTransmission(.pane, direction) : splat3(1)
        let secondTint = .secondPane.isFound() and .secondPane.distance < target.distance ? .sheetTransmission(.secondPane, direction) : splat3(1)
        var open       = 1.0_f32
        var result: FilmLight
        for i in 2_u32
        {
            let film = i == 0 ? .films.first : .films.second
            if not .isFilmSeen(ref film, target, isTail)
            {
                break
            }

            let color = .scene.surface!{.None}(film.hit, direction).baseColor
            let front = (.pane.distance < film.hit.distance ? tint : splat3(1)) * (.secondPane.distance < film.hit.distance ? secondTint : splat3(1))
            result.radiance += color * front * (open * film.opacity)
            open *= 1 - film.opacity
        }

        result.through = tint * secondTint * open
        return result
    }
}

// Returns what the first glass on the ray of a texel reflects.
private func traceGlass!{Mode: TraceMode}(push: *const GlassTracePush, cell: U32x2)->GlassSample
{
    let frame     = push.scene.frame()
    let at        = cast(F32x2, cell) + 0.5
    let size      = cast(F32x2, push.size)
    let origin    = frame.unproject(at, size, -1)
    let direction = normalize(frame.unproject(at, size, 1) - origin)
    var tracer    = Tracer!{Mode}{scene: push.scene}
    tracer.films.isReceiver = true
    let glass = tracer.closest(origin, direction, 1e27)
    tracer.films.isReceiver = false
    if not glass.isFound()
    {
        return {}
    }

    let receiver = push.scene.surface!{.None}(glass, direction)
    let flags    = push.scene.materialFlags(receiver.material)
    if (flags & MaterialSpecularTransmission) == 0 or
       receiver.roughness > push.maxRoughness or
       not receiver.isFront and
       (flags & MaterialDoubleSided) == 0
    {
        return {}
    }

    let isGlossy    = receiver.roughness > GlossyRoughness
    let isMoving    = isGlossy and push.motion.exists()
    let name        = isMoving ? push.scene.placementName(glass.instance, not receiver.isFront) : 0.0_f32
    let depth       = encodeGuideDepth(frame.viewDepth(receiver.position))
    let p           = receiver.position
    let miss: F32x4 = isGlossy ? cast(F32x4, [-1, 0, 0, -depth]) : splat4(0)
    var half        = receiver.normal
    if isGlossy
    {
        // The four texels that the glass reads later cover other parts of the lobe, and the frames turn them.
        let phase   = cast(U32x2, [push.frame, push.frame >> 1])
        let part    = cast(F32x2, (cell ^ phase) & 1)
        let point   = (part + sampleNoise(cast(S32x2, cell), push.frame, 11)) * 0.5
        let tangent = TangentFrame.of(receiver.normal)
        half = tangent.toWorld(sampleVisibleNormal(tangent.toLocal(-direction), receiver.roughness * receiver.roughness, point))
    }

    let reflected = reflect(direction, half)
    if Swag.vecDot(reflected, receiver.geometric) <= 0
    {
        return {miss, reflectedMotion(push, ref receiver, [p.x, p.y, p.z, 1], name, TraceNone)}
    }

    let normal = receiver.geometric
    let start  = traceOffset(p, normal, reflected)
    tracer.guard = [normal.x, normal.y, normal.z, 1]
    tracer.beginPanes(push.reach)
    tracer.beginFilms(push.reach)
    var target = tracer.closest(start, reflected, push.reach)
    tracer.isThroughPanes = false
    let isTail = tracer.films.tail.distance < target.distance
    if isTail
    {
        target = tracer.films.tail
    }

    // Leave out what needs more panes than two, a glass behind the glass, and a sky without anything in front.
    let hasFilm = tracer.isFilmSeen(ref tracer.films.first, ref target, isTail)
    var isLost  = tracer.films.nextPane < target.distance
    if target.isFound()
    {
        let primitive = push.scene.instance(target.instance).info.x
        isLost = isLost or (push.scene.materialFlags(push.scene.primitive(primitive).z) & MaterialSpecularTransmission) != 0
    }
    else
    {
        isLost = isLost or not tracer.pane.isFound() and not hasFilm
    }

    if isLost
    {
        return {miss, reflectedMotion(push, ref receiver, [p.x, p.y, p.z, 1], name, TraceNone)}
    }

    // The rays to the lights use the memory of the panes again, once the layers are blended.
    let film = tracer.filmLight(ref target, isTail, reflected)
    var result: GlassSample
    if isMoving and hasFilm and not push.scene.isDeforming(tracer.films.first.hit.instance)
    {
        let first = tracer.films.first.hit
        result.motion = reflectedMotion(push, ref receiver, imageBehind(ref receiver, start + reflected * first.distance), name, first.instance)
    }

    var radiance: F32x3
    if not target.isFound()
    {
        if isMoving and not hasFilm
        {
            let image = reflect(reflected, receiver.normal)
            result.motion = reflectedMotion(push, ref receiver, [image.x, image.y, image.z, 0], name, TraceNone)
        }

        radiance = push.scene.surroundings(reflected)
    }
    else
    {
        let surface = push.scene.surface!{.None}(target, reflected)
        if isMoving and not hasFilm and not push.scene.isDeforming(target.instance)
        {
            // Project the image behind the glass. It does not move as the pane does, even when nothing changes at its center.
            result.motion = reflectedMotion(push, ref receiver, imageBehind(ref receiver, surface.position), name, target.instance)
        }

        let isShaded = surface.isFront or (push.scene.materialFlags(surface.material) & MaterialDoubleSided) != 0
        if isShaded and surface.isUnlit
        {
            radiance = surface.baseColor
        }
        else if isShaded
        {
            let near       = nearLamps(push, ref surface)
            let directions = frame.counts.z
            let back       = -reflected
            tracer.guard = [surface.geometric.x, surface.geometric.y, surface.geometric.z, 1]
            var visibility: LampVisibility
            for i in directions + near.count
            {
                let light = i < directions ? push.scene.lamp!{false}(i, surface.position) : near.samples[i - directions]
                radiance += tracer.shadowedLight(ref surface, back, light, ref visibility)
            }

            radiance += push.scene.indirectLight(ref surface, back, push.probeVolume)
        }
    }

    let light = clamp(film.radiance + radiance * film.through, splat3(0), splat3(ReflectionHalfMax))
    result.light = [light.x, light.y, light.z, isGlossy ? -depth : depth]
    return result
}

// Traces what the first transmitting surface of each texel reflects.
//
// The grid that every glass shares bounds the number of rays, whatever the size and the overlap of the draws.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func traceGlassReflections!{Mode: TraceMode}(push: GlassTracePush)
{
    let local       = Swag.Gpu.globalInvocationId().xy
    let low:  U32x2 = [push.low & 0xFFFF, push.low >> 16]
    let high: U32x2 = [push.high & 0xFFFF, push.high >> 16]
    let cell        = (low & ~7_u32) + local
    if Swag.vecAny(cell >= push.size)
    {
        return
    }

    var result: GlassSample
    if Swag.vecAll(cell >= low) and Swag.vecAll(cell < high)
    {
        result = traceGlass!{Mode}(ref push, cell)
    }

    Swag.Gpu.store(push.destination.image(), cast(S32x2, local), result.light)
    if push.motion.exists()
    {
        Swag.Gpu.store(push.motion.image(), cast(S32x2, local), result.motion)
    }
}
