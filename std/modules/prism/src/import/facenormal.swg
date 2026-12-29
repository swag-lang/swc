#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// Returns `value` scaled to unit length, or zero when it is exactly zero.
//
// Unlike [[Core.Math.Vector3.normalizedOrZero]], no length is too small: the edges and the faces of
// a mesh modelled in metres are often far shorter than what that method keeps.
func unitVector(value: Vector3)->Vector3
    => unitVectorOf(value.x, value.y, value.z)

// Returns the unit normal of the triangle `a`, `b`, `c`, or zero for one without area.
func unitFaceNormal(a, b, c: Vector3)->Vector3
{
    // Double precision holds the products of any finite corners, however small or large the face.
    let abX = cast(f64, b.x) - a.x
    let abY = cast(f64, b.y) - a.y
    let abZ = cast(f64, b.z) - a.z
    let acX = cast(f64, c.x) - a.x
    let acY = cast(f64, c.y) - a.y
    let acZ = cast(f64, c.z) - a.z
    return unitVectorOf(abY * acZ - abZ * acY, abZ * acX - abX * acZ, abX * acY - abY * acX)
}

private func unitVectorOf(x, y, z: f64)->Vector3
{
    let length = Math.sqrt(x * x + y * y + z * z)
    if length == 0
    {
        return {}
    }

    return {cast(f32, x / length), cast(f32, y / length), cast(f32, z / length)}
}
