#global public
#global namespace Math
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// A point of view in space, with the directions of its image already computed.
//
// It has no projection matrix: it gives the ray of each place of an image, for what follows rays, and tells where a point
// is seen. It only holds packed vectors, so it can be given to a shader as it is, among its push constants. The axes are those
// of [[Matrix4x4.createLookAt]]: a right-handed space where `y` goes up.
struct Camera3
{
    public position:   Simd.F32x3     // Place of the eye.
    public right:      Simd.F32x3 = [1, 0, 0]      // Direction to the right of the image, of length one.
    public up:         Simd.F32x3 = [0, 1, 0]      // Direction to the top of the image, of length one.
    public forward:    Simd.F32x3 = [0, 0, -1]     // Direction to the middle of the image, of length one.
    public halfHeight: f32        = 0.41421356     // Half the height that is seen at a distance of one: 45 degrees by default.
}

impl Camera3
{
    // Creates a camera at `position` turned by `yaw` around the vertical axis, then raised by `pitch` above the horizon.
    //
    // With both angles at zero it looks along the negative `z` axis. A positive yaw turns it to its left.
    // `verticalFov` is the angle between the bottom and the top of the image, strictly between 0 and 180 degrees.
    func createLook(position: Simd.F32x3, yaw, pitch, verticalFov: Angle)->Camera3
    {
        let sinYaw   = sin(yaw.radians)
        let cosYaw   = cos(yaw.radians)
        let sinPitch = sin(pitch.radians)
        let cosPitch = cos(pitch.radians)
        return {position: position,
                right: [cosYaw, 0, -sinYaw],
                up: [sinYaw * sinPitch, cosPitch, cosYaw * sinPitch],
                forward: [-sinYaw * cosPitch, sinPitch, -cosYaw * cosPitch],
                halfHeight: tan(verticalFov.radians * 0.5)}
    }

    // Creates a camera that turns around `target` at a distance of it, and looks at it.
    //
    // `distance` must be positive, and `verticalFov` must be strictly between 0 and 180 degrees.
    // At zero yaw and pitch, the camera is on the positive `z` side. Positive yaw moves it toward positive `x`, and positive
    // pitch raises it above the target.
    func createOrbit(target: Simd.F32x3, distance: f32, yaw, pitch, verticalFov: Angle)->Camera3
    {
        var result = Camera3.createLook(target, yaw, Angle.fromRadians(-pitch.radians), verticalFov)
        result.position = target - result.forward * distance
        return result
    }

    // Creates a camera at `eye` that looks at `target`.
    //
    // `eye` and `target` must differ, and `up` must not be parallel to the view direction.
    // `verticalFov` must be strictly between 0 and 180 degrees.
    func createLookAt(eye, target, up: Simd.F32x3, verticalFov: Angle)->Camera3
    {
        let forward = Swag.vecNormalized(target - eye)
        let right   = Swag.vecNormalized(Swag.vecCross(forward, up))
        return {eye, right, Swag.vecCross(right, forward), forward, tan(verticalFov.radians * 0.5)}
    }

    // Returns the direction of a place of the image, of length one.
    //
    // `place` is zero in the middle and goes from `-1` at the bottom to `1` at the top. The horizontal range follows the
    // shape of the image, as `Gpu.Canvas.Frame.place` gives it.
    mtd const directionAt(place: Simd.F32x2)->Simd.F32x3
    {
        let across = .right * place.x + .up * place.y
        return Swag.vecNormalized(.forward + across * .halfHeight)
    }

    // Returns the ray from the eye through a place of the image, as [[Camera3.directionAt]] says it.
    mtd const rayAt(place: Vector2)->Geometry.Ray3 => {cast(Vector3, .position), cast(Vector3, .directionAt(cast(Simd.F32x2, place)))}

    // Returns the place of the image where a point is seen, in the coordinates of [[Camera3.directionAt]], then its depth.
    //
    // The depth is counted along [[Camera3.forward]]. The place only has a meaning when it is positive.
    mtd const project(point: Simd.F32x3)->Simd.F32x3
    {
        let toward = point - .position
        let depth  = Swag.vecDot(toward, .forward)
        let scale  = 1 / (depth * .halfHeight)
        return [Swag.vecDot(toward, .right) * scale, Swag.vecDot(toward, .up) * scale, depth]
    }

    // Returns the matrix that gives the coordinates of a point in the space of the camera, which looks along its negative
    // `z` axis.
    mtd const viewMatrix()->Matrix4x4 => Matrix4x4.createLookAt(cast(Vector3, .position), cast(Vector3, .position + .forward), cast(Vector3, .up))
}
