#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// How the rays of a shader go through the scene. The values of a frame never change a shader, only its variant.
#[Swag.EnumFlags]
enum TraceMode: u32
{
    None    = 0x00
    Top     = 0x01      // The device can have an acceleration structure of the scene, and the frame tells whether it has.
    TopOnly = 0x02      // Every ray goes through that structure.
    Panes   = 0x04      // Rays go through a clear thin pane, and remember it.
    Shells  = 0x08      // A closed glass is one thin shell, and rays go through two panes.
    Films   = 0x10      // With panes, two of them, and the blended layers in front of what a glass reflects: see [[TraceFilm]].
    Solid   = 0x20      // A blended surface stops the rays, whatever its coverage.
    Rigid   = 0x40      // Rays ignore the placements that a pose moves: a light that several frames keep would leave their ghosts.
    Sheets  = 0x80      // Rays to a light accumulate the transmission of diffuse sheets.
    Plain   = 0x100     // No material changes how the rays go.
    Behind  = 0x200     // The nearest surface of a ray is behind the blended ones. They still stop the light.
    CoverageFactors = 0x400     // Coverage uses material and vertex alpha without texture maps.
    VirtualBaseColor = 0x800    // Reflected hits sample virtual base-color maps.
    UnlitScene = 0x1000     // Traced surfaces use base color without scattering light.
    FactorMeshEmitters = 0x2000 // Sample mesh emitters when the surfaces use material factors.
}

// A ray that goes on past this cosine between its surface and a face takes the face for that surface.
private const GuardParallel = 0.5_f32

// One sibling waits on each level, up to the depth of the deepest hierarchy.
private const TraceStack = 40_u32

// The offset of an instance in the table of shaders, which a query leaves free, holds the flags of its material, and this bit for
// a simplified geometry.
const TopSimplified = 0x800000_u32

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
    secondPane:     TraceHit     // and the next one, with shells or films.
    films:          TraceFilms
    sheetTint:      F32x3        // Combined diffuse transmission of the segment, with `Sheets`.
    sheetStopsLight: bool        // An emitter's light is handled by the transmission leg.
    leftSheet:      U32x2        // The instance and triangle of the sheet the ray leaves.
    sheetEdges:     [4] U32x2    // Recent crossings, by instance and distance, on shared triangle edges.
    sheetEdgeCount: u32
}

