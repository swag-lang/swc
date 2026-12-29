#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math

// Measures a unit normal in double precision so Blender's finite float positions need no
// scale-dependent tolerance. Triangles keep the face winding after triangulation.
func faceNormal(positions: [..] const Vector3, triangles: [..] const u32)->Vector3
{
    var x, y, z: f64
    for triangle in triangles.count / 3
    {
        let start = triangle * 3
        let a     = positions[triangles[start]]
        let b     = positions[triangles[start + 1]]
        let c     = positions[triangles[start + 2]]
        let abX   = cast(f64, b.x) - a.x
        let abY   = cast(f64, b.y) - a.y
        let abZ   = cast(f64, b.z) - a.z
        let acX   = cast(f64, c.x) - a.x
        let acY   = cast(f64, c.y) - a.y
        let acZ   = cast(f64, c.z) - a.z
        x += abY * acZ - abZ * acY
        y += abZ * acX - abX * acZ
        z += abX * acY - abY * acX
    }

    return unitVector(x, y, z)
}

// Weights a face by the angle subtended by its adjacent edges at this vertex.
func cornerAngle(previous, point, next: Vector3)->f32
{
    let before = unitVector(cast(f64, previous.x) - point.x,
                            cast(f64, previous.y) - point.y,
                            cast(f64, previous.z) - point.z)
    let after = unitVector(cast(f64, next.x) - point.x,
                           cast(f64, next.y) - point.y,
                           cast(f64, next.z) - point.z)
    if before.isZero() or after.isZero()
    {
        return 0
    }

    return Math.acos(Math.clamp(before.dot(after), -1, 1))
}

private func unitVector(x, y, z: f64)->Vector3
{
    let length = Math.sqrt(x * x + y * y + z * z)
    if length
    {
        return {cast(f32, x / length), cast(f32, y / length), cast(f32, z / length)}
    }

    return {}
}
