#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// What a viewer sees through a transmissive surface: the scene behind it, spread by its roughness, and the environment past the screen.
//
// A lobe of roughness `r` spreads over (2^(10 r) - 1) / 2^10 of the mean extent of the view, beyond the texel where it lands: nothing for
// a smooth surface, about the whole view for a rough one. In between, this is the share of the Khronos glTF Sample Viewer, whose source is
// 1024 texels wide. It does not depend on the resolution, so a surface blurs alike at every size of the view.

private const SpreadLevels = 10.0_f32

// Returns the share of a bilinear read at `uv` that is inside of a level of the scene.
private func insideShare(scene: *const Swag.Shader.Texture2D, uv: F32x2, level: s32)->f32
{
    let edge   = Swag.min(uv, 1 - uv) * cast(F32x2, Swag.Shader.extent(scene, level))
    let inside = clamp(edge + 0.5, splat2(0), splat2(1))
    return inside.x * inside.y
}

impl FrameConstants
{
    // Returns the light of the scene behind a surface, where the path `ray` through its volume leaves it.
    private mtd const sceneThrough(surface: *const LitSurface, ray: F32x3, ior: f32, at: F32x4)->F32x3
    {
        let sky       = surface.sky
        let roughness = refractedRoughness(surface.core.roughness, ior)
        let square    = Swag.vecDot(ray, ray)
        let clip      = transform(.viewProjection, withAlpha(surface.place + ray, 1))
        var coverage: f32
        var texel:    F32x4
        if clip.w > 0
        {
            let texture = textureAt(.transmissionSource.x)
            let sampler = samplerAt(.transmissionSource.y)
            let level   = Swag.log2(1 + .viewport.z * (Swag.exp2(SpreadLevels * roughness) - 1) / Swag.exp2(SpreadLevels))
            let last    = cast(s32, Swag.Shader.levelCount(texture)) - 1
            let lower   = Swag.min(cast(s32, level), last)
            let upper   = Swag.min(lower + 1, last)
            var uv      = clip.xy / clip.w * 0.5 + 0.5
            var fine    = insideShare(texture, uv, lower)
            var coarse  = insideShare(texture, uv, upper)
            coverage = mix(fine, coarse, fraction(level))
            if coverage > 0 and square > 0 and .transmissionDepth.x != 0
            {
                // The exit can lie behind an object in front of the surface. Check each depth of the bilinear read before a use of the
                // bent path. The straight view through the pane is the read whose visibility holds.
                let depths        = Swag.Shader.gather(textureAt(.transmissionDepth.x), samplerAt(.transmissionDepth.y), uv)
                let f             = fraction(uv * .viewport.xy - 0.5)
                let shares: F32x4 = [(1 - f.x) * f.y, f.x * f.y, f.x * (1 - f.y), (1 - f.x) * (1 - f.y)]
                if Swag.vecReduceAdd(Swag.vecSelect(depths + 1e-6 < at.z, shares, splat4(0))) > 0
                {
                    uv       = at.xy / .viewport.xy
                    fine     = 1
                    coarse   = 1
                    coverage = 1
                }
            }

            // The two levels can hold different colors. At the border, each one counts by its own share inside. The interior stays on the
            // filter of the hardware.
            if coverage > 0
            {
                if fine == coarse
                {
                    texel = Swag.Shader.sampleLevel(texture, sampler, uv, level)
                }
                else
                {
                    let near = Swag.Shader.sampleLevel(texture, sampler, uv, cast(f32, lower)) * fine
                    let far  = Swag.Shader.sampleLevel(texture, sampler, uv, cast(f32, upper)) * coarse
                    texel = mix(near, far, fraction(level)) / coverage
                }
            }
        }

        // The scene is stored with the exposure of the view. A path that a volume bends can leave it inside of the view, where the backdrop
        // of the display shows.
        var scene     = texel.xyz * .exposure.z
        let hasGround = coverage > 0 and texel.w < 1 and square > 0 and sky.intensity() > 0
        if coverage >= 1 and not hasGround
        {
            return scene
        }

        let around = sky.mirrored(square > 0 ? ray : -surface.view, roughness)
        if hasGround
        {
            // Keep the backdrop for a straight view, and the scene for an exit that it covers. Only the backdrop is replaced, which keeps
            // the edges of the levels.
            let bend      = normalize(ray) + surface.view
            let uncovered = (1 - texel.w) * smoothstep(0.02, 0.15, Swag.sqrt(Swag.vecDot(bend, bend)))
            let color     = Swag.Shader.unpackUnorm2x16(.transmissionSource.z)
            let backdrop  = cast(F32x3, [color.x, color.y, Swag.Shader.unpackUnorm2x16(.transmissionSource.w).x]) * .exposure.z
            scene = Swag.max(scene - uncovered * backdrop, splat3(0)) + uncovered * around
        }

        return mix(around, scene, coverage)
    }

