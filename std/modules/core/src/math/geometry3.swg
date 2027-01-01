#global namespace Math
#global namespace Geometry
#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

private func normalizedDirectionOrZero(value: Vector3)->Vector3
{
    let scale = Math.max(Math.abs(value.x), Math.abs(value.y), Math.abs(value.z))
    if scale == 0
    {
        return Vector3.Zero
    }

    let scaled = value / scale
    return scaled / sqrt(scaled.lengthSquared())
}

// A ray with an origin and a direction; points along it are `origin + direction * distance`.
struct Ray3
{
    public origin:    Vector3     // Point where the ray begins.
    public direction: Vector3     // Direction scaled by the ray's parameterization.
}

impl Ray3
{
    // Returns the point at parameter `distance` along this ray.
    mtd const pointAt(distance: f32)->Vector3 => .origin + .direction * distance

    // Returns the nearest point on the forward ray to `point`.
    mtd const closestPoint(point: Vector3)->Vector3
    {
        let lengthSquared = .direction.lengthSquared()
        if lengthSquared == 0
        {
            return .origin
        }

        let parameter = Math.max(0_f32, (point - .origin).dot(.direction) / lengthSquared)
        return .pointAt(parameter)
    }

    // Returns the squared distance from `point` to the forward ray.
    mtd const distanceSquaredTo(point: Vector3)->f32 => .closestPoint(point).distanceSquaredTo(point)
}

// A plane represented by a unit normal and signed distance from the origin.
//
// Points on the plane satisfy `normal.dot(point) == distance`.
struct Plane3
{
    public normal:   Vector3     // Unit normal that points toward the positive half-space.
    public distance: f32         // Signed origin offset: `normal.dot(point) == distance` on the plane.
}

impl Plane3
{
    // Creates a plane through `point` with the given normal; a zero normal produces the X plane.
    func fromPointNormal(point, normal: Vector3)->Plane3
    {
        let unitNormal = normalizedDirectionOrZero(normal)
        if unitNormal.isZero()
        {
            return Plane3{Vector3.UnitX, point.x}
        }

        return Plane3{unitNormal, unitNormal.dot(point)}
    }

    // Creates the plane through three non-collinear points.
    func fromPoints(a, b, c: Vector3)->Plane3
    {
        let normal = normalizedDirectionOrZero((b - a).cross(c - a))
        Swag.assert(not normal.isZero())
        return Plane3{normal, normal.dot(a)}
    }

    // Returns the signed distance of `point` from this plane.
    mtd const signedDistanceTo(point: Vector3)->f32 => .normal.dot(point) - .distance

    // Returns the orthogonal projection of `point` onto this plane.
    mtd const project(point: Vector3)->Vector3 => point - .normal * .signedDistanceTo(point)

    // Intersects this plane with a ray and returns whether the forward ray has a unique hit.
    //
    // `distance` is the ray parameter, so it is a world distance only for unit directions.
    mtd const intersect(ray: Ray3)->struct { intersects: bool, distance: f32, point: Vector3 }
    {
        let denominator = .normal.dot(ray.direction)
        if denominator == 0
        {
            return {intersects: false, distance: 0, point: ray.origin}
        }

        let distance = (.distance - .normal.dot(ray.origin)) / denominator
        if distance < 0
        {
            return {intersects: false, distance: distance, point: ray.pointAt(distance)}
        }

        return {intersects: true, distance: distance, point: ray.pointAt(distance)}
    }
}

// Extracts one clip boundary: the last column of `worldToClip` plus or minus the column of an axis.
//
// `side` is 1 for the lower boundary of the axis and -1 for the upper one.
private func frustumPlane(worldToClip: Matrix4x4, axis: u32, side: f32)->Plane3
{
    var coefficients: [4] f32
    for row in 4
    {
        coefficients[row] = worldToClip.m[row, 3] + side * worldToClip.m[row, axis]
    }

    let normal = Vector3{coefficients[0], coefficients[1], coefficients[2]}

    // With infinite perspective, W - Z is a positive constant over all finite points.
    if axis == 2 and side == -1 and normal.isZero() and coefficients[3] > 0
    {
        return Plane3{{}, -1}
    }

    let length = normal.length()
    if length >= Swag.F32.MinNormal and Math.isFinite(length)
    {
        return Plane3{normal / length, -coefficients[3] / length}
    }

    // A finite clip matrix may produce an out-of-range plane coefficient or length.
    var wide: [4] f64
    for row in 4
    {
        wide[row] = cast(f64, worldToClip.m[row, 3]) + cast(f64, side) * worldToClip.m[row, axis]
    }

    let magnitude = Math.sqrt(wide[0] * wide[0] + wide[1] * wide[1] + wide[2] * wide[2])
    Swag.assert(magnitude > 0)
    return Plane3{{cast(f32, wide[0] / magnitude), cast(f32, wide[1] / magnitude), cast(f32, wide[2] / magnitude)},
                  cast(f32, -wide[3] / magnitude)}
}

