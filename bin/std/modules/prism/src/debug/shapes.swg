#global public
#global namespace DebugDraw

using Core, Core.Math

// Shapes drawn with lines.
impl Writer
{
    // Most segments of a curve: circles and the rings of spheres.
    const MaxSegments = 256_u32

    // Adds the twelve edges of `bounds`.
    mtd box(bounds: Bounds, color: Vector4, width: f32 = 1, style: Style = {})
    {
        .box(bounds, Matrix4x4.createIdentity(), color, width, style)
    }

    // Adds the twelve edges of `bounds`, placed by `transform`.
    mtd box(bounds: Bounds, transform: Matrix4x4, color: Vector4, width: f32 = 1, style: Style = {})
    {
        if bounds.isEmpty()
        {
            return
        }

        var corners: [8] Vector3
        for i in 8
        {
            let corner = Vector3{(i & 1) ? bounds.max.x : bounds.min.x, (i & 2) ? bounds.max.y : bounds.min.y, (i & 4) ? bounds.max.z : bounds.min.z}
            corners[i] = transform.transformPoint(corner)
        }

        // Each edge joins two corners whose indices differ by one bit.
        let packed = packColor(color)
        for i in 8
        {
            for bit in [1, 2, 4]
            {
                if not (i & bit)
                {
                    .add(.Line, style, Record{a: corners[i], color: packed, b: corners[i | bit], width: width})
                }
            }
        }
    }

    // Adds the axes of `transform` from its origin, `size` long: X red, Y green, Z blue.
    mtd axes(transform: Matrix4x4, size: f32 = 1, width: f32 = 2, style: Style = {})
    {
        let origin = transform.transformPoint({0, 0, 0})
        .line(origin, transform.transformPoint({size, 0, 0}), {0.9, 0.2, 0.2, 1}, width, style)
        .line(origin, transform.transformPoint({0, size, 0}), {0.3, 0.85, 0.3, 1}, width, style)
        .line(origin, transform.transformPoint({0, 0, size}), {0.25, 0.45, 0.95, 1}, width, style)
    }

    // Adds a circle of `radius` around `center`, in the plane facing `normal`, with `segments` lines.
    mtd circle(center: Vector3, normal: Vector3, radius: f32, color: Vector4, segments: u32 = 32, width: f32 = 1, style: Style = {})
    {
        let axes = basis(normal)
        .ring(center, axes.u * radius, axes.v * radius, packColor(color), segments, width, style)
    }

    // Adds three circles of `radius` around `center`, one in each plane of the axes.
    mtd sphere(center: Vector3, radius: f32, color: Vector4, segments: u32 = 32, width: f32 = 1, style: Style = {})
    {
        let packed = packColor(color)
        .ring(center, {radius, 0, 0}, {0, radius, 0}, packed, segments, width, style)
        .ring(center, {0, radius, 0}, {0, 0, radius}, packed, segments, width, style)
        .ring(center, {0, 0, radius}, {radius, 0, 0}, packed, segments, width, style)
    }

    // Adds an arrow from `tail` to `head`, its head a fifth of its length unless `headSize` is given.
    mtd arrow(tail, head: Vector3, color: Vector4, headSize: f32 = 0, width: f32 = 1, style: Style = {})
    {
        let direction = head - tail
        let length    = direction.length()
        let packed    = packColor(color)
        .add(.Line, style, Record{a: tail, color: packed, b: head, width: width})
        if length <= 0
        {
            return
        }

        let size    = headSize > 0 ? headSize : length * 0.2
        let forward = direction * (1 / length)
        let axes    = basis(forward)
        let back    = head - forward * size
        let spread  = size * 0.35
        let tips: [4] Vector3 = [back + axes.u * spread, back - axes.u * spread, back + axes.v * spread, back - axes.v * spread]
        for end in tips
        {
            .add(.Line, style, Record{a: head, color: packed, b: end, width: width})
        }
    }

    // Adds three lines `size` long crossing at `position`, along the axes.
    mtd cross(position: Vector3, size: f32, color: Vector4, width: f32 = 1, style: Style = {})
    {
        let half   = size * 0.5
        let packed = packColor(color)
        .add(.Line, style, Record{a: position - Vector3{half, 0, 0}, color: packed, b: position + Vector3{half, 0, 0}, width: width})
        .add(.Line, style, Record{a: position - Vector3{0, half, 0}, color: packed, b: position + Vector3{0, half, 0}, width: width})
        .add(.Line, style, Record{a: position - Vector3{0, 0, half}, color: packed, b: position + Vector3{0, 0, half}, width: width})
    }

    // Adds the edges of the volume a camera sees, from the inverse of its view-projection.
    //
    // The volume is the clip-space cube from -1 to 1 on every axis, as [[Prism.OrbitCamera]]
    // projects it.
    mtd frustum(inverseViewProjection: Matrix4x4, color: Vector4, width: f32 = 1, style: Style = {})
    {
        var corners: [8] Vector3
        for i in 8
        {
            let corner = Vector3{(i & 1) ? 1.0 : -1.0, (i & 2) ? 1.0 : -1.0, (i & 4) ? 1.0 : -1.0}
            corners[i] = inverseViewProjection.transformPoint(corner)
        }

        let packed = packColor(color)
        for i in 8
        {
            for bit in [1, 2, 4]
            {
                if not (i & bit)
                {
                    .add(.Line, style, Record{a: corners[i], color: packed, b: corners[i | bit], width: width})
                }
            }
        }
    }
}

private impl Writer
{
    // Returns two unit vectors that make a right-handed basis with `normal`.
    func basis(normal: Vector3)->{ u: Vector3, v: Vector3 }
    {
        let n    = normal.normalizedOrZero()
        let seed = Math.abs(n.y) < 0.9 ? Vector3{0, 1, 0} : Vector3{1, 0, 0}
        let u    = seed.cross(n).normalizedOrZero()
        return {u, n.cross(u)}
    }

    // Adds the closed curve `center + cos(t) * u + sin(t) * v`, with `segments` lines.
    mtd ring(center, u, v: Vector3, color: u32, segments: u32, width: f32, style: Style)
    {
        let count    = Math.clamp(segments, 3, MaxSegments)
        let step     = Math.ConstF32.TwoPi / cast(f32, count)
        var previous = center + u
        for i in 1 to count
        {
            let angle   = step * cast(f32, i)
            let current = center + u * Math.cos(angle) + v * Math.sin(angle)
            .add(.Line, style, Record{a: previous, color: color, b: current, width: width})
            previous = current
        }
    }
}
