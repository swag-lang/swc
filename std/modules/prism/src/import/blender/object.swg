#global namespace Blender

using Core, Core.Math, Core.Errors

private const EulerAxes: [6, 3] u8 = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
private const Basis = [Vector3.UnitX, Vector3.UnitY, Vector3.UnitZ]

impl Document
{
    mtd const objectTransform(object: Record, parented: bool)->Matrix4x4 fail
    {
        let translation   = try .objectVector(object, "loc") + try .objectVector(object, "dloc")
        let scaleField    = try .fieldAny(object, "scale", "size")
        let scale         = .reader.vectorAt(try .fieldOffset(object, scaleField, 12))
        let deltaScale    = try .objectVector(object, "dscale")
        let modeOffset    = try .fieldOffset(object, try .field(object, "rotmode"), 2)
        let mode          = cast #bit(s16, cast(u16, .reader.number(modeOffset, 2)))
        let rotation      = try .objectRotation(object, mode, false)
        let deltaRotation = try .objectRotation(object, mode, true)
        let scaled        = Vector3{scale.x * deltaScale.x, scale.y * deltaScale.y, scale.z * deltaScale.z}
        var matrix        = Matrix4x4.createTRS(translation, deltaRotation * rotation, scaled)
        if parented
        {
            let parentTypeOffset = try .fieldOffset(object, try .field(object, "partype"), 2)
            let parentType       = .reader.number(parentTypeOffset, 2) & 15
            if parentType != 0
            {
                fail UnsupportedFormatError{"Blender object uses a bone or vertex parent"}
            }

            let start = try .fieldOffset(object, try .field(object, "parentinv"), 64)
            var inverse: Matrix4x4
            for index in 16
            {
                inverse.m[index / 4, index % 4] = .reader.floatAt(start + index * 4)
            }

            matrix = matrix.multiplied(inverse)
        }

        for row in 4
        {
            for column in 4 where not Math.isFinite(matrix.m[row, column])
            {
                fail invalidError("Blender object transform is not finite")
            }
        }

        return matrix
    }

    private mtd const objectVector(object: Record, name: string)->Vector3 fail
    {
        let result = .reader.vectorAt(try .fieldOffset(object, try .field(object, name), 12))
        if not result.isFinite()
        {
            fail invalidError("Blender object vector is not finite")
        }

        return result
    }

    private mtd const objectRotation(object: Record, mode: s16, delta: bool)->Quaternion fail
    {
        if mode > 0 and mode <= 6
        {
            let angles   = try .objectVector(object, delta ? "drot" : "rot")
            let values   = [angles.x, angles.y, angles.z]
            var rotation = Quaternion.Identity
            for index in 3
            {
                let axis = EulerAxes[cast(u64, mode - 1), index]
                rotation = Quaternion.fromAxisAngle(Basis[axis], values[axis]) * rotation
            }

            return rotation
        }

        if mode == -1
        {
            let axis  = try .objectVector(object, delta ? "drotAxis" : "rotAxis")
            let field = try .field(object, delta ? "drotAngle" : "rotAngle")
            let angle = .reader.floatAt(try .fieldOffset(object, field, 4))
            if not Math.isFinite(angle)
            {
                fail invalidError("Blender axis angle is not finite")
            }

            return Quaternion.fromAxisAngle(axis, angle)
        }

        if mode == 0
        {
            let field  = try .field(object, delta ? "dquat" : "quat")
            let start  = try .fieldOffset(object, field, 16)
            let values = [.reader.floatAt(start), .reader.floatAt(start + 4),
                          .reader.floatAt(start + 8), .reader.floatAt(start + 12)]
            if not areFinite(values)
            {
                fail invalidError("Blender quaternion is not finite")
            }

            return Quaternion{values[1], values[2], values[3], values[0]}.normalized()
        }

        fail invalidError("Blender object has an invalid rotation mode")
    }
}