// A sphere described by its center and nonnegative radius.
struct Sphere3
{
    public center: Vector3     // Center of the sphere.
    public radius: f32         // Radius; callers must keep it nonnegative.
}

impl Sphere3
{
    // Returns the distance from `point` to the surface, negative inside the sphere.
    mtd const signedDistanceTo(point: Vector3)->f32 => .center.distanceTo(point) - .radius

    // Returns the nearest point in this sphere to `point`.
    mtd const closestPoint(point: Vector3)->Vector3
    {
        Swag.assert(.radius >= 0)
        let offset = point - .center
        let distanceSquared = offset.lengthSquared()
        if distanceSquared <= .radius * .radius or distanceSquared == 0
        {
            return point
        }

        return .center + offset * (.radius / sqrt(distanceSquared))
    }

    // Returns whether `point` lies inside or on this sphere.
    mtd const contains(point: Vector3)->bool
    {
        Swag.assert(.radius >= 0)
        return .center.distanceSquaredTo(point) <= .radius * .radius
    }

    // Returns whether this sphere overlaps `other`, including tangency.
    mtd const intersects(other: Sphere3)->bool
    {
        Swag.assert(.radius >= 0 and other.radius >= 0)
        let radius = .radius + other.radius
        return .center.distanceSquaredTo(other.center) <= radius * radius
    }

    // Returns whether this sphere overlaps `bounds`, including tangency.
    mtd const intersects(bounds: Bounds3)->bool
    {
        Swag.assert(.radius >= 0)
        if not bounds.isValid()
        {
            return false
        }

        return .center.distanceSquaredTo(bounds.closestPoint(.center)) <= .radius * .radius
    }

    // Returns whether this sphere touches or crosses `plane`.
    mtd const intersects(plane: Plane3)->bool
    {
        Swag.assert(.radius >= 0)
        return Math.abs(plane.signedDistanceTo(.center)) <= .radius
    }
}

// Returns half the length `bounds` covers along the unit direction `normal`.
private func projectedRadius(bounds: Bounds3, normal: Vector3)->f32
{
    let extents = bounds.extents()
    return Math.abs(normal.x) * extents.x + Math.abs(normal.y) * extents.y + Math.abs(normal.z) * extents.z
}

// Narrows the ray parameters `near` and `far` to the slab between `min` and `max` along one axis.
//
// Returns false when the ray runs parallel to the slab and outside it.
#[Swag.Inline]
private func clipToSlab(origin, direction, min, max: f32, near, far: *f32)->bool
{
    if direction == 0
    {
        return origin >= min and origin <= max
    }

    let inverse = 1 / direction
    let a       = (min - origin) * inverse
    let b       = (max - origin) * inverse
    deref near = Math.max(deref near, Math.min(a, b))
    deref far  = Math.min(deref far, Math.max(a, b))
    return true
}

// An axis-aligned 3D box described by inclusive minimum and maximum corners.
struct Bounds3
{
    public min: Vector3     // Inclusive lower corner.
    public max: Vector3     // Inclusive upper corner.
}

impl Bounds3
{
    // Returns the distance from `point` to the surface of the box, negative inside it. The bounds must be valid.
    mtd const signedDistanceTo(point: Vector3)->f32
    {
        let outside = Vector3.max(.min - point, point - .max)
        let nearest = Math.max(outside.x, outside.y, outside.z)
        return Vector3.max(outside, Vector3.Zero).length() + Math.min(nearest, 0)
    }

    // Creates an empty box that can be expanded with [[Core.Math.Geometry.Bounds3.includePoint]].
    func createEmpty()->Bounds3 => Bounds3{Vector3.Max, Vector3.Min}

    // Returns whether every minimum component is no greater than its matching maximum.
    mtd const isValid()->bool => .min.x <= .max.x and .min.y <= .max.y and .min.z <= .max.z

    // Returns the side lengths, or zero for an invalid box.
    mtd const size()->Vector3
    {
        if not .isValid()
        {
            return Vector3.Zero
        }

        return .max - .min
    }

