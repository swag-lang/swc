#global namespace Math
#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Stores a quaternion with vector components `x`, `y`, `z` and scalar component `w`.
//
// Unit quaternions represent 3D rotations. `multiply` composes rotations so that the returned
// quaternion applies `other` first and this quaternion second.
struct Quaternion
{
    public x, y, z, w: f32     // Vector part (x, y, z) and scalar part (w).
}

// Returns the largest component magnitude, or zero when a component is not finite.
private func finiteScale(value: Quaternion)->f32
{
    if not Math.isFinite(value.x) or
       not Math.isFinite(value.y) or
       not Math.isFinite(value.z) or
       not Math.isFinite(value.w)
    {
        return 0
    }

    return largestMagnitude(value)
}

private func largestMagnitude(value: Quaternion)->f32
{
    return Math.max(Math.max(Math.abs(value.x), Math.abs(value.y)), Math.max(Math.abs(value.z), Math.abs(value.w)))
}

// Divides every component by `scale`, so squaring them can neither overflow nor vanish.
private func rescaled(value: Quaternion, scale: f32)->Quaternion
{
    return Quaternion{value.x / scale, value.y / scale, value.z / scale, value.w / scale}
}

private func normalizedQuaternionDirectionOrZero(value: Vector3)->Vector3
{
    let scale = Math.max(Math.abs(value.x), Math.abs(value.y), Math.abs(value.z))
    if scale == 0
    {
        return Vector3.Zero
    }

    let scaled = value / scale
    return scaled / sqrt(scaled.lengthSquared())
}

impl Quaternion
{
    const Identity = Quaternion{0, 0, 0, 1}     // Rotation that leaves vectors unchanged

    // Returns the dot product of this quaternion and `other`.
    mtd const dot(other: Quaternion)->f32 => .x * other.x + .y * other.y + .z * other.z + .w * other.w

    // Returns the squared magnitude of this quaternion.
    mtd const lengthSquared()->f32 => .dot(me)

    // Returns the magnitude of this quaternion.
    mtd const length()->f32
    {
        if Math.isNaN(.x) or Math.isNaN(.y) or Math.isNaN(.z) or Math.isNaN(.w)
        {
            return Swag.F32.NaN
        }

        let scale = largestMagnitude(me)
        if scale == 0
        {
            return 0
        }

        if not Math.isFinite(scale)
        {
            return Swag.F32.Inf
        }

        return scale * sqrt(rescaled(me, scale).lengthSquared())
    }

    // Returns a unit quaternion, or identity for zero or non-finite components.
    mtd const normalized()->Quaternion
    {
        let scale = finiteScale(me)
        if scale == 0
        {
            return Identity
        }

        let unit = rescaled(me, scale)
        let inverseLength = 1 / sqrt(unit.lengthSquared())
        return Quaternion{unit.x * inverseLength, unit.y * inverseLength, unit.z * inverseLength, unit.w * inverseLength}
    }

    // Returns the conjugate, which negates the vector part.
    mtd const conjugate()->Quaternion => Quaternion{-.x, -.y, -.z, .w}

    // Multiplies quaternions using the Hamilton product, composing rotations for unit inputs.
    #[Inline]
    mtd const opBinary!{op: Swag.Operator}(other: Quaternion)->Quaternion
        when op == .Mul
    {
        return .multiply(other)
    }

    // Returns the multiplicative inverse, or identity for zero or non-finite components.
    mtd const inverse()->Quaternion
    {
        let scale = finiteScale(me)
        if scale == 0
        {
            return Identity
        }

        let unit = rescaled(me, scale)
        let norm = unit.lengthSquared() * scale
        return Quaternion{-unit.x / norm, -unit.y / norm, -unit.z / norm, unit.w / norm}
    }

    // Returns the Hamilton product; for unit quaternions this composes rotations.
    mtd const multiply(other: Quaternion)->Quaternion
    {
        return Quaternion{
            .w * other.x + .x * other.w + .y * other.z - .z * other.y,
            .w * other.y - .x * other.z + .y * other.w + .z * other.x,
            .w * other.z + .x * other.y - .y * other.x + .z * other.w,
            .w * other.w - .x * other.x - .y * other.y - .z * other.z}
    }

    // Rotates `vector` by this quaternion; the quaternion is normalized before use.
    mtd const rotate(vector: Vector3)->Vector3
    {
        let q          = .normalized()
        let imaginary  = Vector3{q.x, q.y, q.z}
        let twiceCross = imaginary.cross(vector) * 2
        return vector + twiceCross * q.w + imaginary.cross(twiceCross)
    }

