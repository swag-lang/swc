#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[traceTransparentVisibility]].
struct TransparentVisibilityPush
{
    scene:       TraceScene
    destination: Texels!{.Rgba32F}     // Two grids side by side, one for each receiver.
    reach:       f32
    low:         u32       // First cell of the blended surfaces, X in the low half,
    high:        u32       // and the one after the last.
    size:        U32x2     // Cells of a grid.
    frame:       u32
    flags:       u32     // [[VisibilityGuarded]] and [[VisibilityTemporal]].
}

const VisibilityGuarded  = 1_u32     // Simplified geometries are traced: see [[Tracer.guard]].
const VisibilityTemporal = 2_u32     // The filter keeps the light of the past frames.

enum TransparentVisibilityMode
{
    Diffuse     // No metallic blended receiver.
    Metallic    // A metallic receiver can reflect its surroundings.
    Emissive    // A metallic receiver can reflect emissive surfaces.
}

// The two blended surfaces that a pixel sees first.
private struct Receivers
{
    front:     TraceHit
    rear:      TraceHit
    opacity:   F32x2
    isOrdered: bool     // False when a dense stack needs one receiver drawn by its coverage.
}

// Of the rays that a receiver sends.
private struct RayDraw
{
    radial:    f32
    azimuth:   f32
    count:     u32
    isOrdered: bool
}

private func isSameReceiver(a, b: *const TraceHit)->bool => a.instance == b.instance and a.distance == b.distance

// Returns how far a reflection finds the emitters.
//
// Around the mirror direction, the usual footprint of a reflection grows at twice the slope of the facets. Find the emitters while
// that footprint fits the near field, and at most four times as far, even for a perfect mirror.
private func emitterReach(reach, roughness: f32)->f32 => reach / clamp(2 * roughness * roughness, 0.25_f32, 1.0_f32)

// Returns how many of the two rays the front receiver gets.
//
// Each layer that counts has one. A layer with less than half the weight of the other keeps its part of the second ray over the
// footprint of the filter.
private func frontRays(opacity: F32x2, jitter: f32)->u32
{
    let front = opacity.x
    let rear  = (1 - opacity.x) * opacity.y
    if jitter < 2 * Swag.min(front, rear) / Swag.max(front, rear)
    {
        return 1
    }

    return front > rear ? 2 : 0
}

impl Tracer
{
    // Returns the light that comes through the blended surfaces along a ray, one for an open one.
    //
    // The coverage of a few layers is exact. For deeper stacks, one threshold gives the same mean as independent draws, whatever
    // the order of the layers.
    private mtd visibility(origin, direction: F32x3, reach, threshold: f32)->f32
    {
        var hit: TraceHit
        return .reflectionVisibility!{false}(origin, direction, reach, reach, threshold, ref hit)
    }

