#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The light that a surface sends to the viewer, after the Khronos glTF Sample Viewer (source/shaders/pbr.frag and punctual.glsl).
//
// It adds to it the energy that several bounces between the facets give back under analytic lights, and an occlusion of the reflections
// apart from the one of the diffuse light (Lagarde).

// A lobe narrower than this has no finite height under a light without a size. Only the direct light is wider than the material asks.
private const DirectMinAlpha = 0.001_f32

func largestOf(v: F32x3)->f32 => Swag.max(Swag.max(v.x, v.y), v.z)

// A surface ready to be lit.
struct LitSurface
{
    key:               SurfaceKey
    sky:               Sky
    core:              SurfaceCore
    layers:            SurfaceLayers
    face:              F32x3     // Its normal without its maps.
    place:             F32x3     // In the world.
    view:              F32x3     // Unit direction to the viewer.
    nv:                f32
    alpha:             f32       // Square of the perceptual roughness.
    lobe:              F32x2     // What the GGX lobe keeps of the reflectance at normal incidence, and what it adds to it.
    bentNormal:        F32x3     // Mean direction where no geometry is near.
    ambientVisibility: f32       // Of the hemisphere, past the geometry of the screen.
    ambientDirection:  F32x3     // Unclipped direction of screen visibility for the coat, or zero.
    nearVisibility:    f32       // Of the reflections, past the same geometry.
    specularOcclusion: f32       // Of the reflections, with the occlusion of the material.
    iris:              F32x4     // Optical parameters. X is zero for an ordinary surface.
    irisPoint:         F32x3     // Local receiver in corneal radii, relative to the center of the sphere.
    irisEta:           f32       // Ratio of the index of air to that of the cornea.
}

// What a light brings to a surface, integrated over its shape for each lobe.
struct Incidence
{
    toLight:    F32x3     // From the surface to the center of the light, a unit direction for a directional one.
    toward:     F32x3     // The same, always a unit direction.
    intensity:  F32x3     // Illuminance that a point at the center would bring to a surface that faces it.
    irradiance: F32x3     // Weighted by the cosine of the normal, for the diffuse lobe.
    specular:   F32x3     // Of the GGX lobe, without its Fresnel term.
    fresnel:    f32       // Weight of the reflectance at grazing incidence in this term.
    coat:       F32x3     // Of the lobe of the coat, without its Fresnel term.
    radius:     f32       // Apparent angular half-width of the light.
}

private func reflectAround(v, normal: F32x3)->F32x3 => v - normal * (2 * Swag.vecDot(normal, v))

// Returns the unit direction between two others. Opposite ones have none, as for a sheet that is lit from behind.
private func halfDirection(a, b: F32x3)->F32x3
{
    let h = a + b
    return h * (1 / Swag.sqrt(Swag.max(Swag.vecDot(h, h), 1e-20)))
}

impl LitSurface
{
    // Returns the surface of `core` seen from the unit direction `view`, without what the screen hides from it.
    func seen(key: SurfaceKey, core: SurfaceCore, face, place, view: F32x3, sky: Sky)->LitSurface
    {
        let nv    = clamp(Swag.vecDot(core.normal, view), 0.0_f32, 1.0_f32)
        let alpha = core.roughness * core.roughness
        return {key: key, sky: sky, core: core, face: face, place: place, view: view, nv: nv, alpha: alpha, lobe: sky.lobe(nv, core.roughness), bentNormal: core.normal, ambientVisibility: 1,
                nearVisibility: 1, specularOcclusion: reflectionVisibility(nv, core.occlusion, alpha)}
    }

    // Returns the roughness of the lobe along the fibers, for the one across them.
    private mtd const alongFibers(alpha: f32)->f32 => mix(alpha, 1.0_f32, .layers.fibers * .layers.fibers)

    // Returns the GGX lobe toward `light`, times the cosine of the light.
    mtd const lobeToward(light, half: F32x3, alpha: f32)->f32
    {
        let normal = .core.normal
        let nl     = clamp(Swag.vecDot(normal, light), 0.0_f32, 1.0_f32)
        let nh     = clamp(Swag.vecDot(normal, half), 0.0_f32, 1.0_f32)
        if .key.has(SurfaceKey.Anisotropy)
        {
            let along    = .alongFibers(alpha)
            let tangent  = .layers.tangent
            let across   = Swag.vecCross(normal, tangent)
            let h: F32x3 = [Swag.vecDot(tangent, half), Swag.vecDot(across, half), nh]
            let l: F32x3 = [Swag.vecDot(tangent, light), Swag.vecDot(across, light), nl]
            let v: F32x3 = [Swag.vecDot(tangent, .view), Swag.vecDot(across, .view), .nv]
            return nl * visibilityBrushed(l, v, nl, .nv, along, alpha) * distributionBrushed(h, along, alpha)
        }

        return nl * visibilitySmith(alpha, nl, .nv) * distributionGgx(alpha, nh)
    }

    // Returns the lobe of the coat toward `light`, times the cosine of the light.
    mtd const coatToward(light, half: F32x3, alpha: f32)->f32
    {
        let normal = .layers.coatNormal
        let nl     = clamp(Swag.vecDot(normal, light), 0.0_f32, 1.0_f32)
        let nv     = clamp(Swag.vecDot(normal, .view), 0.0_f32, 1.0_f32)
        let nh     = clamp(Swag.vecDot(normal, half), 0.0_f32, 1.0_f32)
        return nl * visibilitySmith(alpha, nl, nv) * distributionGgx(alpha, nh)
    }

    private mtd const coatAlpha()->f32 => Swag.max(.layers.coatRoughness * .layers.coatRoughness, DirectMinAlpha)

    // Finds what a light without a size brings from a direction of any length, for its illuminance on a surface that faces it. Returns
    // whether it reaches the surface.
    mtd const pointIncidence(toLight, illuminance: F32x3, result: *Incidence)->bool
    {
        let isFiber = .key.has(SurfaceKey.Fiber) and .layers.fiberTilt > 0
        let isIris  = .iris.x > 0
        if largestOf(illuminance) <= 0 or
           (not isFiber and
            not isIris and
            not .key.isLitBehind() and
            Swag.vecDot(.core.normal, toLight) <= 0)
        {
            return false
        }

        let toward = normalize(toLight)
        if isFiber or isIris
        {
            deref result = {toLight: toLight, toward: toward, intensity: illuminance}
            return not isIris or Swag.vecDot(toLight, toLight) > 0
        }

        let half = halfDirection(.view, toward)
        deref result = {toLight, toward, illuminance,
                        illuminance * clamp(Swag.vecDot(.core.normal, toward), 0.0_f32, 1.0_f32),
                        illuminance * .lobeToward(toward, half, Swag.max(.alpha, DirectMinAlpha)),
                        schlickWeight(Swag.vecDot(.view, half)),
                        .key.has(SurfaceKey.Clearcoat) ? illuminance * .coatToward(toward, half, .coatAlpha()) : splat3(0), 0}
        return true
    }

