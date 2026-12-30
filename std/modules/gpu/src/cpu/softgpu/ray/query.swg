#global #[Swag.StrictSafety]
#global public
#global namespace SoftGpu.Ray

// The results must not depend on the optimizer, and a value that is not a number must stay one.
#global #[Swag.StrictFloat]

using Core, Core.Math

// Ray flags, with the values of SPIR-V.
const FlagOpaque         = 0x001_u32     // Every geometry is opaque.
const FlagNoOpaque       = 0x002_u32     // No geometry is opaque.
const FlagTerminateFirst = 0x004_u32     // The first committed hit ends the traversal.
const FlagSkipClosestHit = 0x008_u32     // No effect on a query.
const FlagCullBack       = 0x010_u32     // Triangles that face away from the ray are not hit.
const FlagCullFront      = 0x020_u32     // Triangles that face the ray are not hit.
const FlagCullOpaque     = 0x040_u32     // Opaque geometries are not hit.
const FlagCullNoOpaque   = 0x080_u32     // Geometries that are not opaque are not hit.
const FlagSkipTriangles  = 0x100_u32     // Triangles are not hit.
const FlagSkipBoxes      = 0x200_u32     // Boxes are not hit.

// What a [[Gpu.SoftGpu.Ray.Hit]] is on.
enum HitKind: u32
{
    None         // Nothing.
    Triangle     // A triangle.
    Box          // A box: a candidate that the ray crosses, or a hit that the shader generated in it.
}

// An intersection of a ray query, a candidate or the committed one.
struct Hit
{
    public
    {
        kind:      HitKind     // What it is on; nothing for no intersection.
        t:         f32         // Parameter along the ray. A candidate box has none.
        u:         f32         // Barycentric weight of the second vertex of a triangle.
        v:         f32         // Barycentric weight of the third vertex.
        front:     bool        // The ray meets the front face of the triangle.
        opaque:    bool        // The geometry of a candidate box is opaque.
        instance:  u32         // Index in the top level.
        geometry:  u32         // Index in the bottom level.
        primitive: u32         // Index in the geometry.
    }
}

impl Hit
{
    // Reports whether the hit comes before `other` in the scene, which decides between two at the
    // same distance.
    mtd const isBefore(other: *const Hit)->bool
    {
        if .instance != other.instance
        {
            return .instance < other.instance
        }

        if .geometry != other.geometry
        {
            return .geometry < other.geometry
        }

        return .primitive < other.primitive
    }
}

// A ray in one space, with what the intersection tests derive from it.
struct Ray
{
    public
    {
        origin:    [3] f32     // Where the parameter is zero.
        direction: [3] f32     // What a unit of the parameter adds; its length is free.
    }

    // The triangle test looks along `z`, the longest axis of the direction. The shear brings the
    // direction onto it.
    x:        u32
    y:        u32
    z:        u32
    shearX:   f32
    shearY:   f32
    farthest: f64     // Largest coordinate of the origin, which scales the rounding errors.
}

// A node that waits to be visited, and where the ray enters it.
struct PendingNode
{
    node:  u32
    enter: f32
}

// The nodes that remain to be visited in one hierarchy, and the items of the leaf being visited.
struct Walk
{
    pending: [MaxLevels] PendingNode
    count:   u32
    item:    u32
    itemEnd: u32
}

// A ray query over a [[Gpu.SoftGpu.Ray.TopLevel]], as the shaders of `GL_EXT_ray_query` run it.
//
// [[Gpu.SoftGpu.Ray.Query.proceed]] walks the scene. It commits the closest opaque triangle by
// itself, and stops at each candidate that the shader must judge.
//
// A triangle is hit strictly between the two ends of the ray, a box up to and including them. Two
// triangles that share an edge or a vertex have no gap between them, and a ray through it hits one
// of those around it, not two. Of two triangles at the same distance, the first one in the scene is
// hit. The results depend on neither the hierarchy nor the processor; the order of the candidates
// depends on the hierarchy.
struct Query
{
    public readonly
    {
        flags:     u32     // `FlagOpaque` and the constants beside it.
        ray:       Ray     // The ray in the world.
        tMin:      f32     // Start of the ray, in units of its parameter.
        tMax:      f32     // End of the ray.
        committed: Hit     // The closest hit so far.
        candidate: Hit     // The candidate that the last `proceed` stopped at.
    }

