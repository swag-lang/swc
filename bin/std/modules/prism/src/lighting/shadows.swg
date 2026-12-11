#global public

using Core, Core.Math

// How a [[Prism.Renderer]] draws the shadows of its lights.
//
// Every shadow is drawn into one square depth atlas, within a fixed budget. Each directional light
// gets `cascadeCount` cascades of `cascadeSize` texels. Point and spot lights then get tiles by
// how much of the screen they may light, the largest first, from `localMaxSize` down to
// `localMinSize` texels, until `localViews` views are drawn or the atlas is full; a point light
// takes six views, one per cube face. Lights left out are unshadowed this frame.
struct ShadowSettings
{
    public
    {
        enabled:         bool = true      // Whether lights cast shadows.
        atlasSize:       u32 = 4096       // Side of the depth atlas in texels, a power of two.
        cascadeCount:    u32 = 4          // Cascades of each directional light, from one to four.
        cascadeSize:     u32 = 1024       // Side of each cascade in texels, a power of two.
        cascadeDistance: f32              // View depth the cascades cover; zero covers the whole view.
        cascadeSplit:    f32 = 0.8        // Blend of logarithmic, at one, and uniform, at zero, cascade depths.
        localViews:      u32 = 48         // Most views drawn for point and spot lights in a frame.
        localMaxSize:    u32 = 1024       // Largest tile of a point or spot light view, a power of two.
        localMinSize:    u32 = 128        // Smallest tile of a point or spot light view, a power of two.
        depthBias:       f32 = 1          // Constant depth bias of shadow casters, in depth steps.
        slopeBias:       f32 = 2          // Slope-scaled depth bias of shadow casters.
        normalOffset:    f32 = 1.5        // Distance receivers move along their normal, in shadow texels.
        filterRadius:    f32 = 1          // Spacing of the filter taps, in shadow texels.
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
}

// One view drawn into the shadow atlas: a cascade, a spot light, or a face of a point light.
internal struct ShadowView
{
    viewProjection: Matrix4x4         // World to the clip space of the view, for row vectors.
    planes:         CullPlanes
    tile:           AtlasTile
    items:          Array!{DrawItem}  // Casters kept by culling, kept between frames.
    keys:           Array!{u64}       // Draw keys of the casters the renderer draws, sorted by pipeline and material.
}

// One point or spot light asking for shadow views.
internal struct ShadowRequest
{
    bound:      u32     // Index of the light among the local lights of the grid.
    importance: f32     // Pixels of the screen its sphere may cover.
}

// Plans, culls and owns the shadow views of a frame and the atlas they are drawn into.
//
// [[ShadowMaps.plan]] gives views to the lights of a built [[Prism.LightGrid]] and writes them into
// it, so the shaders find each light's views. Directional lights get stable cascades: each covers
// a slice of the view by a sphere whose radius depends only on the shape of the frustum, so it
// does not change as the camera turns, and its center moves by whole texels, so the shadow does
// not swim as the camera moves. Its depth range reaches back to the scene's casters. Point and
// spot lights get perspective views by importance. [[ShadowMaps.cull]] then culls the world
// against every view with the frustum culling of the main view, as parallel jobs.
#[Swag.NoCopy]
internal struct ShadowMaps
{
    atlas:     TextureHandle
    atlasSize: u32
    allocator: ShadowAtlas
    views:     Array!{ShadowView}      // Views of the frame, then views kept for their storage.
    viewCount: u64
    requests:  Array!{ShadowRequest}
    jobs:      Threading.TaskGraph
}

internal impl ShadowMaps
{
    // Views culled per job, and the instance slots below which every view is culled on the
    // calling thread.
    const ParallelSlots = 32768_u64

    mtd opDrop()
    {
        Swag.assert(not .atlas.isValid(), "release the shadow maps before dropping them")
    }

    // Destroys the atlas.
    mtd release(device: IDevice)
    {
        device.destroyTexture(.atlas)
        .atlas     = {}
        .atlasSize = 0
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
        .atlas     = try device.createTexture({width: size, height: size, format: .Depth32Float, mipmaps: false, renderable: true}, [])
        .atlasSize = size
    }

    // Gives shadow views to the lights of `grid`, built from `world`, within the budget of
    // `settings`, and writes them into the grid. `casters` bounds every shadow caster.
    mtd plan(grid: *LightGrid, settings: ShadowSettings, casters: Bounds)
    {
        .viewCount = 0
        .allocator.reset(.atlasSize)
        grid.shadowAtlas        = .atlas
        grid.header.shadowAtlas = {1.0 / .atlasSize, cast(f32, .atlasSize), settings.filterRadius, 0}

        for light, slot in grid.directional
        {
            .planCascades(grid, settings, casters, cast(u32, slot), light)
        }

        .planLocalLights(grid, settings)
    }