    // Finds what the disk of a directional light brings. Returns whether it reaches the surface.
    //
    // The diffuse light is the form factor of the disk, cut by the horizon. The lobe mirrors the point of the disk nearest to its
    // direction, as wide as a roughness grown by half the angular radius would make it, which keeps its energy (Karis, 2013).
    mtd const sunIncidence(light: *const LightRecord, result: *Incidence)->bool
    {
        let toward = -light.direction
        let sine   = light.axisX.w
        if sine <= 0
        {
            return .pointIncidence(toward, light.intensity, result)
        }

        if .iris.x > 0 or (.key.has(SurfaceKey.Fiber) and .layers.fiberTilt > 0)
        {
            deref result = {toLight: toward, toward: toward, intensity: light.intensity, radius: sine}
            return largestOf(light.intensity) > 0
        }

        let square  = sine * sine
        let nearest = sunDirection(toward, reflectAround(-.view, .core.normal), .core.normal, sine, light.axisY.w)
        let half    = halfDirection(.view, nearest)
        let alpha   = Swag.max(.alpha, DirectMinAlpha)
        let energy  = alpha / Swag.min(alpha + 0.5 * sine, 1)
        deref result = {-light.direction, toward, light.intensity,
                        light.intensity * (capFormFactor(square, Swag.vecDot(.core.normal, toward)) / square),
                        light.intensity * (.lobeToward(nearest, half, alpha) * energy * energy),
                        schlickWeight(Swag.vecDot(.view, half)),
                        splat3(0), 0}
        if .key.has(SurfaceKey.Clearcoat)
        {
            let coatNormal = .layers.coatNormal
            let mirrored   = sunDirection(toward, reflectAround(-.view, coatNormal), coatNormal, sine, light.axisY.w)
            let coatAlpha  = .coatAlpha()
            let coatEnergy = coatAlpha / Swag.min(coatAlpha + 0.5 * sine, 1)
            result.coat = light.intensity * (.coatToward(mirrored, halfDirection(.view, mirrored), coatAlpha) * coatEnergy * coatEnergy)
        }

        return largestOf(light.intensity) > 0
    }

    // Finds what a light of the scene brings. Returns whether it reaches the surface. `onlyPoints` tells that no light has a size.
    mtd const incidence(lights: SceneLights, light: *const LightRecord, isDirectional, onlyPoints: bool, result: *Incidence)->bool
    {
        if isDirectional
        {
            return onlyPoints or light.axisX.w <= 0 ? .pointIncidence(-light.direction, light.intensity, result) : .sunIncidence(light, result)
        }

        let toLight = light.position.xyz - .place
        if onlyPoints or not light.isSized()
        {
            return .pointIncidence(toLight, light.localIlluminance(toLight), result)
        }

        let distance = Swag.sqrt(Swag.vecDot(toLight, toLight))
        let isHidden = light.isFlat() and not light.isTwoSided() and Swag.vecDot(light.direction, -toLight) <= 0
        let fade     = light.window(distance) * light.falloff(toLight)
        let opening  = light.opening(toLight)
        if isHidden or fade <= 0 or opening.share <= 0
        {
            return false
        }

        let toward   = toLight / Swag.max(distance, 1e-6)
        let centered = light.centerIlluminance(toLight) * (fade * opening.share)
        if .iris.x > 0 or (.key.has(SurfaceKey.Fiber) and .layers.fiberTilt > 0)
        {
            let extent = Swag.max(light.axisX.w, light.axisY.w)
            deref result = {toLight: toLight, toward: toward, intensity: centered, radius: extent / Swag.max(distance, extent + 1e-6)}
            return .iris.x <= 0 or distance > 0
        }

        let radiance = light.luminance() * fade
        var lobe     = .lobe
        var frame: CosineFrame
        if .key.has(SurfaceKey.Anisotropy)
        {
            let across      = Swag.max(.alpha, DirectMinAlpha)
            let along       = .alongFibers(across)
            let mean        = Swag.sqrt(along * across)
            let roughness   = Swag.sqrt(mean)
            let entry       = lights.cosineEntry(.nv, roughness)
            let scale: F32x2 = [across / mean, along / mean]
            frame = CosineFrame.brushedGgx(entry, .core.normal, .view, .layers.tangent, scale)
            lobe  = .sky.lobe(.nv, roughness)
        }
        else
        {
            frame = CosineFrame.ggx(lights.cosineEntry(.nv, .core.roughness), .core.normal, .view)
        }

        let whole = lobe.x + lobe.y
        deref result = {toLight,
                        toward,
                        centered,
                        radiance * (Pi * CosineFrame.diffuse(.core.normal).formFactor(light, ref opening)),
                        radiance * (frame.formFactor(light, ref opening) * whole),
                        lobe.y / Swag.max(whole, 1e-6),
                        splat3(0), 0}
        if .key.has(SurfaceKey.Clearcoat)
        {
            let normal    = .layers.coatNormal
            let nv        = clamp(Swag.vecDot(normal, .view), 0.0_f32, 1.0_f32)
            let coatLobe  = .sky.lobe(nv, .layers.coatRoughness)
            let coatFrame = CosineFrame.ggx(lights.cosineEntry(nv, .layers.coatRoughness), normal, .view)
            result.coat = radiance * (coatFrame.formFactor(light, ref opening) * (coatLobe.x + coatLobe.y))
        }

        return true
    }

    // Returns what the surface sends to the viewer of the light of each lobe.
    //
    // What a lobe of a single bounce loses, several of them give back, with the tint of the surface (Kulla and Conty).
    mtd const response()->LobeResponse
    {
        let core      = ref .core
        let base      = core.baseColor
        let f0        = core.f0 * core.specular
        let edge      = core.specular - f0
        let lost      = 1 / Swag.max(.lobe.x + .lobe.y, 1e-4) - 1
        let rest      = 1 - core.metallic
        let diffuse   = base * (rest / Pi)
        let metal     = (1 + base * lost) * core.metallic
        let insulator = (1 + f0 * lost) * rest
        return {diffuse, f0, edge, insulator * f0 + metal * base, insulator * edge + metal * (1 - base)}
    }
}

