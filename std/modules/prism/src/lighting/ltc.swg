#global public

using Core, Core.Math

// The table of Linearly Transformed Cosines that integrates the GGX lobe over area lights.
//
// A linearly transformed cosine (Heitz, Dupuy, Hill and Neubelt, "Real-Time Polygonal-Light
// Shading with Linearly Transformed Cosines", SIGGRAPH 2016) is the clamped cosine distribution
// over the hemisphere, transformed by a 3 by 3 matrix. For each view angle and roughness, the
// table holds the inverse of the matrix whose distribution best fits the GGX lobe times the
// cosine, normalized: moved into the frame of the cosine by that inverse, a polygon, a disk or a
// sphere has a closed-form integral, which is the share of the lobe it covers. The magnitude of
// the lobe and its Fresnel split come from the split-sum table of [[Prism.Environment]], the same
// integral.
//
// The shaders of [[Prism.LightGrid.glslSource]] read the table from the texture
// [[Prism.LtcTable.createTexture]] makes, with four fetches and a bilinear blend of their own, so
// that no device needs to filter 32-bit floats. The functions here are their reference on the
// CPU: they give the same form factors from the same table.
//
// The table was fitted for Prism by `tools/std/prism/fit-ltc.py`, from no third-party data; the README
// beside the file records how. Row `j` is the view angle whose cosine is `1 - (j / 63)^2`,
// column `i` the perceptual roughness `i / 63`, and each entry the inverse matrix divided by its
// middle element, as the elements m00, m02, m20 and m22 of column vectors.
struct LtcTable {}

impl LtcTable
{
    // Entries along each side of the table.
    const Size = 64_u32

    private const TableBytes = #include("tables/ltc.ggx.bin")

    // Returns the entries of the table, four floats each, roughness fastest.
    func entries()->[..] const f32
    {
        let bytes = cast([..] const u8, TableBytes)
        return Swag.makeSlice(cast([*] const f32, bytes.buffer), bytes.count / 4)
    }

    // Creates the table on `device` as a [[Prism.LtcTable.Size]] square `Rgba32Float` texture.
    //
    // The caller owns the texture and destroys it with the device.
    func createTexture(device: IDevice)->TextureHandle fail
    {
        let bytes = cast([..] const u8, TableBytes)
        return try device.createTexture({width: Size, height: Size, format: .Rgba32Float, mipmaps: false}, bytes)
    }

    // Returns the entry for a view at cosine `cosTheta` from the normal and a perceptual
    // `roughness`, blended between the four nearest entries.
    func lookup(cosTheta, roughness: f32)->Vector4
    {
        let last = cast(f32, Size - 1)
        let x    = Math.clamp(Math.sqrt(Math.max(1 - cosTheta, 0)) * last, 0, last)
        let y    = Math.clamp(roughness * last, 0, last)
        let row  = Math.min(cast(u32, x), Size - 2)
        let col  = Math.min(cast(u32, y), Size - 2)
        let fx   = x - row
        let fy   = y - col

        func at(row, col: u32)->Vector4
        {
            let table = LtcTable.entries()
            let index = cast(u64, row * Size + col) * 4
            return {table[index], table[index + 1], table[index + 2], table[index + 3]}
        }

        let low  = at(row, col) * (1 - fx) + at(row + 1, col) * fx
        let high = at(row, col + 1) * (1 - fx) + at(row + 1, col + 1) * fx
        return low * (1 - fy) + high * fy
    }

    // Moves `p` into the frame of the cosine by the inverse matrix of `entry`.
    func transform(entry: Vector4, p: Vector3)->Vector3
    {
        return {entry.x * p.x + entry.y * p.z, p.y, entry.z * p.x + entry.w * p.z}
    }

    // Returns the vector form factor of the polygon `points` around the origin: the integral of
    // the clamped cosine around each direction over the polygon, unclipped by the horizon.
    //
    // Its Z is the form factor seen from a surface of normal +Z when the polygon is above the
    // horizon; it points toward the polygon when the origin is behind the polygon's winding, as
    // given by the right-hand rule, and away from it otherwise.
    func polygonFormFactor(points: [..] const Vector3)->Vector3
    {
        var result: Vector3
        for index in points.count
        {
            let a = points[index].normalized()
            let b = points[(index + 1) % points.count].normalized()
            let c = a.cross(b)
            let s = c.length()
            let t = Math.atan2(s, a.dot(b))
            result += s > 1e-7 ? c * (t / s) : c
        }

        return result * (0.5 / Math.ConstF32.Pi)
    }

