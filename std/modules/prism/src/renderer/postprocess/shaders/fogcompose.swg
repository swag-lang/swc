#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the fog over the opaque surfaces of a frame.
struct FogComposePush
{
    fog:           u32     // The integrated volume.
    depth:         Sampled
    view:          ConstElements!{ScreenView}
    slices:        u32
    size:          S32x2
    far:           f32
    exposure:      f32
    medium:        F32x4     // Density, base height, height falloff, anisotropy.
    extra:         F32x4     // Unit direction toward the extra or authored light, then the horizon, zero for none.
    extraRadiance: F32x4     // Extra light radiance, or the authored directional color and lobe exponent.
    ambient:       F32x4     // Sky texture and light scales, or the authored ambient color and directional start distance.
    lights:        U32x4     // Light data, then the flags in Z.
}

// Gives the light that the fog scatters in front of the surface of a pixel, and the share of this surface that it hides.
//
// Past the volume, the medium goes on as its height profile up to the surface or the horizon, whichever is nearer.
#[Swag.Shader.Fragment]
func composeFog(push: FogComposePush)->F32x4
{
    let pixel   = Swag.min(cast(S32x2, Swag.Shader.fragmentPosition().xy), push.size - 1)
    let view    = screenView(push.view)
    let slices  = FogSlices.of(ref view, push.slices, push.far)
    let count   = cast(f32, push.slices)
    let surface = push.depth.fetch(pixel).x
    let depth   = surface < 1 ? view.linearDepth(surface) : push.far
    let slice   = Swag.min(slices.at(depth), count)
    let uv      = texelCenter(pixel, cast(F32x2, push.size))

    // A slice holds the medium up to its far end. Inside the first slice, interpolate from clear air at the near plane.
    let volume = Swag.Shader.texture3D(TableSet, TextureTable, push.fog)
    var medium = Swag.Shader.sampleLevel(volume, view.linear().sampler(), [uv.x, uv.y, (Swag.max(slice, 1) - 0.5) / count], 0)
    if slice < 1
    {
        medium = mix(cast(F32x4, [0, 0, 0, 1]), medium, slice)
    }

    medium *= cast(F32x4, [FogScale, FogScale, FogScale, 1])
    let tail      = FogTail{push.medium, push.extra, push.extraRadiance, push.ambient, push.lights}
    let mayExtend = push.extra.w > push.far and depth >= push.far
    if mayExtend or tail.hasAuthoredInscattering()
    {
        let ray   = FogRay.through(ref view, uv)
        let start = push.far * ray.stretch
        let end   = tail.endOfRay(start, surface < 1 ? depth * ray.stretch : Swag.F32.Max)
        let unit  = ray.toward / ray.stretch
        if mayExtend and end > start
        {
            medium = tail.extend(medium, ray.origin + ray.toward * push.far, unit, end - start, push.far)
        }

        if tail.hasAuthoredInscattering()
        {
            medium = tail.scatterAuthored(medium, ray.origin, unit, end)
        }
    }

    return withAlpha(Swag.min(medium.xyz * push.exposure, splat3(65504)), 1 - medium.w)
}