// What a surface sends to the viewer of the light of its diffuse and specular lobes.
struct LobeResponse
{
    diffuse:  F32x3     // Before the Fresnel reflection takes its share.
    f0:       F32x3     // This share at normal incidence, for what is not metal.
    edge:     F32x3     // What the Fresnel term adds to it at grazing incidence.
    specular: F32x3     // At normal incidence, for the metal and the rest.
    gain:     F32x3     // What the Fresnel term adds to it at grazing incidence.
}

impl LobeResponse
{
    mtd const shade(incidence: *const Incidence)->F32x3
    {
        let weight = incidence.fresnel
        return incidence.irradiance * .diffuse * (1 - .f0 - .edge * weight) + incidence.specular * (.specular + .gain * weight)
    }
}

// A cosine averaged over a uniform range and renormalized over the sphere.
// Two widths approximate the narrow core and broad tail of a diffusion profile.
func diffusedCosine(facing: f32, width: F32x3)->F32x3
{
    let span = clamp(facing + width, splat3(0), width * 2)
    return (Swag.max(facing - width, splat3(0)) + span * span / Swag.max(4 * width, splat3(1e-6))) / (1 + width * width / 3)
}

// A normalized longitudinal Gaussian widened by the apparent size of the emitter.
private func fiberLobe(angle, width, variance, logAzimuth: f32)->f32
{
    let inverse = 1 / Swag.sqrt(width * width + variance)
    let offset  = angle * inverse
    return 0.19947114 * inverse * Swag.exp(logAzimuth - 0.5 * offset * offset)
}

impl LitSurface
{
    // Evaluates the reflected, transmitted and internally reflected paths of a cylindrical fiber
    // (Marschner et al.). Broad scattering between fibers approximates unresolved bounces.
    mtd const shadeFiber(light: *const Incidence)->F32x3
    {
        let layers       = ref .layers
        let sinLight     = clamp(Swag.vecDot(layers.fiberAxis, light.toward), -1.0_f32, 1.0_f32)
        let cosLight     = Swag.sqrt(Swag.max(1 - sinLight * sinLight, 0))
        let sinView      = layers.fiberView.x
        let cosView      = layers.fiberView.y
        let directions   = Swag.vecDot(.view, light.toward)
        let along        = sinLight * sinView
        let across       = cosLight * cosView
        let cosAzimuth   = clamp((directions - along) / Swag.max(across, 1e-4), -1.0_f32, 1.0_f32)
        let longitudinal = 0.5 * (Swag.asin(sinLight) + layers.fiberViewAngle)

        let f0          = layers.fiberF0
        let towardHalf  = Swag.sqrt(Swag.max(0.5 + 0.5 * directions, 0))
        let innerSquare = Swag.max(0.5 + 0.5 * (along + across), 0)
        let fresnel     = f0 + (1 - f0) * schlickWeight(towardHalf)
        let inside      = f0 + (1 - f0) * schlickWeight(Swag.sqrt(innerSquare))

        let tilt      = layers.fiberTilt - 1
        let width     = layers.fiberWidth
        let variance  = 0.25 * light.radius * light.radius
        let tint      = clamp(.core.baseColor, splat3(0), splat3(1))
        let pass      = 0.97 * (1 - inside) * (1 - inside)
        let reflected = fresnel * fiberLobe(longitudinal + 2 * tilt, width, variance, 0) * (0.25 * Swag.sqrt(0.5 + 0.5 * cosAzimuth))

        // Broaden the azimuth lobes as well as the longitudinal ones for an extended light.
        // Project the light onto the fiber cross section and scale the peak by the
        // inverse width to approximate the same integrated lobe energy.
        let azimuthVariance = layers.fiberSpread + variance / Swag.max(cosLight * cosLight, 0.25)
        let ttSpread        = 1 / (1 + 3.65 * azimuthVariance)
        let trtSpread       = 1 / (1 + 17 * azimuthVariance)
        let transmitted     = pass * Swag.sqrt(ttSpread) * fiberLobe(longitudinal - tilt, 0.5 * width, variance, -3.65 * ttSpread * (1 + cosAzimuth) - 0.33)
        let bounced         = pass * inside * Swag.sqrt(trtSpread) * fiberLobe(longitudinal - 4 * tilt, 2 * width, variance, -17 * trtSpread * (1 - cosAzimuth) + 0.22)

        // Convert from longitudinal angle to projected solid angle. A finite fiber footprint bounds
        // the concentration near its axis, and a share of the light spreads over the groom.
        let through  = layers.fiberTransmittance
        let single   = (reflected + through * (transmitted + through * bounced)) / Swag.max(innerSquare, 0.25)
        let multiple = tint * tint * ((1 - f0) / (Pi * Pi))
        return light.intensity * cosLight * mix(single, multiple, 0.08)
    }

    // Express the iris point in corneal radii, centered on the sphere.
    mtd setIris(optics: F32x4, ior: f32, draw: *const DrawConstants)
    {
        if optics.x <= 0 or draw.normals[0].w == 0
        {
            return
        }

        let origin       = .place - draw.model[3].xyz
        let local: F32x3 = [Swag.vecDot(draw.normals[0].xyz, origin), Swag.vecDot(draw.normals[1].xyz, origin), Swag.vecDot(draw.normals[2].xyz, origin)]
        let pupil        = local * optics.x - cast(F32x3, [0, 0, optics.y])
        if Swag.vecDot(pupil, pupil) < 1
        {
            .iris      = optics
            .irisPoint = pupil
            .irisEta   = 1 / clamp(ior, 1.0_f32, 2.5_f32)
        }
    }

    // Diffuse view factor of the limbal aperture times the share of the hemisphere inside the escape cone.
    mtd const irisAmbient()->f32
    {
        let radius2 = .iris.z * .iris.z
        let height  = Swag.max(Swag.sqrt(Swag.max(1 - radius2, 0)) - .irisPoint.z, 1e-4)
        let height2 = height * height
        let offset  = height2 + Swag.vecDot(.irisPoint.xy, .irisPoint.xy) - radius2
        let opening = 0.5 - 0.5 * offset / Swag.sqrt(offset * offset + 4 * radius2 * height2)
        return opening * .irisEta * .irisEta
    }

