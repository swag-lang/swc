#global internal

using Core, Core.Math

// Draws the casters of one shadow view into its tile of the shadow atlas.
//
// The renderer declares one such pass per view, each writing the atlas, before the passes that
// read it, so each view records into its own command list and can be recorded by its own job.
// A view of many casters is split into parts recorded in parallel, one item per caster.
// Casters are the draws culling kept against the view's frustum, drawn with the forward
// pipelines of [[ShadingPass.Shadow]] through `recordDraws`: depth only, both faces, the depth
// bias of [[Prism.ShadowSettings]], masked materials tested against their cutoff, and skinned or
// morphed instances deformed as the camera sees them. When the GPU culls the view's casters
// ([[ShadowCulling]]), the pass then draws each of its buckets with one indirect draw, one item a
// bucket. When the GPU cuts the clusters of the view's dense casters ([[GpuClusterCut]]), the
// pass then draws each bucket of the cut for the view with one indirect draw with a count, one
// item a bucket.
//
// A page slot of the virtual shadow maps ([[VirtualShadowMaps]]) draws the casters of its group's
// view the same way into its tile of the staging texture, which `atlas` then names, through the
// frame record the GPU wrote for it, `record`, which places the page the slot draws. With GPU
// culling of the slots ([[Renderer.planVirtualSlotDraws]]), `slotGate` names the indirect draws the GPU culled
// for the page: each caster key, each bucket of the view and each count of the cut draws through
// them, so an empty slot, and a caster away from the page, draws nothing.
//
// The pass takes the casters of its view when it is declared, so that the preparation of the
// next frame may plan and cull the shadow views again while it records.
struct ShadowPass
{
    renderer:   *const Renderer
    world:      *const RenderWorld
    keys:       [..] const u64                          // The casters of the view, sorted.
    slots:      u32                                     // Position of `keys` in the frame's draw slot table.
    tile:       AtlasTile                               // Tile of the view in the atlas.
    paged:      bool                                    // Whether the pass is a page slot of the virtual shadow maps.
    bias:       Vector2                                 // Constant and slope bias of the view when the pass was declared.
    frame:      FrameRecord                             // Constants of the frame, the view's transform in place of the camera's.
    atlas:      GraphResource                           // Shadow atlas it draws into.
    culled:     ShadowCulledDraws                       // The casters of the view culled on the GPU.
    clusters:   [..] const ShadowClusterBucket = []     // The buckets of the GPU cut that draw clusters of its casters,
    cut:        CulledDraws                             // from the cut buffer of the frame.
    pageRecord: u32 = NoRecord                          // Buffer table entry of the frame record the GPU wrote, in place of `frame`.
    group:      u32 = VirtualShadowMaps.NoGroup         // For a page slot, its group ([[VirtualShadowMaps.groups]]),
    pageSlot:   u32                                     // its slot,
    slotGate:   VirtualSlotGate                         // and its draws culled on the GPU, when they are.
}

impl ShadowPass
{
    // Returns the items of the pass: its casters, the buckets of those culled on the GPU, then
    // the buckets of the clusters the GPU cuts.
    const NoRecord = Swag.U32.Max

    mtd const itemCount()->u32 => cast(u32, .keys.count + .culled.buckets.count + .clusters.count)

    mtd const recordCasters(commands: *CommandList, record: u32, items: GraphItems)
    {
        let keys  = .keys.count
        let first = Math.min(cast(u64, items.first), keys)
        let end   = cast(u64, items.first) + items.count
        let gate  = ref .slotGate
        if gate.isValid()
        {
            recordDraws(.renderer, .world, .keys[first until Math.min(end, keys)], .Shadow, commands, record, gate: gate.keys(first))
        }
        else
        {
            recordDraws(.renderer, .world, .keys[first until Math.min(end, keys)], .Shadow, commands, record, .slots + cast(u32, first))
        }

        let culled = keys + .culled.buckets.count
        if end > keys and cast(u64, items.first) < culled
        {
            let buckets = .culled.buckets[Math.max(cast(u64, items.first), keys) - keys until Math.min(end, culled) - keys]
            recordShadowCulledDraws(.renderer, .culled, buckets, commands, record, gate.buckets())
        }

        if end > culled
        {
            let start   = Math.max(cast(u64, items.first), culled) - culled
            let buckets = .clusters[start until end - culled]
            recordShadowClusterDraws(.renderer, .cut, buckets, commands, record, gate.counts(start), gate.binBase)
        }
    }
}