    // Culls `world` against every planned view.
    mtd cull(world: *const RenderWorld)
    {
        let slots = world.slotCount()
        if slots * .viewCount < ParallelSlots
        {
            for index in .viewCount
            {
                let view = ref .views[index]
                view.items.clear()
                world.cull(view.planes, 0, slots, ref view.items)
            }

            return
        }

        let maps = me
        .jobs.reset()
        for index in .viewCount
        {
            discard .jobs.add(func|maps, world, slots, index|(_)
            {
                let view = ref maps.views[index]
                view.items.clear()
                world.cull(view.planes, 0, slots, ref view.items)
            })
        }

        assume .jobs.run()
    }
}

private impl ShadowMaps
{
    // Adds a view drawn into `tile` with `viewProjection`, and its record in `grid`. `texelSize`
    // is the world size of a texel, at distance one for a perspective view.
    mtd addView(grid: *LightGrid, settings: ShadowSettings, viewProjection: Matrix4x4, tile: AtlasTile, texelSize: f32, perspective: bool)
    {
        if .views.count == .viewCount
        {
            .views.add({})
        }

        with let view = ref .views[.viewCount]
        {
            .viewProjection = viewProjection
            .planes         = CullPlanes.from(viewProjection)
            .tile           = tile
        }

        .viewCount += 1

        // Clip space to the tile: X and Y to its texture coordinates, depth to zero to one.
        let size  = cast(f32, .atlasSize)
        let scale = Vector2{tile.size / size, tile.size / size}
        let start = Vector2{tile.x / size, tile.y / size}
        var toTile = Matrix4x4.createIdentity()
        toTile.m[0, 0] = 0.5 * scale.x
        toTile.m[1, 1] = 0.5 * scale.y
        toTile.m[2, 2] = 0.5
        toTile.m[3, 0] = 0.5 * scale.x + start.x
        toTile.m[3, 1] = 0.5 * scale.y + start.y
        toTile.m[3, 2] = 0.5
        let toAtlas = viewProjection.multiplied(toTile)

        // The shader builds the matrix from columns, which are the rows of a row-vector matrix.
        var record: GpuShadowView
        for row in 4
        {
            for column in 4
            {
                record.words[row * 4 + column] = LightGrid.bits(toAtlas.m[row, column])
            }
        }

        record.words[16] = LightGrid.bits(start.x)
        record.words[17] = LightGrid.bits(start.y)
        record.words[18] = LightGrid.bits(start.x + scale.x)
        record.words[19] = LightGrid.bits(start.y + scale.y)
        record.words[20] = LightGrid.bits(texelSize)
        record.words[21] = LightGrid.bits(perspective ? 1 : 0)
        record.words[22] = LightGrid.bits(settings.normalOffset)
        grid.shadowViews.add(record)
    }