    // A lens over the diffuse receiver. The reflection belongs to a separate cornea surface.
    mtd const shadeIris(light: *const Incidence, draw: *const DrawConstants)->F32x3
    {
        let pupil   = .irisPoint
        let inside  = Swag.max(1 - Swag.vecDot(pupil, pupil), 0)
        let tint    = light.intensity * .core.baseColor / Pi
        let toward  = light.toward
        let air:         F32x3 = [Swag.vecDot(draw.normals[0].xyz, toward), Swag.vecDot(draw.normals[1].xyz, toward), Swag.vecDot(draw.normals[2].xyz, toward)]
        let outside = normalize(air)
        let eta     = .irisEta
        var ray     = outside
        var axial, path: f32
        var entry:       F32x3

        // Trace backwards to the cap, then refine the entry with the bent ray.
        for _ in 2
        {
            let along = Swag.vecDot(pupil, ray)
            path  = Swag.sqrt(along * along + inside) - along
            entry = pupil + path * ray
            axial = Swag.vecDot(entry, outside)
            ray   = -refractVolumeRay(-outside, entry, eta)
        }

        let spread  = Swag.max(path * light.radius, 0.025)
        let radius2 = Swag.vecDot(entry.xy, entry.xy)
        let opening = 1 - smoothstep(.iris.z - spread, .iris.z + spread, Swag.sqrt(radius2))
        let litCap  = smoothstep(0, Swag.max(light.radius, 0.05), axial) * (entry.z >= 0 ? 1 : 0)
        let ratio   = (1 - eta) / (1 + eta)
        let through = (1 - ratio * ratio) * (1 - schlickWeight(clamp(axial, 0.0_f32, 1.0_f32)))

        // Redistribute the axial compression over the cap. The profile has zero area mean.
        var focus = 1.0_f32
        if .iris.w > 0
        {
            let scale       = Swag.max(1 - (1 - eta) * (1 - pupil.z), 0.8)
            let compression = 1 / (scale * scale) - 1
            let profile     = 1 - 2 * clamp(radius2 / (.iris.z * .iris.z), 0.0_f32, 1.0_f32)
            focus += .iris.w * compression * profile
        }

        let facing = Swag.max(Swag.vecDot(.core.normal, normalize(turn(draw.model, ray))), 0)
        return tint * (opening * litCap * through * focus * facing)
    }

    // Returns what the layers of the surface send to the viewer of the light of `incidence`. `draw` places the volume behind it.
    mtd const shadeLayers(incidence: *const Incidence, draw: *const DrawConstants)->F32x3
    {
        let core   = ref .core
        let layers = ref .layers
        if .key.has(SurfaceKey.Fiber) and layers.fiberTilt > 0
        {
            return .shadeFiber(incidence)
        }

        let normal  = core.normal
        let base    = core.baseColor
        let toward  = incidence.toward
        let facing  = Swag.vecDot(normal, toward)
        let nl      = clamp(facing, 0.0_f32, 1.0_f32)
        let f0      = core.f0 * core.specular
        var fresnel = f0 + (core.specular - f0) * incidence.fresnel
        var diffuse = incidence.irradiance * base / Pi
        if .key.has(SurfaceKey.DiffuseTransmission) and layers.subsurface > 0
        {
            let width   = layers.subsurfaceWidth
            let profile = 0.25 * diffusedCosine(facing, width) + 0.75 * diffusedCosine(facing, Swag.min(width * 3, splat3(1)))
            let energy  = Swag.max(incidence.irradiance + incidence.intensity * (profile - nl), splat3(0))
            diffuse = mix(diffuse, energy * layers.subsurfaceColor / Pi, layers.subsurface)
        }

        if .key.has(SurfaceKey.DiffuseTransmission) and layers.scatter > 0 and not layers.foliage
        {
            diffuse *= 1 - layers.scatter
            if facing < 0
            {
                // Light from behind spreads through, seen as if the surface mirrored it.
                let mirrored  = normalize(toward - normal * (2 * facing))
                var scattered = incidence.intensity * layers.scatterColor * (clamp(-facing, 0.0_f32, 1.0_f32) / Pi)
                if layers.scatterDirectionality > 0
                {
                    // The cosine-weighted hemisphere has mean direction (2/3)N. Centering both
                    // directions keeps the broad forward lobe reciprocal and its integral at one.
                    let mean      = normal * (2.0_f32 / 3.0_f32)
                    let alignment = Swag.vecDot(-toward - mean, .view - mean)
                    scattered *= Swag.max(0, 1 + layers.scatterDirectionality * alignment)
                }

                fresnel = f0 + (core.specular - f0) * schlickWeight(clamp(Swag.vecDot(.view, halfDirection(.view, mirrored)), 0.0_f32, 1.0_f32))
                if .key.has(SurfaceKey.Volume)
                {
                    scattered = attenuate(scattered, splat3(layers.thickness * draw.meanScale()), layers.medium, layers.reach)
                }

                diffuse += scattered * layers.scatter
            }
        }

        if .key.has(SurfaceKey.Transmission)
        {
            diffuse = mix(diffuse, .crossed(incidence, draw), layers.transmission)
        }

        let lost     = 1 / Swag.max(.lobe.x + .lobe.y, 1e-4) - 1
        let bounced  = incidence.specular * (1 + base * lost)
        let specular = incidence.specular * (1 + f0 * lost)
        var metal    = (base + (1 - base) * incidence.fresnel) * bounced
        var rest     = diffuse + (specular - diffuse) * fresnel
        if .key.has(SurfaceKey.Iridescence)
        {
            metal = mix(metal, bounced * layers.filmMetal, layers.film)
            rest  = mix(rest, mixLayer(diffuse, specular, layers.filmInsulator), layers.film)
        }

        var color = mix(rest, metal, core.metallic)
        if .key.has(SurfaceKey.DiffuseTransmission) and layers.foliage
        {
            // Two-sided foliage keeps the front reflection and adds a wrapped
            // cosine on the reverse side with a GGX forward-scattering phase.
            let weight = foliageTransmission(facing, Swag.vecDot(.view, toward))
            color += incidence.intensity * layers.scatterColor * (layers.scatter * weight)
        }
        if .key.has(SurfaceKey.Sheen)
        {
            let nh    = clamp(Swag.vecDot(normal, halfDirection(.view, toward)), 0.0_f32, 1.0_f32)
            let cloth = incidence.irradiance * layers.sheen * (charlieDistribution(layers.sheenRadius, nh) * sheenVisibility(nl, .nv, layers.sheenRadius))
            color = cloth + color * (1 - largestOf(layers.sheen) * Swag.max(layers.sheenAlbedo, .sky.sheenAlbedo(nl, layers.sheenRadius)))
        }

        return .key.has(SurfaceKey.Clearcoat) ? mix(color, incidence.coat, layers.coat) : color
    }