    // Returns the vector form factor of the elliptic cone from the origin through the ellipse of
    // center `center` and conjugate half axes `axisA` and `axisB`: its axis times the form factor
    // of the cone around that axis, unclipped by the horizon.
    func ellipseFormFactor(center, axisA, axisB: Vector3)->Vector3
    {
        // The directions through the ellipse are those where a quadratic form is negative. With
        // `n` the plane normal at distance `d` and the dual axes, a direction `w` meets the
        // plane at coordinates (`g1.w`, `g2.w`) over `n.w`, inside where their squares sum to
        // at most one: `Q = g1 g1' + g2 g2' - n n'`.
        var normal = axisA.cross(axisB)
        let area   = normal.length()
        if area < 1e-12
        {
            return {}
        }

        normal /= area
        var distance = center.dot(normal)
        if distance < 0
        {
            normal   = -normal
            distance = -distance
        }

        let denominator      = axisA.cross(axisB).dot(normal)
        let dualA            = axisB.cross(normal) / denominator
        let dualB            = normal.cross(axisA) / denominator
        let g1v              = dualA * distance - normal * center.dot(dualA)
        let g2v              = dualB * distance - normal * center.dot(dualB)
        let g1:      [3] f32 = [g1v.x, g1v.y, g1v.z]
        let g2:      [3] f32 = [g2v.x, g2v.y, g2v.z]
        let nn:      [3] f32 = [normal.x, normal.y, normal.z]
        var q:       [3, 3] f32
        var largest: f32     = 0
        for row in 3
        {
            for col in 3
            {
                q[row, col] = g1[row] * g1[col] + g2[row] * g2[col] - nn[row] * nn[col]
                largest     = Math.max(largest, Math.abs(q[row, col]))
            }
        }

        // The cone's axis is the eigenvector of the negative eigenvalue; the two positive ones
        // give the tangents of its half angles.
        let values = symmetricEigenvalues(q, largest)
        if values.x >= 0 or values.y <= 0
        {
            return {}
        }

        var axis: Vector3
        var best: f32         = -1
        let rows: [3] Vector3 = [{q[0, 0] / largest - values.x, q[0, 1] / largest, q[0, 2] / largest},
                                 {q[1, 0] / largest, q[1, 1] / largest - values.x, q[1, 2] / largest},
                                 {q[2, 0] / largest, q[2, 1] / largest, q[2, 2] / largest - values.x}]
        for pair in 3
        {
            let candidate     = rows[pair].cross(rows[(pair + 1) % 3])
            let lengthSquared = candidate.lengthSquared()
            if lengthSquared > best
            {
                best = lengthSquared
                axis = candidate
            }
        }

        axis = axis.normalized()
        if axis.dot(center) < 0
        {
            axis = -axis
        }

        let t1 = -values.x / values.y
        let t2 = -values.x / values.z
        return axis * Math.sqrt(t1 * t2 / ((1 + t1) * (1 + t2)))
    }

    // Returns the form factor of a spherical cap of half angle `sigma`, given by the square of
    // its sine, whose center makes the cosine `cosOmega` with the normal, clipped by the horizon
    // (Snyder, "Area Light Sources for Real-Time Graphics", 1996).
    func sphereFormFactor(sin2Sigma, cosOmega: f32)->f32
    {
        let sin2   = Math.clamp(sin2Sigma, 0, 1)
        let cosW   = Math.clamp(cosOmega, -1, 1)
        let sinS   = Math.sqrt(sin2)
        let sigma  = Math.asin(sinS)
        let omega  = Math.acos(cosW)
        let halfPi = Math.ConstF32.Pi / 2
        if omega >= halfPi + sigma
        {
            return 0
        }

        if omega <= halfPi - sigma
        {
            return sin2 * cosW
        }

        // Partly below the horizon.
        let sin2W = Math.max(1 - cosW * cosW, 1e-12)
        let cos2S = 1 - sin2
        let sin2G = Math.min(cos2S / sin2W, 1)
        let cos2G = 1 - sin2G
        let sinG  = Math.sqrt(sin2G)
        let cosG  = Math.sqrt(cos2G)
        let gamma = Math.asin(sinG)
        let g     = (-2 * Math.sqrt(sin2W * cos2S) + sinG) * cosG + (halfPi - gamma)
        let h     = cosW * (cosG * Math.sqrt(Math.max(sin2 - cos2G, 0)) + sin2 * Math.asin(Math.min(cosG / Math.max(sinS, 1e-6), 1)))
        let lit   = omega < halfPi ? sin2 * cosW + (g - h) / Math.ConstF32.Pi : (g + h) / Math.ConstF32.Pi
        return Math.max(lit, 0)
    }

