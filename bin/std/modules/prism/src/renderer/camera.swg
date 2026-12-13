#global public

using Core, Core.Math

// A perspective camera that turns around a target point, the usual camera of a model viewer.
//
// Yaw turns around the world Y axis and pitch lifts the camera above the horizon. At zero yaw
// and pitch the camera looks along -Z, the glTF front view.
struct OrbitCamera
{
    public
    {
        target:      Vector3       // Point the camera looks at.
        distance:    f32   = 1     // Distance from the target, positive.
        yaw:         Angle         // Rotation around the world Y axis.
        pitch:       Angle         // Elevation above the horizon, within ±89 degrees.
        verticalFov: Angle = Angle.fromDegrees(45)     // Vertical field of view.
        sceneRadius: f32   = 1     // Radius of what is shown, which places the depth range.
    }
}

impl OrbitCamera
{
    // Largest elevation, short of the pole where the view direction would align with the up axis.
    const MaxPitch = 89_f32

    // Frames `bounds` entirely, keeping the current yaw and pitch.
    mtd fit(bounds: Bounds)
    {
        if bounds.isEmpty()
        {
            .target      = {}
            .sceneRadius = 1
        }
        else
        {
            .target      = bounds.center()
            .sceneRadius = Math.max(bounds.radius(), 1e-4)
        }

        .distance = .sceneRadius / Math.sin(.verticalFov.radians * 0.5) * 1.1
    }

    // Frames the scene from its first visible perspective camera, or from the bounds.
    //
    // Pass a camera index to select a different authored view. The orbit keeps the authored
    // position, heading and vertical field of view, and uses world +Y as up. Returns whether
    // an authored camera was used.
    #[Swag.Discardable]
    mtd fitScene(scene: *const Scene, cameraIndex = NoCamera)->bool
    {
        .fit(scene.bounds())
        if scene.cameras.isEmpty()
        {
            return false
        }

        let reached    = scene.reachedNodes()
        let transforms = scene.worldTransforms()
        for node, index in scene.nodes where reached[index] and node.camera < scene.cameras.count
        {
            let camera = ref scene.cameras[node.camera]
            if camera.kind != .Perspective or (cameraIndex != NoCamera and node.camera != cameraIndex)
            {
                continue
            }

            let transform = ref transforms[index]
            let eye       = transform.transformPoint({})
            let back      = eye - transform.transformPoint({0, 0, -1})
            if back.isZero()
            {
                continue
            }

            let direction = back.normalized()
            let elevation = Math.toDegrees(Math.asin(Math.clamp(direction.y, -1, 1)))
            .yaw         = Angle.fromRadians(Math.atan2(direction.x, direction.z))
            .pitch       = Angle.fromDegrees(Math.clamp(elevation, -MaxPitch, MaxPitch))
            .verticalFov = camera.verticalFov
            .distance    = Math.max((eye - .target).dot(direction), .sceneRadius * 0.1)
            .target      = eye - .offset()
            return true
        }

        return false
    }

    // Turns the camera around the target by `yaw` and `pitch`.
    mtd orbit(yaw, pitch: Angle)
    {
        .yaw   = (.yaw + yaw).normalizedSigned()
        .pitch = Angle.fromDegrees(Math.clamp((.pitch + pitch).toDegrees(), -MaxPitch, MaxPitch))
    }

    // Moves the camera toward the target when `factor` is below one, away from it above one.
    mtd dolly(factor: f32)
    {
        .distance = Math.clamp(.distance * factor, .sceneRadius * 0.01, .sceneRadius * 100)
    }

    // Returns unit vectors along the camera's right, up and backward directions.
    mtd const axes()->{right, up, back: Vector3}
    {
        let right = Vector3{.yaw.cos(), 0, -.yaw.sin()}
        let back  = .backDirection()
        return {right, back.cross(right), back}
    }

    // Returns the camera position in world space.
    mtd const position()->Vector3 => .target + .offset()

    private mtd const offset()->Vector3 => .backDirection() * .distance

    private mtd const backDirection()->Vector3
        =>
    {.pitch.cos() * .yaw.sin(), .pitch.sin(), .pitch.cos() * .yaw.cos()}

    // Returns the transform from world space to camera space.
    mtd const viewMatrix()->Matrix4x4 => Matrix4x4.createLookAt(.position(), .target, {0, 1, 0})

    // Returns the distances from the camera of the near and far clip planes, which enclose the
    // scene radius around the target.
    mtd const depthRange()->{nearPlane: f32, farPlane: f32}
    {
        let farPlane  = .distance + .sceneRadius * 2
        let nearPlane = Math.max(.distance - .sceneRadius * 2, farPlane * 0.001)
        return {nearPlane, farPlane}
    }

    // Returns the projection for a viewport `aspect` times wider than high.
    mtd const projectionMatrix(aspect: f32)->Matrix4x4
    {
        let range = .depthRange()
        return Matrix4x4.createPerspective(.verticalFov.radians, aspect, range.nearPlane, range.farPlane)
    }
}