    #[Swag.View]
    scene:      maybe *const TopLevel
    mask:       u32
    done:       bool = true
    inInstance: bool
    instance:   u32     // The instance being walked.
    local:      Ray     // The ray in the space of the instance.
    outer:      Walk
    inner:      Walk
}

impl Ray
{
    // Sets the ray and derives what the tests need.
    mtd set(origin, direction: [3] f32)
    {
        .origin    = origin
        .direction = direction
        .farthest  = largest(origin)

        .z = 0
        for axis in 1_u32 until 3
        {
            if Math.abs(direction[axis]) > Math.abs(direction[.z])
            {
                .z = axis
            }
        }

        // Looking along a negative axis swaps the two others, which keeps the winding.
        .x = (.z + 1) % 3
        .y = (.z + 2) % 3
        if direction[.z] < 0
        {
            swap(ref .x, ref .y)
        }

        .shearX = direction[.x] / direction[.z]
        .shearY = direction[.y] / direction[.z]
    }

    // Returns the ray in the space of `instance`. The parameter along both is the same.
    #[Swag.Safety(.Overflow | .Math | .NaN, false)]
    mtd const toObject(instance: *const Instance)->Ray
    {
        let m = instance.toObject
        var origin, direction: [3] f32
        for row in 3
        {
            // The products of two floats are exact, so only the sums round.
            let ox = cast(f64, m[row * 4]) * cast(f64, .origin[0])
            let oy = cast(f64, m[row * 4 + 1]) * cast(f64, .origin[1])
            let oz = cast(f64, m[row * 4 + 2]) * cast(f64, .origin[2])
            let dx = cast(f64, m[row * 4]) * cast(f64, .direction[0])
            let dy = cast(f64, m[row * 4 + 1]) * cast(f64, .direction[1])
            let dz = cast(f64, m[row * 4 + 2]) * cast(f64, .direction[2])
            origin[row]    = cast(f32, ox + oy + oz + cast(f64, m[row * 4 + 3]))
            direction[row] = cast(f32, dx + dy + dz)
        }

        var result: #returntype
        result.set(origin, direction)
        return result
    }

    // Clips the part of the ray from `first` to `last` to a box grown by `margin`, and returns whether
    // something of it remains.
    #[Swag.Safety(.Overflow | .Math | .NaN, false), Swag.Inline]
    internal mtd const clip(box: *const Box, margin: f64, first, last: *f64)->bool
    {
        for axis in 3
        {
            let origin    = cast(f64, .origin[axis])
            let direction = cast(f64, .direction[axis])
            let lo        = cast(f64, box.lo[axis]) - margin - origin
            let hi        = cast(f64, box.hi[axis]) + margin - origin
            if direction == 0
            {
                if lo > 0 or hi < 0
                {
                    return false
                }

                continue
            }

            let a = lo / direction
            let b = hi / direction
            deref first = Math.max(deref first, Math.min(a, b))
            deref last  = Math.min(deref last, Math.max(a, b))
        }

        return deref first <= deref last
    }

    // Returns whether the ray enters the box of a node before `tMax`, and where.
    //
    // The box is grown by more than the rounding of the triangle test and of the change of space, so
    // that no hit is lost.
    #[Swag.Safety(.Overflow | .Math | .NaN, false), Swag.Inline]
    internal mtd const enters(box: *const Box, tMin, tMax: f32, enter: *f32)->bool
    {
        const Slack = 1e-6_f64
        let margin = (.farthest + Math.max(largest(box.lo), largest(box.hi))) * Slack
        var first  = cast(f64, tMin) * (1 - Slack)
        var last   = cast(f64, tMax) * (1 + Slack)
        let hit    = .clip(box, margin, ref first, ref last)
        deref enter = cast(f32, first)
        return hit
    }

