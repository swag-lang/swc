#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// What a surface that lets light through takes from the light of a lamp, as the shadow maps of the filters store it.

// What such a surface absorbs, and the direction toward the lamp.
private struct LampFilter
{
    absorption: F32x3
    toLight:    F32x3     // Of any length, for a transmissive surface.
}

private func fresnel(f0, f90, cosine: f32)->f32 => f0 + (f90 - f0) * schlickWeight(cosine)

// Returns the filter of a transmissive surface.
private func paneFilter(reader: *const MaterialReader, frame: *const FrameConstants, draw: *const DrawConstants, place, surfaceNormal: F32x3)->LampFilter
{
    // The direction to the lamp holds for a directional map and for a perspective one.
    let material = reader.material
    let clip     = transform(frame.viewProjection, withAlpha(place, 1))
    let near     = transform(frame.inverseViewProjection, [clip.x / clip.w, clip.y / clip.w, -1, 1])
    let toLight  = near.xyz - place * near.w
    let square   = Swag.vecDot(toLight, toLight)
    let normal   = normalize(surfaceNormal)
    let cosine   = square > 0 ? clamp(Swag.abs(Swag.vecDot(normal, toLight) / Swag.sqrt(square)), 0.0_f32, 1.0_f32) : 1
    let ior      = Swag.max(material.dielectric.x, 0)
    let f0       = (ior - 1) / (ior + 1)
    let mirrored = ior != 1 ? fresnel(f0 * f0, 1, cosine) * clamp(material.dielectric.y, 0.0_f32, 1.0_f32) : 0
    var through  = 1 - mirrored
    var tint     = clamp(reader.baseColor().xyz, splat3(0), splat3(1))
    if material.volume.x > 0
    {
        // The nearest face stands for both interfaces of a clear shell, as in the traces of the probes.
        var metallic = material.surface.x
        var map: U32x2
        if reader.find(.MetallicRoughness, ref map)
        {
            metallic *= reader.read(.MetallicRoughness).z
        }

        through *= (1 - mirrored) * (1 - clamp(metallic, 0.0_f32, 1.0_f32))
        if material.volume.y > 0 and square > 0
        {
            let light  = toLight * (1 / Swag.sqrt(square))
            let facing = Swag.vecDot(surfaceNormal, -light) < 0 ? normal : -normal
            let path   = draw.refractedPath(facing, light, material.volume.x, Swag.max(ior, 1))
            tint = attenuate(tint, splat3(Swag.sqrt(Swag.vecDot(path, path))), material.attenuationColor.xyz, material.volume.y)
        }
    }

    return {1 - tint * through, toLight}
}

// Returns the filter of a surface whose diffuse light goes through. The neutral variant also draws the others with it, while the shader
// of their material compiles.
private func sheetFilter(reader: *const MaterialReader)->LampFilter
{
    let material     = reader.material
    var map: U32x2
    var transmission = material.diffuseTransmission
    var metallic     = material.surface.x
    if reader.find(.DiffuseTransmission, ref map)
    {
        transmission.w *= reader.read(.DiffuseTransmission).w
    }

    if reader.find(.DiffuseTransmissionColor, ref map)
    {
        transmission = withAlpha(transmission.xyz * reader.read(.DiffuseTransmissionColor).xyz, transmission.w)
    }

    if reader.find(.MetallicRoughness, ref map)
    {
        metallic *= reader.read(.MetallicRoughness).z
    }

    let through = transmission.xyz * transmission.w * (1 - clamp(metallic, 0.0_f32, 1.0_f32))
    return {1 - clamp(through, splat3(0), splat3(1)), splat3(0)}
}

// Stores what a surface absorbs of the light of a lamp, and its depth, reversed and weighted by the absorption. A clear texel then
// contributes zero to both, so a bilinear filter keeps the depth of a sheet at its silhouette.
#[Swag.Shader.Fragment]
func filterLamp!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->F32x4
{
    let push         = ref given
    let key          = SurfaceKey{Key}
    let frame        = frameAt(push.frame)
    let reader       = materialReader!{Key, Options}(ref input, push, frame)
    let material     = reader.material
    let at           = Swag.Shader.fragmentPosition()
    let reverseDepth = Swag.max(1 - at.z - Swag.Shader.fwidth(at.z) - 2e-6, 0)
    let normal       = key.has(SurfaceKey.FlatNormals) ? faceNormal(frame, input.place) : input.normal
    var isKept       = true
    var filter: LampFilter
    if key.alphaMode() == .Blend
    {
        // Opacity is the share of the footprint of the light that the surface covers. Clear fragments leave the depth to the casters
        // behind them.
        let opacity = clamp(reader.baseColor().w, 0.0_f32, 1.0_f32)
        filter = {splat3(opacity), splat3(0)}
        isKept = opacity > 0
    }
    else
    {
        if key.alphaMode() == .Mask and reader.baseColor().w < reader.alphaCutoff()
        {
            // The levels of the maps below still need this fragment.
            Swag.Shader.demoteFragment()
        }

        if key.has(SurfaceKey.Transmission)
        {
            filter = paneFilter(ref reader, frame, drawRecordAt(push.drawTable, input.instance), input.place, normal)
            isKept = Swag.vecAny(filter.absorption != 0)
        }
        else
        {
            filter = sheetFilter(ref reader)
        }
    }

    let weight = Swag.vecDot(filter.absorption, splat3(1.0 / 3))
    let first  = frame.emissiveLighting.z
    if first != 0
    {
        // The front face of a shell already includes the interface where light leaves it.
        if key.has(SurfaceKey.Transmission) and
           key.alphaMode() != .Blend and
           material.volume.x > 0 and
           Swag.vecDot(normal, filter.toLight) < 0
        {
            isKept = false
        }

        // Peel in the same weighted reverse depth as the first pass. The tolerance covers the rounding of both to half floats.
        let texel = fetchTexel(first, cast(S32x2, at.xy))
        if texel.w <= reverseDepth * Swag.vecDot(texel.xyz, splat3(1.0 / 3)) * 1.002
        {
            isKept = false
        }
    }

    if not isKept
    {
        Swag.Shader.discardFragment()
    }

    return withAlpha(filter.absorption, weight * reverseDepth)
}
