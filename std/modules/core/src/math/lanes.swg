#global public
#global namespace Math
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// The packed forms of [[Vector2]], [[Vector3]] and [[Vector4]]: `Simd.F32x2`, `Simd.F32x3` and `Simd.F32x4`.
//
// These functions have the names of the methods of the vector structs, and can be called as methods too, as in
// `v.length()`. They hold in registers and use no table, so the shaders of a graphics device can call them as well as
// the processor. The operators, the comparisons, [[Math.min]], [[Math.max]] and [[Math.clamp]] take these types directly,
// and a number stands for a vector that repeats it: `clamp(v, 0, 1)`.
#[Inline, ConstExpr]
{
    // Builds a packed vector from its components, where nothing else tells the type of a literal.
    func vec2(x, y: f32)->Simd.F32x2       => [x, y]
    func vec3(x, y, z: f32)->Simd.F32x3    => [x, y, z]
    func vec4(x, y, z, w: f32)->Simd.F32x4 => [x, y, z, w]

    // Adds a last component to a packed vector.
    func vec3(xy: Simd.F32x2, z: f32)->Simd.F32x3  => [xy, z]
    func vec4(xyz: Simd.F32x3, w: f32)->Simd.F32x4 => [xyz, w]
}

#[Inline]
{
    // Returns the sum of the products of the matching components.
    func dot(left, right: Simd.F32x2)->f32 => Swag.vecDot(left, right)
    func dot(left, right: Simd.F32x3)->f32 => Swag.vecDot(left, right)
    func dot(left, right: Simd.F32x4)->f32 => Swag.vecDot(left, right)

    // Returns the vector perpendicular to both, following the right-hand rule.
    func cross(left, right: Simd.F32x3)->Simd.F32x3 => Swag.vecCross(left, right)

    // Returns the length. It is infinite when the sum of the squares overflows.
    func length(vector: Simd.F32x2)->f32 => Swag.vecLength(vector)
    func length(vector: Simd.F32x3)->f32 => Swag.vecLength(vector)
    func length(vector: Simd.F32x4)->f32 => Swag.vecLength(vector)

    // Returns the square of the length, which needs no square root.
    func lengthSquared(vector: Simd.F32x2)->f32 => Swag.vecDot(vector, vector)
    func lengthSquared(vector: Simd.F32x3)->f32 => Swag.vecDot(vector, vector)
    func lengthSquared(vector: Simd.F32x4)->f32 => Swag.vecDot(vector, vector)

    // Returns the distance between two points.
    func distanceTo(source, dest: Simd.F32x2)->f32 => Swag.vecLength(dest - source)
    func distanceTo(source, dest: Simd.F32x3)->f32 => Swag.vecLength(dest - source)
    func distanceTo(source, dest: Simd.F32x4)->f32 => Swag.vecLength(dest - source)

    // Returns the vector of length one with the same direction. A zero vector gives components that are not numbers.
    func normalized(vector: Simd.F32x2)->Simd.F32x2 => Swag.vecNormalized(vector)
    func normalized(vector: Simd.F32x3)->Simd.F32x3 => Swag.vecNormalized(vector)
    func normalized(vector: Simd.F32x4)->Simd.F32x4 => Swag.vecNormalized(vector)

    // Returns the mirror image of a direction across a surface, whose `normal` must have a length of one.
    func reflected(direction, normal: Simd.F32x2)->Simd.F32x2 => direction - normal * (2 * Swag.vecDot(direction, normal))
    func reflected(direction, normal: Simd.F32x3)->Simd.F32x3 => direction - normal * (2 * Swag.vecDot(direction, normal))

    // Returns a vector of the plane turned by an angle in radians, counterclockwise when `y` goes up.
    func rotated(vector: Simd.F32x2, angle: f32)->Simd.F32x2
    {
        let sine   = Swag.sin(angle)
        let cosine = Swag.cos(angle)
        return [vector.x * cosine - vector.y * sine, vector.x * sine + vector.y * cosine]
    }

    // Interpolates linearly from `x` to `y`, with one factor for all the components.
    func lerp(x, y: Simd.F32x2, factor: f32)->Simd.F32x2 => x + (y - x) * factor
    func lerp(x, y: Simd.F32x3, factor: f32)->Simd.F32x3 => x + (y - x) * factor
    func lerp(x, y: Simd.F32x4, factor: f32)->Simd.F32x4 => x + (y - x) * factor

    // Clamps every component between zero and one.
    func saturate(x: Simd.F32x2)->Simd.F32x2 => clamp(x, 0, 1)
    func saturate(x: Simd.F32x3)->Simd.F32x3 => clamp(x, 0, 1)

    // Rounds every component downward.
    func floor(x: Simd.F32x2)->Simd.F32x2 => Swag.floor(x)
    func floor(x: Simd.F32x3)->Simd.F32x3 => Swag.floor(x)

    // Returns the fractional part of every component, in [0, 1) for finite values.
    func fract(x: Simd.F32x2)->Simd.F32x2 => x - Swag.floor(x)
    func fract(x: Simd.F32x3)->Simd.F32x3 => x - Swag.floor(x)

    // Returns the absolute value of every component.
    func abs(x: Simd.F32x2)->Simd.F32x2 => Swag.abs(x)
    func abs(x: Simd.F32x3)->Simd.F32x3 => Swag.abs(x)

    // Returns the square root of every component.
    func sqrt(x: Simd.F32x2)->Simd.F32x2 => Swag.sqrt(x)
    func sqrt(x: Simd.F32x3)->Simd.F32x3 => Swag.sqrt(x)

    // Raises every component to the same power.
    func pow(x: Simd.F32x2, y: f32)->Simd.F32x2 => Swag.pow(x, y)
    func pow(x: Simd.F32x3, y: f32)->Simd.F32x3 => Swag.pow(x, y)
    func pow(x: Simd.F32x4, y: f32)->Simd.F32x4 => Swag.pow(x, y)

    // Returns the exponential of every component.
    func exp(x: Simd.F32x2)->Simd.F32x2 => Swag.exp(x)
    func exp(x: Simd.F32x3)->Simd.F32x3 => Swag.exp(x)
    func exp(x: Simd.F32x4)->Simd.F32x4 => Swag.exp(x)

    // Returns the smooth Hermite step of every component between the same two edges, which must differ.
    func smoothstep(edge0, edge1: f32, value: Simd.F32x2)->Simd.F32x2 => interpHermite(saturate((value - edge0) / (edge1 - edge0)))
    func smoothstep(edge0, edge1: f32, value: Simd.F32x3)->Simd.F32x3 => interpHermite(saturate((value - edge0) / (edge1 - edge0)))

    // Returns the smooth Hermite easing `3t² - 2t³` of every component; the factor is not clamped.
    func interpHermite(t: Simd.F32x2)->Simd.F32x2 => t * t * (3 - 2 * t)
    func interpHermite(t: Simd.F32x3)->Simd.F32x3 => t * t * (3 - 2 * t)
}

// Returns the direction of a ray that enters another matter, or zero when it cannot and all of it is reflected.
//
// `direction` and `normal` must have a length of one, with the normal on the side the ray comes from. `ratio` is the
// index of refraction of the matter that the ray leaves over the one of the matter that it enters.
func refracted(direction, normal: Simd.F32x3, ratio: f32)->Simd.F32x3
{
    let facing = -Swag.vecDot(direction, normal)
    let rest   = 1 - ratio * ratio * (1 - facing * facing)
    if rest < 0
    {
        return 0
    }

    return direction * ratio + normal * (ratio * facing - Swag.sqrt(rest))
}

// Returns the smaller of two distances, with a round transition over `radius` where they are close.
//
// It joins two shapes given by their signed distances, such as [[Sphere3.signedDistanceTo]]. `radius` must be positive.
func smoothMin(x, y, radius: f32)->f32
{
    let share = Math.max(radius - Math.abs(x - y), 0) / radius
    return Math.min(x, y) - share * share * radius * 0.25
}
