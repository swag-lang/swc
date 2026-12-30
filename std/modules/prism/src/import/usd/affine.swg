#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// A unit quaternion in the precision of USD transforms.
struct Rotation
{
    x, y, z: f64
    w:       f64 = 1
}

impl Rotation
{
    // Turns by `degrees` about the X, Y or Z axis, 0 to 2.
    func ofAxis(axis: u32, degrees: f64)->Rotation
    {
        let half = Math.toRadians(degrees) * 0.5
        let sine = Math.sin(half)
        return {axis == 0 ? sine : 0,
                axis == 1 ? sine : 0,
                axis == 2 ? sine : 0,
                Math.cos(half)}
    }

    mtd const dot(other: Rotation)->f64 => .x * other.x + .y * other.y + .z * other.z + .w * other.w
    mtd const conjugate()->Rotation => {-.x, -.y, -.z, .w}
    mtd const negated()->Rotation => {-.x, -.y, -.z, -.w}

    // Returns the unit quaternion of the same direction, the identity for a zero or infinite one.
    mtd const normalized()->Rotation
    {
        let length = Math.sqrt(.dot(deref me))
        if not Math.isFinite(length) or length < 1e-150
        {
            return {}
        }

        return {.x / length, .y / length, .z / length, .w / length}
    }

    // Returns the rotation that applies `other` first, then this one.
    mtd const multiplied(other: Rotation)->Rotation
    {
        return {.w * other.x + .x * other.w + .y * other.z - .z * other.y,
                .w * other.y - .x * other.z + .y * other.w + .z * other.x,
                .w * other.z + .x * other.y - .y * other.x + .z * other.w,
                .w * other.w - .x * other.x - .y * other.y - .z * other.z}
    }

    // Returns the angle in degrees of the shortest turn to `other`.
    mtd const degreesTo(other: Rotation)->f64
    {
        return Math.toDegrees(2 * Math.acos(Math.min(Math.abs(.dot(other)), 1_f64)))
    }

    // Blends along the shortest arc to `target`.
    mtd const slerp(target: Rotation, factor: f64)->Rotation
    {
        let start  = .normalized()
        var finish = target.normalized()
        if start.dot(finish) < 0
        {
            finish = finish.negated()
        }

        let angle      = Math.acos(Math.min(start.dot(finish), 1_f64))
        let sine       = Math.sin(angle)
        let isNear     = sine < 1e-6
        let fromWeight = isNear ? 1 - factor : Math.sin((1 - factor) * angle) / sine
        let toWeight   = isNear ? factor : Math.sin(factor * angle) / sine
        let blended    = Rotation{
            start.x * fromWeight + finish.x * toWeight,
            start.y * fromWeight + finish.y * toWeight,
            start.z * fromWeight + finish.z * toWeight,
            start.w * fromWeight + finish.w * toWeight}
        return blended.normalized()
    }

    mtd const toQuaternion()->Quaternion => {cast(f32, .x), cast(f32, .y), cast(f32, .z), cast(f32, .w)}
}

// A scale, then a rotation, then a translation.
struct Placement
{
    translation: [3] f64
    rotation:    Rotation
    scale:       [3] f64 = [1, 1, 1]
}

impl Placement
{
    mtd const translationVector()->Vector3 => {cast(f32, .translation[0]), cast(f32, .translation[1]), cast(f32, .translation[2])}
    mtd const scaleVector()->Vector3 => {cast(f32, .scale[0]), cast(f32, .scale[1]), cast(f32, .scale[2])}

    // Reports whether single precision holds every component.
    mtd const isFinite()->bool => .translationVector().isFinite() and .scaleVector().isFinite()
}

// An affine transform of row vectors in double precision, as USD composes them: three rows for the
// images of the axes, then the translation.
struct Affine
{
    m: [4, 3] f64
}

impl Affine
{
    const Identity = Affine{[[1, 0, 0], [0, 1, 0], [0, 0, 1], [0, 0, 0]]}