    // Returns the form factor of the shape whose vector form factor is `vector`, clipped by the
    // horizon of +Z as a sphere of the same vector form factor would be.
    func clippedFormFactor(vector: Vector3)->f32
    {
        let length = vector.length()
        return length > 0 ? sphereFormFactor(length, vector.z / length) : 0
    }

    // Returns the share of the GGX lobe, normalized, that the rectangle `corners` covers, seen
    // from `position` of unit normal `normal` toward the unit `view`, at a perceptual `roughness`.
    //
    // The corners turn around the rectangle, either way; `facing` is the unit direction its
    // emitting face looks to, and a `twoSided` rectangle also lights what is behind. Times the radiance of the
    // rectangle and the directional albedo of the lobe, this is the specular radiance it reflects
    // toward `view`, before Fresnel.
    func rectFormFactor(normal, view, position: Vector3, corners: [4] Vector3, facing: Vector3, twoSided: bool, roughness: f32)->f32
    {
        let lit = (position - corners[0]).dot(facing) > 0
        if not lit and not twoSided
        {
            return 0
        }

        // The frame of the cosine: the view in the XZ plane, the normal along Z.
        let nv = Math.clamp(normal.dot(view), 0, 1)
        var t1 = (view - normal * nv).normalizedOrZero()
        if t1.isZero()
        {
            t1 = Math.abs(normal.x) < 0.9 ? Vector3{1, 0, 0} : Vector3{0, 1, 0}
            t1 = (t1 - normal * t1.dot(normal)).normalized()
        }

        let t2    = normal.cross(t1)
        let entry = lookup(nv, roughness)
        var local: [4] Vector3
        for corner, index in corners
        {
            let p = corner - position
            local[index] = transform(entry, {p.dot(t1), p.dot(t2), p.dot(normal)})
        }

        // The vector points toward the polygon when the point is behind its winding.
        var vector  = polygonFormFactor(local[0 until 4])
        let winding = (corners[1] - corners[0]).cross(corners[3] - corners[0])
        if winding.dot(corners[0] + corners[2] - position * 2) < 0
        {
            vector = -vector
        }

        return clippedFormFactor(vector)
    }
}

private impl LtcTable
{
    // Returns the eigenvalues of the symmetric matrix `q` divided by `scale`, from the smallest.
    func symmetricEigenvalues(q: [3, 3] f32, scale: f32)->Vector3
    {
        var a: [3, 3] f32
        for row in 3
        {
            for col in 3
            {
                a[row, col] = q[row, col] / scale
            }
        }

        let mean = (a[0, 0] + a[1, 1] + a[2, 2]) / 3
        let off  = a[0, 1] * a[0, 1] + a[0, 2] * a[0, 2] + a[1, 2] * a[1, 2]
        let diag = (a[0, 0] - mean) * (a[0, 0] - mean) + (a[1, 1] - mean) * (a[1, 1] - mean) + (a[2, 2] - mean) * (a[2, 2] - mean)
        let p    = Math.sqrt((diag + 2 * off) / 6)
        if p < 1e-12
        {
            return {mean, mean, mean}
        }

        // The trigonometric solution of the characteristic cubic of the shifted, scaled matrix.
        let b00  = (a[0, 0] - mean) / p
        let b11  = (a[1, 1] - mean) / p
        let b22  = (a[2, 2] - mean) / p
        let b01  = a[0, 1] / p
        let b02  = a[0, 2] / p
        let b12  = a[1, 2] / p
        let det  = b00 * (b11 * b22 - b12 * b12) - b01 * (b01 * b22 - b12 * b02) + b02 * (b01 * b12 - b11 * b02)
        let phi  = Math.acos(Math.clamp(det / 2, -1, 1)) / 3
        let high = mean + 2 * p * Math.cos(phi)
        let low  = mean + 2 * p * Math.cos(phi + 2 * Math.ConstF32.Pi / 3)
        return {low, 3 * mean - high - low, high}
    }
}
