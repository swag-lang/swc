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
    extra:         F32x4     // Unit direction toward a light outside the light data, then the horizon, zero for none.
    extraRadiance: F32x4     // Scattered share of that light, zero for none.
    ambient:       F32x4     // Texture of the light of the sky in float bits, its scattered share, then the one of the lights.
    lights:        U32x4     // Light data, then the flags in Z.
}

// Gives the light that the fog scatters in front of the surface of a pixel, and the share of this surface that it hides.
//
// Past the volume, the medium goes on as its height profile, to the surface or to the horizon.
#[Swag.Shader(.Fragment)]
func composeFog(push: FogComposePush)->F32x4
{
    let pixel   = Swag.min(cast(S32x2, Swag.Gpu.fragmentPosition().xy), push.size - 1)
    let view    = screenView(push.view)
    let slices  = FogSlices.of(ref view, push.slices, push.far)
    let count   = cast(f32, push.slices)
    let surface = push.depth.fetch(pixel).x
    let depth   = surface < 1 ? view.linearDepth(surface) : push.far
    let slice   = Swag.min(slices.at(depth), count)
    let uv      = texelCenter(pixel, cast(F32x2, push.size))

    // A slice holds the medium up to its far end. In the first one, the medium appears from the camera on.
    let volume = Swag.Gpu.texture3D(TableSet, TextureTable, push.fog)
    var medium = Swag.Gpu.sampleLevel(volume, view.linear().sampler(), [uv.x, uv.y, (Swag.max(slice, 1) - 0.5) / count], 0)
    if slice < 1
    {
        medium = mix(cast(F32x4, [0, 0, 0, 1]), medium, slice)
    }

    medium *= cast(F32x4, [FogScale, FogScale, FogScale, 1])
    if push.extra.w > push.far and depth >= push.far
    {
        let ray   = FogRay.through(ref view, uv)
        let start = push.far * ray.stretch
        let end   = surface < 1 ? depth * ray.stretch : push.extra.w
        if end > start
        {
            let tail = FogTail{push.medium, push.extra, push.extraRadiance.xyz, push.ambient, push.lights}
            medium = tail.extend(medium, ray.origin + ray.toward * push.far, ray.toward / ray.stretch, end - start, push.far)
        }
    }

    return withAlpha(Swag.min(medium.xyz * push.exposure, splat3(65504)), 1 - medium.w)
}
