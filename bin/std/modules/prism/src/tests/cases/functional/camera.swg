#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Returns the distance at which `camera` frames a sphere of `radius`, as `fit` places it.
func framingDistance(camera: OrbitCamera, radius: f32)->f32 => radius / Math.sin(camera.verticalFov.radians * 0.5) * 1.1

// Fitting frames the box from its center and keeps the direction of the camera.
#test
{
    var camera: OrbitCamera
    camera.yaw   = Angle.fromDegrees(30)
    camera.pitch = Angle.fromDegrees(-10)

    var bounds: Bounds
    bounds.add(Vector3{-1, -1, -1})
    bounds.add(Vector3{1, 3, 1})
    camera.fit(bounds)
    requireVector(camera.target, {0, 1, 0})
    Swag.require(Math.isEqualEpsilon(camera.sceneRadius, bounds.radius(), Tolerance))
    Swag.require(Math.isEqualEpsilon(camera.distance, framingDistance(camera, bounds.radius()), Tolerance))
    Swag.require(Math.isEqualEpsilon(camera.yaw.toDegrees(), 30, Tolerance))
    Swag.require(Math.isEqualEpsilon(camera.pitch.toDegrees(), -10, Tolerance))

    // An empty box frames a unit sphere at the origin, and a single point a tiny one around it.
    var empty: Bounds
    camera.fit(empty)
    requireVector(camera.target, {0, 0, 0})
    Swag.require(camera.sceneRadius == 1)
    Swag.require(Math.isEqualEpsilon(camera.distance, framingDistance(camera, 1), Tolerance))

    var point: Bounds
    point.add(Vector3{4, 5, 6})
    camera.fit(point)
    requireVector(camera.target, {4, 5, 6})
    Swag.require(camera.sceneRadius > 0 and camera.distance > 0)
}

// Orbiting wraps the yaw around the target and stops the pitch short of the poles.
#test
{
    var camera: OrbitCamera
    camera.orbit(Angle.fromDegrees(170), Angle.fromDegrees(100))
    Swag.require(Math.isEqualEpsilon(camera.pitch.toDegrees(), 89, Tolerance))
    camera.orbit(Angle.fromDegrees(20), Angle.fromDegrees(-300))
    Swag.require(Math.isEqualEpsilon(camera.pitch.toDegrees(), -89, Tolerance))
    Swag.require(Math.isEqualEpsilon(camera.yaw.toDegrees(), -170, 0.01))

    // Even at the pole limit the camera stays off the vertical axis, so the view is defined.
    let view = camera.viewMatrix()
    requireVector(view.transformPoint(camera.target), {0, 0, -camera.distance})
}

// Dollying scales the distance within a range set by the scene radius.
#test
{
    var camera: OrbitCamera
    camera.sceneRadius = 2
    camera.distance    = 10
    camera.dolly(0.5)
    Swag.require(Math.isEqualEpsilon(camera.distance, 5, Tolerance))
    camera.dolly(0.0001)
    Swag.require(Math.isEqualEpsilon(camera.distance, 0.02, Tolerance))
    camera.dolly(1e9)
    Swag.require(Math.isEqualEpsilon(camera.distance, 200, Tolerance))
}

// The camera sits on its orbit: in front of the target along +Z at zero angles, on +X at a
// quarter turn of yaw, above it when pitched up.
#test
{
    var camera: OrbitCamera
    camera.target   = {1, 2, 3}
    camera.distance = 4
    requireVector(camera.position(), {1, 2, 7})

    camera.yaw = Angle.fromDegrees(90)
    requireVector(camera.position(), {5, 2, 3})

    camera.yaw   = Angle.fromDegrees(0)
    camera.pitch = Angle.fromDegrees(30)
    requireVector(camera.position(), {1, 2 + 4 * Math.sin(ConstF32.Pi / 6), 3 + 4 * Math.cos(ConstF32.Pi / 6)})
}

// Returns where `point` lands in normalized device coordinates for `camera` and `aspect`.
func project(camera: OrbitCamera, aspect: f32, point: Vector3)->Vector3
{
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(aspect))
    return viewProjection.transformPoint(point)
}

// The target projects to the center, the near and far sides of the scene stay in the depth
// range, and the aspect only narrows the horizontal axis.
#test
{
    var bounds: Bounds
    bounds.add(Vector3{-1, -1, -1})
    bounds.add(Vector3{1, 1, 1})

    var camera: OrbitCamera
    camera.yaw   = Angle.fromDegrees(40)
    camera.pitch = Angle.fromDegrees(25)
    camera.fit(bounds)

    // Returns whether the whole bounding sphere of the scene lies between the clip planes.
    func inDepthRange(camera: OrbitCamera)->bool
    {
        let toward = (camera.position() - camera.target).normalized() * camera.sceneRadius
        let front  = project(camera, 1, camera.target + toward)
        let back   = project(camera, 1, camera.target - toward)
        return front.z > -1 and front.z < back.z and back.z < 1
    }

    let center = project(camera, 1, camera.target)
    Swag.require(Math.isEqualEpsilon(center.x, 0, Tolerance) and Math.isEqualEpsilon(center.y, 0, Tolerance))
    Swag.require(inDepthRange(camera))

    // A camera dollied inside the scene keeps a positive near plane.
    camera.dolly(0)
    Swag.require(camera.distance < camera.sceneRadius)
    Swag.require(project(camera, 1, camera.target).z < 1)

    // A wide viewport shows more of the scene sideways, at the same height.
    camera.fit(bounds)
    let side   = camera.target + camera.viewMatrix().inverted().transformDirection({1, 1, 0})
    let square = project(camera, 1, side)
    let wide   = project(camera, 2, side)
    Swag.require(Math.isEqualEpsilon(wide.x, square.x * 0.5, Tolerance))
    Swag.require(Math.isEqualEpsilon(wide.y, square.y, Tolerance))
}