impl IRenderPass for ShadowPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        commands.beginShadowDepthPass({graph.texture(.atlas)}, {.tile.x, .tile.y, .tile.size, .tile.size}, .bias)
        .recordCasters(commands, graph.writeRecord(commands, .frame), items)
        commands.endPass()
    }
}

// One contiguous run of tiles of a level. The graph splits by draw, not by
// page: even a single tile may contain thousands of indirect commands.
struct ShadowRowPass
{
    pages: [..] const ShadowPass
}

impl IRenderPass for ShadowRowPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        let head = ref .pages[0]
        let tile = head.tile
        commands.beginShadowDepthPass({graph.texture(head.atlas)}, {tile.x, tile.y, tile.size * cast(u32, .pages.count), tile.size}, head.bias)
        let stride = head.itemCount()
        var start  = items.first
        let end    = start + items.count
        while start < end
        {
            let page   = ref .pages[start / stride]
            let offset = start % stride
            let count  = Math.min(end - start, stride - offset)
            commands.setRegion({page.tile.x, page.tile.y, tile.size, tile.size})
            page.recordCasters(commands, page.pageRecord, {offset, count})
            start += count
        }

        commands.endPass()
    }
}

// The casters of the moving instances of one page slot of the virtual shadow maps, which it
// draws over the depths its staging tile already holds: those of the still casters of its page.
struct ShadowPageDraw
{
    keys:   [..] const u64      // The moving casters of the slot's view, sorted.
    slot:   u32                 // The page slot.
    record: u32                 // Buffer table entry of the frame record the GPU wrote for the slot.
    gate:   VirtualSlotGate     // The draws the GPU culled for the slot's page.
}

// Draws the moving casters of every page slot of the virtual shadow maps in one pass over the
// staging texture, `staging`, one tile after the other ([[ShadowPageDraw]]): a pass a slot costs
// more than the few casters each draws. One item a slot, so that the pass can split across jobs.
struct ShadowPagesPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    draws:    Array!{ShadowPageDraw}
    staging:  GraphResource
    bias:     Vector2
}

impl IRenderPass for ShadowPagesPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        commands.beginShadowDepthPass({graph.texture(.staging)}, {}, .bias, keep: true)
        for index in items.first until items.first + items.count
        {
            let draw = ref .draws[index]
            let tile = VirtualShadowMaps.stagingTile(draw.slot)
            commands.setRegion({tile.x, tile.y, tile.size, tile.size})
            recordDraws(.renderer, .world, draw.keys, .Shadow, commands, draw.record, gate: draw.gate.moving(0))
        }

        commands.endPass()
    }
}

// Thin casters have their own depth test. An opaque blocker at any distance still shadows
// the receiver through the regular depth atlas.
//
// A page slot of the virtual shadow maps ([[VirtualShadowMaps]]) draws the thin casters of its
// group's view into `region`, its tile of a staging filter, which `target` then names, through the
// frame record the GPU wrote for it, `pageRecord`, and through the draws the GPU culled for the
// page, `slotGate`, when it does; without casters, the pass clears the target.
struct ShadowFilterPass
{
    renderer:   *const Renderer
    world:      *const RenderWorld
    keys:       [..] const u64     // The thin casters of the view, sorted.
    slots:      u32     // Position of `keys` in the frame's draw slot table.
    frame:      FrameRecord
    target:     GraphResource
    region:     PassRegion          // The region of `target` the pass draws into; all of it when empty.
    pageRecord: u32 = ShadowPass.NoRecord     // Buffer table entry of the frame record the GPU wrote, in place of `frame`.
    slotGate:   VirtualSlotGate     // For a page slot, its draws culled on the GPU, when they are.
}

impl IRenderPass for ShadowFilterPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        if .region.width
        {
            commands.beginRegionPass(graph.target(.target), .region, {})
        }
        else
        {
            commands.beginPass(graph.target(.target), {})
        }

        let record = .pageRecord != ShadowPass.NoRecord ? .pageRecord : graph.writeRecord(commands, .frame)
        let first  = Math.min(cast(u64, items.first), .keys.count)
        let end    = Math.min(cast(u64, items.first) + items.count, .keys.count)
        if .slotGate.isValid()
        {
            recordDraws(.renderer, .world, .keys[first until end], .ShadowFilter, commands, record, gate: .slotGate.filters(first))
        }
        else
        {
            recordDraws(.renderer, .world, .keys[first until end], .ShadowFilter, commands, record, .slots + cast(u32, first))
        }

        commands.endPass()
    }
}
