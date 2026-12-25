#global internal
#global namespace Shading

// How the rays of a shader go through the scene. The values of a frame never change a shader, only its variant.
#[Swag.EnumFlags]
enum TraceMode: u32
{
    None    = 0x00
    Top     = 0x01     // The device can have an acceleration structure of the scene, and the frame tells whether it has.
    TopOnly = 0x02     // Every ray goes through that structure.
    Panes   = 0x04     // Rays go through a clear thin pane, and remember it.
    Shells  = 0x08     // A closed glass is one thin shell, and rays go through two panes.
}

// A ray that goes on past this cosine between its surface and a face takes the face for that surface.
private const GuardParallel = 0.5_f32

// One sibling waits on each level, up to the depth of the deepest hierarchy.
private const TraceStack = 40_u32

// The offset of an instance in the table of shaders, which a query leaves free, holds the flags of its material, and this bit for
// a simplified geometry.
private const TopSimplified = 0x800000_u32

// A ray, with what its walk through the boxes needs.
struct TraceRay
{
    origin:     F32x3
    direction:  F32x3
    inverse:    F32x3
    isParallel: U32x3
}

impl TraceRay
{
    func of(origin, direction: F32x3)->TraceRay
    {
        let isParallel = direction == 0
        return {origin, direction, 1 / Swag.vecSelect(isParallel, splat3(1), direction), isParallel}
    }

    // Tells whether the ray meets a box before `reach`.
    //
    // A parallel ray on the boundary of a slab stays inside it. A large substitute inverse alone would give the ray an exit
    // distance of zero, losing hits on the far face of a box.
    mtd const meets(low, high: F32x3, reach: f32)->bool
    {
        let a    = (low - .origin) * .inverse
        let b    = (high - .origin) * .inverse
        var near = Swag.min(a, b)
        var far  = Swag.max(a, b)
        if Swag.vecAny(.isParallel)
        {
            let isInside = Swag.min(.origin - low, high - .origin) >= 0
            near = Swag.vecSelect(.isParallel, splat3(0), near)
            far  = Swag.vecSelect(.isParallel, Swag.vecSelect(isInside, splat3(reach), splat3(-1)), far)
        }

        // An inverted box is the empty hierarchy of a primitive or world.
        let first = Swag.max(Swag.max(near.x, near.y), Swag.max(near.z, 0))
        let last  = Swag.min(Swag.min(far.x, far.y), Swag.min(far.z, reach))
        return first <= last and Swag.vecAll(low <= high)
    }

    // Returns which child of a node to visit first.
    //
    // The builder splits the centers from low to high. Take the longest axis of the box for the one of its split, which visits the
    // likely nearer child first without reading both.
    mtd const firstChild(extent: F32x3)->u32
    {
        let d = extent.y > extent.x and extent.y >= extent.z ? .direction.y :
                extent.z > extent.x and extent.z > extent.y ? .direction.z : .direction.x
        return d < 0 ? 1_u32 : 0_u32
    }
}

// What traces the rays of a shader.
struct Tracer!{Mode: TraceMode}
{
    scene:          TraceScene
    guard:          F32x4     // Normal of the surface of the image that the ray leaves, with one in W, or zeros.
    isThroughPanes: bool
    pane:           TraceHit     // The nearest clear pane, beside the opaque hit,
    secondPane:     TraceHit     // and the next one, with shells.
}

// Puts the nearer of two hits first.
private func sortHits(nearest, candidate: *TraceHit)
{
    if candidate.distance < nearest.distance or
       candidate.distance == nearest.distance and
       nearest.isAfter(candidate.instance, candidate.triangle)
    {
        let previous = deref nearest
        deref nearest   = deref candidate
        deref candidate = previous
    }
}

impl Tracer
{
    // Starts to remember the panes of a ray.
    mtd beginPanes(reach: f32)
    {
        .pane           = TraceHit.none(reach)
        .secondPane     = .pane
        .isThroughPanes = true
    }