    // Returns a corner relative to the origin, sheared so that the ray runs along the third axis.
    #[Swag.Safety(.Overflow | .Math | .NaN, false), Swag.Inline]
    internal mtd const shear(corner: [3] f32)->[3] f32
    {
        let z = corner[.z] - .origin[.z]
        let x = corner[.x] - .origin[.x]
        let y = corner[.y] - .origin[.y]
        return [cast(f32, cast(f64, x) - cast(f64, .shearX) * cast(f64, z)),
                cast(f32, cast(f64, y) - cast(f64, .shearY) * cast(f64, z)), z]
    }

    // Intersects a triangle and returns whether the line of the ray crosses it, with the distance,
    // the weights and the face in `hit`.
    //
    // This is the watertight test of Woop, Benthin and Wald (2013). The corners are floats, so the two
    // products of an edge are exact in 64 bits and the edge has the exact sign, opposite on both sides.
    #[Swag.Safety(.Overflow | .Math | .NaN, false)]
    internal mtd const crosses(primitive: *const Primitive, hit: *Hit)->bool
    {
        // Returns the side of the edge from `p` to `q` on which the ray passes, one or minus one. A ray
        // exactly on the edge passes beside it, by a step along the first axis and then a smaller one
        // along the second, the same for every triangle. Zero is an edge seen as a point.
        func side(area: f64, p, q: [3] f32)->s32
        {
            if area != 0
            {
                return area > 0 ? 1 : -1
            }

            if p[1] != q[1]
            {
                return p[1] > q[1] ? 1 : -1
            }

            return p[0] == q[0] ? 0 : (q[0] > p[0] ? 1 : -1)
        }

        func area(p, q: [3] f32)->f64
        {
            let first  = cast(f64, p[0]) * cast(f64, q[1])
            let second = cast(f64, p[1]) * cast(f64, q[0])
            return first - second
        }

        let along = cast(f64, .direction[.z])
        if along == 0
        {
            return false
        }

        let a     = .shear(primitive.corners[0])
        let b     = .shear(primitive.corners[1])
        let c     = .shear(primitive.corners[2])
        let areaA = area(c, b)
        let areaB = area(a, c)
        let areaC = area(b, a)
        let first = side(areaA, c, b)
        if first == 0 or
           side(areaB, a, c) != first or
           side(areaC, b, a) != first
        {
            return false
        }

        let total = areaA + areaB + areaC
        if total == 0
        {
            return false
        }

        var depth = areaA * cast(f64, a[2])
        depth = Math.mulAdd(areaB, cast(f64, b[2]), depth)
        depth = Math.mulAdd(areaC, cast(f64, c[2]), depth)

        hit.t     = cast(f32, depth / total / along)
        hit.u     = cast(f32, areaB / total)
        hit.v     = cast(f32, areaC / total)
        hit.front = total > 0
        return true
    }
}

impl Walk
{
    // Starts at the root of a hierarchy, when the ray enters it.
    mtd begin(hierarchy: *const Hierarchy, ray: *const Ray, tMin, tMax: f32)
    {
        .count   = 0
        .item    = 0
        .itemEnd = 0
        var enter: f32
        if not hierarchy.nodes.isEmpty() and ray.enters(ref hierarchy.nodes[0].box, tMin, tMax, ref enter)
        {
            .pending[0] = {0, enter}
            .count      = 1
        }
    }