    // Emissive reflections keep the nearest stochastically covered hit without
    // committing a partial blocker. The query then still visits each short
    // layer needed by the visibility product.
    private mtd reflectionVisibility!{FindEmitter: bool}(origin, direction: F32x3, reach, farthest, threshold: f32, hit: *TraceHit)->f32
    {
        const ExactLayers = 4_u32
        const Flags = FindEmitter ? Swag.Shader.RayFlags.None : Swag.Shader.RayFlags.FirstHit
        var query: Swag.Shader.RayQuery
        Swag.Shader.startRay(ref query, .scene.frame().top, Flags, 3, origin, Swag.min(reach, 1e-6), direction, farthest)
        var sampled = TraceHit.none(farthest)
        let ray = TraceRay.of(origin, direction)
        var result = 1.0_f32
        var layers: u32
        while Swag.Shader.nextCandidate(ref query)
        {
            if .isCandidateGuarded(ref query, direction)
            {
                continue
            }

            let flags = Swag.Shader.hitTableOffset(ref query, .Candidate) & (TopSimplified - 1)
            if (flags & MaterialAlpha) == 0
            {
                Swag.Shader.acceptCandidate(ref query)
                continue
            }

            let instance  = Swag.Shader.hitCustomIndex(ref query, .Candidate)
            let info      = .scene.instance(instance).info
            let primitive = .scene.primitive(info.x)
            let index     = primitive.y + Swag.Shader.hitPrimitive(ref query, .Candidate)
            let triangle  = .scene.triangle(index)
            let weights   = Swag.Shader.hitWeights(ref query, .Candidate)
            let coverage  = .scene.coverage(primitive.z, primitive.w, flags, triangle.xyz, weights)
            let isMasked  = (flags & MaterialMasked) != 0
            if coverage.x >= (isMasked ? coverage.y : 1.0_f32)
            {
                Swag.Shader.acceptCandidate(ref query)
                continue
            }

            if isMasked or coverage.x <= 0
            {
                continue
            }

            #static if FindEmitter
            {
                let distance = Swag.Shader.hitDistance(ref query, .Candidate)
                let closer   = distance < sampled.distance or (distance == sampled.distance and sampled.isAfter(instance, index))
                if closer and not .isBlendMissed(ref ray, info, coverage.x, triangle.w)
                {
                    sampled = {distance, instance, index, weights}
                }

                if distance > reach
                {
                    continue
                }
            }

            result *= 1 - coverage.x
            layers += 1
            #static if not FindEmitter
            {
                if layers > ExactLayers and result <= threshold
                {
                    Swag.Shader.stopRay(ref query)
                    return 0
                }
            }
        }

        let solid = Swag.Shader.hitKind(ref query, .Committed) == .Triangle
        #static if FindEmitter
        {
            var solidDistance = farthest
            if solid
            {
                solidDistance = Swag.Shader.hitDistance(ref query, .Committed)
                if solidDistance <= sampled.distance
                {
                    let instance = Swag.Shader.hitCustomIndex(ref query, .Committed)
                    let first    = .scene.primitive(.scene.instance(instance).info.x).y
                    sampled      = {solidDistance, instance, first + Swag.Shader.hitPrimitive(ref query, .Committed),
                                    Swag.Shader.hitWeights(ref query, .Committed)}
                }
            }

            deref hit = sampled
            if solid and solidDistance <= reach
            {
                return 0
            }

            return layers <= ExactLayers ? result : (result > threshold ? 1 : 0)
        }

        return solid ? 0 : (layers <= ExactLayers ? result : 1)
    }

    // Tells whether a hit comes before another, by its distance and then by the name of its placement.
    private mtd const isReceiverBefore(candidate, other: *const TraceHit, seed: u32)->bool
    {
        if not other.isFound() or candidate.distance != other.distance
        {
            return not other.isFound() or candidate.distance < other.distance
        }

        let name = .scene.instance(other.instance).info.y
        return seed != name ? seed < name : candidate.triangle < other.triangle
    }

