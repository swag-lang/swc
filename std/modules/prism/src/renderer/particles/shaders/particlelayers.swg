#global internal
#global namespace Shading

struct ParticlePaneTilesPush
{
    size:        U32x2
    nearest:     Sampled
    rear:        Sampled
    destination: u32
    paneOrigin:  u32
}

struct ParticlePaneMaskPush
{
    projection:  Columns4x4
    size:        U32x2
    count:       u32
    records:     ConstElements!{ParticleRecord}
    tiles:       ConstElements!{F32x4}
    destination: u32
}

// The bits use the values of PaneClip. Empty directions start outside the depth range.
const ParticlePaneLayers       = 19_u32
private const ParticleTileSize = 8_u32

// A tile stores the greatest front depth, the least rear-layer depth, and the interval in
// which any of its pixels can belong to the gap between two panes.
#[Swag.Shader.Compute(8, 8)]
func reduceParticlePaneTiles(push: ParticlePaneTilesPush)
{
    let tile = Swag.Shader.globalInvocationId().xy
    let size = (push.size + 7) / ParticleTileSize
    if tile.x >= size.x or tile.y >= size.y
    {
        return
    }

    if not push.nearest.exists() or not push.rear.exists()
    {
        writableAt!{F32x4}(push.destination)[tile.y * size.x + tile.x] = [1, 0, 0, 1]
        return
    }

    var first         = tile * ParticleTileSize
    var last          = Swag.min(first + ParticleTileSize, push.size)
    var limits: F32x4 = [-1, 2, 2, -1]
    if push.paneOrigin != 0
    {
        let packed = push.paneOrigin - 1
        let origin = cast(U32x2, [packed & 0xFFFF, packed >> 16])
        let low    = Swag.max(first, origin)
        let high   = Swag.min(last, origin + cast(U32x2, push.nearest.extent()))
        if Swag.vecAny(low >= high)
        {
            // No pane covers the tile. Only the front layer can receive ribbons.
            writableAt!{F32x4}(push.destination)[tile.y * size.x + tile.x] = [1, 2, 2, -1]
            return
        }

        if Swag.vecAny(first != low) or Swag.vecAny(last != high)
        {
            limits.x = 1
        }

        first = low - origin
        last  = high - origin
    }

    for y in first.y until last.y
    {
        for x in first.x until last.x
        {
            let at: S32x2 = [cast(s32, x), cast(s32, y)]
            let nearest   = push.nearest.fetch(at).x
            let rear      = push.rear.fetch(at).x
            limits.x = Swag.max(limits.x, nearest)
            if nearest < 1
            {
                limits.y = Swag.min(limits.y, rear < 1 ? Swag.max(nearest, rear) : nearest)
                if rear < 1
                {
                    limits.z = Swag.min(limits.z, nearest)
                    limits.w = Swag.max(limits.w, rear)
                }
            }
        }
    }

    writableAt!{F32x4}(push.destination)[tile.y * size.x + tile.x] = limits
}

private func ribbonPaneMask(push: *const ParticlePaneMaskPush, record: u32)->u32
{
    let records = push.records.items()
    let start   = records[record]
    let ribbon  = cast(u32, start.effect.z)
    if ribbon == 0
    {
        return ParticlePaneLayers
    }

    let tip     = records[ribbon]
    let side    = records[ribbon + 1].sphere.xyz
    let corners = [start.sphere.xyz - tip.effect.xyz, start.sphere.xyz + tip.effect.xyz, tip.sphere.xyz - side, tip.sphere.xyz + side]
    var lo      = splat3(1e6)
    var hi      = splat3(-1e6)
    for corner in corners
    {
        let clip = transform(push.projection, withAlpha(corner, 1))
        if not (clip.w > 1e-5 and clip.w < 1e25)
        {
            return ParticlePaneLayers
        }

        let projected = clip.xyz / clip.w
        let extent    = Swag.max(Swag.abs(projected.x), Swag.max(Swag.abs(projected.y), Swag.abs(projected.z)))
        if not (extent < 1e5)
        {
            return ParticlePaneLayers
        }

        lo = Swag.min(lo, projected)
        hi = Swag.max(hi, projected)
    }

    // Expand the rectangle for raster quantization and keep borderline depth comparisons.
    let pixels = cast(F32x2, push.size)
    let first  = cast(U32x2, clamp((lo.xy * 0.5 + 0.5) * pixels - 2, splat2(0), pixels - 1)) / ParticleTileSize
    let last   = cast(U32x2, clamp((hi.xy * 0.5 + 0.5) * pixels + 2, splat2(0), pixels - 1)) / ParticleTileSize
    if (last.x - first.x + 1) * (last.y - first.y + 1) > 64
    {
        return ParticlePaneLayers
    }

    let width = (push.size.x + 7) / ParticleTileSize
    let tiles = push.tiles.items()

    // Prism projects depth to [-1, 1]; pane textures store viewport depth.
    let near = lo.z * 0.5 + 0.5 - 2e-6
    let far  = hi.z * 0.5 + 0.5 + 2e-6
    var mask: u32
    for y in first.y until last.y + 1
    {
        for x in first.x until last.x + 1
        {
            let limits = tiles[y * width + x]
            mask |= (near <= limits.x ? 1_u32 : 0_u32) |
                    (far >= limits.y ? 2_u32 : 0_u32) |
                    (far >= limits.z and near <= limits.w ? 16_u32 : 0_u32)
        }
    }

    return mask
}

// Rejects only draws which cannot touch a layer. The fragment still compares the actual pane depths.
#[Swag.Shader.Compute(64)]
func classifyParticlePaneLayers(push: ParticlePaneMaskPush)
{
    let record = Swag.Shader.globalInvocationId().x
    if record < push.count
    {
        writableAt!{u32}(push.destination)[record] = ribbonPaneMask(ref push, record)
    }
}
