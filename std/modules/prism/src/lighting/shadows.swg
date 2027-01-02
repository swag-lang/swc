#global public

using Core, Core.Math, Core.Threading

// How a [[Prism.Renderer]] draws the shadows of its lights.
//
// Every shadow is drawn into one square depth atlas, within a fixed budget. Each directional light
// gets `cascadeCount` cascades of `cascadeSize` texels. Local lights then get tiles by peak
// intensity weighted by their coverage of the viewport, from `localMaxSize` down to
// `localMinSize` texels, until `localViews` views are drawn or the atlas is full; a spot light
// takes one view, every other local light six, one per cube face around its center, but for the
// faces wholly behind a one-sided rect or disk light, which lights nothing they see. Lights left
// out are unshadowed this frame.
//
// A light with a size (a sun with an angular diameter, a sphere, tube, rect or disk light) casts
// a contact-hardening soft shadow when `softShadows` is on: the shader averages the depth of the
// casters between the receiver and the light, sizes the penumbra from the light's size and the
// distances to the casters and the receiver, as percentage-closer soft shadows do, and filters
// that wide, up to `maxPenumbra` texels. At unit filter spacing, directional shadows narrow to a
// bilinear comparison where a single shadow texel spans several screen pixels.
//
// With `virtual` on, where the device can, directional lights shadow through virtual shadow maps
// in place of their cascades ([[Prism.VirtualShadowSettings]]); the cascades remain the fallback.
struct ShadowSettings
{
    public
    {
        enabled:         bool = true               // Whether lights cast shadows.
        atlasSize:       u32  = 4096               // Side of the depth atlas in texels, a power of two.
        cascadeCount:    u32  = 4                  // Cascades of each directional light, from one to four.
        cascadeSize:     u32  = 1024               // Side of each cascade in texels, a power of two.
        cascadeDistance: f32                       // View depth where cascades finish fading. Zero covers the whole view.
        cascadeSplit:    f32  = 0.94               // Blend of logarithmic, at one, and uniform, at zero, cascade depths.
        localViews:      u32  = 48                 // Most views drawn for point and spot lights in a frame. Those drawn before serve without drawing them again.
        localMaxSize:    u32  = 1024               // Largest tile of a point or spot light view, a power of two.
        localMinSize:    u32  = 128                // Smallest tile of a point or spot light view, a power of two.
        depthBias:       f32  = 1                  // Constant depth bias of shadow casters, in depth steps.
        slopeBias:       f32  = 0.75               // Slope-scaled depth bias of shadow casters.
        normalOffset:    f32  = 0.5                // Distance receivers move along their normal, in shadow texels.
        filterRadius:    f32  = 1                  // Spacing of the filter taps, in shadow texels.
        softShadows:     bool = true               // Whether sized lights cast contact-hardening soft shadows.
        maxPenumbra:     f32  = 16                 // Widest radius of a soft shadow filter, in shadow texels.
        traced:          TracedShadowSettings      // Shadow of the brightest directional light traced through the scene, in place of its shadow map.
        virtual:         VirtualShadowSettings     // Directional shadows through virtual shadow maps, in place of the cascades.
    }
}

// Virtual shadow maps of the directional lights, in place of their cascades.
//
// Each directional light, up to two, gets a sparse shadow map of nested clipmap levels around the
// camera, each level a window of 128 by 128 pages of 112 texels (about 14K texels across), twice
// as wide in texels of twice the size as the level before. The opaque depth of each frame marks
// the pages its pixels sample, at the level whose texels match the size of a pixel there, so that
// the resolution follows the distance; the GPU then gives the marked pages their room in a pool
// of physical pages of `poolSize` texels, the coarsest level first, and draws those not drawn yet
// in the same frame, before the shading reads them, at most `pagesPerFrame` a frame, with a
// border of 8 texels around each page for filtering. A drawn page stays cached across frames
// until it leaves its window, the pool needs its room for a page marked more recently, which is
// never one the frame samples, or a moving, added or removed instance touches it, as does an
// instance whose streamed levels of detail or clusters came or left; turning the light draws
// every page again.
//
// The shading reads the page of a point through the page table of its level, with the filtering
// of [[Prism.ShadowSettings]]. A penumbra wider than the 6 texels the border of a page holds is
// filtered from a coarser level, up to three, where it spans fewer texels, so that soft shadows
// reach `maxPenumbra` texels of the level of the pixel. The last quarter of a level blends with
// the next one, so that no seam shows where the pixels reach it. A point whose page is not drawn
// yet, past the pages of a frame or the room of the pool, falls back to the coarser levels. The
// first frame of a view is shadowed by its pages. The cascades are drawn only for what reads them
// besides the opaque surfaces: one cascade over the whole depth for the volumetric fog, all of
// them when the frame draws transparent surfaces.
//
// A frame takes virtual shadow maps on a device with compute and sampled depth, multisampled
// depth for a multisampled scene, whose marks read the depth of every sample; other frames keep
// the cascades. Each view of a renderer ([[Prism.RenderView]]) has virtual shadow maps of its own,
// a pool included, which its frames mark and draw.
struct VirtualShadowSettings
{
    public
    {
        enabled:           bool           // Whether directional lights shadow through virtual shadow maps where the device can.
        poolSize:          u32 = 4096     // Side of the pool of physical pages in texels, a multiple of 128 up to 8192.
        pagesPerFrame:     u32 = 256      // Most pages drawn in one frame, up to 256; the others wait for the next frames.
        fullPagesPerFrame: u32 = 64       // Of them, most pages drawn with every caster of their level, the coarsest first; a page that only moving casters changed costs far less and is not counted.
        levelBias:         f32            // Added to the level of a pixel: one doubles the texels of every pixel, minus one halves them.
    }
}

// Shadow rays from the visible surfaces toward the brightest directional light, through the traced
// scene, in place of its shadow map and of its contact shadows on the opaque surfaces.
//
// Each texel casts `rays` rays toward points of the sun's disk, drawn uniformly over its angular
// size ([[Prism.Light.angularDiameter]]), so that a sized sun casts a penumbra as wide as its
// disk projects; the shared temporal denoiser of the screen-space signals accumulates them, and
// starts again when the light turns by more than its angular radius. The rays run in frames that
// trace the scene for another pass (traced reflections, the probe volume or emissive lighting)
// with screen-space lighting on and shadows enabled; other frames keep the shadow map. The edge
// of a multisampled surface whose pixel holds another surface takes the shadow of the neighbor
// pixel nearest in depth. The light's cascades are drawn only for the passes that sample its
// shadow where no visible surface stands: the transparent surfaces, which keep the cascades of
// [[ShadowSettings]], and volumetric fog and water caustics, which take one cascade over the whole depth.
//
// Masked and blended surfaces cover the rays as they cover the traced passes' rays, and a clear
// thin pane passes the light it transmits, averaged over its color. A surface that transmits
// diffuse light blocks the rays as an opaque one does.
struct TracedShadowSettings
{
    public
    {
        enabled:    bool          // Whether frames trace the shadow, where the device can; no quality level sets it yet.
        resolution: ScreenSpaceResolution = .Full     // Resolution of the rays; the denoiser upsamples them.
        rays:       u32 = 1       // Rays per texel and frame, from 1 to 16.
        distance:   f32 = 100     // Longest ray, in meters: casters beyond it cast no shadow.
    }
}

// A square of the shadow atlas, in texels; the first row is the one of texture coordinate zero.
internal struct AtlasTile
{
    x:    u32
    y:    u32
    size: u32
}

// Hands out power-of-two squares of a square atlas, as a quadtree: a square is split in four
// when a smaller one is asked for. Allocation is redone every frame.
internal struct ShadowAtlas
{
    size: u32
    free: Array!{Array!{AtlasTile}}     // Free squares of each level, level `k` of side `size >> k`.
}