    // Returns the next item of the hierarchy whose leaf the ray enters before `tMax`, or
    // `Swag.U32.Max` when none remains.
    #[Swag.Safety(.Overflow | .Math | .NaN, false)]
    mtd next(hierarchy: *const Hierarchy, ray: *const Ray, tMin, tMax: f32)->u32
    {
        let nodes = hierarchy.nodes.toSlice()
        for
        {
            if .item < .itemEnd
            {
                .item += 1
                return hierarchy.order[.item - 1]
            }

            if .count == 0
            {
                return Swag.U32.Max
            }

            // A hit committed since the node was seen may hide it.
            .count -= 1
            let top = .pending[.count]
            if cast(f64, top.enter) > cast(f64, tMax) * 1.000002
            {
                continue
            }

            let node = ref nodes[top.node]
            if node.count
            {
                .item    = node.first
                .itemEnd = node.first + node.count
                continue
            }

            // The nearest child is visited first.
            var enterLeft, enterRight: f32
            let left    = PendingNode{node.first, 0}
            let right   = PendingNode{node.first + 1, 0}
            let goLeft  = ray.enters(ref nodes[left.node].box, tMin, tMax, ref enterLeft)
            let goRight = ray.enters(ref nodes[right.node].box, tMin, tMax, ref enterRight)
            if goLeft and goRight
            {
                let leftFirst = enterLeft <= enterRight
                .push(leftFirst ? right.node : left.node, leftFirst ? enterRight : enterLeft)
                .push(leftFirst ? left.node : right.node, leftFirst ? enterLeft : enterRight)
            }
            else if goLeft
            {
                .push(left.node, enterLeft)
            }
            else if goRight
            {
                .push(right.node, enterRight)
            }
        }

        return Swag.U32.Max
    }

    private mtd push(node: u32, enter: f32)
    {
        Swag.assert(.count < MaxLevels, "the hierarchy has too many levels")
        .pending[.count] = {node, enter}
        .count += 1
    }
}

impl Query
{
    // Starts a query along a ray, over the instances that share a bit with `mask`, up to `tMax`.
    //
    // Without a scene, or with a ray that is not valid ([[Gpu.SoftGpu.Ray.Query.isValidRay]]), it
    // hits nothing.
    //
    // The query holds a view of `scene`.
    mtd begin(scene: maybe *const TopLevel, flags, mask: u32, origin: [3] f32, tMin: f32, direction: [3] f32, tMax: f32)
        where .scene keeps scene
    {
        .scene = scene
        .flags = flags
        .mask  = mask & 0xFF
        .tMin  = tMin
        .tMax  = tMax
        .ray.set(origin, direction)
        .committed  = {}
        .candidate  = {}
        .inInstance = false
        .done       = scene == null or not isValidRay(origin, tMin, direction, tMax)
        if scene and not .done
        {
            .outer.begin(ref scene.hierarchy, ref .ray, tMin, tMax)
        }
    }

    // Returns whether a ray has finite coordinates, a direction, and an interval that starts at zero
    // or after and does not end before its start.
    func isValidRay(origin: [3] f32, tMin: f32, direction: [3] f32, tMax: f32)->bool
    {
        return isFinite(origin) and
               isFinite(direction) and
               largest(direction) > 0 and
               tMin >= 0 and
               tMin <= tMax
    }

    // Walks the scene until a candidate that the shader must judge, and returns false once the
    // traversal is complete.
    #[Swag.Safety(.Overflow | .Math | .NaN, false)]
    mtd proceed()->bool
    {
        .candidate = {}
        if .scene == null or .done
        {
            return false
        }

        let scene: *const TopLevel = .scene

        for
        {
            if not .inInstance
            {
                let index = .outer.next(ref scene.hierarchy, ref .ray, .tMin, .limit())
                if index == Swag.U32.Max
                {
                    break
                }

                .enterInstance(ref scene.instances[index], index)
                continue
            }

            let instance = ref scene.instances[.instance]
            let level    = unwrap instance.level
            let item     = .inner.next(ref level.hierarchy, ref .local, .tMin, .limit())
            if item == Swag.U32.Max
            {
                .inInstance = false
                continue
            }

            if .meets(instance, level, item)
            {
                return true
            }

            if .done
            {
                return false
            }
        }

        .done = true
        return false
    }

    // Ends the traversal: `proceed` returns false from now on.
    mtd terminate()
    {
        .done = true
    }

    // Commits the candidate triangle.
    mtd confirm()
    {
        if .candidate.kind == .Triangle
        {
            .commit(.candidate)
        }
    }