    func ofPlacement(placement: Placement)->Affine
    {
        let q = placement.rotation
        let s = placement.scale
        var result: #returntype
        result.m[0, 0] = s[0] * (1 - 2 * (q.y * q.y + q.z * q.z))
        result.m[0, 1] = s[0] * 2 * (q.x * q.y + q.w * q.z)
        result.m[0, 2] = s[0] * 2 * (q.x * q.z - q.w * q.y)
        result.m[1, 0] = s[1] * 2 * (q.x * q.y - q.w * q.z)
        result.m[1, 1] = s[1] * (1 - 2 * (q.x * q.x + q.z * q.z))
        result.m[1, 2] = s[1] * 2 * (q.y * q.z + q.w * q.x)
        result.m[2, 0] = s[2] * 2 * (q.x * q.z + q.w * q.y)
        result.m[2, 1] = s[2] * 2 * (q.y * q.z - q.w * q.x)
        result.m[2, 2] = s[2] * (1 - 2 * (q.x * q.x + q.y * q.y))
        for column in 3
        {
            result.m[3, column] = placement.translation[column]
        }

        return result
    }

    // Returns the transform that applies this one, then `other`.
    mtd const multiplied(other: Affine)->Affine
    {
        var result: #returntype
        for row in 4
        {
            for column in 3
            {
                result.m[row, column] = .m[row, 0] * other.m[0, column] +
                                        .m[row, 1] * other.m[1, column] +
                                        .m[row, 2] * other.m[2, column]
            }
        }

        for column in 3
        {
            result.m[3, column] += other.m[3, column]
        }

        return result
    }

    // Returns the cofactors of the linear part.
    private mtd const cofactors()->[3, 3] f64
    {
        var result: #returntype
        for row in 3
        {
            let a = (row + 1) % 3
            let b = (row + 2) % 3
            result[row, 0] = .m[a, 1] * .m[b, 2] - .m[a, 2] * .m[b, 1]
            result[row, 1] = .m[a, 2] * .m[b, 0] - .m[a, 0] * .m[b, 2]
            result[row, 2] = .m[a, 0] * .m[b, 1] - .m[a, 1] * .m[b, 0]
        }

        return result
    }

    // Returns the determinant of the linear part, negative for a mirroring transform.
    mtd const determinant()->f64
    {
        let cofactors = .cofactors()
        return .m[0, 0] * cofactors[0, 0] + .m[0, 1] * cofactors[0, 1] + .m[0, 2] * cofactors[0, 2]
    }

    // Returns the inverse, the identity when there is none.
    mtd const inverted()->Affine
    {
        let determinant = .determinant()
        if determinant == 0 or not Math.isFinite(1 / determinant)
        {
            return Identity
        }

        let cofactors = .cofactors()
        var result: #returntype
        for row in 3
        {
            for column in 3
            {
                result.m[row, column] = cofactors[column, row] / determinant
            }
        }

        for column in 3
        {
            result.m[3, column] = -(.m[3, 0] * result.m[0, column] +
                                    .m[3, 1] * result.m[1, column] +
                                    .m[3, 2] * result.m[2, column])
        }

        return result
    }

    // Returns the length of the image of the unit vector of `axis`: what a size along it is
    // multiplied by.
    mtd const axisScale(axis: u64)->f64
    {
        return Math.sqrt(.m[axis, 0] * .m[axis, 0] + .m[axis, 1] * .m[axis, 1] + .m[axis, 2] * .m[axis, 2])
    }

    // Reports whether single precision holds every component.
    mtd const isFinite()->bool
    {
        for row in 4
        {
            for column in 3 where not Math.isFinite(cast(f32, .m[row, column]))
            {
                return false
            }
        }

        return true
    }

    mtd const toMatrix4x4()->Matrix4x4
    {
        var result = Matrix4x4.createIdentity()
        for row in 4
        {
            for column in 3
            {
                result.m[row, column] = cast(f32, .m[row, column])
            }
        }

        return result
    }