internal impl ShadowAtlas
{
    // Makes the whole atlas of side `size` free.
    mtd reset(size: u32)
        where ends .free
    {
        .size = size
        var levels = 1_u64
        while (size >> cast(u32, levels)) > 0
        {
            levels += 1
        }

        if .free.count != levels
        {
            .free.resize(levels)
        }

        for ref level in .free
        {
            level.clear()
        }

        .free[0].add(AtlasTile{0, 0, size})
    }

    // Returns a free square of side `size`, a power of two, or a tile of size zero when none is.
    mtd allocate(size: u32)->AtlasTile
    {
        if size == 0 or size > .size
        {
            return {}
        }

        var wanted = 0_u64
        while (.size >> cast(u32, wanted)) > size
        {
            wanted += 1
        }

        // The smallest free square that holds the request, split down to its size.
        var level = wanted
        while .free[level].isEmpty()
        {
            if level == 0
            {
                return {}
            }

            level -= 1
        }

        var tile = .free[level].popBack()
        while level < wanted
        {
            let half = tile.size / 2
            level += 1
            .free[level].add(AtlasTile{tile.x + half, tile.y + half, half})
            .free[level].add(AtlasTile{tile.x, tile.y + half, half})
            .free[level].add(AtlasTile{tile.x + half, tile.y, half})
            tile.size = half
        }

        return tile
    }

    // Takes the square `tile`, and reports whether it was free.
    mtd reserve(tile: AtlasTile)->bool
    {
        var level = 0_u64
        while level < .free.count and (.size >> cast(u32, level)) >= Math.max(tile.size, 1)
        {
            let side = .size >> cast(u32, level)
            for index in .free[level].count
            {
                var square = .free[level][index]
                if square.x != tile.x - tile.x % side or square.y != tile.y - tile.y % side
                {
                    continue
                }

                // Split the free square down to the tile, and give back the other quarters.
                .free[level].removeAt(index)
                while square.size > tile.size
                {
                    let half = square.size / 2
                    let next = AtlasTile{tile.x - tile.x % half, tile.y - tile.y % half, half}
                    level += 1
                    for quarter in 4_u32
                    {
                        let other = AtlasTile{square.x + (quarter & 1) * half, square.y + (quarter >> 1) * half, half}
                        if other.x != next.x or other.y != next.y
                        {
                            .free[level].add(other)
                        }
                    }

                    square = next
                }

                return true
            }

            level += 1
        }

        return false
    }

    // Returns the texels that are free.
    mtd const freeTexels()->u64
    {
        var result = 0_u64
        for level, index in .free
        {
            let side = cast(u64, .size >> cast(u32, index))
            result += level.count * side * side
        }

        return result
    }

    // Counts the tiles of `size` this atlas can still allocate, including splits of larger squares.
    mtd const capacity(size, limit: u32)->u32
    {
        if size == 0
        {
            return 0
        }

        var available = 0_u64
        var side      = .size
        for ref level in .free
        {
            if side < size
            {
                break
            }

            let ratio = cast(u64, side / size)
            available += level.count * ratio * ratio
            if available >= limit
            {
                return limit
            }

            side /= 2
        }

        return cast(u32, available)
    }
}

// One view drawn into the shadow atlas: a cascade, a spot light, or a cube face of any other local
// light.
internal struct ShadowView
{
    viewProjection: Matrix4x4     // World to the clip space of the view, for row vectors.
    planes:         CullPlanes
    tile:           AtlasTile
    retained:       bool                 // An earlier frame already drew this projection into this tile, and this one keeps it.
    drawn:          bool                 // The tile holds this projection, whether the frame shows it or not.
    light:          u64                  // Identity of its local light, zero for another view.
    paged:          bool                 // The view draws a page of a virtual shadow map, into the pool of [[VirtualShadowMaps]].
    group:          u32 = VirtualShadowMaps.NoGroup     // For a paged view, its group of page slots ([[VirtualShadowMaps.groups]]).
    key:            u64                  // What the view draws, steadier than its index ([[ShadowView.pageKey]]); never zero.
    texelLimit:     f32                  // Texels a world unit needs at most, the pixels the screen gives a unit at the nearest receiver the view can shadow; zero for no limit.
    casterScale:    f32 = 1              // For the pages of a virtual shadow map, how many times coarser than its texel its casters are cut.
    items:          Array!{DrawItem}     // Casters kept by culling, kept between frames.
    filterTarget:   TargetHandle         // RGB absorption and its depth at the nearest thin caster.
    filterEntry:    Descriptor
    secondFilter:   TargetHandle     // Allocated only for views with multiple filtering draws.
    secondEntry:    Descriptor
    filterSize:     u32
    filtered:       bool     // Kept with the cached projection across frames.
    filterKeys:     Array!{u64}
    keys:           Array!{u64}     // Draw keys of the casters the renderer draws, sorted by pipeline and primitive.
    dynamicKeys:    Array!{u64}     // For a paged view, the draw keys of the casters of its moving instances, drawn over the static depths of each page.
    keySlots:       u32             // Position of `keys` in the frame's draw slot table.
    filterSlots:    u32             // Position of `filterKeys` in the frame's draw slot table.
    dynamicSlots:   u32             // Position of `dynamicKeys` in the frame's draw slot table.
    sortScratch:    Array!{u64}     // Shared by the depth and filter sorts of this view.
    drawnFrame:     u64             // Shadow plan that last drew it.
    draws:          u32             // Frames in a row that drew what the view shows now, zero once something it shows changed ([[Renderer.retainSettledShadows]]).
    drawnPlan:      u32             // Plan of the mesh streaming at the last of them.
    gained:         bool            // Whether a caster it sees gained detail since.
    texels:         f32             // Texels a world unit covered then, which choose the levels of its casters.
}

internal impl ShadowView
{
    const FilterLimit = 512_u32

    // Frames a view of a streamed scene draws unchanged before it is retained. The cut of the
    // clusters settles between clusters and classic levels from what earlier frames read back.
    const SettledDraws = 6_u32

    // Part of the views a frame may draw that renews those whose tiles still serve.
    const RedrawShare = 4_u32

    // Plans of the mesh streaming a retained view lasts. Its casters ask for their geometry only
    // where they are drawn, and geometry nothing asks for leaves after
    // `MeshStreaming.RetainedPlans` plans.
    const RetainedPlans = 48_u32

    // Marks the key of a page of a virtual shadow map, and that of a view of a local light.
    const PageKey  = 1_u64 << 63
    const LightKey = 1_u64 << 62