    // Commits a hit at `t` in the candidate box, unless it is not in what remains of the ray.
    mtd generate(t: f32)
    {
        if .candidate.kind == .Box and .accepts(t)
        {
            var hit = .candidate
            hit.t = t
            .commit(hit)
        }
    }

    // Returns whether a hit generated at `t` is in the interval of the ray, and not behind the committed one.
    mtd const accepts(t: f32)->bool => t >= .tMin and t <= .limit()

    // Returns the instance of a hit of this query.
    mtd const instanceOf(hit: *const Hit)->*const Instance => ref (unwrap .scene).instances[hit.instance]

    // Returns the ray in the space of the instance of a hit of this query.
    mtd const objectRay(hit: *const Hit)->Ray => .ray.toObject(.instanceOf(hit))
}

private impl Query
{
    // Returns the distance of the committed hit, or the end of the ray.
    #[Swag.Inline]
    mtd const limit()->f32 => .committed.kind == .None ? .tMax : .committed.t

    mtd commit(hit: Hit)
    {
        .committed = hit
        if .flags & FlagTerminateFirst
        {
            .done = true
        }
    }

    // Starts the walk of an instance that the ray may hit.
    mtd enterInstance(instance: *const Instance, index: u32)
    {
        let level = instance.level
        if level == null or not (instance.mask & .mask)
        {
            return
        }

        .local      = .ray.toObject(instance)
        .instance   = index
        .inInstance = true
        .inner.begin(ref level.hierarchy, ref .local, .tMin, .limit())
    }

    // Tests an item of the instance being walked. It commits an opaque triangle, and returns whether
    // the item is a candidate for the shader.
    #[Swag.Safety(.Overflow | .Math | .NaN, false)]
    mtd meets(instance: *const Instance, level: *const BottomLevel, item: u32)->bool
    {
        let primitive = ref level.primitives[item]
        let geometry  = ref level.geometries[primitive.geometry]
        if .flags & (geometry.boxes ? FlagSkipBoxes : FlagSkipTriangles)
        {
            return false
        }

        // The instance overrides the geometry, and the ray overrides both.
        var opaque = geometry.opaque
        if instance.flags & InstanceForceOpaque
        {
            opaque = true
        }

        if instance.flags & InstanceForceNoOpaque
        {
            opaque = false
        }

        if .flags & FlagOpaque
        {
            opaque = true
        }

        if .flags & FlagNoOpaque
        {
            opaque = false
        }

        if .flags & (opaque ? FlagCullOpaque : FlagCullNoOpaque)
        {
            return false
        }

        var hit: Hit
        hit.opaque    = opaque
        hit.instance  = .instance
        hit.geometry  = primitive.geometry
        hit.primitive = primitive.index
        if geometry.boxes
        {
            let box   = Box{primitive.corners[0], primitive.corners[1]}
            var first = cast(f64, .tMin)
            var last  = cast(f64, .limit())
            if .local.clip(ref box, 0, ref first, ref last)
            {
                hit.kind   = .Box
                .candidate = hit
                return true
            }

            return false
        }

        if not .local.crosses(primitive, hit)
        {
            return false
        }

        hit.kind = .Triangle
        if instance.flags & InstanceFlipFacing
        {
            hit.front = not hit.front
        }

        let culled = .flags & (hit.front ? FlagCullFront : FlagCullBack)
        if culled and not (instance.flags & InstanceCullDisable)
        {
            return false
        }

        let closer = hit.t > .tMin and
                     (hit.t < .limit() or
                      (hit.t == .committed.t and
                       .committed.kind != .None and
                       hit.isBefore(ref .committed)))
        if not closer
        {
            return false
        }

        if opaque
        {
            .commit(hit)
            return false
        }

        .candidate = hit
        return true
    }
}

// Returns the largest absolute coordinate of a point.
#[Swag.Inline]
internal func largest(point: [3] f32)->f64
{
    return cast(f64, Math.max(Math.max(Math.abs(point[0]), Math.abs(point[1])), Math.abs(point[2])))
}
