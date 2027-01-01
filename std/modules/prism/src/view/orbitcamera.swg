#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// A camera that turns around a target point, the usual camera of a model viewer.
//
// It is a perspective camera, or an orthographic one while `halfHeight` is positive.
//
// Yaw turns around the world Y axis and pitch lifts the camera above the horizon. At zero yaw
// and pitch the camera looks along -Z, the glTF front view.
struct OrbitCamera
{
    public
    {
        target:      Vector3            // Point the camera looks at.
        distance:    f32   = 1          // Distance from the target, positive.
        yaw:         Angle              // Rotation around the world Y axis.
        pitch:       Angle              // Elevation above the horizon, within ±89 degrees.
        verticalFov: Angle = Angle.fromDegrees(45)     // Vertical field of view.
        sceneRadius: f32   = 1          // Radius of what is shown, which places the depth range.
        halfHeight:  f32                // Half the height an orthographic view shows, in world units, 0 for a perspective view.
        metering:    CameraMetering     // Exposure adjustments inherited by looking through a scene camera.
        nearClip:    f32                // Optional near distance in world units. Zero derives it from the view's bounds.
    }
}

impl OrbitCamera
{
    // Largest elevation, short of the pole where the view direction would align with the up axis.
    const MaxPitch = 89_f32

    // Scene radii from the target to the eye of a framed orthographic view: the near plane, two
    // radii in front of the target, stays in front of the eye.
    private const OrthographicDistance = 2.2_f32

    // Reports whether sizes do not depend on distance in this view.
    mtd const isOrthographic()->bool => .halfHeight > 0

    // Returns half the height the view shows at `depth` in front of the camera, in world units.
    mtd const halfHeightAt(depth: f32)->f32 => .isOrthographic() ? .halfHeight : depth * Math.tan(.verticalFov.radians * 0.5)

    // Frames `bounds` entirely, keeping the current yaw, pitch and projection.
    mtd fit(bounds: Bounds)
    {
        .metering = {}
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

        if .isOrthographic()
        {
            .halfHeight = .sceneRadius * 1.1
            .distance   = .sceneRadius * OrthographicDistance
            return
        }

        .distance = .sceneRadius / Math.sin(.verticalFov.radians * 0.5) * 1.1
    }

    // Fits the entire box into the viewport at the current yaw, pitch and field of view.
    //
    // `aspect` is the viewport width divided by its height. `fill` is the fraction of each
    // viewport dimension available to the box, in (0, 1]. The camera looks at the box center and
    // moves in until a corner reaches the allowed frame or the box needs clearance in depth. An
    // orthographic view changes its height instead.
    // Returns false and leaves the camera unchanged if a valid frame cannot be computed.
    mtd tryFit(bounds: Bounds, aspect: f32, fill = 1_f32)->bool
    {
        let halfFov = .verticalFov.radians * 0.5
        if bounds.isEmpty() or
           not bounds.min.isFinite() or
           not bounds.max.isFinite() or
           not Math.isFinite(aspect) or
           not (aspect > 0 and fill > 0 and fill <= 1) or
           not (halfFov > 0 and halfFov < ConstF32.Pi * 0.5) or
           not (Math.abs(.pitch.toDegrees()) <= MaxPitch) or
           not Math.isFinite(.yaw.radians)
        {
            return false
        }

        let target     = bounds.center()
        let radius     = Math.max(bounds.radius(), 1e-4)
        let vertical   = Math.tan(halfFov) * fill
        let horizontal = vertical * aspect
        if not (horizontal > 0) or not Math.isFinite(horizontal) or not Math.isFinite(radius)
        {
            return false
        }

        let axes     = .axes()
        var distance = 0_f32
        var front    = 0_f32
        var extent   = 0_f32

        // Each corner has depth `distance - back`. At that depth both screen axes must fit.
        for index in 8
        {
            let offset = bounds.corner(index) - target
            let back   = offset.dot(axes.back)
            let width  = Math.abs(offset.dot(axes.right)) / horizontal
            let height = Math.abs(offset.dot(axes.up)) / vertical
            front    = Math.max(front, back)
            extent   = Math.max(extent, Math.max(width, height))
            distance = Math.max(distance, back + Math.max(width, height))
        }

        // Leave room for the near clip plane even when the box is a line along the view axis.
        distance = .isOrthographic() ? radius * OrthographicDistance : Math.max(distance, front + radius * 0.02)
        let eyeDistance = (target + axes.back * distance - target).length()
        if not Math.isFinite(eyeDistance) or
           Math.isZeroEpsilon(eyeDistance) or
           distance + radius == distance
        {
            return false
        }

        if .isOrthographic()
        {
            // The extent is a depth of the perspective frame. A box seen edge-on still needs a height.
            .halfHeight = Math.max(extent * Math.tan(halfFov), radius * 1e-3)
        }

        .target      = target
        .distance    = distance
        .sceneRadius = radius
        return true
    }

    // Frames the scene from [[Prism.Scene.openingCamera]], from its first visible camera, or from the bounds.
    //
    // Pass a camera index to select a different authored view. The orbit keeps the authored
    // position, heading, and vertical field of view or magnification, and uses world +Y as up.
    // Returns whether an authored camera was used.
    #[Swag.Discardable]
    mtd fitScene(scene: *const Scene, cameraIndex = NoCamera)->bool => .fitSceneBounds(scene, scene.bounds(), cameraIndex)

