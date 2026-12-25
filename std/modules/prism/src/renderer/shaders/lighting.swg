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
    core:              SurfaceCore
    face:              F32x3     // Its normal without its maps.
    place:             F32x3     // In the world.
    view:              F32x3     // Unit direction to the viewer.
    nv:                f32
    alpha:             f32       // Square of the perceptual roughness.
    lobe:              F32x2     // What the GGX lobe keeps of the reflectance at normal incidence, and what it adds to it.
    bentNormal:        F32x3     // Mean direction where no geometry is near.
    ambientVisibility: f32       // Of the hemisphere, past the geometry of the screen.
    nearVisibility:    f32       // Of the reflections, past the same geometry.
    specularOcclusion: f32       // Of the reflections, with the occlusion of the material.
}

// What a light brings to a surface, integrated over its shape for each lobe.
struct Incidence
{
    toward:     F32x3     // Unit direction to the center of the light.
    irradiance: F32x3     // Weighted by the cosine of the normal, for the diffuse lobe.
    specular:   F32x3     // Of the GGX lobe, without its Fresnel term.
    fresnel:    f32       // Weight of the reflectance at grazing incidence in this term.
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
    func seen(core: SurfaceCore, face, place, view: F32x3, sky: Sky)->LitSurface
    {
        let nv    = clamp(Swag.vecDot(core.normal, view), 0.0_f32, 1.0_f32)
        let alpha = core.roughness * core.roughness
        return {core: core, face: face, place: place, view: view, nv: nv, alpha: alpha, lobe: sky.lobe(nv, core.roughness), bentNormal: core.normal, ambientVisibility: 1,
                nearVisibility: 1, specularOcclusion: reflectionVisibility(nv, core.occlusion, alpha)}
    }

    // Returns the GGX lobe toward `light`, times the cosine of the light.
    mtd const lobeToward(light, half: F32x3, alpha: f32)->f32
    {
        let nl = clamp(Swag.vecDot(.core.normal, light), 0.0_f32, 1.0_f32)
        let nh = clamp(Swag.vecDot(.core.normal, half), 0.0_f32, 1.0_f32)
        return nl * visibilitySmith(alpha, nl, .nv) * distributionGgx(alpha, nh)
    }

    // Finds what a light without a size brings from a direction of any length, for its illuminance on a surface that faces it. Returns
    // whether it reaches the surface.
    mtd const pointIncidence(toLight, illuminance: F32x3, result: *Incidence)->bool
    {
        if largestOf(illuminance) <= 0 or Swag.vecDot(.core.normal, toLight) <= 0
        {
            return false
        }

        let toward = normalize(toLight)
        let half   = halfDirection(.view, toward)
        deref result = {toward,
                        illuminance * clamp(Swag.vecDot(.core.normal, toward), 0.0_f32, 1.0_f32),
                        illuminance * .lobeToward(toward, half, Swag.max(.alpha, DirectMinAlpha)),
                        schlickWeight(Swag.vecDot(.view, half))}
        return true
    }

    // Finds what the disk of a directional light brings. Returns whether it reaches the surface.
    //
    // The diffuse light is the form factor of the disk, cut by the horizon. The lobe mirrors the point of the disk nearest to its
    // direction, as wide as a roughness grown by half the angular radius would make it, which keeps its energy (Karis, "Real Shading in
    // Unreal Engine 4", 2013).
    mtd const sunIncidence(light: *const LightRecord, result: *Incidence)->bool
    {
        let toward = -light.direction
        let sine   = light.axisX.w
        if sine <= 0
        {
            return .pointIncidence(toward, light.intensity, result)
        }

        let square  = sine * sine
        let nearest = sunDirection(toward, reflectAround(-.view, .core.normal), .core.normal, sine, light.axisY.w)
        let half    = halfDirection(.view, nearest)
        let alpha   = Swag.max(.alpha, DirectMinAlpha)
        let energy  = alpha / Swag.min(alpha + 0.5 * sine, 1)
        deref result = {toward,
                        light.intensity * (capFormFactor(square, Swag.vecDot(.core.normal, toward)) / square),
                        light.intensity * (.lobeToward(nearest, half, alpha) * energy * energy),
                        schlickWeight(Swag.vecDot(.view, half))}
        return largestOf(light.intensity) > 0
    }

