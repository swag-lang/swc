#global internal
#global namespace Shading

// Marks the pages of the virtual shadow maps that the visible surfaces of a frame read ([[Prism.VirtualShadowMaps]]).

struct VirtualMarkPush
{
    lights:  u32     // Descriptors of the light data,
    depth:   u32     // of the depth of the frame
    sampler: u32
    marks:   u32       // and of its marks.
    size:    U32x2     // Of the depth.
    unused:  u32
    samples: u32     // Of a pixel. A depth of one sample is a plain texture.
    toWorld: Columns4x4
}

#assert(#sizeof(VirtualMarkPush) == 96)

impl VirtualMarkPush
{
    // Marks what the surface at `depth` of a pixel reads from each directional light.
    mtd const markDepth(pixel: U32x2, depth: f32)
    {
        let at     = (cast(F32x2, pixel) + 0.5) / cast(F32x2, .size) * 2 - 1
        let point  = transform(.toWorld, [at.x, at.y, depth * 2 - 1, 1])
        let place  = point.xyz / point.w
        let header = bufferAt!{LightDataHeader}(.lights)
        for light in header[0].clusterCounts.w
        {
            let record = header[0].directional[light].w
            if record != 0
            {
                let pages = ShadowPages{.lights, record}
                PageMarks.ofLight(.marks, light).markSurface(pages, place, pages.shadow().levelAt(place))
            }
        }
    }
}

#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func markVisiblePages(push: VirtualMarkPush)
{
    let pixel = Swag.Gpu.globalInvocationId().xy
    if Swag.vecAny(pixel >= push.size)
    {
        return
    }

    let at = cast(S32x2, pixel)
    if push.samples <= 1
    {
        let depth = fetchTexel(push.depth, at).x
        if depth < 1
        {
            push.markDepth(pixel, depth)
        }

        return
    }

    // The samples of a surface often share a depth, which counts once.
    let texture = Swag.Gpu.texture2DMultisampled(TableSet, TextureTable, push.depth)
    var marked  = 1.0_f32
    for i in cast(s32, push.samples)
    {
        let depth = Swag.Gpu.fetch(texture, at, i).x
        if depth < 1 and depth != marked
        {
            marked = depth
            push.markDepth(pixel, depth)
        }
    }
}
