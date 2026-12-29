#global #[Swag.StrictSafety]
#global private

using Swag, Math, Math.Simd

func requireNear(actual, expected: F32x3)
{
    Swag.require((actual - expected).length() < 0.0001)
}

// The packed vectors answer as the vector structs do.
#test
{
    let a = Math.vec3(1, -2, 2)
    let b = Math.vec3(0.5, 4, -1)
    let u = cast(Math.Vector3, a)
    let v = cast(Math.Vector3, b)
    Swag.require(a.length() == 3 and a.lengthSquared() == 9)
    Swag.require(a.dot(b) == u.dot(v))
    Swag.require(Math.isEqualEpsilon(a.distanceTo(b), u.distanceTo(v), 0.0001))
    requireNear(a.cross(b), cast(F32x3, u.cross(v)))
    requireNear(a.normalized(), cast(F32x3, u.normalized()))
    requireNear(a.reflected([0, 1, 0]), [1, 2, 2])
    requireNear(a.lerp(b, 0.5), cast(F32x3, Math.Vector3.lerp(u, v, 0.5)))

    let plane = Math.vec2(3, 4)
    Swag.require(plane.length() == 5 and plane.dot([1, 1]) == 7)
    Swag.require(plane.rotated(Math.ConstF32.PiBy2).distanceTo([-4, 3]) < 0.0001)
    let whole = Math.vec4(a, 4)
    Swag.require(whole.w == 4 and whole.lengthSquared() == 25 and Math.vec3(plane, 1).z == 1)
}

// What works on one number works on each component, and a number stands for a vector that repeats it.
#test
{
    let v = Math.vec3(-0.25, 0.5, 2.25)
    requireNear(v.saturate(), [0, 0.5, 1])
    requireNear(v.fract(), [0.75, 0.5, 0.25])
    requireNear(v.floor(), [-1, 0, 2])
    requireNear(v.abs(), [0.25, 0.5, 2.25])
    requireNear(Math.max(v, 0), [0, 0.5, 2.25])
    requireNear(Math.clamp(v, 0, 2), [0, 0.5, 2])
    requireNear(Math.pow(v.abs(), 2), [0.0625, 0.25, 5.0625])
    requireNear(Math.smoothstep(0, 1, v), [0, 0.5, 1])
    requireNear(Math.exp(Math.vec3(0, 0, 0)), 1)
    requireNear(Math.sqrt(Math.vec3(4, 9, 0.25)), [2, 3, 0.5])
}

// Light bends toward the normal when it enters glass, and cannot leave it at a low angle.
#test
{
    let down = Math.vec3(1, -1, 0).normalized()
    let bent = Math.refracted(down, [0, 1, 0], 1 / 1.5)
    Swag.require(Math.isEqualEpsilon(bent.length(), 1, 0.0001))
    Swag.require(Math.isEqualEpsilon(bent.x, down.x / 1.5, 0.0001) and bent.y < down.y)
    Swag.require(Math.refracted(down, [0, 1, 0], 1.5).length() == 0)
}