    // Returns the light from behind the surface that crosses its volume toward the viewer, in the refracted lobe.
    private mtd const crossed(incidence: *const Incidence, draw: *const DrawConstants)->F32x3
    {
        let normal = .core.normal
        if Swag.vecDot(.face, incidence.toward) >= 0
        {
            return splat3(0)
        }

        let ray     = draw.refractedPath(normal, .view, .layers.thickness, .layers.ior)
        let toLight = incidence.toLight - ray
        if Swag.vecDot(.face, toLight) >= 0
        {
            return splat3(0)
        }

        let through   = normalize(toLight)
        let mirrored  = normalize(through - normal * (2 * Swag.vecDot(through, normal)))
        let half      = halfDirection(.view, mirrored)
        let roughness = Swag.max(refractedRoughness(.alpha, .layers.ior), DirectMinAlpha)
        let nm        = clamp(Swag.vecDot(normal, mirrored), 0.0_f32, 1.0_f32)
        let lobe      = distributionGgx(roughness, clamp(Swag.vecDot(normal, half), 0.0_f32, 1.0_f32)) * visibilitySmith(roughness, nm, .nv)
        let light     = incidence.intensity * .core.baseColor * lobe
        return .key.has(SurfaceKey.Volume) ? attenuate(light, splat3(Swag.sqrt(Swag.vecDot(ray, ray))), .layers.medium, .layers.reach) : light
    }
}

// Returns the share of the reflections that an occlusion of the hemisphere leaves, seen at the cosine `nv`: Lagarde and de Rousiers
// (2014), which narrows the cone of the visible directions with the roughness.
func reflectionVisibility(nv, visibility, alpha: f32)->f32
{
    return clamp(Swag.pow(nv + visibility, Swag.exp2(-16 * alpha - 1)) - 1 + visibility, 0.0_f32, 1.0_f32)
}

// Returns a visibility with the light that bounces inside the hidden creases of a surface (Jimenez et al. 2016).
func bounceVisibility(visibility: f32, albedo: F32x3)->F32x3
{
    let a = 2.0404 * albedo - 0.3324
    let b = -4.7951 * albedo + 0.6417
    let c = 2.7552 * albedo + 0.6903
    return Swag.max(splat3(visibility), ((visibility * a + b) * visibility + c) * visibility)
}

// Returns the share of a specular lobe inside the cone of the visible directions, around the bent normal (Jimenez et al. 2016): the
// intersection of the two caps (Oat and Sander 2007). The aperture of the lobe, around `mirrored`, follows the roughness.
func coneVisibility(bentNormal: F32x3, visibility: f32, mirrored: F32x3, alpha: f32)->f32
{
    let cosVisible  = Swag.sqrt(clamp(1 - visibility, 0.0_f32, 1.0_f32))
    let cosLobe     = Swag.exp2(-3.32193 * alpha * alpha)
    let cosDistance = clamp(Swag.vecDot(bentNormal, mirrored), -1.0_f32, 1.0_f32)
    let lobeArea    = 1 - cosLobe
    if lobeArea == 0
    {
        // The lobe of a mirror is one direction, whose area is zero.
        return visibility > 0 and cosDistance >= cosVisible ? 1 : 0
    }

    let r0       = Swag.acos(cosVisible)
    let r1       = Swag.acos(cosLobe)
    let distance = Swag.acos(cosDistance)
    let inner    = 1 - Swag.max(cosVisible, cosLobe)
    var area     = 0.0_f32
    if Swag.min(r0, r1) <= Swag.max(r0, r1) - distance
    {
        area = inner
    }
    else if r0 + r1 > distance
    {
        let delta = Swag.abs(r0 - r1)
        let x     = 1 - clamp((distance - delta) / Swag.max(r0 + r1 - delta, 1e-4), 0.0_f32, 1.0_f32)
        area = x * x * (3 - 2 * x) * inner
    }

    return clamp(area / lobeArea, 0.0_f32, 1.0_f32)
}

// Returns a bent normal turned toward `normal` as far as its cone of visibility needs to stay above the surface.
//
// The cone lies in the hemisphere of the normal only within an angle whose cosine is the square root of the visibility. A bent normal
// measured at a coarser size or across a silhouette leans further: its cone would leave out the grazing reflections of a convex surface,
// and ring its silhouette with a dark band.
private func visibleBentNormal(normal, bent: F32x3, visibility: f32)->F32x3
{
    let limit  = Swag.sqrt(visibility)
    let cosine = Swag.vecDot(bent, normal)
    if cosine >= limit
    {
        return bent
    }

    let tangent = bent - normal * cosine
    let square  = Swag.vecDot(tangent, tangent)
    return square < 1e-12 ? normal : normal * limit + tangent * (Swag.sqrt(1 - visibility) / Swag.sqrt(square))
}

// The horizon search resolves only broad occlusion. Compare at least that width, even for a mirror.
// A small obstruction uses the scalar estimate until it covers enough of the hemisphere to locate a cone.
private func directionalReflectionVisibility(normal, bent, mirrored: F32x3, nv, alpha, visibility: f32)->f32
{
    let lobe   = Swag.max(alpha, 0.25)
    let open   = coneVisibility(normal, 1, mirrored, lobe)
    let cone   = clamp(coneVisibility(bent, visibility, mirrored, lobe) / Swag.max(open, 1e-4), 0.0_f32, 1.0_f32)
    let spread = reflectionVisibility(nv, visibility, alpha)
    return mix(spread, cone, smoothstep(0, 0.25, 1 - visibility))
}

impl LitSurface
{
    // Applies the occlusion of the screen: its bent normal, zero for none, then the visibility weighted by the cosine.
    mtd hide(ambient: F32x4)
    {
        let visibility = clamp(ambient.w, 0.0_f32, 1.0_f32)
        if Swag.vecDot(ambient.xyz, ambient.xyz) > 0
        {
            let bent     = normalize(ambient.xyz)
            let mirrored = reflectAround(-.view, .core.normal)
            .ambientVisibility = visibility
            .bentNormal        = visibleBentNormal(.core.normal, bent, visibility)
            .nearVisibility    = directionalReflectionVisibility(.core.normal, .bentNormal, mirrored, .nv, .alpha, visibility)
            .specularOcclusion *= .nearVisibility
            if .key.has(SurfaceKey.Clearcoat)
            {
                .ambientDirection = bent
            }
        }
        else if ambient.w < 1
        {
            .ambientVisibility = visibility
            .nearVisibility    = reflectionVisibility(.nv, visibility, .alpha)
            .specularOcclusion = reflectionVisibility(.nv, .core.occlusion * visibility, .alpha)
        }
    }
}