    // Converts this rotation to a row-major 4x4 matrix suitable for row-vector transforms.
    mtd const toMatrix4x4()->Matrix4x4
    {
        let q      = .normalized()
        let xx     = q.x * q.x
        let yy     = q.y * q.y
        let zz     = q.z * q.z
        let xy     = q.x * q.y
        let xz     = q.x * q.z
        let yz     = q.y * q.z
        let wx     = q.w * q.x
        let wy     = q.w * q.y
        let wz     = q.w * q.z
        var result = Matrix4x4.createIdentity()
        result.m[0, 0] = 1 - 2 * (yy + zz)
        result.m[1, 0] = 2 * (xy - wz)
        result.m[2, 0] = 2 * (xz + wy)
        result.m[0, 1] = 2 * (xy + wz)
        result.m[1, 1] = 1 - 2 * (xx + zz)
        result.m[2, 1] = 2 * (yz - wx)
        result.m[0, 2] = 2 * (xz - wy)
        result.m[1, 2] = 2 * (yz + wx)
        result.m[2, 2] = 1 - 2 * (xx + yy)
        return result
    }

    // Converts this rotation to an axis and angle in radians. Identity uses the X axis and zero angle.
    mtd const toAxisAngle()->struct { axis: Vector3, angle: f32 }
    {
        let q        = .normalized()
        let vector   = Vector3{q.x, q.y, q.z}
        let sineHalf = vector.length()
        if sineHalf == 0
        {
            return {axis: Vector3.UnitX, angle: 0}
        }

        // The scalar part rounds to one for a small angle: only the vector part still tells it.
        return {axis: vector / sineHalf, angle: 2 * Math.atan2(sineHalf, q.w)}
    }

    // Creates a rotation of `angle` radians about `axis`; a zero axis returns identity.
    func fromAxisAngle(axis: Vector3, angle: f32)->Quaternion
    {
        let unitAxis = normalizedQuaternionDirectionOrZero(axis)
        if unitAxis.isZero()
        {
            return Identity
        }

        let halfAngle = angle * 0.5
        let sine      = Math.sin(halfAngle)
        return Quaternion{unitAxis.x * sine, unitAxis.y * sine, unitAxis.z * sine, Math.cos(halfAngle)}
    }

    // Creates the shortest rotation that maps `from` onto `target`; zero inputs return identity.
    func fromToRotation(from, target: Vector3)->Quaternion
    {
        let start  = normalizedQuaternionDirectionOrZero(from)
        let finish = normalizedQuaternionDirectionOrZero(target)
        if start.isZero() or finish.isZero()
        {
            return Identity
        }

        let cosine = Math.clamp(start.dot(finish), -1_f32, 1_f32)
        if cosine < -0.999999_f32
        {
            let absolute = start.absolute()
            var basis    = Vector3.UnitZ
            if absolute.x <= absolute.y and absolute.x <= absolute.z
            {
                basis = Vector3.UnitX
            }
            else if absolute.y <= absolute.z
            {
                basis = Vector3.UnitY
            }

            return fromAxisAngle(start.cross(basis), ConstF32.Pi)
        }

        let axis = start.cross(finish)
        return Quaternion{axis.x, axis.y, axis.z, 1 + cosine}.normalized()
    }

    // Creates a rotation from X, Y, and Z Euler angles in radians, applied in that order.
    func fromEulerXYZ(angles: Vector3)->Quaternion
    {
        let half = angles * 0.5
        let sx   = Math.sin(half.x)
        let cx   = Math.cos(half.x)
        let sy   = Math.sin(half.y)
        let cy   = Math.cos(half.y)
        let sz   = Math.sin(half.z)
        let cz   = Math.cos(half.z)
        let x    = Quaternion{sx, 0, 0, cx}
        let y    = Quaternion{0, sy, 0, cy}
        let z    = Quaternion{0, 0, sz, cz}
        return z.multiply(y).multiply(x).normalized()
    }

    // Interpolates between two rotations along the shortest arc.
    func slerp(from, target: Quaternion, factor: f32)->Quaternion
    {
        let start  = from.normalized()
        var finish = target.normalized()
        var cosine = start.dot(finish)
        if cosine < 0
        {
            finish = Quaternion{-finish.x, -finish.y, -finish.z, -finish.w}
            cosine = -cosine
        }

        if cosine > 0.9995
        {
            let blended = Quaternion{
                start.x + factor * (finish.x - start.x),
                start.y + factor * (finish.y - start.y),
                start.z + factor * (finish.z - start.z),
                start.w + factor * (finish.w - start.w)}
            return blended.normalized()
        }

        let angle      = Math.acos(Math.clamp(cosine, -1_f32, 1_f32))
        let sine       = Math.sin(angle)
        let fromWeight = Math.sin((1 - factor) * angle) / sine
        let toWeight   = Math.sin(factor * angle) / sine
        return Quaternion{
            start.x * fromWeight + finish.x * toWeight,
            start.y * fromWeight + finish.y * toWeight,
            start.z * fromWeight + finish.z * toWeight,
            start.w * fromWeight + finish.w * toWeight}
    }
}
