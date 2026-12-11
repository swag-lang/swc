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
        target:      Vector3                           // Point the camera looks at.
        distance:    f32 = 1                           // Distance from the target, positive.
        yaw:         Angle                             // Rotation around the world Y axis.
        pitch:       Angle                             // Elevation above the horizon, within ±89 degrees.
        verticalFov: Angle = Angle.fromDegrees(45)     // Vertical field of view.
        sceneRadius: f32 = 1                           // Radius of what is shown, which places the depth range.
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

    // Returns the camera position in world space.
    mtd const position()->Vector3
    {
        let direction = Vector3{.pitch.cos() * .yaw.sin(), .pitch.sin(), .pitch.cos() * .yaw.cos()}
        return .target + direction * .distance
    }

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
