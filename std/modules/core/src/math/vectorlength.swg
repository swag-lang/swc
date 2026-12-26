#global internal
#global namespace Math
#global #[Swag.StrictSafety, Swag.NeverLocks]

// The calculations on lengths and angles that [[Vector2]], [[Vector3]], and [[Vector4]] share. Their
// contracts are stated by the methods of the same names.

// Returns the cosine of an angle that two unit vectors computed, within [-1, 1].
//
// Rounding can push it just past 1 in magnitude, outside the domain of acos. The comparisons leave
// a NaN untouched.
func boundedCosine(cosine: f32)->f32 => cosine > 1 ? 1 : cosine < -1 ? -1 : cosine

func clampedVectorLength!{T}(vector: T, minLength, maxLength: f32)->T
{
    let length = vector.length()
    if length < minLength
    {
        return vector.normalized() * minLength
    }

    return length > maxLength ? vector.normalized() * maxLength : vector
}

func projectedVector!{T}(vector, other: T)->T
{
    let direction = other.normalizedOrZero()
    return direction.isZero() ? T.Zero : direction * vector.dot(direction)
}

func vectorMovedTowards!{T}(vector, target: T, maxDistance: f32)->T
{
    let path     = target - vector
    let distance = path.length()
    if distance == 0
    {
        return vector
    }

    return distance <= maxDistance ? target : vector + path * (maxDistance / distance)
}
