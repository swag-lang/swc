#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// A camera index that names no camera.
const NoCamera = Swag.U32.Max

// The projection of a [[Prism.Camera]].
enum CameraKind
{
    Perspective      // Distant objects look smaller.
    Orthographic     // Sizes do not depend on distance.
}

// A camera authored in the scene file, after a glTF camera.
//
// A node places the camera: it looks along the node's -Z axis with +Y up. Planes are distances
// in scene units in front of the camera.
struct Camera
{
    public
    {
        name:        String                        // Name given by the source file, possibly empty.
        kind:        CameraKind = .Perspective     // Projection.
        verticalFov: Angle      = Angle.fromDegrees(45)     // Vertical field of view of a perspective camera.
        aspect:      f32                           // Width over height of a perspective camera, 0 to follow the viewport.
        xMagnify:    f32        = 1                // Half the width of an orthographic view.
        yMagnify:    f32        = 1                // Half the height of an orthographic view.
        nearPlane:   f32        = 0.01             // Distance of the near clipping plane, positive.
        farPlane:    f32                           // Distance of the far clipping plane, 0 for none with a perspective camera.
        xShift:      f32                           // Shift of the view to the right, in halves of its width: 1 centers it on its right edge.
        yShift:      f32                           // Shift of the view upward, in halves of its height.
        metering:    CameraMetering                // Exposure adjustments to apply after the scene volumes.
    }
}

impl Camera
{
    // Returns the projection for a viewport `aspect` times wider than high, for row vectors.
    //
    // The clip depth range is [-1, 1], as glTF defines it. A perspective camera with an
    // `aspect` of its own keeps it; without a far plane its projection is infinite. An
    // orthographic camera keeps its magnifications. A shift moves the view across the plane it
    // projects on, without turning it, as the lens of a view camera does.
    mtd const projectionMatrix(aspect: f32)->Matrix4x4
    {
        if .kind == .Orthographic
        {
            var flat = Matrix4x4.createOrthographic(-.xMagnify, .xMagnify, -.yMagnify, .yMagnify, .nearPlane, .farPlane)
            flat.m[3, 0] -= .xShift
            flat.m[3, 1] -= .yShift
            return flat
        }

        let ratio  = .aspect > 0 ? .aspect : aspect
        let hasEnd = .farPlane > .nearPlane
        var result = Matrix4x4.createPerspective(.verticalFov.radians, ratio, .nearPlane, hasEnd ? .farPlane : .nearPlane * 2)
        if not hasEnd
        {
            result.m[2, 2] = -1
            result.m[3, 2] = -2 * .nearPlane
        }

        // Clip W is the depth in front of the camera, minus Z.
        result.m[2, 0] = .xShift
        result.m[2, 1] = .yShift
        return result
    }
}

// The offset added to clip XY before unprojecting a camera ray or position.
internal func projectionShift(projection: Matrix4x4)->Vector2
{
    return projection.m[2, 3] == 0 ? {-projection.m[3, 0], -projection.m[3, 1]} : {projection.m[2, 0], projection.m[2, 1]}
}

// Exposure adjustments carried by an authored camera into a metered view.
struct CameraMetering
{
    public
    {
        compensation:  f32      // Additional exposure in stops, positive to brighten.
        overrideRange: bool     // Whether this camera replaces the scene's exposure limits.
        minEv100:      f32      // Lower EV100 limit when the range is overridden.
        maxEv100:      f32      // Upper EV100 limit when the range is overridden.
        fixed:         bool      // Uses minEv100 and compensation as manual exposure, scaled by the view's exposure.
        rangeWeights:  Vector2   // Independent weights for authored limits when overrideRange is false.
        overrideGrade: bool      // Whether `grade` replaces the color correction of the scene and its volumes.
        grade:         AutoExposure     // Gains, exponents, saturations, shadow range and film curve of this camera. The view ignores its exposure.
    }
}
