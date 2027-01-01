#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// What the extensions of glTF add to a material: a coat, a cloth, a thin film, brushed fibers, and light that crosses the surface.

// The layers of a material at a point. Those that it has not keep a zero weight.
struct SurfaceLayers
{
    coatNormal:            F32x3
    coat:                  f32     // Weight of the coat, then with its Fresnel term.
    coatRoughness:         f32
    sheenAlbedo:           f32     // What the cloth takes of the light, seen from the viewer.
    sheenRadius:           f32     // Its perceptual roughness.
    film:                  f32     // Weight of the interferences of the thin film.
    sheen:                 F32x3
    filmMetal:             F32x3     // What the film reflects over the metal and over the rest.
    filmInsulator:         F32x3
    tangent:               F32x3     // Along the fibers.
    fibers:                f32       // Strength of the anisotropy.
    transmission:          f32       // Share of the light that crosses the surface.
    ior:                   f32
    thickness:             f32     // Of the volume behind it.
    dispersion:            f32
    refractionPlane:       bool
    fillsScene:            bool
    medium:                F32x3     // White light after `reach` in the volume.
    reach:                 f32       // Zero for a clear volume.
    scatter:               f32       // Share of the light that spreads through the sheet.
    foliage:               bool
    scatterDirectionality: f32
    scatterColor:          F32x3
    subsurface:            f32
    subsurfaceWidth:       F32x3
    subsurfaceColor:       F32x3
    fiberTilt:             f32     // Cuticle inclination plus one, or zero when there is no fiber axis.
    fiberAxis:             F32x3
    fiberView:             F32x2     // View sine and cosine relative to the cross section.
    fiberViewAngle:        f32
    fiberWidth:            f32
    fiberSpread:           f32     // Azimuthal variance beyond the fitted lobes.
    fiberF0:               f32
    fiberTransmittance:    F32x3   // Beer-Lambert attenuation across a fiber diameter.
}

impl SurfaceKey
{
    // Reports whether the material has a layer, or lets light through.
    mtd const isLayered()->bool
    {
        return .has(.Clearcoat |
                    .Sheen |
                    .Transmission |
                    .Iridescence |
                    .Anisotropy |
                    .DiffuseTransmission |
                    .Fiber)
    }

    // Reports whether light from behind the surface can reach the viewer, or its coat.
    mtd const isLitBehind()->bool => .has(.Clearcoat | .Transmission | .DiffuseTransmission)
}

impl MaterialReader
{
    // Returns the layers of the material on `frame`, whose core is `core`.
    mtd const layers(frame: *const SurfaceFrame, core: *const SurfaceCore, fiberAxis, view: F32x3)->SurfaceLayers
    {
        var result: SurfaceLayers
        if .key.has(SurfaceKey.Clearcoat)
        {
            let values = .material.clearcoat
            let mapped = .mappedNormal(.ClearcoatNormal, frame, values.z)
            result.coat          = values.x * .read(.Clearcoat).x
            result.coatNormal    = mapped.normal
            result.coatRoughness = clamp(values.y * .readLobe(.ClearcoatRoughness).y, 0.0_f32, 1.0_f32)
            result.coatRoughness = .lobeRoughness(ref mapped, result.coatNormal, result.coatRoughness)
        }

        if .key.has(SurfaceKey.Sheen)
        {
            let values = .material.sheen
            result.sheen       = values.xyz * .read(.SheenColor).xyz
            result.sheenRadius = clamp(values.w * .readLobe(.SheenRoughness).w, 0.0_f32, 1.0_f32)
        }

        if .key.has(SurfaceKey.Fiber) and Swag.vecDot(fiberAxis, fiberAxis) > 1e-12
        {
            let encodedFiber = .material.anisotropy.w
            result.fiberTilt  = Swag.abs(encodedFiber)
            result.fiberAxis  = normalize(fiberAxis)
            let sine = clamp(Swag.vecDot(result.fiberAxis, view), -1.0_f32, 1.0_f32)
            result.fiberView      = [sine, Swag.sqrt(Swag.max(1 - sine * sine, 0))]
            result.fiberViewAngle = Swag.asin(sine)

            // Convert the longitudinal deviation to the half-angle used by shadeFiber.
            let roughness = core.roughness
            result.fiberWidth = Swag.max(0.363 * roughness + 0.406 * roughness * roughness, 0.045)

            let color = clamp(core.baseColor, splat3(0), splat3(1))
            result.fiberTransmittance = color
            if encodedFiber < 0
            {
                // Chiang et al. fit the absorption of a fiber to the groom's
                // appearance color and azimuthal roughness.
                let scaleFit = 5.969 + roughness * (-0.215 + roughness * (2.532 +
                               roughness * (-10.73 + roughness * (5.574 + 0.245 * roughness))))
                let absorption = Swag.log(Swag.max(color, splat3(1e-5))) / scaleFit
                result.fiberTransmittance = Swag.exp(-2 * absorption * absorption)
            }

            // The Chiang azimuthal logistic has variance Pi * Pi * scale * scale / 3. Subtract the
            // variance the fitted lobes already cover at roughness 0.5.
            let scale = roughness * (0.166 + 0.748 * roughness)
            result.fiberSpread = Swag.max((Pi * Pi / 3) * scale * scale - 0.24, 0)
            let index = clamp(.material.dielectric.x, 1.01_f32, 2.5_f32)
            let ratio = (index - 1) / (index + 1)
            result.fiberF0 = ratio * ratio
            result.tangent = frame.tangent * (.isFront ? 1.0_f32 : -1.0_f32)
            result.fibers  = 1
        }

        else if .key.has(SurfaceKey.Anisotropy)
        {
            .brush(frame, core, ref result)
        }

        result.transmission = .transmission()
        #static if HasMaterialShader
        {
            if .key.has(SurfaceKey.Transmission) and core.shaderOpacity >= 0
            {
                result.transmission = 1 - core.shaderOpacity
            }
        }
        result.ior = .material.dielectric.x
        if .key.has(SurfaceKey.Volume)
        {
            let values = .material.volume
            result.thickness       = values.x * .read(.Thickness).y
            result.reach           = values.y
            result.dispersion      = values.z
            result.refractionPlane = values.w == 1
            result.fillsScene      = values.w == 2
            result.medium          = .material.attenuationColor.xyz
        }

        if .key.has(SurfaceKey.DiffuseTransmission)
        {
            result.foliage      = (.material.surfaceFlags & 4) != 0
            result.scatter      = .diffuseTransmission()
            result.scatterDirectionality = .material.clearcoat.w
            result.scatterColor = .material.diffuseTransmission.xyz
            #static if HasMaterialShader
            {
                result.scatterColor *= core.shaderScatter
            }
            if .key.hasMap(.DiffuseTransmissionColor)
            {
                result.scatterColor *= .read(.key.has(SurfaceKey.SharedTransmissionColor) ? .BaseColor : .DiffuseTransmissionColor).xyz
            }
        }

        return result
    }

