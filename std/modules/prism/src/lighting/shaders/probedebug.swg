#global internal
#global namespace Shading

// The push constants of the debug views of the probe volume.
struct ProbeDebugPush
{
    viewProjection: Columns4x4
    volume:         u32     // Volume constants (buffer).
    view:           u32     // [[Prism.ProbeDebugView]].
    exposure:       f32     // Scale the scene color is stored with.
    radius:         f32     // Radius of the sphere of a probe, as a fraction of the spacing of its cascade.
    bounds:         u32     // Buffer of the world-space nodes of the hierarchy of the instances.
}

impl ProbeDebugPush
{
    const Irradiance      = 1_u32
    const IrradianceAtlas = 2_u32
    const State           = 4_u32
    const InstanceBvh     = 5_u32

    // The sphere of a probe is a band of `Slices` around Y by `Stacks` along it, two triangles per cell.
    const Slices   = 8_u32
    const Stacks   = 6_u32
    const Vertices = Slices * Stacks * 6

    mtd const field()->ProbeField => {volume: .volume, data: bufferAt!{ProbeConstants}(.volume)[0].atlases.w}
}

struct ProbeDebugVertex
{
    #[Swag.ShaderField(.Position)]
    position: F32x4
    normal:   F32x3     // Or the place on a face or on the view, in X and Y.

    #[Swag.ShaderField(.Flat)]
    probe: u32     // Of the box of a node, zero for an internal node, else the instances of the leaf.
}

