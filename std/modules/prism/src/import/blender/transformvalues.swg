#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math

private const EulerAxes: [6, 3] u8 = [[0, 1, 2], [0, 2, 1], [1, 0, 2],
                                      [1, 2, 0], [2, 0, 1], [2, 1, 0]]
private const Basis = [Vector3.UnitX, Vector3.UnitY, Vector3.UnitZ]

// The writable transform properties of a Blender Object or bPoseChannel.
// Both rotation arrays follow Blender's RNA order.
struct TransformValues
{
    location:      Vector3
    scale:         Vector3 = {1, 1, 1}
    orientation:   [4] f32 = [1, 0, 0, 0]
    deltaLocation: Vector3
    deltaScale:    Vector3 = {1, 1, 1}
    deltaRotation: [4] f32 = [1, 0, 0, 0]
    rotationMode:  s16
}

impl TransformValues
{
    mtd const translation()->Vector3 => .location + .deltaLocation

    mtd const scaled()->Vector3
        => {.scale.x * .deltaScale.x, .scale.y * .deltaScale.y, .scale.z * .deltaScale.z}

    mtd const rotation()->Quaternion
        => .orientationOf(.deltaRotation) * .orientationOf(.orientation)

    mtd const matrix()->Matrix4x4
        => Matrix4x4.createTRS(.translation(), .rotation(), .scaled())

    private mtd const orientationOf(values: [4] f32)->Quaternion
    {
        if .rotationMode == -1
        {
            return Quaternion.fromAxisAngle({values[1], values[2], values[3]}, values[0])
        }

        if .rotationMode == 0
        {
            return Quaternion{values[1], values[2], values[3], values[0]}.normalized()
        }

        var rotation = Quaternion.Identity
        for index in 3
        {
            let axis = EulerAxes[cast(u64, .rotationMode - 1), index]
            rotation = Quaternion.fromAxisAngle(Basis[axis], values[axis]) * rotation
        }

        return rotation
    }
}
