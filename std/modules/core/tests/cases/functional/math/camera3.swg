#global #[Swag.StrictSafety]
#global private

using Swag, Math, Math.Simd

func requireNear(actual, expected: F32x3)
{
    Swag.require(actual.distanceTo(expected) < 0.0001)
}

// The angles turn the camera as they say, and its three directions stay perpendicular.
#test
{
    let still = Camera3.createLook(0, 0, 0, 90_deg)
    requireNear(still.forward, [0, 0, -1])
    requireNear(still.right, [1, 0, 0])
    requireNear(still.up, [0, 1, 0])
    Swag.require(isEqualEpsilon(still.halfHeight, 1, 0.0001))

    requireNear(Camera3.createLook(0, 90_deg, 0, 90_deg).forward, [-1, 0, 0])
    requireNear(Camera3.createLook(0, 0, 90_deg, 90_deg).forward, [0, 1, 0])

    let turned = Camera3.createLook([1, 2, 3], 35_deg, -20_deg, 60_deg)
    requireNear(turned.right.cross(turned.forward), turned.up)
    requireNear(turned.up.cross(turned.right), turned.forward)
}

// A camera in orbit sees its target in the middle, at its distance, as one that is told to look at it.
#test
{
    let target = vec3(1, 2, -3)
    let orbit  = Camera3.createOrbit(target, 5, 40_deg, 25_deg, 50_deg)
    requireNear(orbit.project(target), [0, 0, 5])
    Swag.require(orbit.position.y > target.y and orbit.position.x > target.x)

    let same = Camera3.createLookAt(orbit.position, target, [0, 1, 0], 50_deg)
    requireNear(same.right, orbit.right)
    requireNear(same.up, orbit.up)
    requireNear(same.forward, orbit.forward)
}

// A point is seen at the place whose ray goes through it, and the view matrix agrees.
#test
{
    let camera = Camera3.createOrbit([0, 1, 0], 4, 200_deg, 10_deg, 45_deg)
    let place  = vec2(0.6, -0.3)
    let point  = camera.position + camera.directionAt(place) * 3
    let seen   = camera.project(point)
    requireNear(seen, vec3(place, seen.z))
    Swag.require(isEqualEpsilon(camera.directionAt([0, 1]).dot(camera.forward), cos(Math.toRadians(22.5_f32)), 0.0001))

    let local = camera.viewMatrix().transformPoint(cast(Vector3, point))
    Swag.require(isEqualEpsilon(local.z, -seen.z, 0.0001))
    let ray = camera.rayAt({0.6, -0.3})
    requireNear(cast(F32x3, ray.pointAt(3)), point)
}