    // Returns the key of the view that draws page `x`, `y` of level `level` of the virtual shadow
    // map of the light of slot `light`: the same whatever the view's index among the frame's
    // views, which changes from frame to frame as pages come and go (std.prism.098). The view of
    // a group of page slots, which draws the casters of a level, is keyed as page 0, 0 of its
    // level. The views of the atlas, whose order follows the lights and their cascades, are keyed
    // by their index.
    func pageKey(light, level: u32, x, y: s32)->u64
    {
        let column = cast(u64, cast #bit (u32, x)) & 0x0FFF_FFFF
        let row    = cast(u64, cast #bit (u32, y)) & 0x0FFF_FFFF
        return PageKey |
               (cast(u64, light & 3) << 60) |
               (cast(u64, level & 15) << 56) |
               (column << 28) |
               row
    }

    mtd sortDraws()
        where ends .filterKeys
        where ends .keys
        where ends .sortScratch
    {
        sortDrawKeys(ref .keys, ref .sortScratch)
        sortDrawKeys(ref .filterKeys, ref .sortScratch)
        sortDrawKeys(ref .dynamicKeys, ref .sortScratch)
    }

    mtd releaseFilter(device: IDevice)
    {
        device.destroyDescriptor(.secondEntry)
        device.destroyTarget(.secondFilter)
        .secondEntry  = {}
        .secondFilter = {}
        device.destroyDescriptor(.filterEntry)
        device.destroyTarget(.filterTarget)
        .filterEntry  = {}
        .filterTarget = {}
        .filterSize   = 0
        .filtered     = false
    }

    mtd prepareFilter(device: IDevice) fail
    {
        // The tint varies at textile scale. Keep the opaque depth atlas at full resolution.
        let size    = Math.min(.tile.size, FilterLimit)
        let layered = .filterKeys.count > 1
        if .filterEntry.isValid() and .filterSize == size and .secondEntry.isValid() == layered
        {
            return
        }

        .releaseFilter(device)
        defer #fail .releaseFilter(device)
        .filterTarget = try device.createTarget({width: size, height: size, samples: 1, format: .Rgba16Float, sampled: true})
        .filterEntry  = try device.createTargetDescriptor(.filterTarget)

        // The graph returns cached maps to shader-read after a redraw and leaves them there
        // throughout frames that reuse the same light projection.
        var commands: CommandList
        commands.barrier(Barrier.ofTarget(.filterTarget, .Color, .ColorTarget, .ShaderRead))
        if layered
        {
            .secondFilter = try device.createTarget({width: size, height: size, samples: 1, format: .Rgba16Float, sampled: true})
            .secondEntry  = try device.createTargetDescriptor(.secondFilter)
            commands.barrier(Barrier.ofTarget(.secondFilter, .Color, .ColorTarget, .ShaderRead))
        }

        let lists: [1] *const CommandList = [ref commands]
        discard try device.submit(SubmitDesc{lists: lists})
        .filterSize = size
        .filtered   = true
    }
}

// The cascades a frame draws for the directional light whose shadow it traces
// ([[Prism.TracedShadowSettings]]): none when only the opaque surfaces read its shadow, which
// the traced shadow serves, a single one when only the volumetric fog reads them too.
internal struct TracedCascades
{
    slot:  u32 = Swag.U32.Max     // Position of the light among the directional lights of the grid; none by default.
    size:  u32     // Side of each of its cascades in texels; zero draws none.
    count: u32     // Most cascades it gets.
}

// What the virtual shadow maps of a frame need besides the light grid ([[ShadowMaps.plan]]).
internal struct VirtualShadowFrame
{
    active:       bool                         // Whether the frame shadows its directional lights through virtual shadow maps.
    world:        maybe *const RenderWorld     // The instances whose changes invalidate pages.
    cascades:     u32                          // Most cascades of a light whose pages serve the opaque surfaces.
    lateReach:    u32                          // Coarser levels than a pixel's the late marks ask for ([[VirtualShadowMaps.lateReach]]).
    lateFar:      f32                          // Farthest camera depth whose late marks ask for them ([[VirtualShadowMaps.lateFar]]).
    outputHeight: u32                          // Stable display height during dynamic resolution.
    streamed:     [..] const u32 = []          // Instances whose streamed geometry changed since the last frame.
    filtering:    [..] const u32 = []          // Changed instances with a light-filtering caster, in the order of the changes.
}

// One point or spot light asking for shadow views.
internal struct ShadowRequest
{
    bound:      u32     // Index of the light among the local lights of the grid.
    pixels:     f32     // Diameter of the projected influence, used to size its shadow tiles.
    importance: f64     // Viewport-weighted intensity, including recent shadow admission.
}

// The tiles of a local light in the shadow atlas.
internal struct LocalShadow
{
    light:  u64     // Identity of the light, zero for one that no frame can recognize.
    bound:  u32     // Its index among the local lights of the grid.
    faces:  u32     // Cube faces that have a view, one bit for a spot.
    size:   u32     // Side of each tile, zero when the atlas has no room,
    wanted: u32     // and the side that its footprint asks for.
    reach:  f32     // Far plane of its views.
    tiles:  [6] AtlasTile
    held:   bool     // Whether it keeps the tiles of an earlier frame.
}

internal impl LocalShadow
{
    // Returns the texels of its tiles.
    mtd const texels()->u64 => cast(u64, .size) * .size * Math.countOnes(.faces)
}

// The streamed geometry of a mesh, as the shadow views last drew it.
internal struct CasterGeometry
{
    resident:   u32     // Finest resident level of detail.
    indexCount: u32
    clusters:   u64     // Residency count of its cluster hierarchy.
}

internal impl CasterGeometry
{
    // Reports whether a caster of `next` can cast a better shadow than one of this geometry. An
    // eviction leaves the depths already drawn usable without their source.
    mtd const improves(next: CasterGeometry)->bool
    {
        return next.clusters != .clusters or
               next.resident < .resident or
               (next.resident == .resident and next.indexCount != .indexCount) or
               (.indexCount == 0 and next.indexCount != 0)
    }
}

// Plans, culls and owns the shadow views of a frame and the atlas they are drawn into.
//
// [[ShadowMaps.plan]] gives views to the lights of a built [[Prism.LightGrid]] and writes them into
// it, so the shaders find each light's views. Directional lights get nested windows in light
// space, snapped to whole texels and anchored while the eye stays near the center. Shading fades
// from a finer window to its neighbor over their overlap, fixed through small camera movements.
// The depth range reaches back to the scene's casters. Point and
// spot lights get perspective views by importance. [[ShadowMaps.cull]] then culls the world
// against every view with the frustum culling of the main view, as parallel jobs.
#[Swag.NoCopy]
internal struct ShadowMaps
{
    atlas:            TextureHandle
    atlasEntry:       Descriptor     // Entry of `atlas` in the texture table, for compute passes that read its depths.
    atlasSize:        u32
    allocator:        ShadowAtlas
    views:            Array!{ShadowView}     // Views of the frame, then views kept for their storage.
    viewCount:        u64
    windActive:       bool     // Whether the views drew with an active wind.
    materialTime:     f32      // Animation time of the retained material vertices.
    windRevision:     u64      // Time and origin of the wind that the retained views drew.
    meshWindRevision: u64      // Mesh responses that the retained views drew.
    retainedViews:    u64      // Views that the last frame drew or kept, which still hold.
    dropsViews:       bool     // Whether nothing of what the atlas holds serves the next plan,
    renewsViews:      bool     // or whether all of it draws again, in turn, while it still serves.
    retainsStaticWorld: bool   // Whether this logical view can reuse its previous atlas draws.
    staticWorld:       ChangeCursor
    staticDepth:       u64
    staticMaterials:   u64
    staticImages:   u64
    requests:         Array!{ShadowRequest}
    admittedLocals:   HashSet!{u64}    // Identities admitted to this view's last local shadow plan.
    localPlans:       Array!{LocalShadow}             // The local lights of the frame that ask for shadows, the most important first.
    heldLocals:       HashTable!{u64, LocalShadow}    // Of each local light, by identity, the tiles that the atlas holds for it.
    redraws:          Array!{u32}                     // Views whose tiles serve while they wait for a new draw.
    frame:            u64                             // Shadow plans so far.
    localLightWorld:  u64              // World lifetime that owns the admission history.
    cullViews:        Array!{u64}     // Views whose tiles need to be drawn again.
    cullBatches:      Array!{Array!{DrawItem}}     // Casters kept by each parallel job.
    cascadeEye:       Vector3
    cascadeEyePlaced: bool
    geometry:         Array!{CasterGeometry}     // What each streamed mesh drew with at the last plan.
    changedCasters:   HashSet!{u32}              // Primitives whose streamed geometry improved since.
    castersShort:     bool                       // Whether a cut read back a caster that lacked room for its clusters,
    shortPlan:        u64                        // in the views drawn since this plan.
    cutsOnGpu:        bool                       // How the last plan's casters were cut,
    levelError:       f32                        // and the level error they had.
    virtual:          VirtualShadowMaps          // The virtual shadow maps of the directional lights.
}

internal impl ShadowMaps
{
    mtd opDrop()
    {
        Swag.assert(not .atlas.isValid(), "release the shadow maps before dropping them")
    }

    // Destroys the atlas.
    mtd release(device: IDevice)
    {
        for ref view in .views
        {
            view.releaseFilter(device)
        }

        .virtual.release(device)
        device.destroyDescriptor(.atlasEntry)
        device.destroyTexture(.atlas)
        .atlas      = {}
        .atlasEntry = {}
        .atlasSize  = 0
        .resetPlacement()
    }

    // Reports whether the frame retains some of its views.
    mtd const retainsViews()->bool
    {
        for index in .viewCount where .views[index].retained
        {
            return true
        }

        return false
    }

    // Starts cascade placement and local light admission again for a new scene.
    mtd resetPlacement()
    {
        .cascadeEyePlaced = false
        .dropsViews       = true
        .admittedLocals.clear()
        .heldLocals.clear()
    }

    // A logical view owns its atlas. Keep its exact tiles only while the world
    // and its caster inputs match. Planning still checks each tile's projection.
    mtd retainStaticWorld(world: *const RenderWorld, eligible: bool, imageChanges = 0_u64)
    {
        let cursor = world.changeCursor()
        if not eligible or not .retainsStaticWorld or cursor.origin != .staticWorld.origin or
           cursor.serial != .staticWorld.serial or world.depthRevision != .staticDepth or
           world.materialRevision != .staticMaterials or imageChanges != .staticImages
        {
            .dropsViews = true
        }

        .retainsStaticWorld = eligible
        .staticWorld        = cursor
        .staticDepth        = world.depthRevision
        .staticMaterials    = world.materialRevision
        .staticImages       = imageChanges
    }

    // Creates the atlas of `settings` on `device`, again when its size changed.
    mtd prepare(device: IDevice, settings: ShadowSettings) fail
    {
        let size = Math.max(settings.atlasSize, 64)
        if .atlas.isValid() and .atlasSize == size
        {
            return
        }

        .release(device)
        .atlas      = try device.createTexture({width: size, height: size, format: .Depth32Float, mipmaps: false, renderable: true}, [])
        .atlasEntry = try device.createTextureDescriptor(.atlas)
        .atlasSize  = size
    }

    // Gives shadow views to the lights of `grid`, built from `world`, within the budget of
    // `settings`, and writes them into the grid. `casters` bounds every shadow caster, and `traced`
    // gives the cascades of the directional light whose shadow the frame traces. With `virtual`
    // active, the first directional lights shadow through their virtual shadow maps: the pages
    // they draw come after every other view, and a light whose pages serve the frame keeps at
    // most `virtual.cascades` cascades.
    mtd plan(grid: *LightGrid, settings: ShadowSettings, casters: Bounds, traced: TracedCascades = {}, virtual: VirtualShadowFrame = {})
    {
        // The views past those of the last frame keep what they drew before, while nothing else
        // takes their tiles.
        for index in .views.count
        {
            let view = ref .views[index]
            view.drawn = not .dropsViews and (index < .viewCount ? index < .retainedViews and not view.paged : view.drawn)
            if .renewsViews
            {
                view.draws = 0
            }
        }

        .dropsViews    = false
        .renewsViews   = false
        .retainedViews = 0
        .viewCount = 0
        .allocator.reset(.atlasSize)
        grid.shadowAtlas = .atlas
        grid.atlasEntry  = .atlasEntry.index
        let soft = settings.softShadows ? Math.max(settings.maxPenumbra, 1) : 0
        grid.header.shadow = [1.0 / .atlasSize, cast(f32, .atlasSize), settings.filterRadius, soft]
        .planVirtual(grid, settings, casters, virtual)

        if not grid.directional.isEmpty() and settings.cascadeCount and not casters.isEmpty()
        {
            let cascades   = Math.min(settings.cascadeCount, 4)
            let near       = grid.view.nearPlane
            let far        = settings.cascadeDistance > near ? Math.min(settings.cascadeDistance, grid.view.farPlane) : grid.view.farPlane
            let wide       = grid.tanX * (1 + Math.abs(grid.shift.x))
            let high       = grid.tanY * (1 + Math.abs(grid.shift.y))
            let slope      = wide * wide + high * high
            let eye        = grid.view.view.inverted().transformPoint({})
            let firstSplit = cascadeSplit(near, far, 1.0 / cascades, settings.cascadeSplit)
            .followCascadeEye(eye, sliceReach(near, firstSplit, slope))
            var tracedSettings = settings
            tracedSettings.cascadeSize  = traced.size
            tracedSettings.cascadeCount = traced.count
            for light, slot in grid.directional
            {
                let isTraced = cast(u32, slot) == traced.slot
                if isTraced and not traced.size
                {
                    continue
                }

                // Plan the splits for the tiles actually available. The final
                // tile must reach the far plane even in a crowded atlas.
                var lightSettings = isTraced ? tracedSettings : settings
                if cast(u32, slot) < VirtualShadowMaps.MaxLights and
                   virtual.active and
                   .virtual.lights[slot].primed
                {
                    lightSettings.cascadeCount = Math.min(lightSettings.cascadeCount, virtual.cascades)
                    if lightSettings.cascadeCount == 0
                    {
                        continue
                    }
                }

                let count = .allocator.capacity(lightSettings.cascadeSize, Math.min(lightSettings.cascadeCount, cascades))
                if count == 0
                {
                    break
                }

                .planCascades(grid, lightSettings, casters, cast(u32, slot), light, eye, count, near, far, slope)
            }
        }

        if settings.localViews and not grid.locals.isEmpty()
        {
            .planLocalLights(grid, settings)
        }
        else
        {
            .admittedLocals.clear()
            .heldLocals.clear()
        }

        .addPageViews()
    }

    // Culls the views whose tiles need drawing. Its parent job completes after their casters
    // have been joined in slot order. With active `casters`, the GPU culls the casters of the
    // primitives it draws ([[ShadowCulling]]), and each view walks only the slots of `casters`.
    mtd cull(world: *const RenderWorld, job: Threading.TaskJob, profiler: *FrameProfiler, parent: ProfileJob = {}, casters: ShadowCasterSlots = {})
        where ends any TaskGraph
    {
        let views      = .views.toSlice()[0 until .viewCount]
        var dirtyViews = 0_u64
        for ref view in views where not view.retained
        {
            dirtyViews += 1
        }

        if dirtyViews == 0
        {
            return
        }

        let mark          = profiler.beginJob("shadow culling", parent)
        let slots         = world.slotCount()
        let parallelSlots = 2 * RenderWorld.CullBatch
        if casters.active
        {
            .cullSlots(world, casters, dirtyViews, job, profiler, mark)
            return
        }

        if slots >= parallelSlots
        {
            let workers = cast(u64, Swag.workerCount())
            if dirtyViews < workers
            {
                // A few views can split smaller ranges to use their share of the workers.
                let share    = (workers + dirtyViews - 1) / dirtyViews
                let capacity = Math.max(slots / RenderWorld.CullBatch, Math.min(share, slots / RenderWorld.MinCullBatch))
                let parts    = Math.min(capacity, (2 * workers + dirtyViews - 1) / dirtyViews)
                .cullByRange(world, slots, parts, job, profiler, mark)
                return
            }
        }

        if slots * dirtyViews < parallelSlots
        {
            for ref view in views where not view.retained
            {
                view.items.clear()
                world.cull(view.planes, 0, slots, ref view.items, shadows: true)
            }

            profiler.endJob(mark)
            return
        }

        let join = job.spawn(func|profiler, mark|(_) { profiler.endJob(mark) })
        for index in views.count where not views[index].retained
        {
            let view = ref views[index]
            let cull = job.spawn(func|view, world, slots|(_)
            {
                view.items.clear()
                world.cull(view.planes, 0, slots, ref view.items, shadows: true)
            })
            job.graph().precede(cull, join)
        }
    }

    // Culls the slots of `casters` against each of the `dirtyViews` views whose tiles need
    // drawing, one job a view when they are many.
    private mtd cullSlots(world: *const RenderWorld, casters: ShadowCasterSlots, dirtyViews: u64, job: Threading.TaskJob, profiler: *FrameProfiler, mark: ProfileJob)
    {
        let views = .views.toSlice()[0 until .viewCount]
        if casters.slots.count * dirtyViews < 2 * RenderWorld.CullBatch
        {
            for ref view in views where not view.retained
            {
                view.items.clear()
                world.cullSlots(view.planes, casters.slots, casters.primitives, ref view.items, shadows: true)
            }

            profiler.endJob(mark)
            return
        }

        let join = job.spawn(func|profiler, mark|(_) { profiler.endJob(mark) })
        for index in views.count where not views[index].retained
        {
            let view = ref views[index]
            let cull = job.spawn(func|view, world, casters|(_)
            {
                view.items.clear()
                world.cullSlots(view.planes, casters.slots, casters.primitives, ref view.items, shadows: true)
            })
            job.graph().precede(cull, join)
        }
    }

    private mtd cullByRange(world: *const RenderWorld, slots, parts: u64, job: Threading.TaskJob, profiler: *FrameProfiler, mark: ProfileJob)
    {
        let views = .views.toSlice()[0 until .viewCount]
        .cullViews.clear()
        .cullViews.reserve(views.count)
        for ref view, index in views where not view.retained
        {
            .cullViews.add(index)
        }

        let ranges       = .cullViews.count * parts
        let scratchCount = ranges - .cullViews.count
        if .cullBatches.count < scratchCount
        {
            .cullBatches.resize(scratchCount)
        }

        let shadows = me
        let join    = job.spawn(func|shadows, parts, profiler, mark|(_)
        {
            // The sort key keeps the cull order within a material, so join by slot.
            for viewIndex, activeIndex in shadows.cullViews
            {
                let items = ref shadows.views[viewIndex].items
                let first = activeIndex * (parts - 1)
                var count = items.count
                for batch in first until first + parts - 1
                {
                    count += shadows.cullBatches[batch].count
                }

                items.reserve(count)
                for batch in first until first + parts - 1
                {
                    items.add(shadows.cullBatches[batch].toSlice())
                }
            }

            profiler.endJob(mark)
        })

        for range in ranges
        {
            let cull = job.spawn(func|shadows, world, slots, parts, range|(_)
            {
                let activeIndex = range / parts
                let view        = ref shadows.views[shadows.cullViews[activeIndex]]
                let part        = range % parts

                // The first job writes directly to the destination and the others keep disjoint lists.
                let items = part == 0 ? ref view.items : ref shadows.cullBatches[range - activeIndex - 1]
                items.clear()
                world.cull(view.planes, part * slots / parts, (part + 1) * slots / parts, items, shadows: true)
            })
            job.graph().precede(cull, join)
        }
    }
}

internal impl ShadowMaps
{
    // Returns `x` and `y` that turn a depth `d` of a view of `projection`, from zero to one, into
    // the distance from the view's origin along its axis: `1 / (x d + y)` for a perspective
    // projection, `x d + y` for an orthographic one.
    //
    // The projections are those of [[Core.Math.Matrix4x4.createPerspective]] and
    // [[Core.Math.Matrix4x4.createOrthographic]], with a clip depth from minus one to one that the
    // atlas maps to zero to one.
    func depthToDistance(projection: Matrix4x4, perspective: bool)->Vector2
    {
        let a = projection.m[2, 2]
        let b = projection.m[3, 2]
        if perspective
        {
            // d = (b / distance - a + 1) / 2.
            return {2 / b, (a - 1) / b}
        }

        // d = (b - a distance + 1) / 2.
        return {-2 / a, (b + 1) / a}
    }

    // Returns the cube faces around `light`, a bit each in the order +X, -X, +Y, -Y, +Z, -Z, that
    // see a point it lights: all six, but a one-sided light leaves dark the faces wholly behind
    // its plane, which passes through the apex of every face.
    func litFaces(light: RenderLight)->u32
    {
        if not light.isOneSided()
        {
            return 0x3F
        }

        // The corner of face `axis` (sign `side`) farthest along the normal `n` reaches
        // side * n[axis] + |n[other]| + |n[third]|: the face sees the lit side when it is positive.
        let n: [3] f32 = [light.direction.x, light.direction.y, light.direction.z]
        var result     = 0_u32
        for face in 6_u32
        {
            let axis  = face / 2
            let side  = face % 2 == 1 ? -1.0 : 1.0
            let reach = side * n[axis] + Math.abs(n[(axis + 1) % 3]) + Math.abs(n[(axis + 2) % 3])
            if reach > 1e-6
            {
                result |= 1 << face
            }
        }

        return result
    }
}

private impl ShadowMaps
{
    // The sample footprint and receiver bias need real depth beyond a split or cube-face edge.
    // Reserve room for the center's snap and the comparison sampler's bilinear footprint too.
    func guardBand(settings: ShadowSettings, size: u32, sized: bool, directional: bool = false)->f32
    {
        // A directional filter can span eight texels to cover a projected screen pixel.
        let taps   = directional ? Math.max(settings.filterRadius, 8) : settings.filterRadius
        let filter = sized and settings.softShadows ? Math.max(taps, settings.maxPenumbra) : taps
        return Math.min(Math.ceil(filter + Math.abs(settings.normalOffset) + 2), cast(f32, size) * 0.25)
    }

    // Adds a view drawn into `tile` with `viewProjection`, and its record in `grid`. `texelSize`
    // is the world size of a texel, at distance one for a perspective view, and
    // `depthToDistance` turns a depth of the view back into a distance from the light.
    //
    // A view keeps what an earlier frame drew for it whatever its place among the views, which
    // changes with the lights in sight. `light` is the identity of a local light and `face` the
    // place of the view among its own.
    mtd addView(grid: *LightGrid, settings: ShadowSettings, viewProjection: Matrix4x4, tile: AtlasTile, texelSize: f32, perspective: bool, depthToDistance: Vector2, filterGuard: f32 = 0, light = 0_u64, face = 0_u32)
    {
        if .views.count == .viewCount
        {
            .views.add({})
        }

        let index    = .findDrawn(viewProjection, tile)
        let isStored = index != NotDrawn
        if isStored
        {
            if index != .viewCount
            {
                swap(ref .views[index], ref .views[.viewCount])
            }
        }
        else if .views[.viewCount].drawn
        {
            // Its tile can still serve a light out of view.
            .views.add({})
            swap(ref .views[.viewCount], ref .views[.views.count - 1])
        }

        with let view = ref .views[.viewCount]
        {
            .retained = isStored
            .drawn    = .retained
            .light    = light
            if not .retained
            {
                .draws = 0
            }

            .viewProjection = viewProjection
            .planes         = CullPlanes.from(viewProjection)
            .tile           = tile
            .paged          = false
            .group          = VirtualShadowMaps.NoGroup
            .key            = light ? (light * 8 + face) | ShadowView.LightKey : me.viewCount + 1
            .texelLimit     = 0
        }

        .viewCount += 1

        // Clip space to the tile: X and Y to its texture coordinates, depth to zero to one.
        let size   = cast(f32, .atlasSize)
        let scale  = Vector2{tile.size / size, tile.size / size}
        let start  = Vector2{tile.x / size, tile.y / size}
        var toTile = Matrix4x4.createIdentity()
        toTile.m[0, 0] = 0.5 * scale.x
        toTile.m[1, 1] = 0.5 * scale.y
        toTile.m[2, 2] = 0.5
        toTile.m[3, 0] = 0.5 * scale.x + start.x
        toTile.m[3, 1] = 0.5 * scale.y + start.y
        toTile.m[3, 2] = 0.5
        let toAtlas = viewProjection.multiplied(toTile)

        // The shader builds the matrix from columns, which are the rows of a row-vector matrix.
        var record = Shading.ShadowView{
            rect: [start.x, start.y, start.x + scale.x, start.y + scale.y],
            texelSize: texelSize,
            isPerspective: perspective ? 1.0_f32 : 0.0_f32,
            offset: settings.normalOffset,
            margin: filterGuard / size,
            toDistance: [depthToDistance.x, depthToDistance.y]}
        for row in 4
        {
            record.toView[row] = [toAtlas.m[row, 0], toAtlas.m[row, 1], toAtlas.m[row, 2], toAtlas.m[row, 3]]
        }

        grid.shadowViews.add(record)
    }

    // Brings the virtual shadow maps of the first directional lights of `grid` up to the frame,
    // and writes their records into the grid; drops their pages when `virtual` is not active.
    mtd planVirtual(grid: *LightGrid, settings: ShadowSettings, casters: Bounds, virtual: VirtualShadowFrame)
    {
        .virtual.marking = false
        if not virtual.active or not .virtual.pool.isValid()
        {
            .virtual.disable()
            return
        }

        var inputs: [VirtualShadowMaps.MaxLights] VirtualLightInput
        var count = 0_u64
        if not casters.isEmpty()
        {
            for light, slot in grid.directional where slot < VirtualShadowMaps.MaxLights
            {
                let record = ref grid.gpuLights[light]
                let cosine = record.axisY.w
                let radius = cosine > 0 ? record.axisX.w / cosine : 0
                inputs[count] = {cast(u32, slot), vector3Of(record.direction), casters, radius}
                count         += 1
            }
        }

        let toWorld = grid.view.view.inverted()

        // An orthographic view shows the same width at every depth: its levels surround its middle.
        let middle = grid.orthographic ?
            Vector3{grid.shift.x * grid.tanX, grid.shift.y * grid.tanY, (grid.view.nearPlane + grid.view.farPlane) * -0.5} :
            Vector3.Zero
        let camera = VirtualCamera{eye: toWorld.transformPoint(middle),
                                   forward: toWorld.transformDirection({0, 0, -1}).normalized(),
                                   pixelScale: 2 * grid.tanY / Math.max(cast(f32, grid.view.height), 1),
                                   nearPlane: grid.view.nearPlane,
                                   farPlane: grid.view.farPlane,
                                   toWorld: toWorld,
                                   tanX: grid.tanX,
                                   tanY: grid.tanY,
                                   shift: grid.shift,
                                   gridScale: virtual.outputHeight ? 2 * grid.tanY / cast(f32, virtual.outputHeight) : 0,
                                   orthographic: grid.orthographic}
        .virtual.lateReach = virtual.lateReach
        .virtual.lateFar   = virtual.lateFar
        .virtual.update(unwrap virtual.world, camera, inputs[0 until count], settings, virtual.streamed, virtual.filtering)

        // The records, then the page tables of their levels, which the GPU writes each frame.
        var tables = 0_u32
        for light, slot in .virtual.lights where light.active and slot < grid.directional.count
        {
            tables += VirtualShadowMaps.RecordTexels + light.levels
        }

        for light, slot in .virtual.lights where light.active and slot < grid.directional.count
        {
            grid.virtualRecords[slot] = .virtual.writeRecord(cast(u32, slot), ref grid.virtualWords, settings, tables)
            tables += light.levels * VirtualShadowMaps.TableTexels
        }

        grid.virtualTables = tables - cast(u32, grid.virtualWords.count / 4)

        .virtual.marking = .virtual.current.lights != 0
    }

    // Adds a view for each group of page slots of the virtual shadow maps, after every other view:
    // its casters are those of every page of its level the frame may ask for, culled and cut at
    // the level's texel, and each slot of the group draws them into the page the GPU gives it.
    mtd addPageViews()
    {
        let casterScale = .virtual.casterScale
        for ref group, index in .virtual.groups
        {
            let page = .virtual.groupView(group)
            if .views.count == .viewCount
            {
                .views.add({})
            }
            else if .views[.viewCount].drawn
            {
                .views.add({})
                swap(ref .views[.viewCount], ref .views[.views.count - 1])
            }

            with let view = ref .views[.viewCount]
            {
                .retained       = false
                .drawn          = false
                .light          = 0
                .draws          = 0
                .paged          = true
                .group          = cast(u32, index)
                .viewProjection = page.viewProjection
                .planes         = CullPlanes.from(page.viewProjection)
                .tile           = {0, 0, page.texels}
                .texelLimit     = 0
                .casterScale    = casterScale
                .key            = ShadowView.pageKey(group.light, group.level, 0, 0)
            }

            group.view = .viewCount
            .viewCount += 1
        }
    }

    // A practical split blends logarithmic and uniform depths.
    func cascadeSplit(near, far, fraction, blend: f32)->f32
    {
        return Math.lerp(near + (far - near) * fraction, near * Math.pow(far / near, fraction), blend)
    }

    // Footprint budget from the bounding sphere of a view slice.
    func sliceReach(near, far, slope: f32)->f32
    {
        let along = Math.clamp((near + far) * (1 + slope) * 0.5, near, far)
        return Math.max(Math.sqrt(far * far * slope + (far - along) * (far - along)),
                        Math.sqrt(near * near * slope + (along - near) * (along - near)))
    }

    // Hold the overlap in world space while the eye is well inside the finest window.
    // Outside that allowance, move only as far as required to keep the eye inside.
    mtd followCascadeEye(eye: Vector3, reach: f32)
    {
        let offset    = eye - .cascadeEye
        let distance  = offset.length()
        let allowance = reach * 0.35
        if not .cascadeEyePlaced or distance > reach
        {
            .cascadeEye       = eye
            .cascadeEyePlaced = true
        }
        else if distance > allowance
        {
            .cascadeEye = eye - offset * (allowance / distance)
        }
    }

    // Returns the texels a world unit of a cascade needs at most: no receiver the cascade shadows
    // is nearer the eye than its light-space box, the window `radius` around `low.xy` from depth
    // `low.z` to `high.z`, nor than `nearest`, where the previous cascades hand it their receivers.
    // A finer texel than the pixels the screen gives a unit there shows nothing a caster's level
    // could change, however tightly the cascade fits a small scene.
    func cascadeTexelLimit(grid: *const LightGrid, eye, low, high: Vector3, radius, nearest: f32)->f32
    {
        let dx       = Math.max(Math.abs(eye.x - low.x) - radius, 0)
        let dy       = Math.max(Math.abs(eye.y - low.y) - radius, 0)
        let dz       = Math.max(Math.max(low.z - eye.z, eye.z - high.z), 0)
        let distance = Math.max(Math.max(Math.sqrt(dx * dx + dy * dy + dz * dz), nearest), grid.view.nearPlane)
        return cast(f32, grid.view.height) / (2 * grid.spread(distance) * Math.max(grid.tanY, 1e-6))
    }

    // Plans the cascades of the directional light `light`, `slot` among the directional lights.
    mtd planCascades(grid: *LightGrid, settings: ShadowSettings, casters: Bounds, slot, light: u32, cameraEye: Vector3, cascades: u32, near, far, slope: f32)
    {
        let isSized   = grid.gpuLights[light].axisX.w != 0
        let direction = vector3Of(grid.gpuLights[light].direction)
        let up        = Math.abs(direction.y) < 0.99 ? Vector3{0, 1, 0} : Vector3{1, 0, 0}
        let rotation  = Matrix4x4.createLookAt({}, direction, up)
        let first     = cast(u32, grid.shadowViews.count)

        // The scene bounds in light space give each cascade a depth interval independent of the
        // camera, and give the distant cascade a tighter fit when it can cover the entire scene.
        let scene       = casters.transformed(rotation)
        let sceneCenter = scene.center()
        let sceneSize   = scene.size()
        let sceneReach  = Math.max(Math.max(sceneSize.x, sceneSize.y) * 0.5, 0.001)
        let eye         = rotation.transformPoint(cameraEye)
        let anchor      = rotation.transformPoint(.cascadeEye)
        let toWorld     = grid.view.view.inverted()
        let axis        = rotation.transformDirection(toWorld.transformDirection({0, 0, -1}))

        var count       = 0_u32
        var start       = near
        var coveredNear = near
        for cascade in cascades
        {
            let t     = cast(f32, cascade + 1) / cascades
            let split = cascadeSplit(near, far, t, grid.orthographic ? 0 : settings.cascadeSplit)
            let tile  = .allocator.allocate(settings.cascadeSize)
            if tile.size == 0
            {
                break
            }

            // Use the practical split's bounding sphere as the footprint budget. The transition
            // itself is evaluated in light space, inside the filter guard.
            let last = cascade + 1 == cascades

            // The final window must cover a far frustum corner in every orientation.
            // Every slice of an orthographic view is as wide, so each window encloses its own.
            let halfSlice = (split - coveredNear) * 0.5
            let reach     = grid.orthographic ? Math.sqrt(slope + halfSlice * halfSlice) :
                            last ? split * Math.sqrt(1 + slope) : sliceReach(coveredNear, split, slope)
            let guard       = guardBand(settings, tile.size, isSized, true)
            let coversScene = sceneReach <= reach
            let radius      = Math.ceil(Math.min(reach, sceneReach) * 16) / 16 * tile.size / (tile.size - 2 * guard)
            let texel       = 2 * radius / tile.size

            // The final window follows the eye to cover the far corners. Local windows share
            // the steadier anchor and keep their overlap on the same receivers.
            let middle     = grid.orthographic ? eye + axis * (coveredNear + halfSlice) : last ? eye : anchor
            let center     = coversScene ? sceneCenter : middle
            let offset     = Vector3{-Math.round(center.x / texel) * texel, -Math.round(center.y / texel) * texel, 0}
            let view       = rotation.multiplied(Matrix4x4.createTranslation(offset))
            let margin     = Math.max(0.01, texel * (Math.abs(settings.normalOffset) + 1))
            let projection = Matrix4x4.createOrthographic(-radius, radius, -radius, radius, -scene.max.z - margin, -scene.min.z + margin)
            let blendStart = Math.lerp(split, start, 0.125)
            .addView(grid, settings, view.multiplied(projection), tile, texel, false, depthToDistance(projection, false), coversScene or last ? 0 : guard)
            .views[.viewCount - 1].texelLimit = cascadeTexelLimit(grid, eye, {-offset.x, -offset.y, scene.min.z - margin}, {-offset.x, -offset.y, scene.max.z + margin}, radius, coveredNear)
            grid.header.splits[slot][cascade] = coversScene ? far : split
            count += 1

            // Farther receivers already have coverage in this tile.
            if coversScene
            {
                break
            }

            coveredNear = blendStart
            start       = split
        }

        if count
        {
            grid.gpuLights[light].shadow    = first
            grid.gpuLights[light].shadows.x |= count
            grid.header.directional[slot].y = first
            grid.header.directional[slot].z = count
            let end                         = grid.header.splits[slot][count - 1]
            grid.header.cascadeFade[slot]    = far < grid.view.farPlane ? Math.lerp(end, near, 0.15) : 0
        }
    }

    // Measures the overlap of a local light's projected sphere with one axis of the viewport.
    func localCoverageAxis(center, depth, radius, tangent, shift, near, far: f32, orthographic: bool)->f32
    {
        var low  = center - radius
        var high = center + radius
        if not orthographic
        {
            if depth - radius >= near
            {
                // In the plane of this axis and depth, the two view rays tangent to the circle
                // give the projection's extremes. This also accounts for off-axis perspective.
                let base   = (depth - radius) * (depth + radius)
                let middle = center * depth / base
                let half   = radius * Math.sqrt(base + center * center) / base
                low  = middle - half
                high = middle + half
            }
            else
            {
                // Across the near plane, project the depth-clipped box around the sphere.
                // Its interval stays conservative even when the light wraps around the eye.
                let end = Math.min(depth + radius, far)
                low  /= low < 0 ? near : end
                high /= high > 0 ? near : end
            }
        }

        return Math.clamp(high / tangent - shift, -1.0, 1.0) - Math.clamp(low / tangent - shift, -1.0, 1.0)
    }

    // Gives views to local lights, the most important first.
    mtd planLocalLights(grid: *LightGrid, settings: ShadowSettings)
    {
        // A challenger must lead by more than this margin before it can displace an
        // admitted light. Larger changes in visible contribution still take effect immediately.
        const RetentionWeight = 1.125_f64
        if .localLightWorld != grid.lightWorld
        {
            .admittedLocals.clear()
            .heldLocals.clear()
            .localLightWorld = grid.lightWorld
        }

        .requests.clear()
        .requests.reserve(grid.bounds.count)
        let height   = cast(f32, grid.view.height)
        let near     = grid.view.nearPlane
        let far      = grid.view.farPlane
        let centered = grid.shift.isZero()
        for bound, index in grid.bounds where bound.visible and (centered or bound.onScreen)
        {
            let c = bound.center
            if centered
            {
                let wideX = grid.orthographic ? bound.radius : bound.radius * Math.sqrt(1 + grid.tanX * grid.tanX)
                let wideY = grid.orthographic ? bound.radius : bound.radius * Math.sqrt(1 + grid.tanY * grid.tanY)
                let depth = grid.spread(c.z)
                if Math.abs(c.x) > depth * grid.tanX + wideX or Math.abs(c.y) > depth * grid.tanY + wideY
                {
                    continue
                }
            }

            let widthOnScreen  = localCoverageAxis(c.x, c.z, bound.radius, grid.tanX, grid.shift.x, near, far, grid.orthographic)
            let heightOnScreen = localCoverageAxis(c.y, c.z, bound.radius, grid.tanY, grid.shift.y, near, far, grid.orthographic)
            let intensity      = grid.locals[index].peakIntensity()
            let importance     = cast(f64, intensity) * widthOnScreen * heightOnScreen
            let weight         = .admittedLocals.contains(grid.localIds[index]) ? RetentionWeight : 1

            // Keep tile resolution tied to the unclipped footprint so a lamp keeps the same
            // shadow texel density as its influence enters or leaves the edge of the view.
            let distance = c.length()
            let pixels   = grid.orthographic ? bound.radius / grid.tanY * height :
                           distance > bound.radius ? bound.radius / distance / grid.tanY * height : height * 4
            .requests.add(ShadowRequest{cast(u32, index), pixels, importance * weight})
        }

        .admittedLocals.clear()
        .requests.sort(func(a, b: ShadowRequest)->s32 => a.importance > b.importance ? -1 :
                       a.importance < b.importance ? 1 : a.bound <=> b.bound)

        // Every requesting light gets tiles; the budget only bounds the views drawn in the frame, once
        // the atlas keeps what it drew.
        .planLocalTiles(grid, settings)
        var budget = settings.localViews
        var drawn  = 0_u32
        for ref plan in .localPlans where plan.size
        {
            let record = grid.locals[plan.bound]
            let first  = cast(u32, grid.shadowViews.count)
            let views  = Math.countOnes(plan.faces)
            let asked  = .planLocalViews(grid, settings, record, plan, budget, .retainsStaticWorld and not drawn)
            if asked == NotPlanned
            {
                continue
            }

            if plan.light != 0
            {
                discard .admittedLocals.add(plan.light)
            }

            let light = grid.localLights[plan.bound]
            grid.gpuLights[light].shadow    = first
            grid.gpuLights[light].shadows.x |= views
            if record.kind != .Spot
            {
                grid.gpuLights[light].shadows.y = plan.faces
            }

            drawn  += asked
            budget -= Math.min(budget, asked)
        }

        .keepHiddenLocals()
    }

    // Gives a tile size to each request, and its tiles in the atlas: those it had while they fit.
    //
    // A light keeps the size and the reach it was drawn with through small changes of its footprint
    // and of the exposure, so that the camera alone does not draw its shadow again.
    mtd planLocalTiles(grid: *const LightGrid, settings: ShadowSettings)
    {
        let least = Math.max(settings.localMinSize, 1)
        var total = 0_u64
        .localPlans.clear()
        for request in .requests
        {
            let record = grid.locals[request.bound]
            let faces  = record.kind == .Spot ? 1_u32 : litFaces(record)
            let pixels = record.kind == .Spot ? request.pixels : request.pixels * 0.5
            let most   = record.kind == .Spot ? settings.localMaxSize : settings.localMaxSize / 2

            // A tile about as large as the light's footprint on screen, a power of two in range.
            var size = least
            while size < most and cast(f32, size) < pixels
            {
                size *= 2
            }

            var plan = LocalShadow{light: grid.localIds[request.bound], bound: request.bound, faces: faces, size: size, wanted: size, reach: record.reach(grid.cutoff)}
            if let held = .heldLocals.tryFind(plan.light) where plan.light != 0 and held.value.faces == faces
            {
                let last  = held.value.size
                let grows = size > last and pixels > cast(f32, last) * 1.25
                let drops = size < last and (pixels * 2.5 < cast(f32, last) or last > settings.localMaxSize)
                plan.size   = drops ? size : last
                plan.wanted = grows or drops ? size : last
                plan.tiles  = held.value.tiles
                plan.held   = plan.size == last
                plan.reach  = plan.reach <= held.value.reach and held.value.reach <= plan.reach * 2 ? held.value.reach : plan.reach * 1.25
            }

            total += plan.texels()
            .localPlans.add(plan)
        }

        // The least important lights give up resolution first, then their shadow once every tile is
        // the smallest. What is left goes to those that want more, the most important first.
        let room = .allocator.freeTexels()
        while total > room
        {
            var shrinks = false
            for place in .localPlans.count
            {
                let plan = ref .localPlans[.localPlans.count - 1 - place]
                if total > room and plan.size > least
                {
                    total     -= plan.texels()
                    plan.size /= 2
                    plan.held = false
                    total     += plan.texels()
                    shrinks   = true
                }
            }

            if not shrinks
            {
                total -= .localPlans.back().texels()
                .localPlans.removeBack()
            }
        }

        for ref plan in .localPlans
        {
            while plan.size < plan.wanted and total + plan.texels() * 3 <= room
            {
                total     += plan.texels() * 3
                plan.size *= 2
                plan.held = false
            }
        }

        // The tiles that stay, then the others, the largest first. When the free squares are too
        // scattered, every light takes new ones.
        var fits = true
        for ref plan in .localPlans where plan.held
        {
            for index in Math.countOnes(plan.faces)
            {
                fits = .allocator.reserve(plan.tiles[index]) and fits
            }
        }

        if not fits or not .placeLocals()
        {
            .allocator.reset(.atlasSize)
            for index in .viewCount
            {
                discard .allocator.reserve(.views[index].tile)
            }

            for ref plan in .localPlans
            {
                plan.held = false
            }

            discard .placeLocals()
        }
    }

    // Allocates the tiles of the plans that hold none, the largest first, and reports whether every
    // one found its size. One that does not takes smaller tiles, or none.
    mtd placeLocals()->bool
    {
        var result = true
        var order: Array!{u64}
        for plan, index in .localPlans where not plan.held
        {
            order.add((cast(u64, Swag.U32.Max - plan.size) << 32) | index)
        }

        order.sort()
        for entry in order
        {
            let plan  = ref .localPlans[entry & Swag.U32.Max]
            let views = Math.countOnes(plan.faces)
            while plan.size and .allocator.capacity(plan.size, views) < views
            {
                plan.size /= 2
                result    = false
            }

            for index in views where plan.size
            {
                plan.tiles[index] = .allocator.allocate(plan.size)
            }
        }

        return result
    }

    // Remembers the tiles of the frame's lights, and those of the lights out of view that nothing
    // took: their shadows serve again when the camera turns back.
    mtd keepHiddenLocals()
    {
        var hidden: Array!{LocalShadow}
        for _, plan in .heldLocals
        {
            hidden.add(plan)
        }

        .heldLocals.clear()
        for plan in .localPlans where plan.size and plan.light
        {
            .heldLocals.add(plan.light, plan)
        }

        for plan in hidden where not .heldLocals.contains(plan.light)
        {
            var fits = true
            for index in Math.countOnes(plan.faces)
            {
                fits = .allocator.reserve(plan.tiles[index]) and fits
            }

            if fits
            {
                .heldLocals.add(plan.light, plan)
            }
        }

        for index in .viewCount until .views.count
        {
            let view = ref .views[index]
            view.drawn = view.drawn and view.light and .heldLocals.contains(view.light)
        }
    }

    // Returned by [[findDrawn]] for a view that no tile holds.
    const NotDrawn = Swag.U64.Max

    // Returned by [[planLocalViews]] for a light that gets no view.
    const NotPlanned = Swag.U32.Max

    // Adds a view for each tile of `plan`: the spot's, one bit in its faces, or its cube faces.
    // Returns how many of them the frame must draw, or `NotPlanned`, without adding any, when they
    // are more than `budget`, unless `forced`.
    mtd planLocalViews(grid: *LightGrid, settings: ShadowSettings, light: RenderLight, plan: *const LocalShadow, budget: u32, forced: bool)->u32
    {
        let views = Math.countOnes(plan.faces)
        let side  = plan.size
        let reach = plan.reach

        // Exposure and intensity extend the light's reach. They must not move
        // the near plane through a shade or a wall next to the bulb.
        let near = Math.min(0.01, reach * 0.5)

        // Reserve the filter footprint in texels, not a fixed angular margin.
        // Punctual lights never need the much wider soft-shadow search.
        let guard   = guardBand(settings, side, light.shadowRadius() > 0)
        let tanHalf = side / (side - 2 * guard)
        var projections: [6] Matrix4x4
        var texel      = 2 * tanHalf / side
        var toDistance: Vector2
        if light.kind == .Spot
        {
            let cosOuter   = Math.clamp(-light.spotOffset / light.spotScale, 0.001, 1)
            let cone       = Math.sqrt(Math.max(1 - cosOuter * cosOuter, 1e-6)) / cosOuter
            let fov        = 2 * Math.atan(cone * tanHalf)
            let up         = Math.abs(light.direction.y) < 0.99 ? Vector3{0, 1, 0} : Vector3{1, 0, 0}
            let view       = Matrix4x4.createLookAt(light.position, light.position + light.direction, up)
            let projection = Matrix4x4.createPerspective(fov, 1, near, reach)
            projections[0] = view.multiplied(projection)
            texel          = 2 * cone * tanHalf / side
            toDistance     = depthToDistance(projection, true)
        }
        else
        {
            // The faces in the order +X, -X, +Y, -Y, +Z, -Z, around the center of the light.
            let directions: [6] Vector3 = [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}]
            let ups:        [6] Vector3 = [{0, 1, 0}, {0, 1, 0}, {0, 0, 1}, {0, 0, 1}, {0, 1, 0}, {0, 1, 0}]
            let projection              = Matrix4x4.createPerspective(2 * Math.atan(tanHalf), 1, near, reach)
            toDistance                  = depthToDistance(projection, true)
            var tile                    = 0
            for face in 6 where plan.faces & (1 << face)
            {
                let view = Matrix4x4.createLookAt(light.position, light.position + directions[face], ups[face])
                projections[tile] = view.multiplied(projection)
                tile += 1
            }
        }

        var result = 0_u32
        for index in views where .findDrawn(projections[index], plan.tiles[index]) == NotDrawn
        {
            result += 1
        }

        if result > budget and not forced
        {
            return NotPlanned
        }

        for index in views
        {
            .addView(grid, settings, projections[index], plan.tiles[index], texel, true, toDistance, light: plan.light, face: cast(u32, index))
        }

        return result
    }

    // Returns the place of the view that an earlier frame drew into `tile` with `viewProjection`,
    // among those that the frame has not taken, or `NotDrawn`.
    mtd const findDrawn(viewProjection: Matrix4x4, tile: AtlasTile)->u64
    {
        for index in .viewCount until .views.count
        {
            let view = ref .views[index]
            if view.drawn and view.tile.x == tile.x and view.tile.y == tile.y and view.tile.size == tile.size and view.viewProjection.m == viewProjection.m
            {
                return index
            }
        }

        return NotDrawn
    }
}