    // Plans the cascades of the directional light `light`, `slot` among the directional lights.
    mtd planCascades(grid: *LightGrid, settings: ShadowSettings, casters: Bounds, slot, light: u32)
    {
        if casters.isEmpty() or settings.cascadeCount == 0
        {
            return
        }

        let cascades  = Math.min(settings.cascadeCount, 4)
        let near      = grid.view.nearPlane
        let far       = settings.cascadeDistance > near ? Math.min(settings.cascadeDistance, grid.view.farPlane) : grid.view.farPlane
        let toWorld   = grid.view.view.inverted()
        let slope     = grid.tanX * grid.tanX + grid.tanY * grid.tanY
        let words     = grid.gpuLights[light].words
        let direction = Vector3{cast #bit (f32, words[4]), cast #bit (f32, words[5]), cast #bit (f32, words[6])}
        let up        = Math.abs(direction.y) < 0.99 ? Vector3{0, 1, 0} : Vector3{1, 0, 0}
        let rotation  = Matrix4x4.createLookAt({}, direction, up)
        let unrotate  = rotation.inverted()
        let first     = cast(u32, grid.shadowViews.count)

        var count = 0_u32
        var start = near
        for cascade in cascades
        {
            // Practical split: a blend of the logarithmic and the uniform split depths.
            let t      = cast(f32, cascade + 1) / cascades
            let split  = Math.lerp(near + (far - near) * t, near * Math.pow(far / near, t), settings.cascadeSplit)
            let tile   = .allocator.allocate(settings.cascadeSize)
            if tile.size == 0
            {
                break
            }

            // The sphere around the slice of the frustum from `start` to `split`, centered on the
            // view axis where it is smallest, its radius rounded up so it never changes by a hair.
            let along  = Math.clamp((start + split) * (1 + slope) * 0.5, start, split)
            let reach  = Math.max(Math.sqrt(split * split * slope + (split - along) * (split - along)),
                                  Math.sqrt(start * start * slope + (along - start) * (along - start)))
            let radius = Math.ceil(reach * 16) / 16
            let texel  = 2 * radius / tile.size

            // Snap the center to whole texels across the light, so the texels stay on the world.
            var center = rotation.transformPoint(toWorld.transformPoint({0, 0, -along}))
            center.x = Math.floor(center.x / texel) * texel
            center.y = Math.floor(center.y / texel) * texel
            let origin = unrotate.transformPoint(center)

            // Depth reaches back to every caster between the light and the sphere.
            let view   = Matrix4x4.createLookAt(origin, origin + direction, up)
            var toward = -radius
            for corner in 8
            {
                let point = Vector3{corner & 1 ? casters.max.x : casters.min.x,
                                    corner & 2 ? casters.max.y : casters.min.y,
                                    corner & 4 ? casters.max.z : casters.min.z}
                toward = Math.min(toward, -view.transformPoint(point).z)
            }

            let projection = Matrix4x4.createOrthographic(-radius, radius, -radius, radius, toward, radius)
            .addView(grid, settings, view.multiplied(projection), tile, texel, false)
            grid.header.cascadeSplits[slot * 4 + cascade] = split
            count += 1
            start = split
        }

        if count
        {
            grid.gpuLights[light].words[11] = first
            grid.gpuLights[light].words[14] = count
            grid.header.directional[slot * 4 + 1] = first
            grid.header.directional[slot * 4 + 2] = count
        }
    }

    // Gives views to point and spot lights, the most important first, within the budget.
    mtd planLocalLights(grid: *LightGrid, settings: ShadowSettings)
    {
        .requests.clear()
        let height = cast(f32, grid.view.height)
        for bound, index in grid.bounds where bound.visible
        {
            // Outside the view, the light shows nothing its shadows could change.
            let c     = bound.center
            let wideX = bound.radius * Math.sqrt(1 + grid.tanX * grid.tanX)
            let wideY = bound.radius * Math.sqrt(1 + grid.tanY * grid.tanY)
            if Math.abs(c.x) > c.z * grid.tanX + wideX or Math.abs(c.y) > c.z * grid.tanY + wideY
            {
                continue
            }

            // The pixels its sphere spans, the whole screen once the camera is inside it.
            let distance = c.length()
            let pixels   = distance > bound.radius ? bound.radius / distance / grid.tanY * height : height * 4
            .requests.add(ShadowRequest{cast(u32, index), pixels})
        }

        .requests.sort(func(a, b: ShadowRequest)->s32 => a.importance > b.importance ? -1 : a.importance < b.importance ? 1 : 0)

        var budget = settings.localViews
        for request in .requests
        {
            let record = grid.locals[request.bound]
            let views  = record.kind == .Point ? 6_u32 : 1_u32
            if views > budget
            {
                continue
            }

            // A tile about as large as the light's footprint on screen, a power of two in range.
            var size = Math.max(settings.localMinSize, 1)
            while size < settings.localMaxSize and cast(f32, size) < request.importance
            {
                size *= 2
            }

            if views == 6
            {
                size = Math.max(size / 2, settings.localMinSize)
            }

            let first = cast(u32, grid.shadowViews.count)
            if not .planLocalViews(grid, settings, record, size, views)
            {
                continue
            }

            let light = grid.localLights[request.bound]
            grid.gpuLights[light].words[11] = first
            grid.gpuLights[light].words[14] = views
            budget -= views
        }
    }

    // Allocates `views` tiles of `size` texels, smaller when they do not fit, and adds the views
    // of `light`. Returns whether the light got all of them.
    mtd planLocalViews(grid: *LightGrid, settings: ShadowSettings, light: RenderLight, size: u32, views: u32)->bool
    {
        var tiles: [6] AtlasTile
        var side = size
        for index in views
        {
            tiles[index] = .allocator.allocate(side)
            while tiles[index].size == 0 and side > settings.localMinSize
            {
                side /= 2
                tiles[index] = .allocator.allocate(side)
            }

            if tiles[index].size == 0
            {
                return false
            }
        }

        let reach = light.reach(grid.cutoff)
        let near  = Math.max(reach * 0.002, 0.01)
        if light.kind == .Spot
        {
            let cosOuter = Math.clamp(-light.spotOffset / light.spotScale, 0.05, 1)
            let fov      = Math.min(2 * Math.acos(cosOuter) + 0.02, 3)
            let up       = Math.abs(light.direction.y) < 0.99 ? Vector3{0, 1, 0} : Vector3{1, 0, 0}
            let view     = Matrix4x4.createLookAt(light.position, light.position + light.direction, up)
            let tile     = tiles[0]
            .addView(grid, settings, view.multiplied(Matrix4x4.createPerspective(fov, 1, near, reach)), tile, 2 * Math.tan(fov / 2) / tile.size, true)
            return true
        }

        // Cube faces in the order +X, -X, +Y, -Y, +Z, -Z.
        let directions: [6] Vector3 = [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}]
        let ups: [6] Vector3        = [{0, 1, 0}, {0, 1, 0}, {0, 0, 1}, {0, 0, 1}, {0, 1, 0}, {0, 1, 0}]
        let projection = Matrix4x4.createPerspective(Math.ConstF32.Pi / 2, 1, near, reach)
        for face in 6
        {
            let view = Matrix4x4.createLookAt(light.position, light.position + directions[face], ups[face])
            .addView(grid, settings, view.multiplied(projection), tiles[face], 2 / cast(f32, tiles[face].size), true)
        }

        return true
    }
}