    // Splits the transform into a translation, a rotation and a scale. A mirroring transform
    // scales X negatively. `isExact` is false when the transform also shears: the rotation then
    // follows the X axis, then the XY plane, and the shear is lost.
    mtd const decomposed()->struct { placement: Placement, isExact: bool }
    {
        const Tolerance = 1e-5_f64
        var result: #returntype
        result.isExact = true
        for axis in 3
        {
            result.placement.translation[axis] = .m[3, axis]
            result.placement.scale[axis]       = .axisScale(axis)
        }

        let scale   = result.placement.scale
        let largest = Math.max(scale[0], Math.max(scale[1], scale[2]))
        if not (largest > 0) or not Math.isFinite(largest)
        {
            return result
        }

        // Unit axes, each made perpendicular to the ones before it.
        var frame: Frame
        for axis in 3 where scale[axis] > largest * 1e-12
        {
            for column in 3
            {
                frame.axes[axis, column] = .m[axis, column] / scale[axis]
            }

            for previous in axis where frame.known[previous]
            {
                let along = frame.dot(previous, axis)
                if Math.abs(along) > Tolerance
                {
                    result.isExact = false
                }

                for column in 3
                {
                    frame.axes[axis, column] -= along * frame.axes[previous, column]
                }
            }

            let length = Math.sqrt(frame.dot(axis, axis))
            if length < Tolerance
            {
                continue
            }

            frame.known[axis] = true
            for column in 3
            {
                frame.axes[axis, column] /= length
            }
        }

        // An axis that a zero scale flattens is free: complete a right-handed frame.
        frame.complete()
        if .determinant() < 0
        {
            result.placement.scale[0] = -scale[0]
            for column in 3
            {
                frame.axes[0, column] = -frame.axes[0, column]
            }
        }

        result.placement.rotation = frame.rotation()
        return result
    }
}

// Three unit axes as rows, of which some may be unknown.
private struct Frame
{
    axes:  [3, 3] f64
    known: [3] bool
}

private impl Frame
{
    mtd const dot(a, b: u64)->f64
    {
        return .axes[a, 0] * .axes[b, 0] + .axes[a, 1] * .axes[b, 1] + .axes[a, 2] * .axes[b, 2]
    }

    // Fills the unknown axes of an orthonormal frame, of which at least one is known.
    mtd complete()
    {
        for row in 3 where not .known[row]
        {
            let a = (row + 1) % 3
            let b = (row + 2) % 3
            .known[row] = true
            if .known[a] and .known[b]
            {
                .axes[row, 0] = .axes[a, 1] * .axes[b, 2] - .axes[a, 2] * .axes[b, 1]
                .axes[row, 1] = .axes[a, 2] * .axes[b, 0] - .axes[a, 0] * .axes[b, 2]
                .axes[row, 2] = .axes[a, 0] * .axes[b, 1] - .axes[a, 1] * .axes[b, 0]
                continue
            }

            // One axis is known: take the least aligned coordinate axis, made perpendicular to it.
            let given = .known[a] ? a : b
            var least = 0_u64
            for column in 3 where Math.abs(.axes[given, column]) < Math.abs(.axes[given, least])
            {
                least = column
            }

            let along  = .axes[given, least]
            let length = Math.sqrt(1 - along * along)
            for column in 3_u32
            {
                .axes[row, column] = ((column == least ? 1_f64 : 0_f64) - along * .axes[given, column]) / length
            }
        }
    }

    // Returns the rotation of the orthonormal axes, from its largest component.
    mtd const rotation()->Rotation
    {
        let r     = .axes
        let trace = r[0, 0] + r[1, 1] + r[2, 2]
        var result: Rotation
        if trace > 0
        {
            result = {r[1, 2] - r[2, 1], r[2, 0] - r[0, 2], r[0, 1] - r[1, 0], 1 + trace}
        }
        else if r[0, 0] >= r[1, 1] and r[0, 0] >= r[2, 2]
        {
            result = {1 + r[0, 0] - r[1, 1] - r[2, 2], r[0, 1] + r[1, 0], r[0, 2] + r[2, 0], r[1, 2] - r[2, 1]}
        }
        else if r[1, 1] >= r[2, 2]
        {
            result = {r[0, 1] + r[1, 0], 1 - r[0, 0] + r[1, 1] - r[2, 2], r[1, 2] + r[2, 1], r[2, 0] - r[0, 2]}
        }
        else
        {
            result = {r[0, 2] + r[2, 0], r[1, 2] + r[2, 1], 1 - r[0, 0] - r[1, 1] + r[2, 2], r[0, 1] - r[1, 0]}
        }

        return result.normalized()
    }
}
