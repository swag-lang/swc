#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The GGX lobe times the cosine, f(v, l) n.l, around the normal +Z, as reflectance.swg evaluates it.
func ggxCosine(v, l: Vector3, alpha: f32)->f32
{
    let nl = l.z
    let nv = v.z
    if nl <= 0 or nv <= 0
    {
        return 0
    }

    let h  = (l + v).normalized()
    let a2 = alpha * alpha
    let f  = h.z * h.z * (a2 - 1) + 1
    let d  = a2 / (Math.ConstF32.Pi * f * f)
    let gv = nl * Math.sqrt(nv * nv * (1 - a2) + a2)
    let gl = nv * Math.sqrt(nl * nl * (1 - a2) + a2)
    return d * 0.5 / (gv + gl) * nl
}

// Returns the directional albedo of the GGX lobe seen from `v`: the integral of ggxCosine over
// the hemisphere, by stratified samples of the half vector drawn from the distribution.
func ggxAlbedo(v: Vector3, alpha: f32)->f32
{
    const Samples = 128
    var total: f64
    for i in Samples
    {
        for j in Samples
        {
            let u1  = (cast(f32, i) + 0.5) / Samples
            let u2  = (cast(f32, j) + 0.5) / Samples
            let phi = 2 * Math.ConstF32.Pi * u1
            let c2  = (1 - u2) / (1 + (alpha * alpha - 1) * u2)
            let c   = Math.sqrt(c2)
            let s   = Math.sqrt(Math.max(1 - c2, 0))
            let h   = Vector3{s * Math.cos(phi), s * Math.sin(phi), c}
            let vh  = v.dot(h)
            let l   = h * (2 * vh) - v
            let a2  = alpha * alpha
            let f   = c2 * (a2 - 1) + 1
            let pdf = a2 / (Math.ConstF32.Pi * f * f) * c / (4 * Math.abs(vh))
            if pdf > 0
            {
                total += ggxCosine(v, l, alpha) / pdf
            }
        }
    }

    return cast(f32, total / (Samples * Samples))
}

// Returns the integral of ggxCosine seen from `v` over the rectangle of center `center` and half
// extents `extent` in the plane of constant Z, by the area measure.
func ggxOverRect(v: Vector3, alpha: f32, center: Vector3, extent: Vector2)->f32
{
    const Samples = 256
    var total: f64
    for i in Samples
    {
        for j in Samples
        {
            let x = ((cast(f32, i) + 0.5) / Samples * 2 - 1) * extent.x
            let y = ((cast(f32, j) + 0.5) / Samples * 2 - 1) * extent.y
            let p = center + Vector3{x, y, 0}
            let d = p.length()
            let l = p / d
            total += ggxCosine(v, l, alpha) * Math.abs(l.z) / (d * d)
        }
    }

    return cast(f32, total * 4 * extent.x * extent.y / (Samples * Samples))
}

// Reads the cosine fit for a GGX lobe around +Z, through the same lookup as the shader.
func cosineFit(view: Vector3, roughness: f32)->Shading.F32x4
{
    let table = LtcTable.entries()
    let place = Shading.cosinePlace([LtcTable.Size, LtcTable.Size], view.z, roughness)
    func at(table: [..] const f32, texel: Shading.S32x2)->Shading.F32x4
    {
        let index = cast(u64, texel.y * cast(s32, LtcTable.Size) + texel.x) * 4
        return [table[index], table[index + 1], table[index + 2], table[index + 3]]
    }

    let low   = Shading.mix(at(table, place.texel), at(table, place.texel + cast(Shading.S32x2, [1, 0])), place.share.x)
    let high  = Shading.mix(at(table, place.texel + cast(Shading.S32x2, [0, 1])), at(table, place.texel + 1), place.share.x)
    return Shading.mix(low, high, place.share.y)
}

// Returns the share of the GGX lobe that the parallelogram covers.
func lobeOver(view, center, a, b: Vector3, roughness: f32)->f32
{
    let frame = Shading.CosineFrame.ggx(cosineFit(view, roughness), [0, 0, 1], laneOf(view))
    return frame.parallelogram(laneOf(center), laneOf(a), laneOf(b))
}

func laneOf(v: Vector3)->Shading.F32x3 => [v.x, v.y, v.z]

