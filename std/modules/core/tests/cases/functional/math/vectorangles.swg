#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    Swag.require(Math.isNaN(Math.Vector2.Zero.angleCosineTo(Math.Vector2.UnitX)))
    Swag.require(Math.isNaN(Math.Vector2.UnitX.angleTo(Math.Vector2.Zero)))
    Swag.require(Math.isNaN(Math.Vector2.Zero.orientedAngleTo(Math.Vector2.UnitY)))

    Swag.require(Math.isNaN(Math.Vector3.Zero.angleCosineTo(Math.Vector3.UnitX)))
    Swag.require(Math.isNaN(Math.Vector3.UnitX.angleTo(Math.Vector3.Zero)))

    Swag.require(Math.isNaN(Math.Vector4.Zero.angleCosineTo(Math.Vector4.UnitX)))
    Swag.require(Math.isNaN(Math.Vector4.UnitX.angleTo(Math.Vector4.Zero)))
}

// The zero vector has a length but no polar angle.
#test
{
    let zero = Math.Vector3.Zero.toSpherical()
    Swag.require(Math.isNaN(zero.phi) and zero.radius == 0 and zero.theta == 0)

    let up = Math.Vector3{0, 2, 0}.toSpherical()
    Swag.require(up.phi == 0 and up.radius == 2)
}
