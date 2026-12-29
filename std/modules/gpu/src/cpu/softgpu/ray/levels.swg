#global #[Swag.StrictSafety]
#global public
#global namespace SoftGpu.Ray

// The results must not depend on the optimizer, and a value that is not a number must stay one.
#global #[Swag.StrictFloat]

using Core, Core.Math

// One triangle or box of a [[Gpu.SoftGpu.Ray.BottomLevel]].
struct Primitive
{
    corners:  [3] [3] f32     // Vertices of a triangle, or the lowest and highest corners of a box.
    geometry: u32
    index:    u32     // Index within its geometry.
}

// A geometry of a [[Gpu.SoftGpu.Ray.BottomLevel]].
struct Geometry
{
    opaque: bool     // Its triangles are committed without asking the shader.
    boxes:  bool     // It holds boxes, whose hits the shader generates.
    count:  u32      // Its primitives.
}

// The triangles and boxes of a mesh in its own space, which the instances of a
// [[Gpu.SoftGpu.Ray.TopLevel]] place in a scene.
//
// Fill it with [[Gpu.SoftGpu.Ray.BottomLevel.addGeometry]] and the primitives of each geometry in
// turn, then build it. To move its vertices, clear it, add the same primitives at their new places,
// and update it.
struct BottomLevel
{
    geometries: Array!{Geometry}
    primitives: Array!{Primitive}
    hierarchy:  Hierarchy
}

impl BottomLevel
{
    // Removes the geometries. Rays meet nothing until the next build or update.
    mtd clear()
        where ends .geometries
        where ends .primitives
    {
        .geometries.clear()
        .primitives.clear()
    }

    // Starts a geometry, which receives the triangles, or the boxes with `boxes`, added next.
    //
    // A ray query commits the triangles of an `opaque` geometry by itself, and hands the others to
    // the shader as candidates. It always hands it the boxes.
    mtd addGeometry(opaque: bool, boxes: bool = false)
        where ends .geometries
    {
        .geometries.add(Geometry{opaque: opaque, boxes: boxes})
    }

    // Adds a triangle to the last geometry. It is inactive when a coordinate is not
    // finite, or is beyond 1e18.
    mtd addTriangle(a, b, c: [3] f32)
        where ends .primitives
    {
        Swag.assert(not .geometries.isEmpty() and not .geometries.back().boxes, "a triangle is added to a geometry of triangles")
        .addPrimitive([a, b, c])
    }

    // Adds a box to the last geometry, between its lowest and highest corners. It is inactive when a
    // coordinate is not finite, or is beyond 1e18, or when `lo` is above `hi`.
    mtd addBox(lo, hi: [3] f32)
        where ends .primitives
    {
        Swag.assert(not .geometries.isEmpty() and .geometries.back().boxes, "a box is added to a geometry of boxes")
        .addPrimitive([lo, hi, hi])
    }

    // Builds the hierarchy that rays walk.
    mtd build(builder: HierarchyBuilder)
        where ends .hierarchy.nodes
        where ends .hierarchy.order
    {
        let boxes = .boxes()
        .hierarchy.build(boxes.toSlice(), builder)
    }

    // Refits the hierarchy of the last build to the primitives, which are the same in other places.
    mtd update(builder: HierarchyBuilder)
        where ends .hierarchy.nodes
        where ends .hierarchy.order
    {
        let boxes = .boxes()
        .hierarchy.update(boxes.toSlice(), builder)
    }

    // Returns the box of the primitives of the last build, empty when it has none.
    mtd const bounds()->Box => .hierarchy.bounds()

    private mtd addPrimitive(corners: [3] [3] f32)
    {
        let geometry = .geometries.backPtr()
        .primitives.add(Primitive{corners, cast(u32, .geometries.count - 1), geometry.count})
        geometry.count += 1
    }

    private mtd const boxes()->Array!{Box}
    {
        var result: #returntype
        result.reserve(.primitives.count)
        for primitive in .primitives
        {
            var box: Box
            var finite = true
            for corner in primitive.corners
            {
                box.add(corner)
                finite = finite and isFinite(corner) and largest(corner) <= MaxCoordinate
            }

            // The corners of a box say which one is the lowest.
            if .geometries[primitive.geometry].boxes
            {
                for axis in 3
                {
                    finite = finite and primitive.corners[0][axis] <= primitive.corners[1][axis]
                }
            }

            result.add(finite ? box : Box{})
        }

        return result
    }
}

// Flags of an [[Gpu.SoftGpu.Ray.Instance]], with the values of Vulkan.
const InstanceCullDisable   = 1_u32     // The ray query culls none of its triangles by their face.
const InstanceFlipFacing    = 2_u32     // The front face of its triangles is the other one.
const InstanceForceOpaque   = 4_u32     // Its geometries are opaque.
const InstanceForceNoOpaque = 8_u32     // Its geometries are not opaque.