impl TraceScene
{
    // Returns the light that goes through a diffuse sheet.
    private mtd const sheetShare!{HasMaps: bool}(sheet: *const TraceHit)->F32x3
    {
        let record    = .instance(sheet.instance)
        let primitive = .primitive(record.info.x)
        let material  = .material(primitive.z)
        var through   = clamp(material.transmission, splat4(0), splat4(1))
        var metallic  = material.surface.x
        if HasMaps
        {
            let vertices = .triangle(sheet.triangle).xyz
            let w        = cast(F32x3, [1 - sheet.weights.x - sheet.weights.y, sheet.weights.x, sheet.weights.y])
            let uv       = .firstUv(vertices.x) * w.x + .firstUv(vertices.y) * w.y + .firstUv(vertices.z) * w.z
            let at       = TraceCoordinates{vertices: vertices, extra: primitive.w, weights: w, uv: uv}
            let flags    = .materialFlags(primitive.z)
            through      = .diffuseTransmission(primitive.z, flags, ref at)
            let map      = material.textures.y
            if map != 0
            {
                metallic *= .sampleMap(map, material.samplers.y, ref at, primitive.z, flags, MapMetallicRoughness).z
            }
        }

        return through.xyz * (through.w * (1 - clamp(metallic, 0.0_f32, 1.0_f32)))
    }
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
        .films.nextPane = reach
    }

    // Remembers a pane, and tells whether films leave no place for it.
    private mtd rememberPane(hit: TraceHit)->bool
    {
        var candidate = hit
        sortHits(ref .pane, ref candidate)
        if (Mode & (.Shells | .Films)) == .None or
           not candidate.isFound() or
           candidate.instance == .pane.instance and
           candidate.distance == .pane.distance
        {
            return false
        }

        // The approximation of a shell already includes its exit. A separate pane in the same thin mesh, however, still contributes
        // its own transmission.
        if (Mode & .Shells) != .None and candidate.instance == .pane.instance
        {
            let primitive = .scene.instance(candidate.instance).info.x
            if (.scene.materialFlags(.scene.primitive(primitive).z) & MaterialShell) != 0
            {
                return false
            }
        }

        sortHits(ref .secondPane, ref candidate)
        if (Mode & .Films) == .None or
           not candidate.isFound() or
           candidate.instance == .secondPane.instance and
           candidate.distance == .secondPane.distance
        {
            return false
        }

        // Keep the distance of the first pane left out for the nearest hit. A shadow ray can stop there, since every candidate is
        // between the surface and its light.
        .films.nextPane = Swag.min(.films.nextPane, candidate.distance)
        return true
    }

    // Returns whether this sheet stops the segment. Only rays collecting tint
    // need the sheet's textures.
    private mtd crossSheet(hit: TraceHit)->bool
    {
        if not .isThroughPanes or (hit.instance == .leftSheet.x and hit.triangle == .leftSheet.y)
        {
            return false
        }

        if .sheetStopsLight
        {
            return true
        }

        let weights = hit.weights
        if Swag.min(weights.x, Swag.min(weights.y, 1 - weights.x - weights.y)) <= 2e-6 and .isRepeatedSheetEdge(ref hit)
        {
            return false
        }

        .sheetTint *= .scene.sheetShare!{(Mode & .CoverageFactors) == .None}(ref hit)
        return Swag.vecAll(.sheetTint <= 0)
    }

    // A ray query can report both faces of a shared edge. Treat crossings at
    // the same depth in the same instance as one, even across a rounding bit.
    private mtd isRepeatedSheetEdge(hit: *const TraceHit)->bool
    {
        let distance = cast #bit (u32, hit.distance)
        for index in Swag.min(.sheetEdgeCount, 4)
        {
            let edge = .sheetEdges[index]
            if edge.x == hit.instance and Swag.max(edge.y, distance) - Swag.min(edge.y, distance) <= 2
            {
                return true
            }
        }

        .sheetEdges[.sheetEdgeCount & 3] = [hit.instance, distance]
        .sheetEdgeCount += 1
        return false
    }

    // The coverage of these materials is tested.
    private const AlphaFlags: u32 = (Mode & .Solid) != .None ? MaterialMasked : MaterialAlpha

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
    // product of the uncovered fractions along the ray.
    private mtd isUncovered!{IsAny: bool}(ray: *const TraceRay, info, primitive: U32x4, flags: u32, triangle: U32x4, weights: F32x2)->bool
    {
        if (Mode & .Behind) != .None and not IsAny and (flags & MaterialBlended) != 0
        {
            return true
        }

        let coverage = .scene.coverageWith!{(Mode & .CoverageFactors) == .None}(primitive.z, primitive.w, flags, triangle.xyz, weights)
        if (flags & MaterialMasked) != 0
        {
            return coverage.x < coverage.y
        }

        // To a light, take the expected visibility itself. A sample on a smooth reflection turns the changes of the shadow ray into
        // changes of color. Stop once the layers leave less than one part in 65536 of the light.
        if IsAny and (Mode & .Films) != .None and .isThroughPanes
        {
            .films.visibility *= 1 - clamp(coverage.x, 0.0_f32, 1.0_f32)
            return .films.visibility > 1.0 / 65536
        }

        return .isBlendMissed(ray, info, coverage.x, triangle.w)
    }

    // Tells whether a ray goes through a blended triangle. The ray and the placed triangle give the sample, whatever the order of the
    // instances.
    mtd const isBlendMissed(ray: *const TraceRay, info: U32x4, opacity: f32, triangle: u32)->bool
    {
        if opacity >= 1
        {
            return false
        }

        if opacity <= 0
        {
            return true
        }

        let o      = cast #bit (U32x3, ray.origin)
        let d      = cast #bit (U32x3, ray.direction)
        let start  = pcg(o.x + #wrap pcg(o.y + #wrap pcg(o.z)))
        let seed   = pcg(start + #wrap d.x + #wrap pcg(d.y + #wrap pcg(d.z)))
        let face   = pcg(info.x + #wrap pcg(triangle))
        var random = TraceRandom{seed + #wrap pcg(info.y + #wrap face)}
        return random.next() >= opacity
    }

    // Finds a hit nearer than `hit` among the triangles of an instance, and tells whether there is one.
    private mtd walkInstance!{IsAny: bool}(world: *const TraceRay, instance: u32, hit: *TraceHit)->bool
    {
        let record = .scene.instance(instance)
        let info   = record.info
        if (Mode & .Rigid) != .None and (info.w & InstanceDeforming) != 0
        {
            return false
        }

        let toObject  = record.toObject
        let primitive = .scene.primitive(info.x)
        let ray       = TraceRay.of(toObject.point(world.origin), toObject.direction(world.direction))
        let flags     = (Mode & .Plain) != .None ? 0_u32 : .scene.materialFlags(primitive.z)
        if IsAny and (flags & MaterialShadowless) != 0
        {
            return false
        }

        if (Mode & .Films) != .None and .films.isLayer(flags)
        {
            return false
        }

        let isPane   = (Mode & .Panes) != .None and .isThroughPanes and (flags & PaneFlags) != 0
        let isFilm   = (Mode & .Films) != .None and not IsAny and .isThroughPanes and isFilmMaterial(flags)
        let isSheet  = (Mode & .Sheets) != .None and IsAny and (flags & MaterialShadowFilter) != 0
        let hasAlpha = (flags & AlphaFlags) != 0 and not isFilm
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

                if (Mode & .Films) != .None and
                   .films.isReceiver and
                   (flags & MaterialDoubleSided) == 0 and
                   det <= 0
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

                let isShadowFilm = (Mode & .Films) != .None and IsAny and (flags & MaterialBlended) != 0
                if .isThroughPanes and isShadowFilm and isEdgeOfOther(ray.direction, e1, e2, u, v, det)
                {
                    continue
                }

                if (Mode & .Films) != .None and isFilm and .rememberFilm(world, {t, instance, i, [u, v]}, primitive, flags)
                {
                    continue
                }

                if hasAlpha and .isUncovered!{IsAny}(world, info, primitive, flags, triangle, [u, v])
                {
                    continue
                }

                if isPane
                {
                    let isFull = .rememberPane({t, instance, i, [u, v]})
                    if not IsAny or not isFull
                    {
                        continue
                    }
                }

                if isSheet and not .crossSheet({t, instance, i, [u, v]})
                {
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
    mtd const candidateNormal(triangle: U32x4)->F32x3
    {
        let a = .scene.position(triangle.x)
        return Swag.vecCross(.scene.position(triangle.y) - a, .scene.position(triangle.z) - a)
    }

    // Tells whether the ray goes on past the triangle that a query has found, because of the surface that it leaves.
    mtd const isCandidateGuarded(query: *const Swag.Shader.RayQuery, direction: F32x3)->bool
    {
        if .guard.w <= 0 or (Swag.Shader.hitTableOffset(query, .Candidate) & TopSimplified) == 0
        {
            return false
        }

        let record = .scene.instance(Swag.Shader.hitCustomIndex(query, .Candidate))
        let info   = record.info
        let offset = cast #bit (f32, info.z)
        let height = Swag.Shader.hitDistance(query, .Candidate) * Swag.vecDot(direction, .guard.xyz)

        // Only candidates inside the error of the simplification need their triangle and transform.
        if offset <= 0 or height >= offset
        {
            return false
        }

        let triangle = .scene.triangle(.scene.primitive(info.x).y + Swag.Shader.hitPrimitive(query, .Candidate))
        let toObject = record.toObject
        return .isGuarded(ref toObject, .candidateNormal(triangle), height, offset)
    }

    // Tells whether the ray goes through the surface that a query has found, and remembers a pane.
    private mtd isCandidateRejected!{IsAny: bool}(query: *const Swag.Shader.RayQuery, ray: *const TraceRay)->bool
    {
        if (Mode & .Plain) != .None
        {
            return false
        }

        let instance = Swag.Shader.hitCustomIndex(query, .Candidate)
        let flags    = Swag.Shader.hitTableOffset(query, .Candidate) & (TopSimplified - 1)
        if IsAny and (flags & MaterialShadowless) != 0
        {
            return true
        }

        // Mirrored draws reverse the raster winding. Testing in object space cancels that reversal.
        if IsAny and (flags & MaterialFrontShadow) != 0
        {
            let first    = .scene.primitive(.scene.instance(instance).info.x).y
            let triangle = .scene.triangle(first + Swag.Shader.hitPrimitive(query, .Candidate))
            if Swag.vecDot(.candidateNormal(triangle), Swag.Shader.hitObjectDirection(query, .Candidate)) < 0
            {
                return true
            }
        }

        if (Mode & .Films) != .None
        {
            // What blends the layers of the image already has the coverage of those in front of the glass.
            if .films.isLayer(flags)
            {
                return true
            }

            if .films.isReceiver and (flags & MaterialDoubleSided) == 0
            {
                let first    = .scene.primitive(.scene.instance(instance).info.x).y
                let triangle = .scene.triangle(first + Swag.Shader.hitPrimitive(query, .Candidate))
                if Swag.vecDot(.candidateNormal(triangle), Swag.Shader.hitObjectDirection(query, .Candidate)) >= 0
                {
                    return true
                }
            }
        }

        let hasAlpha = (flags & AlphaFlags) != 0
        let isPane   = (Mode & .Panes) != .None and .isThroughPanes and (flags & PaneFlags) != 0
        let isSheet  = (Mode & .Sheets) != .None and IsAny and (flags & MaterialShadowFilter) != 0
        if not hasAlpha and not isPane and not isSheet
        {
            return false
        }

        let info      = .scene.instance(instance).info
        let primitive = .scene.primitive(info.x)
        let index     = primitive.y + Swag.Shader.hitPrimitive(query, .Candidate)
        let weights   = Swag.Shader.hitWeights(query, .Candidate)
        if (Mode & .Films) != .None and not IsAny and .isThroughPanes and isFilmMaterial(flags)
        {
            return .rememberFilm(ray, {Swag.Shader.hitDistance(query, .Candidate), instance, index, weights}, primitive, flags)
        }

        if hasAlpha and .isUncovered!{IsAny}(ray, info, primitive, flags, .scene.triangle(index), weights)
        {
            return true
        }

        if isPane
        {
            let isFull = .rememberPane({Swag.Shader.hitDistance(query, .Candidate), instance, index, weights})
            return not IsAny or not isFull
        }

        return isSheet and not .crossSheet({Swag.Shader.hitDistance(query, .Candidate), instance, index, weights})
    }

    // The placements that a pose moves are those of the second bit.
    private const RayMask: u32 = (Mode & .Rigid) != .None ? 1_u32 : 3_u32

    // Traces a ray through the acceleration structure of the frame.
    //
    // Candidates with a coverage or a pane are tested here. The device keeps the opaque ones by itself.
    private mtd walkTop!{IsAny: bool}(ray: *const TraceRay, reach: f32)->TraceHit
    {
        // Keep a hit at the origin of the ray out, as the other walk does. Both take directions of any length.
        var query: Swag.Shader.RayQuery
        let flags = IsAny ? Swag.Shader.RayFlags.FirstHit : Swag.Shader.RayFlags.None
        let every = (Mode & .Films) != .None and .films.isReceiver ? Swag.Shader.RayFlags.NotOpaque : Swag.Shader.RayFlags.None
        Swag.Shader.startRay(ref query, .scene.frame().top, flags | every, RayMask, ray.origin, Swag.min(reach, 1e-6), ray.direction, reach)
        while Swag.Shader.nextCandidate(ref query)
        {
            if not .isCandidateGuarded(ref query, ray.direction) and not .isCandidateRejected!{IsAny}(ref query, ray)
            {
                Swag.Shader.acceptCandidate(ref query)
            }
        }

        if Swag.Shader.hitKind(ref query, .Committed) != .Triangle
        {
            return TraceHit.none(reach)
        }

        let instance = Swag.Shader.hitCustomIndex(ref query, .Committed)
        let first    = .scene.primitive(.scene.instance(instance).info.x).y
        return {
            Swag.Shader.hitDistance(ref query, .Committed),
            instance,
            first + Swag.Shader.hitPrimitive(ref query, .Committed),
            Swag.Shader.hitWeights(ref query, .Committed)}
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
