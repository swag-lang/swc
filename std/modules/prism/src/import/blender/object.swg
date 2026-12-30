#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math

const ObjectParent   = 0_u64
const SkeletonParent = 4_u64
const BoneParent     = 7_u64

impl Document
{
    mtd const objectTransform(object: Record, adjustment: Matrix4x4)->Matrix4x4 fail
    {
        let values = try .objectValues(object)
        let matrix = values.matrix().multiplied(adjustment)
        for row in 4
        {
            for column in 4 where not Math.isFinite(matrix.m[row, column])
            {
                fail invalidError("Blender object transform is not finite")
            }
        }

        return matrix
    }

    mtd const objectParentType(object: Record)->u64 fail => (try .numberIf(object, "partype")) & 15

    mtd const objectParentInverse(object: Record)->Matrix4x4 fail
    {
        let start = try .fieldOffset(object, try .field(object, "parentinv"), 64)
        var inverse: Matrix4x4
        for index in 16_u32
        {
            inverse.m[index / 4, index % 4] = .reader.floatAt(start + index * 4)
        }

        return inverse
    }

    mtd const objectValues(object: Record)->TransformValues fail
    {
        // Before 2.5 an object holds Euler angles alone, and an additive delta scale.
        let mode = .schema.find(object.structure, "rotmode") ? try .rotationMode(object) : 1_s16
        let scale = try .transformVector(object, try .fieldAny(object, "scale", "size"))
        var deltaScale = Vector3{1, 1, 1}
        if .schema.find(object.structure, "dscale")
        {
            deltaScale = try .transformVector(object, try .field(object, "dscale"))
        }
        else if .schema.find(object.structure, "dsize")
        {
            let added = try .transformVector(object, try .field(object, "dsize"))
            deltaScale = {scale.x != 0 ? 1 + added.x / scale.x : 1, scale.y != 0 ? 1 + added.y / scale.y : 1,
                          scale.z != 0 ? 1 + added.z / scale.z : 1}
        }

        return TransformValues{location: try .transformVector(object, try .field(object, "loc")),
                               scale: scale,
                               orientation: try .readOrientation(object, mode, "rot", "quat", "rotAxis", "rotAngle"),
                               deltaLocation: try .transformVector(object, try .field(object, "dloc")),
                               deltaScale: deltaScale,
                               deltaRotation: try .readOrientation(object, mode, "drot", "dquat", "drotAxis", "drotAngle"),
                               rotationMode: mode}
    }

    mtd const poseBasis(channel: Record, connected: bool)->Matrix4x4 fail
        => (try .poseValues(channel, connected)).matrix()

    mtd const poseValues(channel: Record, connected: bool)->TransformValues fail
    {
        let mode = try .rotationMode(channel)
        let delta: [4] f32 = [mode == 0 ? 1_f32 : 0_f32, 0, 0, 0]
        let location = connected ? Vector3{} : try .transformVector(channel, try .field(channel, "loc"))
        return TransformValues{location: location,
                               scale: try .transformVector(channel, try .fieldAny(channel, "scale", "size")),
                               orientation: try .readOrientation(channel, mode, "eul", "quat", "rotAxis", "rotAngle"),
                               deltaRotation: delta,
                               rotationMode: mode}
    }

    private mtd const rotationMode(record: Record)->s16 fail
    {
        let mode = cast #bit(s16, cast(u16, try .numberIf(record, "rotmode")))
        if mode < -1 or mode > 6
        {
            fail invalidError("Blender object has an invalid rotation mode")
        }

        return mode
    }

    private mtd const transformVector(record: Record, field: Field)->Vector3 fail
    {
        let result = .reader.vectorAt(try .fieldOffset(record, field, 12))
        if not result.isFinite()
        {
            fail invalidError("Blender transform vector is not finite")
        }

        return result
    }

    private mtd const readOrientation(record: Record, mode: s16, euler, quaternion, axis, angle: string)->[4] f32 fail
    {
        if mode > 0
        {
            let angles = try .transformVector(record, try .field(record, euler))
            return [angles.x, angles.y, angles.z, 0]
        }

        if mode == -1
        {
            let direction = try .transformVector(record, try .field(record, axis))
            let rotation = .reader.floatAt(try .fieldOffset(record, try .field(record, angle), 4))
            if not Math.isFinite(rotation)
            {
                fail invalidError("Blender axis angle is not finite")
            }

            return [rotation, direction.x, direction.y, direction.z]
        }

        let start  = try .fieldOffset(record, try .field(record, quaternion), 16)
        let values = [.reader.floatAt(start), .reader.floatAt(start + 4),
                      .reader.floatAt(start + 8), .reader.floatAt(start + 12)]
        if not areFinite(values)
        {
            fail invalidError("Blender quaternion is not finite")
        }

        return values
    }
}