    // Returns the two lit blended surfaces that a ray meets first.
    //
    // The coverage still tells whether a surface is there, but no random number exchanges the two receivers.
    private mtd receivers(ray: *const TraceRay, farthest: f32)->Receivers
    {
        var result = Receivers{front: TraceHit.none(farthest), rear: TraceHit.none(farthest), isOrdered: true}
        var third  = farthest
        var drawn  = result.front
        var isLit  = false
        var query: Swag.Shader.RayQuery
        Swag.Shader.startRay(ref query, .scene.frame().top, .None, 3, ray.origin, 1e-6, ray.direction, farthest)
        while Swag.Shader.nextCandidate(ref query)
        {
            // A hit past both choices can bound the ray, even that of a clear film.
            let distance = Swag.Shader.hitDistance(ref query, .Candidate)
            let flags    = Swag.Shader.hitTableOffset(ref query, .Candidate) & (TopSimplified - 1)
            if distance > Swag.max(third, drawn.distance) or (flags & MaterialAlpha) == 0
            {
                Swag.Shader.acceptCandidate(ref query)
                continue
            }

            let instance  = Swag.Shader.hitCustomIndex(ref query, .Candidate)
            let info      = .scene.instance(instance).info
            let primitive = .scene.primitive(info.x)
            let index     = primitive.y + Swag.Shader.hitPrimitive(ref query, .Candidate)
            let weights   = Swag.Shader.hitWeights(ref query, .Candidate)
            let triangle  = .scene.triangle(index)
            if (flags & MaterialDoubleSided) == 0 and Swag.vecDot(.candidateNormal(triangle), Swag.Shader.hitObjectDirection(ref query, .Candidate)) >= 0
            {
                continue
            }

            let coverage = .scene.coverage(primitive.z, primitive.w, flags, triangle.xyz, weights)
            if (flags & MaterialMasked) != 0
            {
                if coverage.x >= coverage.y
                {
                    Swag.Shader.acceptCandidate(ref query)
                }

                continue
            }

            if coverage.x <= 0
            {
                continue
            }

            let hit     = TraceHit{distance, instance, index, weights}
            let isShown = (flags & MaterialUnlit) == 0
            if .isReceiverBefore(ref hit, ref drawn, info.y) and not .isBlendMissed(ray, info, coverage.x, triangle.w)
            {
                drawn = hit
                isLit = isShown
            }

            if isShown and
               not isSameReceiver(ref hit, ref result.front) and
               not isSameReceiver(ref hit, ref result.rear)
            {
                let opacity = Swag.min(coverage.x, 1)
                if .isReceiverBefore(ref hit, ref result.front, info.y)
                {
                    third          = result.rear.distance
                    result.rear    = result.front
                    result.front   = hit
                    result.opacity = [opacity, result.opacity.x]
                }
                else if .isReceiverBefore(ref hit, ref result.rear, info.y)
                {
                    third            = result.rear.distance
                    result.rear      = hit
                    result.opacity.y = opacity
                }
                else
                {
                    third = Swag.min(third, distance)
                }
            }

            if coverage.x >= 1 or distance == Swag.max(third, drawn.distance)
            {
                Swag.Shader.acceptCandidate(ref query)
            }
        }

        var limit = farthest
        if Swag.Shader.hitKind(ref query, .Committed) == .Triangle
        {
            limit = Swag.Shader.hitDistance(ref query, .Committed)
        }

        // The first two may have very little of the light in a thick stack of faint films. Draw one receiver by its coverage there,
        // so that the layers after them count too.
        if third < farthest and third <= limit
        {
            result.isOrdered     = false
            result.front         = drawn
            result.rear.instance = TraceNone
            if not isLit
            {
                result.front.instance = TraceNone
            }
        }

        if result.front.distance > limit
        {
            result.front.instance = TraceNone
        }

        if result.rear.distance > limit
        {
            result.rear.instance = TraceNone
        }

        return result
    }

    // Returns reflected emitter light and its coverage in W.
    //
    // The short visibility ray already accounts for a nearby emitter's opacity.
    // A farther emitter replaces its share of the open reflection.
    private mtd reflectedEmission(hit: TraceHit, direction: F32x3, reach, farthest: f32, visibility: *f32)->F32x4
    {
        if not hit.isFound()
        {
            return splat4(0)
        }

        let material = .scene.primitive(.scene.instance(hit.instance).info.x).z
        if Swag.vecAll(.scene.material(material).emission.xyz <= 0)
        {
            return splat4(0)
        }

        let emitted = .scene.surface!{.None}(hit, direction).emission
        if Swag.vecAll(emitted <= 0)
        {
            return splat4(0)
        }

        var coverage = 1.0_f32
        if hit.distance > reach
        {
            coverage         = 1 - smoothstep(Swag.max(reach, 0.75 * farthest), farthest, hit.distance)
            deref visibility -= coverage
        }

        let light = emitted * coverage
        return [light.x, light.y, light.z, coverage]
    }