// The table fits the GGX lobe: integrated over a rectangle through the table, the normalized lobe
// times its albedo matches a brute-force integration of the lobe within ten percent, from smooth
// to rough and from normal to grazing views.
#test
{
    struct Case
    {
        cosTheta:  f32
        roughness: f32
        center:    Vector3
        extent:    Vector2
    }

    let cases: [5] Case = [{0.9, 0.5, {0, 0, 2}, {1, 1}},
                           {0.7, 0.3, {-1, 0, 1.5}, {0.5, 0.8}},
                           {0.5, 0.8, {0.5, 1, 1}, {0.6, 0.6}},
                           {0.95, 0.15, {-0.4, 0, 1.2}, {0.3, 0.3}},
                           {0.3, 0.6, {-2, 0.5, 1}, {1, 0.4}}]

    for c in cases
    {
        let alpha = c.roughness * c.roughness
        let v     = Vector3{Math.sqrt(1 - c.cosTheta * c.cosTheta), 0, c.cosTheta}
        let x     = Vector3{c.extent.x, 0, 0}
        let y     = Vector3{0, c.extent.y, 0}
        let share     = lobeOver(v, c.center, x, y, c.roughness)
        let ltc       = share * ggxAlbedo(v, alpha)
        let reference = ggxOverRect(v, alpha, c.center, c.extent)
        Swag.require(Math.abs(ltc - reference) < 0.1 * reference, "the LTC table strays from the GGX lobe")
    }
}

// Integrates the brushed BRDF over a front-facing rectangle in the tangent frame.
func brushedOverRect(view, center, tangent: Vector3, half: Vector2, along, across: f32)->f32
{
    const Samples = 64
    let bitangent = Vector3{0, 0, 1}.cross(tangent)
    let v: Shading.F32x3 = [view.dot(tangent), view.dot(bitangent), view.z]
    var total: f64
    for y in Samples
    {
        for x in Samples
        {
            let at = center + Vector3{((cast(f32, x) + 0.5) * (2.0_f32 / Samples) - 1) * half.x,
                                      ((cast(f32, y) + 0.5) * (2.0_f32 / Samples) - 1) * half.y, 0}
            let distance = at.length()
            let toward   = at / distance
            let l: Shading.F32x3 = [toward.dot(tangent), toward.dot(bitangent), toward.z]
            let h = Shading.normalize(l + v)
            let d = Shading.distributionBrushed(h, along, across)
            let g = Shading.visibilityBrushed(l, v, l.z, v.z, along, across)
            total += d * g * l.z * l.z / (distance * distance)
        }
    }

    return cast(f32, total * 4 * half.x * half.y / (Samples * Samples))
}

// Rotating the brush rotates the reflected panel profile. Check the center and both axes of
// the highlight against the integral, with straight and oblique views.
#test
{
    const Across = 0.31_f32 * 0.31
    const Along  = Across + (1 - Across) * (0.83_f32 * 0.83)
    let mean     = Math.sqrt(Along * Across)
    let half     = Vector2{0.33, 0.23}
    let a: Shading.F32x3 = [half.x, 0, 0]
    let b: Shading.F32x3 = [0, half.y, 0]
    let views: [2] Vector3 = [{0, 0, 1}, {0.52, 0.27, 0.81}]
    let turns: [2] Vector3 = [{1, 0, 0}, {0, 1, 0}]
    let offsets: [5] Vector3 = [{0, 0, 0}, {0.64, 0, 0}, {-0.64, 0, 0}, {0, 0.64, 0}, {0, -0.64, 0}]
    for ray in views
    {
        let view   = ray.normalized()
        let mirror = Vector3{-view.x / view.z, -view.y / view.z, 1}
        let weight = ggxAlbedo(view, mean)
        let entry  = cosineFit(view, Math.sqrt(mean))
        let round  = Shading.CosineFrame.ggx(entry, [0, 0, 1], laneOf(view))
        var baseline, corrected: f32
        for direction in turns
        {
            let brush = Shading.CosineFrame.brushedGgx(entry, [0, 0, 1], laneOf(view), laneOf(direction), [Across / mean, Along / mean])
            let change = brush.turned(laneOf(mirror)) - round.turned(laneOf(mirror))
            Swag.require(Swag.vecDot(change, change) < 1e-8, "stretching displaced the mirror ray")
            for offset in offsets
            {
                let center = mirror + offset
                let target = brushedOverRect(view, center, direction, half, Along, Across)
                baseline  += Math.abs(round.parallelogram(laneOf(center), a, b) * weight - target)
                corrected += Math.abs(brush.parallelogram(laneOf(center), a, b) * weight - target)
            }
        }

        Swag.require(corrected < baseline * 0.65, "the oriented frame did not improve the brushed highlight profile")
    }
}

// The winding of a rectangle does not change its light.
#test
{
    let v     = Vector3{0.3, 0, Math.sqrt(cast(f32, 0.91))}
    let share = lobeOver(v, {0, 0, 2}, {1, 0, 0}, {0, 1, 0}, 0.5)
    Swag.require(share > 0 and Math.isEqualEpsilon(lobeOver(v, {0, 0, 2}, {0, 1, 0}, {1, 0, 0}, 0.5), share, 1e-5))
}

