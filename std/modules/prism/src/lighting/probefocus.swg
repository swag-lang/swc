#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// A small sample of the surfaces in front of the camera, taken from the same
// triangles as the probe traces. No depth readback or per-frame allocation.
struct ProbeFocus
{
    center:    Vector3
    width:     f32
    height:    f32
    depth:     f32
    farOffset: Vector3     // Horizontal reach from the median toward the farther visible receivers.
}

impl ProbeFocus
{
    // Use the median depth so a gap through a door or a single foreground
    // object cannot place the volume in another room. Each ray starts at the
    // near plane, which also handles an orthographic camera.
    func measure(scene: *const RayScene, projection: Matrix4x4)->ProbeFocus
    {
        if scene.tlasNodes.isEmpty() or scene.instances.isEmpty()
        {
            return {}
        }

        let geometry = scene.focusGeometry()
        let inverse = projection.inverted()
        let tlas    = scene.tlasNodes.toSlice()
        let near    = inverse.transformPoint({0, 0, -1})
        let middle  = inverse.transformPoint({0, 0, 0})
        let segment = middle - near
        let forward = segment.normalized()
        let step    = segment.length()
        let start   = (inverse.transformPoint({1, 0, -1}) - near).length()
        let end     = (inverse.transformPoint({1, 0, 0}) - middle).length()
        let far     = inverse.transformVector({0, 0, 1, 1})
        let limit   = far.w > 0 ? (Vector3{far.x, far.y, far.z} / far.w - near).dot(forward) : Swag.F32.Max

        var depths:  [25] f32
        var heights: [25] f32
        var hits = 0_u32
        for row in 5
        {
            for column in 5
            {
                let x   = (cast(f32, column) - 2) * 0.32
                let y   = (cast(f32, row) - 2) * 0.32
                let hit = traceReceiver(scene, ref geometry, tlas, inverse, x, y, step, limit)
                if hit.depth < limit
                {
                    var i = hits
                    while i and depths[i - 1] > hit.depth
                    {
                        depths[i]  = depths[i - 1]
                        heights[i] = heights[i - 1]
                        i          -= 1
                    }

                    depths[i]  = hit.depth
                    heights[i] = hit.height
                    hits       += 1
                }
            }
        }

        if not hits
        {
            return {}
        }

        // A ground plane can fill the image below the horizon without
        // crossing the center ray. Anchor the grid on the actual receivers.
        // Keep distant surfaces beyond the current room out of this span.
        let depth = depths[(hits - 1) / 2]
        var low   = heights[0]
        var high  = low
        for i in hits
        {
            if depths[i] > depth * 1.5
            {
                break
            }

            low  = Math.min(low, heights[i])
            high = Math.max(high, heights[i])
        }

        var center = near + forward * depth
        center.y = (low + high) * 0.5

        // A distant surface along the viewing direction may fall between the
        // coarse rays. Sample closer to the center without changing the median
        // used by the near grid. Ignore a single distant hit through a gap.
        var furthest = depths[hits - 1]
        var farDepth = depths[Math.max(hits, 2) - 2]
        for sample in [Vector2{-0.12, 0}, Vector2{0.12, 0}, Vector2{0, -0.12}, Vector2{0, 0.12}]
        {
            let hit = traceReceiver(scene, ref geometry, tlas, inverse, sample.x, sample.y, step, limit)
            if hit.depth < limit
            {
                farDepth = Math.max(farDepth, Math.min(furthest, hit.depth))
                furthest = Math.max(furthest, hit.depth)
            }
        }

        var farOffset = forward * (farDepth - depth)
        farOffset.y = 0
        return {center, 2 * (start + (end - start) * (depth / step)), high - low, depth, farOffset}
    }
}

private func traceReceiver(scene: *const RayScene, geometry: *const RayFocusGeometry, tlas: [..] const Gpu.BvhNode, inverse: Matrix4x4, x, y, step, limit: f32)->struct {depth, height: f32}
{
    let origin    = inverse.transformPoint({x, y, -1})
    let direction = (inverse.transformPoint({x, y, 0}) - origin) / step
    var ray       = FocusRay{closest: limit}
    ray.trace(scene, geometry, tlas, 0, origin, direction, true)
    if ray.truncated
    {
        return {limit, 0}
    }

    return {ray.closest, origin.y + direction.y * ray.closest}
}

private struct FocusRay
{
    truncated: bool
    closest:   f32
    budget:    u32 = 768
    oneSided:  bool     // The instance being traced draws no back faces.
    extra:     u32      // Optional attributes carrying the vertex alpha of a masked draw.
    cutoff:    f32
}

