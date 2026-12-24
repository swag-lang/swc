#global public
#global namespace DebugDraw

using Core, Core.Math

/*
A shape the overlay draws as one instance: a built-in shape or a mesh registered with
[[Prism.DebugDraw.Overlay.registerShape]].

Each shape is stored once on the device, as its edges and as its faces, and each instance written
holds only its transform and its color, so a frame of a hundred thousand boxes uploads a hundred
thousand transforms. Each constant below says where its shape lies before its transform.
*/
struct Shape
{
    public id: u32     // Built-in shapes first, then registered ones in the order of their registration.
}

impl Shape
{
    const Box:        Shape = {0}     // The cube from -1 to 1 on every axis.
    const Sphere:     Shape = {1}     // The sphere of radius one around the origin.
    const Hemisphere: Shape = {2}     // The top half of [[Prism.DebugDraw.Shape.Sphere]], open at its base.
    const Cylinder:   Shape = {3}     // The cylinder of radius one around Y, from -1 to 1, with its caps.
    const Tube:       Shape = {4}     // The side of [[Prism.DebugDraw.Shape.Cylinder]], its edges four lines along Y.
    const Cone:       Shape = {5}     // The cone around Y, its base of radius one at zero and its apex at one.
    const Disc:       Shape = {6}     // The disc of radius one around the origin, facing Y.
    const Plane:      Shape = {7}     // The square from -1 to 1 on X and Z, facing Y.
}

// How a shape is drawn.
enum ShapeMode: u8
{
    Wire      // Its edges, as lines of the width given.
    Solid     // Its faces, shaded by how they face the camera.
    Both      // Its faces, faint, under its edges.
}

// Alpha of the faces of a shape drawn as [[Prism.DebugDraw.ShapeMode.Both]], scaling the color's.
const BothFaceAlpha: f32 = 0.25

// One shape as the shaders read it: two records.
#[Swag.NoDoc]
struct Instance
{
    rows:  [3] Vector4     // World X, Y and Z of a point of the shape, each from its X, Y, Z and one.
    color: u32
    width: f32
    pad:   [2] u32
}

#assert(#sizeof(Instance) == 2 * #sizeof(Record))

// Shapes drawn as instances, and shapes drawn with lines.
impl Writer
{
    // Most segments of a curve drawn with lines.
    const MaxSegments = 256_u32

    // Adds `shape`, placed by `transform`; `width` is the width of its edges in pixels.
    mtd shape(shape: Shape, transform: Matrix4x4, color: Vector4, mode: ShapeMode = .Wire, width: f32 = 1, style: Style = {})
    {
        var instance = Instance{width: width}
        for k in 3
        {
            instance.rows[k] = {transform.m[0, k], transform.m[1, k], transform.m[2, k], transform.m[3, k]}
        }

        if mode != .Wire
        {
            var faces = color
            if mode == .Both
            {
                faces.w *= BothFaceAlpha
            }

            instance.color = packColor(faces)
            .addShape(.Solid, style, shape.id, instance)
        }

        if mode != .Solid
        {
            instance.color = packColor(color)
            .addShape(.Wire, style, shape.id, instance)
        }
    }

    // Adds the box `bounds`.
    mtd box(bounds: Bounds, color: Vector4, mode: ShapeMode = .Wire, width: f32 = 1, style: Style = {})
    {
        .box(bounds, Matrix4x4.createIdentity(), color, mode, width, style)
    }

    // Adds the box `bounds`, placed by `transform`.
    mtd box(bounds: Bounds, transform: Matrix4x4, color: Vector4, mode: ShapeMode = .Wire, width: f32 = 1, style: Style = {})
    {
        if bounds.isEmpty()
        {
            return
        }

        let local = Matrix4x4.createScale((bounds.max - bounds.min) * 0.5).multiplied(Matrix4x4.createTranslation((bounds.min + bounds.max) * 0.5))
        .shape(Shape.Box, local.multiplied(transform), color, mode, width, style)
    }