// At the identity, the form factor of a parallelogram and of an ellipse is the clamped cosine
// integrated over them, which a brute-force integration over their area gives.
#test
{
    // Integrates the cosine over the parallelogram or ellipse of center `c` and half axes `a`, `b`.
    func cosineOver(c, a, b: Vector3, ellipse: bool)->f32
    {
        const Samples = 400
        let normal = a.cross(b)
        let area   = normal.length() * (ellipse ? Math.ConstF32.Pi : 4)
        var total: f64
        var count  = 0
        for i in Samples
        {
            for j in Samples
            {
                let s = (cast(f32, i) + 0.5) / Samples * 2 - 1
                let t = (cast(f32, j) + 0.5) / Samples * 2 - 1
                if ellipse and s * s + t * t > 1
                {
                    continue
                }

                let p = c + a * s + b * t
                let d = p.length()
                total += Math.max(p.z / d, 0) * Math.abs(p.dot(normal) / (d * normal.length())) / (d * d)
                count += 1
            }
        }

        return cast(f32, total * area / count / Math.ConstF32.Pi)
    }

    let c       = Vector3{0.4, -0.3, 1.5}
    let a       = Vector3{0.8, 0.2, 0.1}
    let b       = Vector3{-0.1, 0.5, 0.3}
    let frame   = Shading.CosineFrame{[1, 0, 0], [0, 1, 0], [0, 0, 1]}
    let polygon = frame.parallelogram(laneOf(c), laneOf(a), laneOf(b))
    let ellipse = Shading.ellipseFormFactor(laneOf(c), laneOf(a), laneOf(b))
    Swag.require(Math.abs(polygon - cosineOver(c, a, b, false)) < 2e-3)
    Swag.require(Math.abs(ellipse.z - cosineOver(c, a, b, true)) < 2e-3)

    // A long rectangle near the horizon is clipped by its edges. A cap of the same
    // vector form factor would give light where every point is below the horizon.
    let heights: [7] f32 = [-0.31, -0.3, -0.29, -0.05, 0.29, 0.3, 0.31]
    for roll in [0.0_f32, 0.45_f32]
    {
        let width  = Vector3{1.2 * Math.cos(roll), 0, 1.2 * Math.sin(roll)}
        let height = Vector3{-0.3 * Math.sin(roll), 0, 0.3 * Math.cos(roll)}
        for z in heights
        {
            let center    = Vector3{0, 2, z}
            let reference = cosineOver(center, width, height, false)
            let facing    = frame.parallelogram(laneOf(center), laneOf(width), laneOf(height))
            let reversed  = frame.parallelogram(laneOf(center), laneOf(height), laneOf(width))
            Swag.require(Math.abs(facing - reference) < 2e-5 and Math.abs(reversed - reference) < 2e-5,
                         "the rectangle must match the cosine integral as it crosses the horizon")
        }
    }

    // A disk straight above, of radius one at height one, subtends a cone of half angle 45
    // degrees: a form factor of one half.
    let disk = Shading.ellipseFormFactor([0, 0, 1], [1, 0, 0], [0, 1, 0])
    Swag.require(Math.abs(disk.z - 0.5) < 1e-4 and Math.abs(disk.x) < 1e-4)
}

// The form factor of a spherical cap clipped by the horizon is its unclipped form factor above
// it, zero below it, and matches an integration of the clamped cosine over the cap in between.
#test
{
    func capIntegral(sin2Sigma, cosOmega: f32)->f32
    {
        const Samples = 600
        let cosSigma = Math.sqrt(1 - sin2Sigma)
        let sinOmega = Math.sqrt(1 - cosOmega * cosOmega)
        var total: f64
        for i in Samples
        {
            for j in Samples
            {
                // Uniform directions in the cap around +Z, then turned by omega around Y.
                let z   = 1 - (cast(f32, i) + 0.5) / Samples * (1 - cosSigma)
                let r   = Math.sqrt(1 - z * z)
                let phi = 2 * Math.ConstF32.Pi * (cast(f32, j) + 0.5) / Samples
                let x   = r * Math.cos(phi)
                total += Math.max(-sinOmega * x + cosOmega * z, 0)
            }
        }

        let solid = 2 * Math.ConstF32.Pi * (1 - cosSigma)
        return cast(f32, total / (Samples * Samples) * solid / Math.ConstF32.Pi)
    }

    Swag.require(Math.abs(Shading.capFormFactor(0.1, 0.9) - 0.09) < 1e-6)
    Swag.require(Shading.capFormFactor(0.1, -0.9) == 0)
    let pairs: [4] Vector2 = [{0.1, 0.1}, {0.3, -0.2}, {0.5, 0}, {0.8, 0.3}]
    for pair in pairs
    {
        Swag.require(Math.abs(Shading.capFormFactor(pair.x, pair.y) - capIntegral(pair.x, pair.y)) < 2e-3)
    }
}