    private mtd rememberPane(hit: TraceHit)
    {
        var candidate = hit
        sortHits(ref .pane, ref candidate)
        if (Mode & .Shells) == .None or
           not candidate.isFound() or
           candidate.instance == .pane.instance and
           candidate.distance == .pane.distance
        {
            return
        }

        // The approximation of a shell already includes its exit. A separate pane in the same thin mesh, however, still contributes
        // its own transmission.
        if candidate.instance == .pane.instance
        {
            let primitive = .scene.instance(candidate.instance).info.x
            if (.scene.materialFlags(.scene.primitive(primitive).z) & MaterialShell) != 0
            {
                return
            }
        }

        sortHits(ref .secondPane, ref candidate)
    }

    private const PaneFlags: u32 = (Mode & .Shells) != .None ? MaterialThinGlass | MaterialShell : MaterialThinGlass

    // Tells whether a ray goes on past a hit on a face of object normal `normal`, `height` above the plane of the surface that it
    // leaves.
    //
    // A streamed primitive is traced through a simplified level, whose surface may lie as far as `offset` from the surface that the
    // raster frame draws. A hit closer than that to the surface of the ray, on a face nearly parallel to it, is its traced stand-in,
    // as a caster moves away from the light by the error of its level. Faces across the surface, such as a wall standing on a
    // floor, are kept, so that the guard does not open corners to light.
    private mtd const isGuarded(toObject: *const TraceRows, normal: F32x3, height, offset: f32)->bool
    {
        return height < offset and Swag.abs(Swag.vecDot(toObject.normal(normal), .guard.xyz)) > GuardParallel
    }

