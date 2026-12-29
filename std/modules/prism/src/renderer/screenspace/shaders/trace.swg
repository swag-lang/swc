#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[traceScreenRays]].
struct ScreenTracePush
{
    view:         ConstElements!{ScreenView}     // Record of the view buffer.
    depth:        Sampled     // Depth of the G-buffer.
    normals:      Sampled     // Normals and roughness of the G-buffer.
    hzb:          Sampled     // Hierarchical depth, sampled.
    destination:  Texels!{.Rgba32F}     // Image of the rays.
    levels:       u32         // Levels of the hierarchical depth.
    scale:        u32         // Full-resolution texels per ray texel along each axis: 1 or 2.
    iterations:   u32         // Most steps of one trace.
    size:         U32x2       // Texels of the rays.
    maxRoughness: f32         // Roughest surface that traces reflections.
    thickness:    f32         // Depth behind a surface still counted as a hit, relative to its depth.
    distance:     f32         // Longest ray, in world units.
    probeVolume:  u32
    probeData:    u32
    hitLight:     Texels!{.Rgba16F}     // Reflected irradiance and probe coverage of an accepted diffuse hit.
    reflectance:  Sampled     // Diffuse reflectance and eligibility for probe shading.
}

// Smallest GGX alpha traced, so that densities stay within half floats in the resolve.
const ScreenMinAlpha = 0.005_f32

// Traces one screen-space ray per texel through the hierarchical depth: a reflection ray drawn from the GGX distribution of
// visible normals (stochastic screen-space reflections, Stachowiak 2015), or a ray of the cosine-weighted hemisphere for
// diffuse light.
//
// The output stores the ray for the resolve pass, which reuses the rays of neighboring texels: a hit as its texture
// coordinates and stored depth with 1 plus its radiance confidence in A; a miss as its octahedral direction with 0 in A; no
// ray (the sky, or a surface too rough for screen reflections) as -1 in A.
#[Swag.Shader.Compute(8, 8)]
func traceScreenRays!{IsDiffuse: bool}(push: ScreenTracePush)
{
    let at   = Swag.Shader.globalInvocationId().xy
    let cell = cast(S32x2, at)
    if Swag.vecAny(at >= push.size)
    {
        return
    }

    let view   = screenView(push.view)
    let output = push.destination.image()
    let p      = view.signalPixel(cell, push.scale, view.signalOffset(push.scale))
    let d      = push.depth.fetch(p).x
    if d >= 1
    {
        Swag.Shader.store(output, cell, [0, 0, 0, -1])
        return
    }

    let surface = readGBuffer(push.normals, p)
    if not IsDiffuse and surface.roughness > push.maxRoughness
    {
        Swag.Shader.store(output, cell, [0, 0, 0, -1])
        return
    }

    let frame    = cast(u32, view.camera.w)
    let position = view.worldPosition(texelCenter(p, view.viewport.xy), d)
    let n        = surface.normal
    var l: F32x3
    if IsDiffuse
    {
        l = TangentFrame.of(n).toWorld(sampleCosine(sampleNoise(cell, frame, 1)))
    }
    else
    {
        l = sampleReflectionDirection(ref surface, normalize(view.towardCamera(position)), ScreenMinAlpha, cell, frame, 1)
    }

    let missed = encodeOctahedral(l)
    if not IsDiffuse and Swag.vecDot(l, n) <= 0
    {
        Swag.Shader.store(output, cell, [missed.x, missed.y, 0, 0])
        return
    }

    // Start a little off the surface, in proportion to its depth.
    let reach  = view.reach(view.linearDepth(d))
    let ray    = view.projectRay(position + n * (0.002 * reach), l, push.distance)
    let images = DepthImages{push.hzb, push.depth, IsDiffuse ? Sampled{} : push.normals, cast(s32, push.levels)}
    let hit    = traceHierarchicalDepth(view, images, ray, l, push.thickness, cast(s32, push.iterations))
    if hit.hit
    {
        let hitPosition = view.worldPosition(hit.position.xy, hit.storedDepth)
        let separation  = hitPosition - position

        // The intersection tolerance can stop at a neighboring texel of the receiver. Its actual surface must be above the receiver's
        // tangent plane to contribute radiance.
        if hit.storedDepth < 1 and
           Swag.vecDot(separation, n) > 0.001 * reach and
           Swag.vecDot(separation, separation) <= push.distance * push.distance
        {
            var confidence = 1.0_f32
            if IsDiffuse
            {
                // Stop at the opaque blocker even on the opposite face. Zero confidence prevents resolve from borrowing its camera-side
                // light.
                let hitNormal = readGBuffer(push.normals, hit.texel).normal
                if Swag.vecDot(hitNormal, l) >= 0
                {
                    Swag.Shader.store(output, cell, [hit.position.x, hit.position.y, hit.storedDepth, 1])
                    return
                }

                if push.probeVolume != 0
                {
                    let albedo = push.reflectance.fetch(hit.texel)
                    let probes = ProbeField{volume: push.probeVolume, data: push.probeData}.irradiance(hitPosition, hitNormal, hitNormal)
                    let light  = probes.xyz * albedo.xyz
                    Swag.Shader.store(push.hitLight.image(), cell, [light.x, light.y, light.z, albedo.w >= 0.5 ? probes.w : 0.0_f32])
                }
            }
            else
            {
                confidence = specularHistoryConfidence(view.towardCamera(hitPosition), l, hit.roughness, hit.metallic)
            }

            Swag.Shader.store(output, cell, [hit.position.x, hit.position.y, hit.storedDepth, 1 + confidence])
            return
        }
    }

    Swag.Shader.store(output, cell, [missed.x, missed.y, 0, 0])
}