    // Adds the sphere of `radius` around `center`; drawn as wire, it is three circles.
    mtd sphere(center: Vector3, radius: f32, color: Vector4, mode: ShapeMode = .Wire, width: f32 = 1, style: Style = {})
    {
        .shape(Shape.Sphere, placed({radius, 0, 0}, {0, radius, 0}, {0, 0, radius}, center), color, mode, width, style)
    }

    // Adds the cylinder of `radius` around the segment from `a` to `b`.
    mtd cylinder(a, b: Vector3, radius: f32, color: Vector4, mode: ShapeMode = .Wire, width: f32 = 1, style: Style = {})
    {
        let axes = axisFrame(b - a, radius)
        .shape(Shape.Cylinder, placed(axes.x, (b - a) * 0.5, axes.z, (a + b) * 0.5), color, mode, width, style)
    }

    // Adds the cone of `radius` at `base`, pointing at `apex`.
    mtd cone(base, apex: Vector3, radius: f32, color: Vector4, mode: ShapeMode = .Wire, width: f32 = 1, style: Style = {})
    {
        let axes = axisFrame(apex - base, radius)
        .shape(Shape.Cone, placed(axes.x, apex - base, axes.z, base), color, mode, width, style)
    }

    // Adds the capsule of `radius` around the segment from `a` to `b`: three shapes.
    mtd capsule(a, b: Vector3, radius: f32, color: Vector4, mode: ShapeMode = .Wire, width: f32 = 1, style: Style = {})
    {
        let axis   = b - a
        let length = axis.length()
        if length <= 0
        {
            .sphere(a, radius, color, mode, width, style)
            return
        }

        let up   = axis * (radius / length)
        let axes = axisFrame(axis, radius)
        .shape(Shape.Tube, placed(axes.x, axis * 0.5, axes.z, (a + b) * 0.5), color, mode, width, style)
        .shape(Shape.Hemisphere, placed(axes.x, up, axes.z, b), color, mode, width, style)
        .shape(Shape.Hemisphere, placed(axes.x, -up, axes.z, a), color, mode, width, style)
    }

    // Adds the disc of `radius` around `center`, facing `normal`.
    mtd disc(center, normal: Vector3, radius: f32, color: Vector4, mode: ShapeMode = .Wire, width: f32 = 1, style: Style = {})
    {
        let axes = axisFrame(normal, radius)
        .shape(Shape.Disc, placed(axes.x, normal.normalizedOrZero() * radius, axes.z, center), color, mode, width, style)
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

    // Returns the transform that places the X, Y and Z of a shape at `x`, `y` and `z`, its origin
    // at `origin`.
    func placed(x, y, z, origin: Vector3)->Matrix4x4
    {
        var result = Matrix4x4.createIdentity()
        let rows: [4] Vector3 = [x, y, z, origin]
        for row, i in rows
        {
            result.m[i, 0] = row.x
            result.m[i, 1] = row.y
            result.m[i, 2] = row.z
        }

        return result
    }

    // Returns two axes across `axis`, `radius` long, that make a right-handed frame with it.
    func axisFrame(axis: Vector3, radius: f32)->{ x: Vector3, z: Vector3 }
    {
        let frame = basis(axis)
        return {frame.u * radius, frame.u.cross(axis.normalizedOrZero()) * radius}
    }

    // Appends `instance` to an open block of `kind` and `shape`.
    mtd addShape(kind: RecordKind, style: Style, shape: u32, instance: Instance)
    {
        let block = .room(kind, style, shape, 2)
        if not block
        {
            return
        }

        Memory.copy(ref block.records[block.used], ref instance, #sizeof(Instance))
        block.used += 2

        // The shape lies within its radius times the norm of its transform from its origin.
        var norm: f32 = 0
        for row in instance.rows
        {
            norm += row.x * row.x + row.y * row.y + row.z * row.z
        }

        enclose(block, {instance.rows[0].w, instance.rows[1].w, instance.rows[2].w})
        block.reach  = Math.max(block.reach, Math.sqrt(norm))
        block.pixels = Math.max(block.pixels, instance.width * 0.5 + 1)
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