    // Finds what a light of the scene brings. Returns whether it reaches the surface. `onlyPoints` tells that no light has a size.
    mtd const incidence(lights: SceneLights, light: *const LightRecord, onlyPoints: bool, result: *Incidence)->bool
    {
        let toLight = light.toward(.place)
        if onlyPoints or not light.isSized()
        {
            return .pointIncidence(toLight, light.illuminance(toLight), result)
        }

        if light.isDirectional()
        {
            return .sunIncidence(light, result)
        }

        let distance = Swag.sqrt(Swag.vecDot(toLight, toLight))
        let isHidden = light.isFlat() and not light.isTwoSided() and Swag.vecDot(light.direction, -toLight) <= 0
        let fade     = light.window(distance) * light.falloff(toLight)
        if isHidden or fade <= 0
        {
            return false
        }

        let radiance = light.luminance() * fade
        let whole    = .lobe.x + .lobe.y
        let frame    = CosineFrame.ggx(lights.cosineEntry(.nv, .core.roughness), .core.normal, .view)
        deref result = {toLight / Swag.max(distance, 1e-6),
                        radiance * (Pi * CosineFrame.diffuse(.core.normal).formFactor(light, .place)),
                        radiance * (frame.formFactor(light, .place) * whole),
                        .lobe.y / Swag.max(whole, 1e-6)}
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

// Returns the share of the reflections that an occlusion of the hemisphere leaves, seen at the cosine `nv`: Lagarde and de Rousiers,
// "Moving Frostbite to Physically Based Rendering" (2014), which narrows the cone of the visible directions with the roughness.
func reflectionVisibility(nv, visibility, alpha: f32)->f32
{
    return clamp(Swag.pow(nv + visibility, Swag.exp2(-16 * alpha - 1)) - 1 + visibility, 0.0_f32, 1.0_f32)
}

// Returns a visibility with the light that bounces inside the hidden creases of a surface (Jimenez et al. 2016).
private func bounceVisibility(visibility: f32, albedo: F32x3)->F32x3
{
    let a = 2.0404 * albedo - 0.3324
    let b = -4.7951 * albedo + 0.6417
    let c = 2.7552 * albedo + 0.6903
    return Swag.max(splat3(visibility), ((visibility * a + b) * visibility + c) * visibility)
}

// Returns the share of a specular lobe inside the cone of the visible directions, around the bent normal (Jimenez et al. 2016): the
// intersection of the two caps (Oat and Sander 2007). The aperture of the lobe, around `mirrored`, follows the roughness.
private func coneVisibility(bentNormal: F32x3, visibility: f32, mirrored: F32x3, alpha: f32)->f32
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

impl LitSurface
{
    // Applies the occlusion of the screen: its bent normal, zero for none, then the visibility weighted by the cosine.
    mtd hide(ambient: F32x4)
    {
        let visibility = clamp(ambient.w, 0.0_f32, 1.0_f32)
        if Swag.vecDot(ambient.xyz, ambient.xyz) > 0
        {
            // The share of the lobe inside the cone counts against the one that the open hemisphere leaves, which the filtered light
            // already has. The search of the horizon tells no finer direction than some tens of degrees, and the lobe of a mirror would
            // show each of its steps: the compared lobe is at least as wide.
            let mirrored = reflectAround(-.view, .core.normal)
            let lobe     = Swag.max(.alpha, 0.25)
            let open     = coneVisibility(.core.normal, 1, mirrored, lobe)
            .ambientVisibility = visibility
            .bentNormal        = visibleBentNormal(.core.normal, normalize(ambient.xyz), visibility)

            // The cone puts what is hidden in a band around the horizon. A small share hides little in each direction, but the band would
            // still remove a whole grazing reflection. Until a quarter is hidden, the estimate goes from the one that does not place the
            // occlusion to the cone.
            let cone   = clamp(coneVisibility(.bentNormal, visibility, mirrored, lobe) / Swag.max(open, 1e-4), 0.0_f32, 1.0_f32)
            let spread = reflectionVisibility(.nv, visibility, .alpha)
            .nearVisibility    = mix(spread, cone, smoothstep(0, 0.25, 1 - visibility))
            .specularOcclusion *= .nearVisibility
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
// gets wider (Frostbite). The weight of the metal keeps the Fresnel reflection of a dielectric on its ray.
private func mirrorDirection(normal, view: F32x3, roughness, metallic: f32)->F32x3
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
    reflection:   F32x4     // Light that a lobe gathers from the screen, and the share of the lobe that it covers.
    indirect:     F32x4     // Diffuse light gathered from the screen, and the share of the hemisphere that it covers.
    hasDiffuse:   bool
    isGathered:   bool     // The final gather computes it: its share covers the whole hemisphere.
    uncertainty:  f32      // How much the probes can support a gather whose history cannot stand alone.
    needsDiffuse: bool
}

// What the probes of a volume say of a pixel, and the share of it that the environment fills.
private func skyConfidence(coverage: f32)->f32 => smoothstep(0, 0.02, coverage)

// Returns the diffuse light of a white surface: the one of the probes where they cover it, and the environment for the rest.
//
// A probe can see a roof in its first update, before the whole cell converges. This occlusion of the sky applies to the environment too,
// and fades out over the last two hundredths of the coverage at the border of the volume.
private func diffuseLight(sky: Sky, normal: F32x3, probes: F32x4, visibility: f32)->F32x3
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

impl LitSurface
{
    // Returns the light that the surface mirrors from `direction`. `probes` has what the probes give there.
    mtd const mirroredLight(sky: Sky, direction: F32x3, probes: *const ProbeLight)->F32x3
    {
        let environment = sky.mirrored(direction, .core.roughness)
        let fallback    = environment * .specularOcclusion
        if probes.coverage == 0
        {
            return fallback
        }

        // Only the rays toward the sky decide of its visibility: the local light cannot open a hidden environment again. A wide lobe also
        // averages the local light across near blockers, whose visibility applies to it, but a polished one keeps its directions.
        let visible  = clamp(probes.sky.w, 0.0_f32, 1.0_f32)
        let rough    = smoothstep(0.5, 1, .core.roughness)
        let filtered = mix(environment * visible, probes.sky.xyz / Pi, rough)
        let local    = probes.specular * (mix(1.0_f32, .nearVisibility, rough) / Pi)
        return mix(fallback * mix(1.0_f32, visible, skyConfidence(probes.coverage)), local + filtered * .nearVisibility, probes.coverage)
    }

    // Returns the light that the surroundings send through the surface to the viewer.
    //
    // The reflections go from the environment, or the probes that replace it, to what the screen shows, by the share of the lobe that its
    // hits cover. Without diffuse light from the screen, the surroundings are read along the bent normal, times the visibility of the
    // creases. With it, the hits bring their light for the share of the hemisphere that they cover, and the surroundings light the rest,
    // times the smaller of the visibility and of this rest: both measure what the near geometry hides. The rays of the final gather cover
    // the whole hemisphere, so its share tells how much of its history is there, and the surroundings keep their own occlusion.
    mtd const surroundings(sky: Sky, given: ScreenLight, field: ProbeField, hasProbes, hasNormalMap: bool)->F32x3
    {
        let core     = ref .core
        let normal   = core.normal
        let mirrored = mirrorDirection(normal, .view, core.roughness, core.metallic)
        var screen   = given
        var probes: ProbeLight
        if hasProbes and field.volume != 0
        {
            let share = probeReflectionShare(core.roughness, core.metallic)
            probes = field.gather({.place, .face, .bentNormal, mirrored, screen.needsDiffuse, screen.reflection.w < 1 or share > 0, true})
            if screen.isGathered and probes.sky.w > 0 and screen.indirect.w > 0.25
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

        let around  = withAlpha(probes.irradiance, probes.coverage)
        var diffuse = diffuseLight(sky, .bentNormal, around, core.occlusion) * core.baseColor
        if screen.isGathered
        {
            let open = diffuse * bounceVisibility(.ambientVisibility, core.baseColor)
            diffuse = screen.indirect.xyz * core.baseColor + open * (1 - screen.indirect.w)
            if probes.coverage > 0.25 and screen.uncertainty > 0
            {
                let deficit = Swag.vecDot(open - diffuse, Luminance) / Swag.max(Swag.vecDot(open, Luminance), 1e-4)
                var weight  = screen.uncertainty * smoothstep(0.12, 0.55, deficit) * smoothstep(0.25, 0.75, probes.coverage)
                if sky.intensity() > 0
                {
                    // A diffuse probe can see the sky past a crease even where the mirrored lobe sees none.
                    weight *= 1 - smoothstep(0.30, 0.55, deficit) * smoothstep(0.25, 0.75, screen.indirect.w)
                }

                diffuse = mix(diffuse, open, weight)
            }
        }
        else if screen.hasDiffuse
        {
            diffuse = screen.indirect.xyz * core.baseColor + diffuse * Swag.min(.ambientVisibility, 1 - screen.indirect.w)
        }
        else if .ambientVisibility < 1
        {
            diffuse *= bounceVisibility(.ambientVisibility, core.baseColor * (1 - core.metallic))
        }

        var specular = screen.reflection.xyz
        if screen.reflection.w < 1
        {
            specular += .mirroredLight(sky, mirrored, ref probes) * (1 - screen.reflection.w)
        }

        if hasNormalMap
        {
            // A tilted normal can send a reflection below the surface. Fade it there, but not the grazing mirror of a flat one.
            let horizon = clamp(1 + Swag.vecDot(reflectAround(-.view, normal), .face), 0.0_f32, 1.0_f32)
            specular *= horizon * horizon
        }

        let metal      = ggxReflectance(.lobe, core.baseColor, 1) * specular
        let dielectric = diffuse + (specular - diffuse) * ggxReflectance(.lobe, core.f0, core.specular)
        return mix(dielectric, metal, core.metallic)
    }
}