    private func glassExitCoordinate(pixel: S32x2, origin: u32)->S32x2
    {
        return pixel - cast(S32x2, cast(U32x2, [origin & 0xFFFF, origin >> 16]))
    }

    private func glassExitWork(size: S32x2)->u32
    {
        let groups = (cast(U32x2, size) + 7) / 8
        return groups.x * groups.y * 64
    }

    // Returns the light that was traced through the back face of an opaque glass at a pixel, then its weight.
    private mtd const tracedExit(thickness: f32, at: F32x4)->F32x4
    {
        let exit = .glassExit
        if exit.x == 0 or thickness <= 0 or not Swag.Shader.isFrontFacing()
        {
            return splat4(0)
        }

        let pixel    = cast(S32x2, at.xy)
        var local    = glassExitCoordinate(pixel, exit.z)
        var size     = Swag.Shader.extent(textureAt(exit.x), 0)
        var source   = exit.x
        var strength = cast #bit (f32, exit.w)
        if exit.y != 0
        {
            let secondSize = Swag.Shader.extent(textureAt(exit.y), 0)
            let work       = glassExitWork(size) + glassExitWork(secondSize)
            strength = clamp((cast(f32, GlassExitPixelBudget) - cast(f32, work)) / GlassExitFadePixels, 0.0_f32, 1.0_f32)
            if Swag.vecAny(local < 0) or Swag.vecAny(local >= size)
            {
                local  = glassExitCoordinate(pixel, exit.w)
                size   = secondSize
                source = exit.y
            }
        }

        if Swag.vecAny(local < 0) or Swag.vecAny(local >= size)
        {
            return splat4(0)
        }

        let light = fetchTexel(source, local)
        let depth = .viewDepth(at)
        if light.w <= 0 or Swag.abs(decodeGuideDepth(light.w) - depth) >= depth * 0.002
        {
            return splat4(0)
        }

        return withAlpha(light.xyz, strength)
    }

    // Returns the light of the scene under the surface of a liquid, which fades on its way down to it, then back to the surface.
    private mtd const lightThroughLiquid(surface: *const LitSurface, draw: *const DrawConstants, at: F32x4)->F32x3
    {
        let layers = ref surface.layers
        let most   = layers.thickness * draw.meanScale()
        var length = most
        if .transmissionDepth.x != 0
        {
            let depth  = fetchTexel(.transmissionDepth.x, cast(S32x2, at.xy)).x
            let ndc    = at.xy / .viewport.xy * 2 - 1
            let bottom = transform(.inverseViewProjection, [ndc.x, ndc.y, depth * 2 - 1, 1])
            let path   = bottom.xyz / bottom.w - surface.place
            length = Swag.min(Swag.sqrt(Swag.vecDot(path, path)), most)
        }

        let normal = normalize(surface.core.normal)
        let bent   = refractVolumeRay(-surface.view, normal, 1 / layers.ior)
        let light  = .sceneThrough(surface, bent * length, layers.ior, at)
        let down   = length * Swag.abs(Swag.vecDot(surface.view, surface.face))
        return attenuate(light, splat3(length + down), layers.medium, layers.reach)
    }

    // Returns the light refracted through the volume of `surface`, before the Fresnel term, as `getIBLVolumeRefraction` of the Sample
    // Viewer does.
    mtd const refractedLight(surface: *const LitSurface, draw: *const DrawConstants, at: F32x4)->F32x3
    {
        let key    = surface.key
        let layers = ref surface.layers
        let normal = surface.core.normal
        let tint   = surface.core.baseColor
        if layers.fillsScene
        {
            return .lightThroughLiquid(surface, draw, at)
        }

        if key.has(SurfaceKey.Dispersion)
        {
            // Each channel has its own index around the one of the material.
            let spread = (layers.ior - 1) * 0.025 * layers.dispersion
            var light, lengths: F32x3
            for i in 3
            {
                let ior = layers.ior + (cast(f32, i) - 1) * spread
                let ray = draw.refractedPath(normal, surface.view, layers.thickness, ior, surface.place, layers.refractionPlane)
                lengths[i] = Swag.sqrt(Swag.vecDot(ray, ray))
                light[i]   = .sceneThrough(surface, ray, ior, at)[i]
            }

            return attenuate(light, lengths, layers.medium, layers.reach) * tint
        }

        let traced = key.alphaMode() == .Opaque ? .tracedExit(layers.thickness, at) : splat4(0)
        if traced.w >= 1
        {
            return traced.xyz * tint
        }

        let ray   = draw.refractedPath(normal, surface.view, layers.thickness, layers.ior, surface.place, layers.refractionPlane)
        var light = .sceneThrough(surface, ray, layers.ior, at)
        if key.has(SurfaceKey.Volume)
        {
            light = attenuate(light, splat3(Swag.sqrt(Swag.vecDot(ray, ray))), layers.medium, layers.reach)
        }

        return mix(light, traced.xyz, traced.w) * tint
    }
}