    internal mtd fitSceneBounds(scene: *const Scene, bounds: Bounds, cameraIndex = NoCamera)->bool
    {
        .fit(bounds)
        if scene.cameras.isEmpty()
        {
            return false
        }

        if cameraIndex == NoCamera and
           scene.openingCamera != NoCamera and
           .fitSceneBounds(scene, bounds, scene.openingCamera)
        {
            return true
        }

        let reached    = scene.reachedNodes()
        let transforms = scene.worldTransforms()
        for node, index in scene.nodes where reached[index] and node.camera < scene.cameras.count
        {
            let camera = ref scene.cameras[node.camera]
            if cameraIndex != NoCamera and node.camera != cameraIndex
            {
                continue
            }

            let focus = .target
            if .lookThrough(ref transforms[index], camera, ref focus)
            {
                return true
            }
        }

        return false
    }

    // Looks from the camera `camera` that `transform` places, along its local -Z axis, with its
    // field of view or magnification and world +Y as up.
    //
    // Give it [[Prism.AnimationInstance.nodeWorld]] and [[Prism.AnimationInstance.camera]] each frame
    // to follow a camera that a clip animates. The target stays `distance` away, or beside `focus`.
    // The depth range still comes from `sceneRadius`, and the aspect from the viewport.
    // Returns false, changing nothing, for a transform that gives no direction.
    mtd lookThrough(transform: *const Matrix4x4, camera: *const Camera, focus: maybe *const Vector3 = null)->bool
    {
        let eye  = transform.transformPoint({})
        let back = eye - transform.transformPoint({0, 0, -1})
        if back.isZero() or not back.isFinite() or not eye.isFinite()
        {
            return false
        }

        let direction = back.normalized()
        let elevation = Math.toDegrees(Math.asin(Math.clamp(direction.y, -1, 1)))
        .yaw        = Angle.fromRadians(Math.atan2(direction.x, direction.z))
        .pitch      = Angle.fromDegrees(Math.clamp(elevation, -MaxPitch, MaxPitch))
        .metering   = camera.metering
        .halfHeight = camera.kind == .Orthographic ? Math.max(Math.abs(camera.yMagnify), 1e-6) : 0
        if camera.kind == .Perspective
        {
            .verticalFov = camera.verticalFov
        }

        if focus
        {
            .distance = Math.max((eye - deref focus).dot(direction), .sceneRadius * 0.1)
        }

        .target = eye - .offset()
        return true
    }

    // Switches between a perspective and an orthographic view of the same height at the target.
    //
    // A view that turns to perspective moves along its axis to keep that height.
    mtd setOrthographic(orthographic: bool)
    {
        if orthographic != .isOrthographic()
        {
            let height = .halfHeightAt(.distance)
            .halfHeight = orthographic ? height : 0
            if not orthographic
            {
                .distance = height / Math.tan(.verticalFov.radians * 0.5)
            }
        }
    }

    // Turns the camera around the target by `yaw` and `pitch`.
    mtd orbit(yaw, pitch: Angle)
    {
        .yaw   = (.yaw + yaw).normalizedSigned()
        .pitch = Angle.fromDegrees(Math.clamp((.pitch + pitch).toDegrees(), -MaxPitch, MaxPitch))
    }

    // Moves the camera toward the target when `factor` is below one, away from it above one.
    //
    // An orthographic view shows less or more height instead, from the same place.
    mtd dolly(factor: f32)
    {
        if .isOrthographic()
        {
            .halfHeight = Math.clamp(.halfHeight * factor, .sceneRadius * 0.001, .sceneRadius * 100)
            return
        }

        .distance = Math.clamp(.distance * factor, .sceneRadius * 0.01, .sceneRadius * 100)
    }

    // Returns unit vectors along the camera's right, up and backward directions.
    mtd const axes()->struct {right, up, back: Vector3}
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

    // Returns the near and far clip distances in scene units.
    //
    // A growing far plane can raise the precision floor of the near plane at most halfway to
    // the orbit target. A finite positive [[Prism.OrbitCamera.nearClip]] below the far
    // distance overrides the automatic near plane.
    mtd const depthRange()->struct {nearPlane: f32, farPlane: f32}
    {
        let span           = .sceneRadius * 2
        let farPlane       = .distance + span
        let precisionFloor = Math.min(farPlane * 0.001, .distance * 0.5)
        let automatic      = Math.max(.distance - span, precisionFloor)
        let nearPlane      = Math.isFinite(.nearClip) and .nearClip > 0 and .nearClip < farPlane ? .nearClip : automatic
        return {nearPlane, farPlane}
    }

    // Returns the projection for a viewport `aspect` times wider than high.
    mtd const projectionMatrix(aspect: f32)->Matrix4x4
    {
        let range = .depthRange()
        if .isOrthographic()
        {
            let halfWidth = .halfHeight * aspect
            return Matrix4x4.createOrthographic(-halfWidth, halfWidth, -.halfHeight, .halfHeight, range.nearPlane, range.farPlane)
        }

        return Matrix4x4.createPerspective(.verticalFov.radians, aspect, range.nearPlane, range.farPlane)
    }
}