    // Returns the midpoint, or zero for an invalid box.
    mtd const center()->Vector3
    {
        if not .isValid()
        {
            return Vector3.Zero
        }

        // Halving before addition keeps a representable midpoint from overflowing.
        return .min * 0.5 + .max * 0.5
    }

    // Returns half of each side length, or zero for an invalid box.
    mtd const extents()->Vector3
    {
        if not .isValid()
        {
            return Vector3.Zero
        }

        // Halving before subtraction keeps representable extents finite when the full size is not.
        return .max * 0.5 - .min * 0.5
    }

    // Returns the volume, or zero for an invalid box.
    mtd const volume()->f32
    {
        let dimensions = .size()
        return dimensions.x * dimensions.y * dimensions.z
    }

    // Returns the total surface area, or zero for an invalid box.
    mtd const surfaceArea()->f32
    {
        let dimensions = .size()
        return 2 * (dimensions.x * dimensions.y + dimensions.y * dimensions.z + dimensions.z * dimensions.x)
    }

    // Returns whether this box contains `point`, including its boundary.
    mtd const contains(point: Vector3)->bool
    {
        return .isValid() and
               point.x >= .min.x and
               point.x <= .max.x and
               point.y >= .min.y and
               point.y <= .max.y and
               point.z >= .min.z and
               point.z <= .max.z
    }

    // Returns whether this box overlaps `other`, including touching faces, edges, or corners.
    mtd const intersects(other: Bounds3)->bool
    {
        return .isValid() and
               other.isValid() and
               .min.x <= other.max.x and
               .max.x >= other.min.x and
               .min.y <= other.max.y and
               .max.y >= other.min.y and
               .min.z <= other.max.z and
               .max.z >= other.min.z
    }

    // Returns whether this box overlaps `sphere`, including tangency.
    mtd const intersects(sphere: Sphere3)->bool => sphere.intersects(me)

    // Returns whether this box touches or crosses `plane`.
    mtd const intersects(plane: Plane3)->bool
    {
        if not .isValid()
        {
            return false
        }

        return Math.abs(plane.signedDistanceTo(.center())) <= projectedRadius(me, plane.normal)
    }

    // Returns the nearest point in this box to `point`; an invalid box returns `point` unchanged.
    mtd const closestPoint(point: Vector3)->Vector3
    {
        if not .isValid()
        {
            return point
        }

        return Vector3{
            Math.clamp(point.x, .min.x, .max.x),
            Math.clamp(point.y, .min.y, .max.y),
            Math.clamp(point.z, .min.z, .max.z)}
    }

    // Expands this box to include `point`.
    mtd includePoint(point: Vector3)
    {
        .min = Vector3.min(.min, point)
        .max = Vector3.max(.max, point)
    }

    // Returns the smallest box containing both this box and `other`.
    mtd const merged(other: Bounds3)->Bounds3
    {
        if not .isValid()
        {
            return other
        }

        if not other.isValid()
        {
            return me
        }

        return Bounds3{Vector3.min(.min, other.min), Vector3.max(.max, other.max)}
    }

    // Intersects this box with a ray using the slab method.
    //
    // `distance` is the first forward parameter, or the exit parameter when the ray starts inside.
    // A miss returns false.
    mtd const intersect(ray: Ray3)->struct { intersects: bool, distance: f32, point: Vector3 }
    {
        if not .isValid()
        {
            return {intersects: false, distance: 0, point: ray.origin}
        }

        if ray.direction.isZero()
        {
            let containsOrigin = .contains(ray.origin)
            return {intersects: containsOrigin, distance: 0, point: ray.origin}
        }

        var near = -Swag.F32.Max
        var far  = Swag.F32.Max
        let hitsEverySlab = clipToSlab(ray.origin.x, ray.direction.x, .min.x, .max.x, ref near, ref far) and
                            clipToSlab(ray.origin.y, ray.direction.y, .min.y, .max.y, ref near, ref far) and
                            clipToSlab(ray.origin.z, ray.direction.z, .min.z, .max.z, ref near, ref far)
        if not hitsEverySlab or near > far or far < 0
        {
            return {intersects: false, distance: 0, point: ray.origin}
        }

        let distance = near < 0 ? far : near
        return {intersects: true, distance: distance, point: ray.pointAt(distance)}
    }
}

// A view frustum represented by six inward-facing planes.
// A projection with no far boundary has a zero far normal and a negative far distance.
// The other planes have unit normals.
struct Frustum3
{
    public left, right, bottom, top, near, far: Plane3     // Clip boundary planes; their positive side is inside.
}