    // Finds the way of the fibers.
    private mtd const brush(frame: *const SurfaceFrame, core: *const SurfaceCore, result: *SurfaceLayers)
    {
        let values    = .material.anisotropy
        var direction = cast(F32x2, [1, 0])
        var strength  = 1.0_f32
        if .key.hasMap(.Anisotropy)
        {
            // Opposite directions can cancel in a level of the map. A neutral texel of eight bits has a residue of up to 2 / 255 squared,
            // and no direction to trust.
            let texel  = .read(.Anisotropy)
            let local  = texel.xy * 2 - 1
            let square = Swag.vecDot(local, local)
            let isSure = square > 3.1e-5
            direction = isSure ? local * (1 / Swag.sqrt(square)) : direction
            strength  = isSure ? texel.z : 0.0_f32
        }

        let turned: F32x2 = [values.y * direction.x - values.z * direction.y, values.z * direction.x + values.y * direction.y]
        var axis = frame.tangent * turned.x + frame.bitangent * turned.y
        if .key.hasMap(.Normal)
        {
            // Turn the fibers with the normal along the shortest arc. GGX needs orthogonal axes, even on a normal that a map tilts a lot.
            let from = Swag.vecDot(frame.normal, core.normal) < 0 ? -frame.normal : frame.normal
            axis -= (from + core.normal) * (Swag.vecDot(axis, core.normal) / (1 + Swag.vecDot(from, core.normal)))
        }

        result.tangent = axis
        result.fibers  = clamp(values.x * strength, 0.0_f32, 1.0_f32)
    }
}

// Interferences of a thin film over a base (Belcour and Barla, as the Sample Viewer has them).

private func interfaceReflectance!{T}(transmitted: T, incident: f32)->T
{
    let ratio = (transmitted - incident) / (transmitted + incident)
    return ratio * ratio
}

// Returns the color of a phase shift, in linear channels.
private func filmSensitivity(path: f32, shift: F32x3)->F32x3
{
    const Heights: F32x3 = [5.4856e-13, 4.4201e-13, 5.2481e-13]
    const Places:  F32x3 = [1.6810e+06, 1.7953e+06, 2.2084e+06]
    const Widths:  F32x3 = [4.3278e+09, 9.3046e+09, 6.6121e+09]
    let phase = 2 * Pi * path * 1.0e-9
    var xyz   = Heights * Swag.sqrt(2 * Pi * Widths) * Swag.cos(Places * phase + shift) * Swag.exp(-phase * phase * Widths)
    xyz.x += 9.7470e-14 * Swag.sqrt(2 * Pi * 4.5282e+09_f32) * Swag.cos(2.2399e+06 * phase + shift.x) * Swag.exp(-4.5282e+09 * phase * phase)
    xyz   /= 1.0685e-7
    return cast(F32x3, [3.2404542, -0.9692660, 0.0556434]) * xyz.x + cast(F32x3, [-1.5371385, 1.8760108, -0.2040259]) * xyz.y +
           cast(F32x3, [-0.4985314, 0.0415560, 1.0572252]) * xyz.z
}

