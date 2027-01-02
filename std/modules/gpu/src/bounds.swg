#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// An axis-aligned box, empty until a point is added.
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
            Math.min(.min.z, point.z)}
        .max = {
            Math.max(.max.x, point.x),
            Math.max(.max.y, point.y),
            Math.max(.max.z, point.z)}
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

    public mtd const corner(index: u64)->Vector3
    {
        return {
            (index & 1) ? .max.x : .min.x,
            (index & 2) ? .max.y : .min.y,
            (index & 4) ? .max.z : .min.z}
    }

    // Returns the box that contains this one after `transform` maps its eight corners.
    mtd const transformed(transform: Matrix4x4)->Bounds
    {
        var result: #returntype
        if .isEmpty()
        {
            return result
        }

        // Without a projection, each corner sums one of two products per axis, so the least
        // products give the least corner, but for the rounding of the sums.
        let m = transform.m
        if m[0, 3] == 0 and m[1, 3] == 0 and m[2, 3] == 0 and m[3, 3] == 1
        {
            var low, high: [3] f32
            for axis in 3
            {
                let x0 = m[0, axis] * .min.x
                let x1 = m[0, axis] * .max.x
                let y0 = m[1, axis] * .min.y
                let y1 = m[1, axis] * .max.y
                let z0 = m[2, axis] * .min.z
                let z1 = m[2, axis] * .max.z
                low[axis]  = Math.min(x0, x1) + Math.min(y0, y1) + Math.min(z0, z1) + m[3, axis]
                high[axis] = Math.max(x0, x1) + Math.max(y0, y1) + Math.max(z0, z1) + m[3, axis]
            }

            result.min = {low[0], low[1], low[2]}
            result.max = {high[0], high[1], high[2]}
            return result
        }

        for index in 8
        {
            result.add(transform.transformPoint(.corner(index)))
        }

        return result
    }
}