impl Frustum3
{
    // Extracts a frustum with a clip-space depth range of [-1, 1] from a world-to-clip row-vector matrix.
    func fromMatrix(worldToClip: Matrix4x4)->Frustum3
    {
        return Frustum3{
            left: frustumPlane(worldToClip, 0, 1),
            right: frustumPlane(worldToClip, 0, -1),
            bottom: frustumPlane(worldToClip, 1, 1),
            top: frustumPlane(worldToClip, 1, -1),
            near: frustumPlane(worldToClip, 2, 1),
            far: frustumPlane(worldToClip, 2, -1)}
    }

    // Returns whether `point` lies inside or on all six clip planes.
    mtd const contains(point: Vector3)->bool
    {
        return .left.signedDistanceTo(point) >= 0 and
               .right.signedDistanceTo(point) >= 0 and
               .bottom.signedDistanceTo(point) >= 0 and
               .top.signedDistanceTo(point) >= 0 and
               .near.signedDistanceTo(point) >= 0 and
               .far.signedDistanceTo(point) >= 0
    }

    // Returns whether `bounds` may intersect the frustum, rejecting it when wholly outside any one plane.
    //
    // This conservative plane test can keep boxes that miss only at a frustum corner.
    mtd const intersects(bounds: Bounds3)->bool
    {
        if not bounds.isValid()
        {
            return false
        }

        return boundsIntersectsPlane(bounds, .left) and
               boundsIntersectsPlane(bounds, .right) and
               boundsIntersectsPlane(bounds, .bottom) and
               boundsIntersectsPlane(bounds, .top) and
               boundsIntersectsPlane(bounds, .near) and
               boundsIntersectsPlane(bounds, .far)
    }
}

private func boundsIntersectsPlane(bounds: Bounds3, plane: Plane3)->bool
{
    return plane.signedDistanceTo(bounds.center()) + projectedRadius(bounds, plane.normal) >= 0
}

// Returns the intersection of a ray and a sphere, or a miss when the ray points away.
//
// The returned distance uses the ray parameter and the nearest nonnegative root.
func intersectRaySphere(ray: Ray3, center: Vector3, radius: f32)->struct { intersects: bool, distance: f32, point: Vector3 }
{
    Swag.assert(radius >= 0)
    let offset = ray.origin - center
    let a      = ray.direction.dot(ray.direction)
    if a == 0
    {
        return {intersects: false, distance: 0, point: ray.origin}
    }

    let b = offset.dot(ray.direction)
    let c = offset.dot(offset) - radius * radius
    let discriminant = b * b - a * c
    if discriminant < 0
    {
        return {intersects: false, distance: 0, point: ray.origin}
    }

    let root     = sqrt(discriminant)
    var distance = (-b - root) / a
    if distance < 0
    {
        distance = (-b + root) / a
    }

    if distance < 0
    {
        return {intersects: false, distance: distance, point: ray.origin}
    }

    return {intersects: true, distance: distance, point: ray.pointAt(distance)}
}

// Returns the intersection of a ray with a triangle using a two-sided Möller–Trumbore test.
//
// A ray almost parallel to the triangle misses it, whatever the size of the triangle and the length of the direction.
func intersectRayTriangle(ray: Ray3, a, b, c: Vector3)->struct { intersects: bool, distance: f32, barycentric: Vector3, point: Vector3 }
{
    let edge1       = b - a
    let edge2       = c - a
    let p           = ray.direction.cross(edge2)
    let determinant = edge1.dot(p)

    // The determinant grows with these three lengths, which say nothing of the angle.
    let least = ConstF32.Epsilon * edge1.length() * edge2.length() * ray.direction.length()
    if Math.abs(determinant) <= Math.max(least, Swag.F32.MinNormal)
    {
        return {intersects: false, distance: 0, barycentric: Vector3.Zero, point: ray.origin}
    }

    let inverse = 1 / determinant
    let offset  = ray.origin - a
    let u       = offset.dot(p) * inverse
    if u < 0 or u > 1
    {
        return {intersects: false, distance: 0, barycentric: Vector3.Zero, point: ray.origin}
    }

    let q = offset.cross(edge1)
    let v = ray.direction.dot(q) * inverse
    if v < 0 or u + v > 1
    {
        return {intersects: false, distance: 0, barycentric: Vector3.Zero, point: ray.origin}
    }

    let distance = edge2.dot(q) * inverse
    if distance < 0
    {
        return {intersects: false, distance: distance, barycentric: Vector3{1 - u - v, u, v}, point: ray.origin}
    }

    return {intersects: true, distance: distance, barycentric: Vector3{1 - u - v, u, v}, point: ray.pointAt(distance)}
}