private func boundsVertex(push: *const ProbeDebugPush, vertex: u32)->ProbeDebugVertex
{
    // The corners of the two triangles of a face, a bit for each: (0, 0), (1, 0), (1, 1), (0, 0), (1, 1), (0, 1).
    const Right = 0b010110_u32
    const Up    = 0b110100_u32
    let node   = vertex / 36
    let local  = vertex - node * 36
    let face   = local / 6
    let corner = local - face * 6
    let u      = cast(f32, (Right >> corner) & 1)
    let v      = cast(f32, (Up >> corner) & 1)
    let side   = cast(f32, face & 1)
    let nodes  = bufferAt!{U32x4}(push.bounds)
    let low    = nodes[node * 2]
    let high   = nodes[node * 2 + 1]
    var share: F32x3
    switch face / 2
    {
    case 0:  share = [side, u, v]
    case 1:  share = [v, side, u]
    default: share = [u, v, side]
    }

    let from  = cast #bit (F32x4, low).xyz
    let place = from + (cast #bit (F32x4, high).xyz - from) * share
    return {position: transform(push.viewProjection, withAlpha(place, 1)), normal: [u, v, 0], probe: high.w}
}

// Places the vertices of the debug views of the probe volume: in the probe views, the sphere of each probe the volume reads, vertex
// after vertex, a sphere per `Vertices`; in the atlas views, one triangle that covers the viewport at the near plane, in front of the
// scene.
#[Swag.Shader(.Vertex)]
func placeProbeDebug(given: ProbeDebugPush)->ProbeDebugVertex
{
    let push   = ref given
    let vertex = Swag.Gpu.vertexIndex()
    if push.view == ProbeDebugPush.InstanceBvh
    {
        return boundsVertex(push, vertex)
    }

    if push.view != ProbeDebugPush.Irradiance and push.view != ProbeDebugPush.State
    {
        let corner: F32x2 = [cast(f32, (vertex << 1) & 2), cast(f32, vertex & 2)]
        return {position: [corner.x * 2 - 1, corner.y * 2 - 1, -1, 1], normal: [corner.x, corner.y, 0]}
    }

    let sphere = vertex / ProbeDebugPush.Vertices
    let local  = vertex - sphere * ProbeDebugPush.Vertices
    let cell   = local / 6
    let corner = local - cell * 6

    // A probe that gives no light at its place draws nothing, nor one of a coarse cascade at the place of a probe of the finer one:
    // its triangles have no area.
    let field   = push.field()
    var grid: S32x3
    let probe   = field.activeIndex(sphere, ref grid)
    let cascade = probe / field.storage().w
    let state   = field.state(probe)
    let hasTile = field.isStoredAt(probe, grid) and state != ProbeFresh and state != ProbePending
    if (cascade > 0 and field.isInCascade(cascade - 1, grid * 2)) or (push.view == ProbeDebugPush.Irradiance and not hasTile)
    {
        return {position: [0, 0, -2, 1], normal: [0, 1, 0], probe: probe}
    }

    // The slice and the stack of each corner of a cell, a bit for each.
    const NextSlice = 0b010110_u32
    const NextStack = 0b110100_u32
    let stack         = cell / ProbeDebugPush.Slices
    let slice         = cell - stack * ProbeDebugPush.Slices
    let around        = cast(f32, slice + ((NextSlice >> corner) & 1)) * (2 * Pi / cast(f32, ProbeDebugPush.Slices))
    let up            = cast(f32, stack + ((NextStack >> corner) & 1)) * (Pi / cast(f32, ProbeDebugPush.Stacks))
    let ring          = Swag.sin(up)
    let normal: F32x3 = [ring * Swag.cos(around), Swag.cos(up), ring * Swag.sin(around)]
    let place         = field.position(probe, grid) + normal * (push.radius * field.cascade(cascade).spacing)
    return {position: transform(push.viewProjection, withAlpha(place, 1)), normal: normal, probe: probe}
}

// Colors the debug views of the probe volume, in linear radiance times the exposure: the sphere of a probe reflects, as a white
// Lambertian surface, the irradiance that the probe stores toward its normal, or is a plain red when the probe is inactive; the
// irradiance atlas shows its texels; the visibility atlas shows the mean distance of each texel over four spacings of its cascade.
#[Swag.Shader(.Fragment)]
func paintProbeDebug(vertex: ProbeDebugVertex, given: ProbeDebugPush)->F32x4
{
    let push = ref given
    let uv   = vertex.normal.xy
    if push.view == ProbeDebugPush.InstanceBvh
    {
        let edge = Swag.Gpu.fwidth(uv) * 1.25
        if Swag.vecAll(Swag.min(uv, 1 - uv) > edge)
        {
            Swag.Gpu.discardFragment()
        }

        return vertex.probe == 0 ? cast(F32x4, [0.03, 0.28, 0.8, 1]) : cast(F32x4, [0.02, 0.65, 0.3, 1])
    }

    let field = push.field()
    let probe = vertex.probe
    if push.view == ProbeDebugPush.State
    {
        let stored       = field.stored(probe)
        let held         = field.state(probe)
        let isHeld       = Swag.vecAll(stored.xyz == field.gridKey(probe / field.storage().w, field.gridOf(probe)))
        let state        = isHeld ? held : ProbeFresh
        var color: F32x3 = [0.05, 0.3, 0.8]
        if state == ProbeInactive
        {
            color = [0.7, 0.01, 0.02]
        }
        else if state == ProbePending or (state == ProbeActive and stored.w < 2)
        {
            color = [0.9, 0.36, 0.02]
        }
        else if state == ProbeActive
        {
            color = [0.04, 0.65, 0.1]
        }

        return withAlpha(color * (0.65 + 0.35 * Swag.max(normalize(vertex.normal).y, 0)), 1)
    }

    let volume  = field.constants()
    let atlases = volume.atlases
    let scale   = volume.atlasScale
    if push.view == ProbeDebugPush.Irradiance
    {
        if field.state(probe) == ProbeInactive
        {
            return [0.5, 0, 0, 1]
        }

        let place = field.atlasCoordinates(probe, normalize(vertex.normal), ProbeIrradianceTexels, scale.xy)
        return withAlpha(field.sampleAtlas(atlases.x, place).xyz * (push.exposure / Pi), 1)
    }

    if push.view == ProbeDebugPush.IrradianceAtlas
    {
        // Only the bordered irradiance maps are displayed. Stop at the last texel center so linear filtering cannot pick up the
        // history stored just below.
        let counts       = field.counts()
        let rows         = cast(f32, counts.z * counts.w * (ProbeIrradianceTexels + 2))
        let place: F32x2 = [uv.x, Swag.min(uv.y * rows, rows - 0.5) * scale.y]
        return withAlpha(field.sampleAtlas(atlases.x, place).xyz * (push.exposure / Pi), 1)
    }

    // Every cascade stores distances in units of its own grid spacing.
    return withAlpha(splat3(clamp(field.sampleAtlas(atlases.y, uv).x / 4, 0.0_f32, 1.0_f32)), 1)
}