// Returns the direction of the filtered light that a surface mirrors.
//
// The filter assumes a view along the normal. On rough metals the main direction moves from the mirrored ray to the normal as the lobe
// gets wider. The weight of the metal keeps the Fresnel reflection of a dielectric on its ray.
func mirrorDirection(normal, view: F32x3, roughness, metallic: f32)->F32x3
{
    // The normal of a map can face away from the view: opposite directions would cancel in the blend.
    let mirrored = reflectAround(-view, normal)
    if metallic == 0 or Swag.vecDot(normal, view) < 0
    {
        return mirrored
    }

    let alpha      = roughness * roughness
    let smoothness = Swag.max(1 - alpha, 0)
    let weight     = smoothness * (Swag.sqrt(smoothness) + alpha)
    return normalize(mix(mirrored, normal, metallic * (1 - weight)))
}

// What the passes in the space of the screen found at a pixel.
struct ScreenLight
{
    reflection:        F32x4    // Light that a lobe gathers from the screen, and the share of the lobe that it covers.
    indirect:          F32x4    // Diffuse light gathered from the screen, and the share of the hemisphere that it covers.
    mirrored:          F32x4    // Light that a wide lobe mirrors, from the final gather, times the share of the frames that have it.
    hasDiffuse:        bool
    isGathered:        bool     // The final gather computes it: its share covers the whole hemisphere.
    uncertainty:      f32      // How much the probes can support a gather whose history cannot stand alone.
    cornerUncertainty: f32      // Support from the probes while a newly visible corner builds up its gather.
    needsDiffuse:     bool

    // For a blended surface, what the blended surfaces near it leave of the diffuse light and of the reflections, then the light of
    // those that shine, and the share of the lobe that they fill.
    openness:      f32 = 1
    reflected:     f32 = 1
    emission:      F32x3
    emissionShare: f32
}

// What comes through a surface from its other side.
struct ThroughLight
{
    scattered: F32x3     // Light that a sheet spreads.
    refracted: F32x3     // Light seen through the volume.
}

// What the probes of a volume say of a pixel, and the share of it that the environment fills.
private func skyConfidence(coverage: f32)->f32 => smoothstep(0, 0.02, coverage)

// A final gather samples the entire hemisphere. Its alpha measures support, not
// a fraction open to the sky. Compare conditional radiance before the material
// response, and undo the GI gain so it cannot change the measured visibility.
func gatheredSkyVisibility(indirect: F32x4, sky: F32x3, gain: f32)->f32
{
    let reference = Swag.vecDot(sky, Luminance) * indirect.w * gain
    if reference <= 1e-6
    {
        return 1
    }

    // As with the volume estimate, only a two-to-fourfold excess
    // distinguishes a blocked sky from normal directional variation.
    let ratio   = clamp(Swag.vecDot(indirect.xyz, Luminance) / reference, 0.0_f32, 1.0_f32)
    let excess  = 1 - smoothstep(0.25, 0.5, ratio)
    let support = smoothstep(0, 0.25, indirect.w)
    return mix(1.0_f32, ratio, excess * support)
}

// Returns the diffuse light of a white surface: the one of the probes where they cover it, and the environment for the rest.
//
// A probe can see a roof in its first update, before the whole cell converges. This occlusion of the sky applies to the environment too,
// and fades out over the last two hundredths of the coverage at the border of the volume.
func diffuseLight(sky: Sky, normal: F32x3, probes: F32x4, visibility: f32)->F32x3
{
    let radiance = probes.xyz / Pi
    if probes.w >= 1
    {
        return radiance
    }

    let open     = sky.diffuse(normal) * visibility
    let fallback = mix(open, Swag.min(open, radiance), skyConfidence(probes.w))
    return mix(fallback, radiance, probes.w)
}

// How a lobe mirrors the surroundings.
struct MirrorLobe
{
    direction: F32x3
    roughness: f32
    open:      f32     // What the material and the near geometry leave of the environment.
    near:      f32     // What the near geometry alone leaves.
    emission:  f32     // Share of the lobe whose local light is known.
}

// Returns the light that a lobe mirrors. `probes` has what the probes give there. `nearLocal` tells whether the near geometry hides their
// local light too.
func mirroredLight(sky: Sky, lobe: MirrorLobe, probes: *const ProbeLight, nearLocal: bool, skyLimit: f32 = 1)->F32x3
{
    let environment = sky.mirrored(lobe.direction, lobe.roughness)
    let fallback    = environment * Swag.min(lobe.open, skyLimit)
    if probes.coverage == 0
    {
        return fallback
    }

    // Only the rays toward the sky decide of its visibility: the local light cannot open a hidden environment again. A wide lobe also
    // averages the local light across near blockers, whose visibility applies to it, but a polished one keeps its directions.
    let visible  = clamp(probes.sky.w, 0.0_f32, 1.0_f32)
    let rough    = smoothstep(0.5, 1, lobe.roughness)
    let filtered = mix(environment * (visible * probes.displayGain), probes.sky.xyz / Pi, rough)
    let local    = probes.specular * ((1 - lobe.emission) * (nearLocal ? mix(1.0_f32, lobe.near, rough) : 1.0_f32) / Pi)
    return mix(fallback * mix(1.0_f32, visible, skyConfidence(probes.coverage)), local + filtered * lobe.near, probes.coverage)
}

// Returns a normal bent toward the fibers, which spread a reflection across them, for an environment that a round lobe filters.
private func brushedNormal(normal, view: F32x3, roughness, fibers: f32, across: F32x3)->F32x3
{
    let bend   = 1 - fibers * (1 - roughness)
    let bent   = mix(Swag.vecCross(Swag.vecCross(across, view), across), normal, bend * bend * bend * bend)
    let square = Swag.vecDot(bent, bent)
    return square > 1e-12 ? bent * (1 / Swag.sqrt(square)) : normal
}