    // Tells whether a ray goes through a material without its whole coverage.
    //
    // A blend describes the coverage of a surface. Sample it independently at each triangle, so that the expected visibility is the
    // product of the uncovered fractions along the ray. The ray and the placed triangle give the sample, whatever the order of the
    // instances.
    private mtd const isUncovered(ray: *const TraceRay, info, primitive: U32x4, flags: u32, triangle: U32x4, weights: F32x2)->bool
    {
        let coverage = .scene.coverage(primitive.z, primitive.w, flags, triangle.xyz, weights)
        if (flags & MaterialMasked) != 0
        {
            return coverage.x < coverage.y
        }

        if coverage.x >= 1
        {
            return false
        }

        if coverage.x <= 0
        {
            return true
        }

        let o      = cast #bit (U32x3, ray.origin)
        let d      = cast #bit (U32x3, ray.direction)
        let start  = pcg(o.x + #wrap pcg(o.y + #wrap pcg(o.z)))
        let seed   = pcg(start + #wrap d.x + #wrap pcg(d.y + #wrap pcg(d.z)))
        let face   = pcg(info.x + #wrap pcg(triangle.w))
        var random = TraceRandom{seed + #wrap pcg(info.y + #wrap face)}
        return random.next() >= coverage.x
    }

    // Finds a hit nearer than `hit` among the triangles of an instance, and tells whether there is one.
    private mtd walkInstance!{IsAny: bool}(world: *const TraceRay, instance: u32, hit: *TraceHit)->bool
    {
        let record    = .scene.instance(instance)
        let info      = record.info
        let toObject  = record.toObject
        let primitive = .scene.primitive(info.x)
        let ray       = TraceRay.of(toObject.point(world.origin), toObject.direction(world.direction))
        let flags     = .scene.materialFlags(primitive.z)
        if IsAny and (flags & MaterialShadowless) != 0
        {
            return false
        }

        let hasAlpha = (flags & MaterialAlpha) != 0
        let isPane   = (Mode & .Panes) != .None and .isThroughPanes and (flags & PaneFlags) != 0
        let offset   = .guard.w > 0 ? cast #bit (f32, info.z) : 0.0_f32
        let nodes    = bufferAt!{TraceNode}(.scene.geometry.x)
        var isFound  = false
        var stack: [TraceStack] u32
        var count    = 0_u32
        var node     = primitive.x
        while node != TraceNone
        {
            let low   = nodes[node].low
            let high  = nodes[node].high
            let first = cast #bit (u32, low.w)
            let size  = cast #bit (u32, high.w)
            let isMet = ray.meets(low.xyz, high.xyz, hit.distance)
            if isMet and size == 0
            {
                let child = ray.firstChild(high.xyz - low.xyz)
                stack[count] = first + (1 - child)
                count        += 1
                node         = first + child
                continue
            }

            node = TraceNone
            if count > 0
            {
                count -= 1
                node  = stack[count]
            }

            if not isMet
            {
                continue
            }

            for i in first until first + size
            {
                let triangle = .scene.triangle(i)
                let a        = .scene.position(triangle.x)
                let e1       = .scene.position(triangle.y) - a
                let e2       = .scene.position(triangle.z) - a

                // Moller and Trumbore 1997, both faces.
                let p   = Swag.vecCross(ray.direction, e2)
                let det = Swag.vecDot(e1, p)

                // Shadow rays start at the receiver, opposite to a shadow map's view.
                if IsAny and (flags & MaterialFrontShadow) != 0 and det >= 0
                {
                    continue
                }

                // Compare cancellation against the products themselves. A uniform scale of the object multiplies both by its cube.
                if Swag.abs(det) <= 1.2e-7 * Swag.vecDot(Swag.abs(e1), Swag.abs(p))
                {
                    continue
                }

                let inverse = 1 / det
                let s       = ray.origin - a
                let u       = Swag.vecDot(s, p) * inverse
                if u < 0 or u > 1
                {
                    continue
                }

                let q = Swag.vecCross(s, e1)
                let v = Swag.vecDot(ray.direction, q) * inverse
                if v < 0 or u + v > 1
                {
                    continue
                }

                let t = Swag.vecDot(e2, q) * inverse
                if t <= 0 or t > hit.distance or t == hit.distance and not hit.isAfter(instance, i)
                {
                    continue
                }

                if offset > 0 and .isGuarded(ref toObject, Swag.vecCross(e1, e2), t * Swag.vecDot(world.direction, .guard.xyz), offset)
                {
                    continue
                }

                if hasAlpha and .isUncovered(world, info, primitive, flags, triangle, [u, v])
                {
                    continue
                }

                if isPane
                {
                    .rememberPane({t, instance, i, [u, v]})
                    continue
                }

                deref hit = {t, instance, i, [u, v]}
                isFound   = true
                if IsAny
                {
                    return true
                }
            }
        }

        return isFound
    }

    // Walks the instances of the scene.
    private mtd walk!{IsAny: bool}(ray: *const TraceRay, reach: f32)->TraceHit
    {
        let nodes = bufferAt!{TraceNode}(.scene.world.x)
        var hit   = TraceHit.none(reach)
        var stack: [TraceStack] u32
        var count = 0_u32
        var node  = 0_u32
        while node != TraceNone
        {
            let low   = nodes[node].low
            let high  = nodes[node].high
            let first = cast #bit (u32, low.w)
            let size  = cast #bit (u32, high.w)
            let isMet = ray.meets(low.xyz, high.xyz, hit.distance)
            if isMet and size == 0
            {
                let child = ray.firstChild(high.xyz - low.xyz)
                stack[count] = first + (1 - child)
                count        += 1
                node         = first + child
                continue
            }

            node = TraceNone
            if count > 0
            {
                count -= 1
                node  = stack[count]
            }

            if not isMet
            {
                continue
            }

            for i in first until first + size
            {
                if .walkInstance!{IsAny}(ray, i, ref hit) and IsAny
                {
                    return hit
                }
            }
        }

        return hit
    }

    // Returns the normal in the space of the object, of any length, of the triangle of a candidate.
    private mtd const candidateNormal(triangle: U32x4)->F32x3
    {
        let a = .scene.position(triangle.x)
        return Swag.vecCross(.scene.position(triangle.y) - a, .scene.position(triangle.z) - a)
    }

    // Tells whether the ray goes on past the triangle that a query has found, because of the surface that it leaves.
    private mtd const isCandidateGuarded(query: *const Swag.Gpu.RayQuery, direction: F32x3)->bool
    {
        if .guard.w <= 0 or (Swag.Gpu.hitTableOffset(query, .Candidate) & TopSimplified) == 0
        {
            return false
        }

        let record = .scene.instance(Swag.Gpu.hitCustomIndex(query, .Candidate))
        let info   = record.info
        let offset = cast #bit (f32, info.z)
        let height = Swag.Gpu.hitDistance(query, .Candidate) * Swag.vecDot(direction, .guard.xyz)

        // Only candidates inside the error of the simplification need their triangle and transform.
        if offset <= 0 or height >= offset
        {
            return false
        }

        let triangle = .scene.triangle(.scene.primitive(info.x).y + Swag.Gpu.hitPrimitive(query, .Candidate))
        let toObject = record.toObject
        return .isGuarded(ref toObject, .candidateNormal(triangle), height, offset)
    }

    // Tells whether the ray goes through the surface that a query has found, and remembers a pane.
    private mtd isCandidateRejected!{IsAny: bool}(query: *const Swag.Gpu.RayQuery, ray: *const TraceRay)->bool
    {
        let instance = Swag.Gpu.hitCustomIndex(query, .Candidate)
        let flags    = Swag.Gpu.hitTableOffset(query, .Candidate) & (TopSimplified - 1)
        if IsAny and (flags & MaterialShadowless) != 0
        {
            return true
        }

        // Mirrored draws reverse the raster winding. Testing in object space cancels that reversal.
        if IsAny and (flags & MaterialFrontShadow) != 0
        {
            let first    = .scene.primitive(.scene.instance(instance).info.x).y
            let triangle = .scene.triangle(first + Swag.Gpu.hitPrimitive(query, .Candidate))
            if Swag.vecDot(.candidateNormal(triangle), Swag.Gpu.hitObjectDirection(query, .Candidate)) < 0
            {
                return true
            }
        }

        let hasAlpha = (flags & MaterialAlpha) != 0
        let isPane   = (Mode & .Panes) != .None and .isThroughPanes and (flags & PaneFlags) != 0
        if not hasAlpha and not isPane
        {
            return false
        }

        let info      = .scene.instance(instance).info
        let primitive = .scene.primitive(info.x)
        let index     = primitive.y + Swag.Gpu.hitPrimitive(query, .Candidate)
        let weights   = Swag.Gpu.hitWeights(query, .Candidate)
        if hasAlpha and .isUncovered(ray, info, primitive, flags, .scene.triangle(index), weights)
        {
            return true
        }

        if isPane
        {
            .rememberPane({Swag.Gpu.hitDistance(query, .Candidate), instance, index, weights})
        }

        return isPane
    }

    // Traces a ray through the acceleration structure of the frame.
    //
    // Candidates with a coverage or a pane are tested here. The device keeps the opaque ones by itself.
    private mtd walkTop!{IsAny: bool}(ray: *const TraceRay, reach: f32)->TraceHit
    {
        // Keep a hit at the origin of the ray out, as the other walk does. Both take directions of any length.
        var query: Swag.Gpu.RayQuery
        Swag.Gpu.startRay(ref query, .scene.frame().top, IsAny ? .FirstHit : .None, 3, ray.origin, Swag.min(reach, 1e-6), ray.direction, reach)
        while Swag.Gpu.nextCandidate(ref query)
        {
            if not .isCandidateGuarded(ref query, ray.direction) and not .isCandidateRejected!{IsAny}(ref query, ray)
            {
                Swag.Gpu.acceptCandidate(ref query)
            }
        }

        if Swag.Gpu.hitKind(ref query, .Committed) != .Triangle
        {
            return TraceHit.none(reach)
        }

        let instance = Swag.Gpu.hitCustomIndex(ref query, .Committed)
        let first    = .scene.primitive(.scene.instance(instance).info.x).y
        return {
            Swag.Gpu.hitDistance(ref query, .Committed),
            instance,
            first + Swag.Gpu.hitPrimitive(ref query, .Committed),
            Swag.Gpu.hitWeights(ref query, .Committed)}
    }

    private mtd trace!{IsAny: bool}(origin, direction: F32x3, reach: f32)->TraceHit
    {
        let ray = TraceRay.of(origin, direction)
        if (Mode & .TopOnly) != .None or (Mode & .Top) != .None and .scene.frame().top != 0
        {
            return .walkTop!{IsAny}(ref ray, reach)
        }

        return .walk!{IsAny}(ref ray, reach)
    }

    // Returns the nearest surface along a ray, whose direction does not need a length of one.
    mtd closest(origin, direction: F32x3, reach: f32)->TraceHit => .trace!{false}(origin, direction, reach)

    // Tells whether something lies between `origin` and `origin + direction * reach`.
    mtd isBlocked(origin, direction: F32x3, reach: f32)->bool => .trace!{true}(origin, direction, reach).isFound()
}
