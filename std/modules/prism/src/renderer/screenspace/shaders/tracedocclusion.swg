#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Ambient occlusion traced through the scene, in place of the horizon search of `gtao.swg`.

// The push constants of [[traceOcclusion]].
struct TracedOcclusionPush
{
    scene:       TraceScene
    view:        ConstElements!{ScreenView}
    depth:       Sampled
    normals:     Sampled
    radius:      f32
    destination: Texels!{.Rgba16F}
    size:        u32     // Of the image: the width in the low half, the height in the high one.
    falloff:     f32     // Part of the radius over which occluders fade.
    rays:        u32     // Rays per texel in the low byte, then the scale.
}

// Casts a few cosine-distributed rays from the surface of each texel, as far as the radius.
//
// Unlike the horizon search it sees occluders hidden behind the visible surfaces and outside the screen. An occluder fades out
// over the last part of the radius, as those of the horizon search do. The image is the same: the first moment of the open
// directions, in world space, then the visibility, for the temporal filter.
#[Swag.Shader.Compute(8, 8)]
func traceOcclusion!{Mode: TraceMode}(push: TracedOcclusionPush)
{
    let cell = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    let size = cast(U32x2, [push.size & 0xFFFF, push.size >> 16])
    if Swag.vecAny(cast(U32x2, cell) >= size)
    {
        return
    }

    let view        = screenView(push.view)
    let frame       = cast(u32, view.camera.w)
    let rays        = Swag.max(push.rays & 0xFF, 1)
    let scale       = Swag.max((push.rays >> 8) & 0xFF, 1)
    let pixel       = view.signalPixel(cell, scale, size)
    let depth       = push.depth.fetch(pixel).x
    let destination = push.destination.image()
    if depth >= 1
    {
        Swag.Shader.store(destination, cell, [0, 0, 0, 1])
        return
    }

    // Each frame draws the next points of the sequence, which no other frame repeats.
    let normal     = readGBuffer(push.normals, pixel).normal
    let start      = view.rayStart(texelCenter(pixel, view.viewport.xy), depth)
    let fade       = Swag.max(push.falloff * push.radius, 1e-4)
    let around     = TangentFrame.of(normal)
    var tracer     = Tracer!{Mode}{scene: push.scene, guard: [normal.x, normal.y, normal.z, 1]}
    var visibility = 0.0_f32
    var bent: F32x3
    for i in rays
    {
        let direction = around.toWorld(sampleCosine(sampleNoise(cell, frame * #wrap rays, 11 + #wrap i)))
        let hit       = tracer.closest(traceOffset(start, normal, direction), direction, push.radius)
        let open      = hit.isFound() ? clamp((hit.distance - (push.radius - fade)) / fade, 0.0_f32, 1.0_f32) : 1.0_f32
        visibility += open
        bent       += direction * open
    }

    let share = 1 / cast(f32, rays)
    Swag.Shader.store(destination, cell, [bent.x * share, bent.y * share, bent.z * share, visibility * share])
}
