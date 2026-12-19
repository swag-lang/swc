#global public

using Core, Core.Math

// An axis-aligned box in scene units, empty until a point is added.
struct Bounds
{
    public
    {
        min: Vector3 = {Swag.F32.Max, Swag.F32.Max, Swag.F32.Max}        // Smallest corner.
        max: Vector3 = {-Swag.F32.Max, -Swag.F32.Max, -Swag.F32.Max}     // Largest corner.
    }
}

impl Bounds
{
    // Reports whether no point has been added.
    mtd const isEmpty()->bool => .min.x > .max.x

    // Grows the box so that it contains `point`.
    mtd add(point: Vector3)
    {
        .min = {
            Math.min(.min.x, point.x),
            Math.min(.min.y, point.y),
            Math.min(.min.z, point.z),
        }
        .max = {
            Math.max(.max.x, point.x),
            Math.max(.max.y, point.y),
            Math.max(.max.z, point.z),
        }
    }

    // Grows the box so that it contains `other`.
    mtd add(other: Bounds)
    {
        if other.isEmpty()
        {
            return
        }

        .add(other.min)
        .add(other.max)
    }

    // Returns the center of a non-empty box.
    mtd const center()->Vector3 => (.min + .max) * 0.5

    // Returns the edge lengths of a non-empty box.
    mtd const size()->Vector3 => .max - .min

    // Returns the radius of the sphere centered on the box that passes through its corners.
    mtd const radius()->f32 => .isEmpty() ? 0 : .size().length() * 0.5

    internal mtd const corner(index: u64)->Vector3
    {
        return {
            (index & 1) ? .max.x : .min.x,
            (index & 2) ? .max.y : .min.y,
            (index & 4) ? .max.z : .min.z,
        }
    }

    // Returns the box that contains this one after `transform` maps its eight corners.
    mtd const transformed(transform: Matrix4x4)->Bounds
    {
        var result: #returntype
        if .isEmpty()
        {
            return result
        }

        for index in 8
        {
            result.add(transform.transformPoint(.corner(index)))
        }

        return result
    }
}