private impl FocusRay
{
    mtd const entry(node: *const Gpu.BvhNode, origin, direction: Vector3)->f32
    {
        var first = 0_f32
        var last  = .closest
        for axis in 3
        {
            let component = Gpu.axisOf(direction, axis)
            let lo        = Gpu.axisOf(node.lo, axis) - Gpu.axisOf(origin, axis)
            let hi        = Gpu.axisOf(node.hi, axis) - Gpu.axisOf(origin, axis)
            if component == 0
            {
                if lo > 0 or hi < 0
                {
                    return Swag.F32.Max
                }

                continue
            }

            let a = lo / component
            let b = hi / component
            first = Math.max(first, Math.min(a, b))
            last  = Math.min(last, Math.max(a, b))
            if first > last
            {
                return Swag.F32.Max
            }
        }

        return first
    }

    // Keep the ray parameter in view units even in scaled instances. Visit nearer
    // boxes first and reject a partial result only if a live branch was skipped.
    mtd trace(scene: *const RayScene, geometry: *const RayFocusGeometry, nodes: [..] const Gpu.BvhNode, index: u32, origin, direction: Vector3, top: bool, distance: f32 = -1)
    {
        let node = ref nodes[index]
        let near = distance < 0 ? .entry(node, origin, direction) : distance
        if near >= .closest
        {
            return
        }

        if not .budget
        {
            .truncated = true
            return
        }

        .budget -= 1
        if not node.count
        {
            let a     = .entry(ref nodes[node.first], origin, direction)
            let b     = .entry(ref nodes[node.first + 1], origin, direction)
            let first = a <= b ? node.first : node.first + 1
            let last  = a <= b ? node.first + 1 : node.first
            .trace(scene, geometry, nodes, first, origin, direction, top, Math.min(a, b))
            .trace(scene, geometry, nodes, last, origin, direction, top, Math.max(a, b))
            return
        }

        for item in node.first until node.first + node.count
        {
            if not .budget
            {
                .truncated = true
                return
            }

            .budget -= 1
            if top
            {
                let instance  = ref scene.ordered[item]
                let primitive = geometry.primitive(instance.primitive)
                if instance.deforming() or
                   not primitive.triangleCount or
                   scene.materials[primitive.material].flags & (RayScene.BlendedFlag | RayScene.ClosedGlassFlag)
                {
                    continue
                }

                // Texture coverage can only reduce the material and vertex
                // opacity. Reject known holes without a texture readback.
                let material = ref scene.materials[primitive.material]
                .extra = 0
                if material.flags & RayScene.MaskedFlag
                {
                    if material.baseColor.w < material.alphaCutoff
                    {
                        continue
                    }

                    if material.baseColor.w > 0
                    {
                        .extra  = primitive.extraOffset
                        .cutoff = material.alphaCutoff / material.baseColor.w
                    }
                }

                .oneSided = not (material.flags & RayScene.DoubleSidedFlag)
                let rows = instance.toObject
                let o    = Vector4{origin.x, origin.y, origin.z, 1}
                let d    = Vector4{direction.x, direction.y, direction.z, 0}
                .trace(scene, geometry, geometry.nodes, primitive.root, {rows[0].dot(o), rows[1].dot(o), rows[2].dot(o)}, {rows[0].dot(d), rows[1].dot(d), rows[2].dot(d)}, false)
                continue
            }

            let triangle = geometry.triangles[item]
            let va       = ref geometry.vertices[triangle.a]
            let vb       = ref geometry.vertices[triangle.b]
            let vc       = ref geometry.vertices[triangle.c]

            // The raster reverses its front winding for a mirrored instance.
            // In object space the triangle order always gives that front.
            let a = va.position
            let b = vb.position - a
            let c = vc.position - a
            let p = direction.cross(c)
            let determinant = b.dot(p)
            if determinant == 0 or (.oneSided and determinant < 0)
            {
                continue
            }

            let offset = origin - a
            let u      = offset.dot(p) / determinant
            let q      = offset.cross(b)
            let v      = direction.dot(q) / determinant
            let t      = c.dot(q) / determinant
            if u >= 0 and v >= 0 and u + v <= 1 and t > 0 and t < .closest
            {
                if .extra
                {
                    let alpha = geometry.vertices[triangle.a + .extra].tangent.w * (1 - u - v) +
                                geometry.vertices[triangle.b + .extra].tangent.w * u +
                                geometry.vertices[triangle.c + .extra].tangent.w * v
                    if alpha < .cutoff
                    {
                        continue
                    }
                }

                .closest = t
            }
        }
    }
}