impl LitSurface
{
    // Returns the light of the surroundings that the cloth sends to the viewer, before its color.
    //
    // Its broad lobe sees the hemisphere of the diffuse layer. The sky has its own filter, but the local light counts even without a sky.
    private mtd const clothLight(probes: *const ProbeLight)->F32x3
    {
        let normal      = .core.normal
        let open        = .specularOcclusion
        let environment = .sky.cloth(reflectAround(-.view, normal), .layers.sheenRadius)
        let fallback    = environment * open
        if probes.coverage == 0
        {
            return fallback
        }

        let radiance = probes.irradiance / Pi
        if .sky.intensity() == 0
        {
            return radiance * probes.coverage
        }

        let sky     = probes.diffuseSky / Pi
        let bright  = Swag.vecDot(.sky.diffuse(.bentNormal), Luminance)
        let visible = bright > 0 ? clamp(Swag.vecDot(sky, Luminance) / bright, 0.0_f32, 1.0_f32) : 1.0
        let local   = Swag.max(radiance - sky * probes.displayGain, splat3(0))
        return mix(fallback * mix(1.0_f32, visible, skyConfidence(probes.coverage)),
                   environment * (visible * open * probes.displayGain) + local, probes.coverage)
    }

    // Returns the light that the surroundings send through the surface to the viewer.
    //
    // The reflections go from the environment, or the probes that replace it, to what the screen shows, by the share of the lobe that its
    // hits cover. Without diffuse light from the screen, the surroundings are read along the bent normal, times the visibility of the
    // creases. With it, the hits bring their light for the share of the hemisphere that they cover, and the surroundings light the rest,
    // times the smaller of the visibility and of this rest: both measure what the near geometry hides. The rays of the final gather cover
    // the whole hemisphere, so its share tells how much of its history is there, and the surroundings keep their own occlusion.
    mtd const surroundings(given: ScreenLight, through: ThroughLight, field: ProbeField, hasProbes, isBlended: bool,
                           baked: F32x4, material: *const MaterialConstants, captures: u32)->F32x3
    {
        let sky    = .sky
        let core   = ref .core
        var normal = core.normal
        if .key.has(SurfaceKey.Anisotropy | SurfaceKey.Fiber)
        {
            normal = brushedNormal(normal, .view, core.roughness, .layers.fibers, Swag.vecCross(normal, .layers.tangent))
        }

        let mirrored = mirrorDirection(normal, .view, core.roughness, core.metallic)
        var screen   = given
        var probes: ProbeLight
        if hasProbes and field.volume != 0
        {
            let share      = isBlended ? 0.0_f32 : probeReflectionShare(core.roughness, core.metallic)
            let sheen      = .key.has(SurfaceKey.Sheen)
            let hasDiffuse = (baked.w == 0 and screen.needsDiffuse) or sheen
            // Interpolate sky-lit diffuse light in linear units so a dark probe does not draw its cell into a contact shadow.
            // Keep the square-root filter where probes supply direct mesh light, which can arrive through a few bright probes.
            var source = field
            source.isLinear = field.isLinear or (sky.intensity() > 0 and field.constants().schedule.z != 0)
            // The probes of the screen stand on the surfaces that the frame shows, and a pixel reads what they have for its lobe in one
            // texel. A narrow lobe keeps the environment that the probes of the world let through.
            let wide = not isBlended and baked.w == 0 and screen.mirrored.w > 0.1 ? smoothstep(0.25, 0.4, core.roughness) : 0.0_f32
            if wide < 1 or hasDiffuse
            {
                probes = source.gather({.place, .face, .bentNormal, mirrored, hasDiffuse, screen.reflection.w < 1 or share > 0, true, sheen})
            }

            if wide > 0
            {
                probes.specular = mix(probes.specular, screen.mirrored.xyz * (Pi / screen.mirrored.w), wide)
                probes.sky      *= 1 - wide
                probes.coverage = mix(probes.coverage, 1.0_f32, wide)
            }

            if baked.w == 0 and screen.isGathered and probes.sky.w > 0 and screen.indirect.w > 0.25
            {
                // A probe across a thin wall can see an open sky at a closed corner. The screen has its own visibility where it covers the
                // point: it limits what the volume has in excess, but not the narrow reflections.
                let local     = screen.indirect.xyz * (Pi / screen.indirect.w)
                let reference = Swag.max(largestOf(local), 1e-5)
                let support   = smoothstep(0.25, 0.75, screen.indirect.w)
                let excess    = smoothstep(2 * reference, 4 * reference, largestOf(probes.irradiance))
                let skyExcess = smoothstep(2 * reference, 4 * reference, largestOf(probes.sky.xyz))
                probes.irradiance = mix(probes.irradiance, local, excess * support)
                probes.sky        *= 1 - smoothstep(0.5, 0.75, core.roughness) * skyExcess * support
            }

            // The traced light fills the share that the probes cannot give yet.
            screen.reflection *= 1 - share * probes.coverage
        }

        let around = withAlpha(probes.irradiance, probes.coverage)
        var albedo = .key.has(SurfaceKey.DiffuseTransmission) and .layers.subsurface > 0 ?
                     mix(core.baseColor, .layers.subsurfaceColor, .layers.subsurface) : core.baseColor
        if .key.has(SurfaceKey.Fiber) and .layers.fiberTilt > 0
        {
            // Approximate the return through a neighboring fiber in the broad reflected light.
            albedo *= clamp(core.baseColor, splat3(0), splat3(1))
        }

        let incident = diffuseLight(sky, .bentNormal, around, core.occlusion)
        var diffuse  = incident * albedo
        var skyLimit = 1.0_f32
        if isBlended and screen.openness < 1
        {
            diffuse *= bounceVisibility(screen.openness, core.baseColor)
        }

        if screen.isGathered
        {
            // Where the volume cannot establish sky visibility, filling gaps in
            // the gather with unoccluded sky puts bright speckles behind walls.
            // Use the screen until the volume takes over, without applying the
            // same occlusion twice or attenuating a narrow mirror direction.
            let confidence = skyConfidence(probes.coverage)
            if hasProbes and field.volume != 0 and baked.w == 0 and confidence < 1 and sky.intensity() > 0
            {
                let visible = gatheredSkyVisibility(screen.indirect, incident, field.constants().params.z)
                skyLimit = mix(visible, 1.0_f32, confidence)
            }

            let open = diffuse * Swag.min(bounceVisibility(.ambientVisibility, core.baseColor), splat3(skyLimit))
            diffuse = screen.indirect.xyz * albedo + open * (1 - screen.indirect.w)
            if probes.coverage > 0.25 and screen.uncertainty > 0
            {
                let deficit = Swag.vecDot(open - diffuse, Luminance) / Swag.max(Swag.vecDot(open, Luminance), 1e-4)
                var weight  = screen.uncertainty * smoothstep(0.12, 0.55, deficit) * smoothstep(0.25, 0.75, probes.coverage)
                if sky.intensity() > 0
                {
                    // A diffuse probe can see the sky past a crease even where the mirrored lobe sees none.
                    weight *= 1 - smoothstep(0.30, 0.55, deficit) * smoothstep(0.25, 0.75, screen.indirect.w)

                    // The environment can support a new corner while the gather has only a few samples.
                    // Keep the larger deficits that can mark occlusion the probes do not resolve.
                    let corner = screen.cornerUncertainty * smoothstep(0.025, 0.18, deficit) * (1 - smoothstep(0.28, 0.50, deficit))
                    weight = Swag.max(weight, 0.7 * corner * smoothstep(0.25, 0.75, probes.coverage))
                }

                diffuse = mix(diffuse, open, weight)
            }
        }
        else if screen.hasDiffuse
        {
            diffuse = screen.indirect.xyz * albedo + diffuse * Swag.min(.ambientVisibility, 1 - screen.indirect.w)
        }
        else if .ambientVisibility < 1
        {
            diffuse *= bounceVisibility(.ambientVisibility, core.baseColor * (1 - core.metallic))
        }

        if baked.w > 0
        {
            diffuse = baked.xyz * (albedo / Pi)
        }

        if .key.has(SurfaceKey.DiffuseTransmission)
        {
            diffuse = .layers.foliage ? diffuse + through.scattered * .layers.scatter :
                      mix(diffuse, through.scattered, .layers.scatter)
        }

        if .key.has(SurfaceKey.Transmission)
        {
            // What is seen through the glass is already shaded: the occlusion belongs to the diffuse light that it replaces.
            diffuse = mix(diffuse, through.refracted, .layers.transmission)
        }

        var specular = screen.reflection.xyz
        if screen.reflection.w < 1
        {
            let lobe = MirrorLobe{mirrored, core.roughness, .specularOcclusion * screen.reflected, Swag.min(screen.reflected, .nearVisibility), screen.emissionShare}
            let maps = material.maps[ReflectionMapIndex]
            var mapped: F32x4
            if maps.x != 0 and material.reflectionStrength != 0
            {
                mapped = mappedReflection(mirrored, core.roughness, material.reflectionStrength, maps,
                                          material.mappings[ReflectionMapIndex * 2].xyz, material.mappings[ReflectionMapIndex * 2 + 1].xyz)
            }

            let openness = .specularOcclusion * screen.reflected
            var ambient = mapped.xyz * openness
            if mapped.w < 1
            {
                let local    = localReflection(captures, .place, mirrored, core.roughness)
                let limit    = mix(1.0_f32, skyLimit, smoothstep(0.5, 0.75, core.roughness))
                let fallback = local.w == 1 ? local.xyz * openness :
                               mix(mirroredLight(sky, lobe, ref probes, not isBlended, limit), local.xyz * openness, local.w)
                ambient = mix(fallback, ambient, mapped.w)
            }
            specular += (ambient + screen.emission) * (1 - screen.reflection.w)
        }

        if .key.hasMap(.Normal)
        {
            // A tilted normal can send a reflection below the surface. Fade it there, but not the grazing mirror of a flat one.
            let horizon = clamp(1 + Swag.vecDot(reflectAround(-.view, normal), .face), 0.0_f32, 1.0_f32)
            specular *= horizon * horizon
        }

        var metal = ggxReflectance(.lobe, core.baseColor, 1) * specular
        var rest  = diffuse + (specular - diffuse) * ggxReflectance(.lobe, core.f0, core.specular)
        if .key.has(SurfaceKey.Iridescence)
        {
            metal = mix(metal, specular * .layers.filmMetal, .layers.film)
            rest  = mix(rest, mixLayer(diffuse, specular, .layers.filmInsulator), .layers.film)
        }

        let result = mix(rest, metal, core.metallic)
        return .key.has(SurfaceKey.Sheen | SurfaceKey.Clearcoat) ? .covered(result, ref probes, field, hasProbes, isBlended) : result
    }