// A bottom level placed in a [[Gpu.SoftGpu.Ray.TopLevel]].
struct Instance
{
    public
    {
        toWorld:     [12] f32     // Object to world transform, three rows of four, for column vectors.
        customIndex: u32          // Index that the shader reads back.
        mask:        u32          // The ray meets the instance when its cull mask shares one of these eight bits.
        hitOffset:   u32          // Hit group offset, which the shader reads back.
        flags:       u32          // `InstanceCullDisable` and the constants beside it.
        #[Swag.View]
    level:       maybe *const BottomLevel     // The bottom level, or null for an inactive instance.
    }

    toObject: [12] f32     // Inverse of `toWorld`.
}

// The instances that a ray query traces.
//
// It borrows the bottom levels: one must live as long as the top level is traced, and the top level
// must be built or updated again after it. An instance whose transform is not finite, or has no
// inverse, or that reaches beyond 1e18, is inactive.
struct TopLevel
{
    instances: Array!{Instance}
    hierarchy: Hierarchy
}

impl TopLevel
{
    // Removes the instances. Rays meet nothing until the next build or update.
    mtd clear()
        where ends .instances
    {
        .instances.clear()
    }

    // Adds an instance. Its index is the number of instances added before it.
    mtd addInstance(instance: Instance)
        where ends .instances
        where .instances keeps instance.level
    {
        .instances.add(instance)
        let added = .instances.backPtr()
        if added.level and not added.invert()
        {
            added.level = null
        }
    }

    // Builds the hierarchy that rays walk.
    mtd build(builder: HierarchyBuilder)
        where ends .hierarchy.nodes
        where ends .hierarchy.order
    {
        let boxes = .boxes()
        .hierarchy.build(boxes.toSlice(), builder)
    }

    // Refits the hierarchy of the last build to the instances, which are as many.
    mtd update(builder: HierarchyBuilder)
        where ends .hierarchy.nodes
        where ends .hierarchy.order
    {
        let boxes = .boxes()
        .hierarchy.update(boxes.toSlice(), builder)
    }

    private mtd const boxes()->Array!{Box}
    {
        var result: #returntype
        result.reserve(.instances.count)
        for instance in .instances
        {
            result.add(instance.bounds())
        }

        return result
    }
}

private impl Instance
{
    // Computes the inverse of the transform, and returns whether it has one.
    //
    // The products of two floats are exact in 64 bits, so the cofactors round once, whether or not
    // the build fuses a product with a sum.
    mtd invert()->bool
    {
        func cofactor(a, b, c, d: f32)->f64
        {
            let first  = cast(f64, a) * cast(f64, b)
            let second = cast(f64, c) * cast(f64, d)
            return first - second
        }

        let m = .toWorld
        var cofactors: [9] f64
        for row in 3_u32
        {
            for column in 3_u32
            {
                let r1 = ((column + 1) % 3) * 4
                let r2 = ((column + 2) % 3) * 4
                let c1 = (row + 1) % 3
                let c2 = (row + 2) % 3
                cofactors[row * 3 + column] = cofactor(m[r1 + c1], m[r2 + c2], m[r1 + c2], m[r2 + c1])
            }
        }

        // The first column of the transform against the first row of its cofactors.
        var determinant = 0_f64
        for row in 3
        {
            determinant = Math.mulAdd(cast(f64, m[row * 4]), cofactors[row], determinant)
        }

        if determinant == 0 or not Math.isFinite(determinant)
        {
            return false
        }

        for row in 3
        {
            var offset = 0_f64
            for column in 3
            {
                let value = cofactors[row * 3 + column] / determinant
                .toObject[row * 4 + column] = cast(f32, value)
                offset = Math.mulAdd(value, cast(f64, m[column * 4 + 3]), offset)
            }

            .toObject[row * 4 + 3] = cast(f32, 0_f64 - offset)
        }

        for i in 12
        {
            if not Math.isFinite(.toObject[i]) or not Math.isFinite(.toWorld[i])
            {
                return false
            }
        }

        return true
    }

    // Returns the box of the instance in the world, empty when it is inactive.
    mtd const bounds()->Box
    {
        var result: Box
        if not .level
        {
            return result
        }

        let object = .level.bounds()
        if object.isEmpty()
        {
            return result
        }

        for row in 3
        {
            var lo = cast(f64, .toWorld[row * 4 + 3])
            var hi = lo
            for column in 3
            {
                let first  = cast(f64, .toWorld[row * 4 + column]) * cast(f64, object.lo[column])
                let second = cast(f64, .toWorld[row * 4 + column]) * cast(f64, object.hi[column])
                lo += Math.min(first, second)
                hi += Math.max(first, second)
            }

            if Math.max(Math.abs(lo), Math.abs(hi)) > MaxCoordinate
            {
                return Box{}
            }

            result.lo[row] = cast(f32, lo)
            result.hi[row] = cast(f32, hi)
        }

        return result
    }
}

// Largest coordinate of an active primitive or instance. The sums and products of the builds and of
// the tests stay far from the end of the floats below it.
internal const MaxCoordinate = 1e18_f32

// Returns whether the three coordinates of a point are finite.
internal func isFinite(point: [3] f32)->bool
{
    return Math.isFinite(point[0]) and Math.isFinite(point[1]) and Math.isFinite(point[2])
}