// Returns what a film `thickness` nanometers thick reflects over a base of reflectance `f0`, seen at the cosine `cosine`.
private func filmReflectance(index, cosine, thickness: f32, f0: F32x3)->F32x3
{
    // The film vanishes as it gets thinner.
    let film   = mix(1.0_f32, index, smoothstep(0, 0.03, thickness))
    let ratio  = 1 / film
    let square = 1 - ratio * ratio * (1 - cosine * cosine)
    if square < 0
    {
        return splat3(1)
    }

    let inner = Swag.sqrt(square)

    // The outer face.
    let r0  = interfaceReflectance!{f32}(film, 1)
    let r12 = r0 + (1 - r0) * schlickWeight(cosine)
    let t12 = 1 - r12

    // The face with the base.
    let root  = Swag.sqrt(clamp(f0, splat3(0), splat3(0.9999)))
    let base  = (1 + root) / (1 - root)
    let r1    = interfaceReflectance!{F32x3}(base, film)
    let r23   = r1 + (1 - r1) * schlickWeight(inner)
    let outer = film < 1 ? 0.0_f32 : Pi
    let shift = Swag.vecSelect(base < film, splat3(Pi), splat3(0)) + outer

    // Their light in phase.
    let path     = 2 * film * thickness * inner
    let both     = clamp(r12 * r23, splat3(1e-5), splat3(0.9999))
    let decay    = Swag.sqrt(both)
    let returned = t12 * t12 * r23 / (1 - both)
    let first    = (returned - t12) * decay
    let result   = r12 + returned + first * 2 * filmSensitivity(path, shift) + first * decay * 2 * filmSensitivity(2 * path, 2 * shift)

    // A color out of the gamut can be negative.
    return Swag.max(result, splat3(0))
}

impl MaterialReader
{
    // Completes the layers for a view of cosine `nv`: the film, the Fresnel term of the coat and what the cloth takes.
    mtd const finish(result: *SurfaceLayers, core: *const SurfaceCore, sky: Sky, view: F32x3, nv: f32)
    {
        if .key.has(SurfaceKey.Sheen)
        {
            result.sheenAlbedo = sky.sheenAlbedo(nv, result.sheenRadius)
        }

        if .key.has(SurfaceKey.Iridescence)
        {
            let values    = .material.iridescence
            var thickness = values.w
            result.film = values.x * .read(.Iridescence).x
            if .key.hasMap(.IridescenceThickness)
            {
                thickness = mix(values.z, values.w, .read(.IridescenceThickness).y)
            }

            if thickness == 0
            {
                result.film = 0
            }

            if result.film > 0
            {
                if core.metallic > 0
                {
                    result.filmMetal = filmReflectance(values.y, nv, thickness, core.baseColor)
                }

                if core.metallic < 1
                {
                    result.filmInsulator = filmReflectance(values.y, nv, thickness, core.f0)
                }
            }
        }

        if .key.has(SurfaceKey.Clearcoat)
        {
            let ior = .material.dielectric.x
            let r   = (ior - 1) / (ior + 1)
            let f0  = r * r
            result.coat *= f0 + (1 - f0) * schlickWeight(clamp(Swag.vecDot(result.coatNormal, view), 0.0_f32, 1.0_f32))
        }
    }
}

// Mixes a layer over a base by a weight for each channel, as the Sample Viewer does.
func mixLayer(base, layer, weight: F32x3)->F32x3 => base * (1 - largestOf(weight)) + weight * layer

// The lobe of brushed fibers.

// Returns the density of the facets around the half vector, given in the frame of the fibers: along them, across, and along the normal.
func distributionBrushed(half: F32x3, along, across: f32)->f32
{
    let square = along * across
    let f      = half * cast(F32x3, [across, along, square])
    let length = Swag.vecDot(f, f)
    let w      = length > 0 ? square / length : 0.0_f32
    return square * w * w / Pi
}

// Returns the part of the facets that both directions see, over four times the product of their cosines. The directions are in the frame
// of the fibers.
func visibilityBrushed(light, view: F32x3, nl, nv, along, across: f32)->f32
{
    let scale: F32x3 = [along, across, 1]
    let v   = view * scale
    let l   = light * scale
    let sum = nl * Swag.sqrt(Swag.vecDot(v, v)) + nv * Swag.sqrt(Swag.vecDot(l, l))
    return sum > 0 ? 0.5 / sum : 0
}