    // Evaluates the screen and material occlusion along the coat's own reflection.
    private mtd const coatLobe()->MirrorLobe
    {
        let normal     = .layers.coatNormal
        let roughness  = .layers.coatRoughness
        let mirrored   = reflectAround(-.view, normal)
        let nv         = clamp(Swag.vecDot(normal, .view), 0.0_f32, 1.0_f32)
        let alpha      = roughness * roughness
        let visibility = .ambientVisibility
        var near       = 1.0_f32
        var occlusion  = .core.occlusion
        if visibility < 1
        {
            if Swag.vecAny(.ambientDirection != 0)
            {
                let bent = visibleBentNormal(normal, .ambientDirection, visibility)
                near = directionalReflectionVisibility(normal, bent, mirrored, nv, alpha, visibility)
                return {mirrored, roughness, reflectionVisibility(nv, occlusion, alpha) * near, near, 0}
            }

            near = reflectionVisibility(nv, visibility, alpha)
            occlusion *= visibility
        }

        return {mirrored, roughness, reflectionVisibility(nv, occlusion, alpha), near, 0}
    }

    // Returns the light of the surroundings that the cloth and the coat send to the viewer over `below`, the one of the layers under them.
    private mtd const covered(below: F32x3, probes: *const ProbeLight, field: ProbeField, hasProbes, isBlended: bool)->F32x3
    {
        let layers = ref .layers
        var color  = below
        if .key.has(SurfaceKey.Sheen)
        {
            color = .clothLight(probes) * layers.sheen * layers.sheenAlbedo + color * (1 - largestOf(layers.sheen) * layers.sheenAlbedo)
        }

        if .key.has(SurfaceKey.Clearcoat) and layers.coat > 0
        {
            let lobe = .coatLobe()
            var around: ProbeLight
            if hasProbes and field.volume != 0
            {
                around = field.gather({.place, .face, .core.normal, lobe.direction, true, true, true})
            }

            color = mix(color, mirroredLight(.sky, lobe, ref around, not isBlended), layers.coat)
        }

        return color
    }
}

// The two-sided foliage model uses a half-width wrap and a 0.6 GGX slope.
func foliageTransmission(facing, viewLight: f32)->f32
{
    let back = clamp((0.5_f32 - facing) / 2.25_f32, 0.0_f32, 1.0_f32)
    let alignment = clamp(-viewLight, 0.0_f32, 1.0_f32)
    let divisor = 1 - 0.64_f32 * alignment * alignment
    return back * 0.36_f32 / (Pi * divisor * divisor)
}