    // Returns the visibility of the reflections of a metal, with the bits of their light and of their count in Y.
    private mtd reflected!{Visibility: TransparentVisibilityMode}(surface: *const TraceSurface, toCamera: F32x3, reach: f32, draw: RayDraw, random: *TraceRandom)->F32x2
    {
        let tangent     = TangentFrame.of(surface.normal)
        let localCamera = tangent.toLocal(toCamera)
        if localCamera.z <= 0
        {
            return [1, 0]
        }

        // A dense stack keeps the reach of the near field for its drawn receiver.
        let alpha    = Swag.max(surface.roughness * surface.roughness, 1e-4)
        let radial = draw.count == 2 ? 0.5 * draw.radial : draw.radial
        var emission: F32x4
        var sum:      f32
        var count:    f32
        for i in draw.count
        {
            let step      = 0.5 * cast(f32, i)
            let at: F32x2 = [radial + step, fraction(draw.azimuth / (2 * Pi) + step)]
            let direction = reflect(-toCamera, tangent.toWorld(sampleVisibleNormal(localCamera, alpha, at)))
            if Swag.vecDot(direction, surface.geometric) <= 0 or Swag.vecDot(direction, surface.normal) <= 0
            {
                continue
            }

            let start = traceOffset(surface.position, surface.geometric, direction)
            var open: f32
            #static if Visibility == .Emissive
            {
                let farthest = draw.isOrdered ? emitterReach(reach, surface.roughness) : reach
                var hit: TraceHit
                open = .reflectionVisibility!{true}(start, direction, reach, farthest, random.next(), ref hit)
                emission += .reflectedEmission(hit, direction, reach, farthest, ref open)
            }
            else
            {
                open = .visibility(start, direction, reach, random.next())
            }

            sum   += open
            count += 1
        }

        // A sampled far emitter can cover more than this ray's exact short visibility.
        // Subtract its share across the whole sample before bounding the result.
        #static if Visibility == .Emissive
        {
            sum = Swag.max(sum, 0)
        }

        let bits = packTransparentEmission(emission / Swag.max(count, 1)) | (cast(u32, count) << 24)
        return [count > 0 ? sum / count : 1.0_f32, cast #bit (f32, bits)]
    }

    // Returns the visibility of a receiver, its depth, the name of its placement and a guide of its light.
    //
    // A reflection stores its visibility as -(1 + visibility). The guide holds the bits of the light of a reflection, or of the
    // mean direction that is blocked, then the count of the rays.
    private mtd measure!{Visibility: TransparentVisibilityMode}(hit: TraceHit, origin, direction: F32x3, push: *const TransparentVisibilityPush, draw: RayDraw, random: *TraceRandom)->F32x4
    {
        if not hit.isFound()
        {
            return [1, 0, 0, 0]
        }

        let position   = origin + direction * hit.distance
        let depth      = .scene.frame().viewDepth(position)
        let isTemporal = (push.flags & VisibilityTemporal) != 0
        let guarded    = (push.flags & VisibilityGuarded) != 0 ? 1.0_f32 : 0.0_f32
        let record     = .scene.instance(hit.instance)
        let toObject   = record.toObject
        var normal     = toObject.normal(.candidateNormal(.scene.triangle(hit.triangle)))
        let isBack     = Swag.vecDot(normal, direction) > 0
        let name       = isTemporal ? .scene.placementName(hit.instance, isBack) : cast(f32, hit.instance)
        #static if Visibility != .Diffuse
        {
            let material = .scene.primitive(record.info.x).z
            if .scene.material(material).surface.x >= 1
            {
                var surface = .scene.surface!{.None}(hit, direction)
                if surface.metallic >= 1
                {
                    .guard = [surface.geometric.x, surface.geometric.y, surface.geometric.z, guarded]
                    surface.position = position
                    let result = .reflected!{Visibility}(ref surface, -direction, push.reach, draw, random)
                    return [-1 - result.x, depth, name, result.y]
                }
            }
        }

        // Keep a receiver without a ray in the guides of depth and placement.
        if draw.count == 0
        {
            return [1, depth, name, 0]
        }

        if isBack
        {
            normal = -normal
        }

        .guard = [normal.x, normal.y, normal.z, guarded]
        let start      = traceOffset(position, normal, normal)
        let radial     = draw.count == 2 ? 0.5 * draw.radial : draw.radial
        // Keep both samples on one traversal path through the driver compiler.
        var visibility: f32
        var blocked: F32x3
        for rayIndex in draw.count
        {
            let at = rayIndex ? radial + 0.5 : radial
            let angle = rayIndex ? draw.azimuth + Pi : draw.azimuth
            let sampleDirection = cosineDirection(normal, at, angle)
            let open = .visibility(start, sampleDirection, push.reach, random.next())
            let occlusion = sampleDirection * (1 - open)
            if rayIndex
            {
                blocked    = (blocked + occlusion) * 0.5
                visibility = 0.5 * (visibility + open)
            }
            else
            {
                blocked    = occlusion
                visibility = open
            }
        }

        if not isTemporal
        {
            blocked = splat3(0)
        }

        // The count is in the high byte, and keeps these bits a finite number.
        let guide = Swag.Shader.packSnorm4x8([blocked.x, blocked.y, blocked.z, cast(f32, draw.count) / 127])
        return [visibility, depth, name, cast #bit (f32, guide)]
    }
}

// Traces the visibility of the near field for the two blended surfaces that each cell sees first.
//
// One ray of the camera finds them. Two short rays then go to the layers that count more. A metal takes its reflection in place of the
// diffuse directions.
#[Swag.Shader.Compute(8, 8)]
func traceTransparentVisibility!{Mode: TraceMode, Visibility: TransparentVisibilityMode}(push: TransparentVisibilityPush)
{
    let cell = Swag.Shader.globalInvocationId().xy
    if Swag.vecAny(cell >= push.size)
    {
        return
    }

    let low:   U32x2 = [push.low & 0xFFFF, push.low >> 16]
    let high:  U32x2 = [push.high & 0xFFFF, push.high >> 16]
    var first: F32x4 = [1, 0, 0, 0]
    var second       = first
    if Swag.vecAll(cell >= low) and Swag.vecAll(cell < high)
    {
        let frame     = push.scene.frame()
        let size      = cast(F32x2, push.size)
        let at        = cast(F32x2, cell) + 0.5
        let origin    = frame.unproject(at, size, -1)
        let direction = frame.rayDirection(at, size, origin)
        let ray       = TraceRay.of(origin, direction)
        var tracer    = Tracer!{Mode}{scene: push.scene}
        let seen      = tracer.receivers(ref ray, 1e27)
        var random    = TraceRandom.of(cell, push.frame, 53)
        let azimuth   = 2 * Pi * random.next()
        let radial    = random.next()
        var rays      = 2_u32
        let rearFound = seen.rear.isFound()
        if rearFound
        {
            // Each group of two by two cells has one threshold for each quarter.
            var shared  = TraceRandom.of(cell >> 1, push.frame, 67)
            let parity  = cell & 1
            let stratum = 2 * (parity.x ^ parity.y) + parity.y
            rays = frontRays(seen.opacity, fraction(shared.next() + 0.25 * cast(f32, stratum)))
        }

        // Visit the front first so the two receivers consume the same random draws in order.
        let receivers = rearFound ? 2_u32 : 1_u32
        for receiver in receivers
        {
            let hit = receiver ? seen.rear : seen.front
            let draw = RayDraw{radial: receiver ? fraction(radial + 0.5) : radial,
                               azimuth: receiver ? azimuth + Pi : azimuth,
                               count: receiver ? 2 - rays : rays, isOrdered: seen.isOrdered}
            let measured = tracer.measure!{Visibility}(hit, origin, direction, ref push, draw, ref random)
            if receiver
            {
                second = measured
            }
            else
            {
                first = measured
            }
        }
    }

    let destination = push.destination.image()
    Swag.Shader.store(destination, cast(S32x2, cell), first)
    Swag.Shader.store(destination, [cast(s32, cell.x + push.size.x), cast(s32, cell.y)], second)
}
