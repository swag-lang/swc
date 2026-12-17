#global internal

using Core, Core.Math

// Counters of the virtual shadow maps of a [[Prism.Renderer]] for its last frame.
//
// [[Prism.VirtualShadowSettings]] describes the pages these counters count.
public struct VirtualShadowStats
{
    public
    {
        lights:      u32     // Directional lights shadowed through a virtual shadow map.
        poolPages:   u32     // Physical pages of the pool.
        resident:    u32     // Pages of the pool that hold a drawn page.
        requested:   u32     // Pages the marks of an earlier frame asked for.
        cached:      u32     // Of them, those drawn by an earlier frame and still valid.
        drawn:       u32     // Pages the frame drew.
        waiting:     u32     // Pages asked for and not drawn: past the frame's budget or without room in the pool.
        invalidated: u32     // Drawn pages a moving, added or removed instance made stale.
        evicted:     u32     // Drawn pages whose room went to a page asked for more recently.
        primed:      u32     // Lights whose pages served the frame's opaque surfaces in place of their cascades.
    }
}

// One page of a clipmap level window, in pages of the level from the light-space origin.
struct VirtualWindow
{
    x: s32
    y: s32
}

// A page of the physical pool and the virtual page it holds.
struct VirtualPage
{
    light: u32 = VirtualShadowMaps.NoLight     // Slot of the light whose page it holds, `NoLight` when free.
    level: u32
    x:     s32
    y:     s32
    drawn: bool     // Whether its depths are those of its virtual page.
    used:  u64      // Serial of the last frame that asked for it.
}

// The virtual shadow map of one directional light.
struct VirtualLight
{
    active:     bool
    generation: u64           // Changes when the pages of the light no longer mean what earlier marks asked for.
    direction:  Vector3       // Unit direction the light travels.
    radius:     f32           // Shadow radius: the tangent of the angular radius of the sun.
    rotation:   Matrix4x4     // World to light space, the light looking down its minus Z axis.
    depthNear:  f32           // Light-space depth range of the drawn pages, kept while the casters fit in it.
    depthFar:   f32
    exponent:   s32     // Level zero has texels of 2^exponent meters.
    levels:     u32
    primed:     bool     // Whether the light's pages serve the current frame without its cascades.
    windows:    [VirtualShadowMaps.MaxLevels] VirtualWindow
    drawnPages: [VirtualShadowMaps.MaxLevels] u32
    entries:    Array!{u32}     // Per level and page of the window modulo its size: one plus the physical page, `Drawn` once drawn; zero for none.
}

// What one directional light brings to the virtual shadow maps of a frame.
// A page a frame asks for that has no physical page yet.
struct VirtualMiss
{
    slot:  u32
    level: u32
    x:     s32
    y:     s32
}

struct VirtualLightInput
{
    slot:      u32         // Position among the directional lights of the light grid.
    direction: Vector3     // Unit direction the light travels.
    casters:   Bounds      // Bounds of every shadow caster.
    radius:    f32         // Shadow radius: the tangent of the angular radius of the sun.
}

// The camera of a frame, as the virtual shadow maps place their levels.
struct VirtualCamera
{
    eye:        Vector3
    forward:    Vector3
    pixelScale: f32     // Size of a pixel per meter of distance from the eye.
    nearPlane:  f32
    farPlane:   f32
}

// What a streamed primitive held on the GPU when the virtual shadow maps last looked at it.
struct VirtualGeometry
{
    resident:   u32     // Finest resident level of detail.
    indexCount: u32
    clusters:   u64     // Residency count of its cluster hierarchy.
}

// The windows the light data of a frame gives the marking pass, which decodes its marks.
struct VirtualMarkSnapshot
{
    serial:      u64
    eye:         Vector3
    forward:     Vector3
    generations: [VirtualShadowMaps.MaxLights] u64
    levels:      [VirtualShadowMaps.MaxLights] u32
    windows:     [VirtualShadowMaps.MaxLights] [VirtualShadowMaps.MaxLevels] VirtualWindow
}

// Where one frame marks its pages, and the copy the CPU reads once the frame is complete.
struct VirtualMarkSlot
{
    buffer:    BufferHandle
    readback:  BufferHandle
    entry:     Descriptor
    ticket:    SubmitTicket
    published: bool
    pending:   bool     // Captured by a frame not submitted yet.
    snapshot:  VirtualMarkSnapshot
}

// The virtual shadow maps of the directional lights of a renderer ([[Prism.VirtualShadowSettings]]).
//
// Each frame, [[VirtualShadowMaps.update]] places the clipmap levels of each light around the
// camera, frees the pages that left their window, invalidates the pages the instances changed
// since the frame before touch, and those of the instances whose streamed levels of detail or
// clusters came or left, then takes the pages the newest complete marks asked for:
// a page drawn and valid is cached, any other one takes a physical page, a free one or the one
// asked for the longest ago, and is drawn, at most `pagesPerFrame` of them, from the coarsest
// level. The shadow maps of the frame draw each page as an orthographic view of the casters into
// its tile of the pool ([[ShadowMaps.addPageViews]]), and the light data carries the level
// windows and the page tables the shading and the marking read (shaders/lights.glsl).
//
// The marking pass of a frame ([[VirtualMarkPass]]) reads the opaque depth and sets a bit per
// page the pixels sample, in a buffer it copies to a readback buffer of one of three slots; the
// frames after read it once the GPU completed it.
#[Swag.NoCopy]
struct VirtualShadowMaps
{
    pool:       TextureHandle
    poolEntry:  Descriptor
    poolSize:   u32
    pages:      Array!{VirtualPage}
    free:       Array!{u32}
    lights:     [MaxLights] VirtualLight
    serial:     u64
    stats:      VirtualShadowStats
    draws:      Array!{u32}             // Physical pages the frame draws, coarsest level first.
    requests:   Array!{u32}             // Physical pages the frame asked for and has to draw.
    victims:    Array!{u32}             // Physical pages that may be evicted, the least recently asked first.
    misses:     Array!{VirtualMiss}     // Pages the frame asks for without a physical page.
    victimNext: u64

    // The world as the last update saw it.
    cursor:   ChangeCursor
    boxes:    Array!{WorldBox}
    changes:  Array!{u32}
    geometry: Array!{VirtualGeometry}     // Per streamed mesh, what its primitive held on the GPU at the last update.
    streamed: Array!{u32}     // Instances whose streamed geometry changed since then.

    // The marks.
    slots:         [3] VirtualMarkSlot
    marks:         Array!{u32}     // The newest complete marks.
    marksSnapshot: VirtualMarkSnapshot
    hasMarks:      bool
    snapshot:      VirtualMarkSnapshot     // The windows of the current frame.
    markPipeline:  PipelineHandle
    clearPipeline: PipelineHandle
    cut:           bool     // Whether the camera moved too far from that of the newest marks.
    marking:       bool     // Whether the current frame marks the pages it samples.
    pixelScale:    f32      // Size of a pixel per meter of distance, as the last update placed the levels.
    levelBias:     f32      // Level bias of the last update.
    levelBlend:    f32 = LevelBlend     // Share of a level, toward its end, that the shading blends with the next level.

    // The filter pools: the tint of the light-filtering casters of each page, and of the casters
    // behind the nearest, in tiles of `FilterTexels` laid out as the pages of the depth pool.
    filterPool:    TargetHandle
    filterEntry:   Descriptor
    secondPool:    TargetHandle
    secondEntry:   Descriptor
    filterSize:    u32
    filterSampler: u32                  // Sampler table entry the shading reads the tints with.
    tinted:        Array!{u8}           // Per physical page, `TintedFirst` and `TintedSecond` when its tiles of the pools hold a tint.
}

impl VirtualShadowMaps
{
    const MaxLights      = 2_u32
    const MaxLevels      = 16_u32
    const PagesAcross    = 128_u32         // Pages across the window of a level.
    const PageTexels     = 128_u32         // Texels across the tile of a page in the pool.
    const PageBorder     = 8_u32           // Texels of border on each side of a page.
    const PageInterior   = PageTexels - 2 * PageBorder
    const LevelPages     = PagesAcross * PagesAcross
    const MarkBits       = MaxLevels * LevelPages     // Marks of one light.
    const MarkWords      = MaxLights * MarkBits / 32
    const NoLight        = Swag.U32.Max
    const NoSlot         = Swag.U32.Max
    const Drawn          = 0x10000_u32
    const RecordTexels   = 9_u32           // Texels of a light's record before its level windows.
    const SoftTexels     = PageBorder - 2  // Widest soft filter within the border of a page.
    const WideLevels     = 3_u32           // Most coarser levels a wide penumbra is filtered from.
    const LevelBlend     = 0.25            // Default share of a level blended with the next one.
    const TableTexels    = LevelPages / 8  // Texels of a level's page table: two entries per word.

    const MarkSource  = #include("shaders/virtualmark.comp")
    const ClearSource = """
                        #version 450
                        layout(local_size_x = 64) in;
                        PRISM_PUSH_CONSTANTS { uvec4 marks; } prismPush;
                        PRISM_BUFFER(VirtualMarks) { uint words[]; } PRISM_BUFFER_INSTANCE(virtualMarks);
                        void main()
                        {
                            if (gl_GlobalInvocationID.x < prismPush.marks.y)
                                prismBuffer(virtualMarks, prismPush.marks.x).words[gl_GlobalInvocationID.x] = 0u;
                        }
                        """

    mtd opDrop()
    {
        Swag.assert(not .pool.isValid() and not .filterPool.isValid(), "release the virtual shadow maps before dropping them")
    }

    // Returns whether a frame of `settings` of `samples` samples on a device of `features` can
    // shadow its directional lights through virtual shadow maps: its marks read the depth of
    // every sample.
    func supports(settings: ShadowSettings, samples: u32, features: DeviceFeatures)->bool
    {
        return settings.enabled and
               settings.virtual.enabled and
               features.compute and
               features.sampledDepth and
               (samples <= 1 or (features.sampledDepthSamples & samples) != 0)
    }

    // Returns the pages across the pool of `size` texels.
    func poolColumns(size: u32)->u32 => Math.clamp(size, PageTexels, 64 * PageTexels) / PageTexels

    // Creates the pool of `settings` on `device`, again when its size changed, which drops every page.
    mtd prepare(device: IDevice, settings: VirtualShadowSettings) fail
    {
        let columns = poolColumns(settings.poolSize)
        let size    = columns * PageTexels
        if .pool.isValid() and .poolSize == size
        {
            return
        }

        .releasePool(device)
        .pool      = try device.createTexture({width: size, height: size, format: .Depth32Float, mipmaps: false, renderable: true}, [])
        .poolEntry = try device.createTextureDescriptor(.pool)
        .poolSize  = size
        .resetPool(columns * columns)
    }

    // Makes `count` physical pages, every one free, and forgets every light.
    mtd resetPool(count: u32)
    {
        .pages.resize(count)
        .free.clear()
        for index in count
        {
            .pages[index] = {}
            .free.add(count - 1 - index)
        }

        for ref light in .lights
        {
            light.active     = false
            light.generation += 1
            light.entries.clear()
            light.drawnPages = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        }

        .cursor = {}
    }

    // Creates the pipelines of the marking pass and the buffers of its slots.
    mtd prepareMarking(device: IDevice) fail
    {
        if not .markPipeline.isValid()
        {
            var source = String.from("#version 450\n#define PRISM_LIGHTS\n#define PRISM_VIRTUAL_MARKS\n")
            source += """
                      PRISM_PUSH_CONSTANTS
                      {
                          uint lightDataIndex;
                          uint depthIndex;
                          uint samplerIndex;
                          uint marksIndex;
                          uvec4 size;
                          mat4 inverseViewProjection;
                      } prismPush;
                      #define PRISM_PUSH_DECLARED 1

                      """
            source        += LightGrid.glslSource()
            source        += cast(string, MarkSource)
            .markPipeline = try device.createComputePipeline({shaders: {glslCompute: source}, pushConstantBytes: cast(u32, #sizeof(VirtualMarkConstants))})
        }

        if not .clearPipeline.isValid()
        {
            .clearPipeline = try device.createComputePipeline({shaders: {glslCompute: ClearSource}, pushConstantBytes: 16})
        }
    }

    // Destroys the pool, the pipelines and the mark buffers.
    mtd release(device: IDevice)
    {
        .releasePool(device)
        .releaseFilters(device)
        for ref slot in .slots
        {
            device.destroyDescriptor(slot.entry)
            device.destroyBuffer(slot.buffer)
            device.destroyBuffer(slot.readback)
            deref slot = {}
        }

        device.destroyPipeline(.markPipeline)
        device.destroyPipeline(.clearPipeline)
        .markPipeline  = {}
        .clearPipeline = {}
        .hasMarks      = false
        .marks.clear()
    }

    private mtd releasePool(device: IDevice)
    {
        device.destroyDescriptor(.poolEntry)
        device.destroyTexture(.pool)
        .pool      = {}
        .poolEntry = {}
        .poolSize  = 0
        .pages.clear()
        .free.clear()
        for ref light in .lights
        {
            light.active     = false
            light.generation += 1
            light.entries.clear()
        }
    }

    // Takes the newest marks of the slots the GPU completed.
    mtd poll(device: IDevice)
    {
        for ref slot in .slots where slot.ticket.isValid() and device.isComplete(slot.ticket)
        {
            slot.ticket = {}
            if not slot.published or (.hasMarks and slot.snapshot.serial <= .marksSnapshot.serial)
            {
                continue
            }

            let bytes = cast(u64, MarkWords) * #sizeof(u32)
            catch device.invalidateBuffer(slot.readback, 0, bytes)
            {
                continue
            }

            let mapped = catch device.mapBuffer(slot.readback)
            {
                continue
            }

            if mapped.count >= bytes
            {
                .marks.resize(MarkWords)
                Memory.copy(.marks.storage(), mapped.buffer, bytes)
                .marksSnapshot = slot.snapshot
                .hasMarks      = true
            }
        }
    }

    // Returns the slot the current frame can mark into, creating its buffers, or `NoSlot` when
    // every slot is in flight. The slot keeps the windows of the frame until it is submitted
    // ([[VirtualShadowMaps.submitted]]).
    mtd capture(device: IDevice)->u32 fail
    {
        for ref slot, index in .slots where not slot.ticket.isValid() and not slot.pending
        {
            if not slot.buffer.isValid()
            {
                let bytes = cast(u64, MarkWords) * #sizeof(u32)
                slot.buffer   = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage | .CopySource}, [])
                slot.readback = try device.createBuffer(BufferDesc{size: bytes, usage: .CopyDest, memory: .Readback}, [])
                slot.entry    = try device.createBufferDescriptor(slot.buffer, 0, bytes)
            }

            slot.snapshot  = .snapshot
            slot.published = false
            slot.pending   = true
            return cast(u32, index)
        }

        return NoSlot
    }

    // Records `ticket`, the submission that carries the marks of slot `slot`, and whether it ran
    // every pass; `slot` may be `NoSlot`.
    mtd submitted(slot: u32, ticket: SubmitTicket, published: bool)
    {
        if slot != NoSlot
        {
            .slots[slot].ticket    = ticket
            .slots[slot].published = published
            .slots[slot].pending   = false
        }
    }

    // Brings the virtual shadow maps of `lights` up to the camera `camera` and to the instances of
    // `world`, then takes the pages the newest marks asked for, and lists in `draws` those the
    // frame draws. A light absent from `lights` loses its pages. The instances of `streamed`,
    // whose streamed geometry changed, invalidate the pages under them as a moving one does.
    mtd update(world: *const RenderWorld, camera: VirtualCamera, lights: [..] const VirtualLightInput, settings: VirtualShadowSettings, streamed: [..] const u32 = [])
    {
        .serial += 1
        .draws.clear()
        .requests.clear()
        .victims.clear()
        .misses.clear()
        .victimNext = 0
        .stats      = {poolPages: cast(u32, .pages.count)}
        .pixelScale = camera.pixelScale
        .levelBias  = settings.levelBias
        for slot in MaxLights
        {
            var input = lights.count
            for candidate, index in lights where candidate.slot == slot
            {
                input = index
            }

            if input < lights.count
            {
                .placeLight(slot, lights[input], camera, settings)
            }
            else if .lights[slot].active
            {
                .dropLight(slot)
            }
        }

        .invalidateChanges(world)
        for slot in streamed where slot < world.boxes.count
        {
            .invalidateBox(world.boxes[slot])
        }

        .cut = not .hasMarks or
               .marksSnapshot.forward.dot(camera.forward) < 0.966 or
               (camera.eye - .marksSnapshot.eye).length() > 0.05 * camera.farPlane
        .takeMarks()
        .drawRequests(settings.pagesPerFrame)

        .snapshot = {serial: .serial, eye: camera.eye, forward: camera.forward}
        for ref light, slot in .lights where light.active
        {
            .stats.lights += 1
            .snapshot.generations[slot] = light.generation
            .snapshot.levels[slot]      = light.levels
            .snapshot.windows[slot]     = light.windows
            if light.primed
            {
                .stats.primed += 1
            }
        }

        for page in .pages where page.light != NoLight and page.drawn
        {
            .stats.resident += 1
        }
    }

    // Drops the pages of every light, for a frame without virtual shadow maps.
    mtd disable()
    {
        for ref light, slot in .lights where light.active
        {
            .dropLight(cast(u32, slot))
        }

        .draws.clear()
        .stats = {poolPages: cast(u32, .pages.count)}
    }

    // Makes every drawn page stale, as after a frame that may not have drawn them or a change of
    // what the casters draw with. The tiles of the filter pools may then hold any tint.
    mtd invalidateDrawn()
    {
        for ref page in .pages where page.light != NoLight and page.drawn
        {
            .stalePage(page)
        }

        .tinted.fill(TintedFirst | TintedSecond)
    }

    // Returns the light-space center of page `x`, `y` of level `level` of `light`, and the size of
    // its texels.
    mtd const pageCenter(light: *const VirtualLight, level: u32, x, y: s32)->{center: Vector2, texel: f32}
    {
        let texel = levelTexel(light, level)
        let size  = texel * PageInterior
        return {{(x + 0.5) * size, (y + 0.5) * size}, texel}
    }

    // Returns the transform from the world to the clip space of the drawing of physical page
    // `physical`, and its tile in the pool.
    mtd const pageView(physical: u32)->{viewProjection: Matrix4x4, tile: AtlasTile}
    {
        let page    = .pages[physical]
        let light   = ref .lights[page.light]
        let placed  = .pageCenter(light, page.level, page.x, page.y)
        let half    = placed.texel * PageTexels * 0.5
        let view    = light.rotation.multiplied(Matrix4x4.createTranslation({-placed.center.x, -placed.center.y, 0}))
        let ortho   = Matrix4x4.createOrthographic(-half, half, -half, half, light.depthNear, light.depthFar)
        let columns = .poolSize / PageTexels
        return {view.multiplied(ortho), {(physical % columns) * PageTexels, (physical / columns) * PageTexels, PageTexels}}
    }

    // Appends to `words` the record of the light of slot `slot` and its page tables, as
    // shaders/lights.glsl reads them, and returns its first texel in `words`.
    mtd const writeRecord(slot: u32, words: *Array!{u32}, settings: ShadowSettings)->u32
    {
        let light  = ref .lights[slot]
        let first  = cast(u32, words.count / 4)
        let ortho  = Matrix4x4.createOrthographic(-1, 1, -1, 1, light.depthNear, light.depthFar)
        var toTile = Matrix4x4.createIdentity()
        toTile.m[2, 2] = 0.5
        toTile.m[3, 2] = 0.5
        let depth      = light.rotation.multiplied(ortho).multiplied(toTile)
        let toDistance = ShadowMaps.depthToDistance(ortho, false)
        let camera     = .snapshot
        let widest     = settings.softShadows ? Math.max(settings.maxPenumbra, 1) : 0
        let wide       = widest > SoftTexels ? Math.min(cast(u32, Math.ceil(Math.log2(widest / SoftTexels))), WideLevels) : 0

        var record: Array!{u32}
        record.resize(cast(u64, RecordTexels + light.levels) * 4)
        for row in 4
        {
            record[row]     = LightGrid.bits(light.rotation.m[row, 0])
            record[4 + row] = LightGrid.bits(light.rotation.m[row, 1])
            record[8 + row] = LightGrid.bits(depth.m[row, 2])
        }

        record[12] = LightGrid.bits(camera.eye.x)
        record[13] = LightGrid.bits(camera.eye.y)
        record[14] = LightGrid.bits(camera.eye.z)
        record[15] = LightGrid.bits(.pixelScale)
        record[16] = cast #bit (u32, light.exponent)
        record[17] = light.levels
        record[18] = .poolSize / PageTexels
        record[19] = .poolEntry.index
        record[20] = LightGrid.bits(1.0 / .poolSize)
        record[21] = LightGrid.bits(cast(f32, .poolSize))
        record[22] = LightGrid.bits(settings.filterRadius)
        record[23] = LightGrid.bits(Math.min(widest, cast(f32, SoftTexels)))
        record[24] = LightGrid.bits(toDistance.x)
        record[25] = LightGrid.bits(toDistance.y)
        record[26] = LightGrid.bits(settings.normalOffset)
        record[27] = LightGrid.bits(.levelBias)
        record[28] = LightGrid.bits(widest)
        record[29] = LightGrid.bits(cast(f32, wide))
        record[30] = LightGrid.bits(.levelBlend)
        record[31] = LightGrid.bits(light.radius)
        record[32] = 0
        record[33] = 0
        record[34] = 0
        record[35] = 0

        // Record texel +8, the filter pools and the marks of the frame, is written once the frame
        // knows them ([[VirtualShadowMaps.patchRecords]]).

        // The page tables follow the record, one for each level with a drawn page.
        var table = RecordTexels + light.levels
        for level in light.levels
        {
            let base = cast(u64, (RecordTexels + level) * 4)
            record[base]     = cast #bit (u32, light.windows[level].x)
            record[base + 1] = cast #bit (u32, light.windows[level].y)
            record[base + 2] = light.drawnPages[level] != 0 ? table : Swag.U32.Max
            if light.drawnPages[level] != 0
            {
                table += TableTexels
            }
        }

        words.add(record.toSlice())
        for level in light.levels where light.drawnPages[level] != 0
        {
            let entries = light.entries.toSlice()[cast(u64, level) * LevelPages until cast(u64, level + 1) * LevelPages]
            for pair in LevelPages / 2
            {
                let low  = entries[pair * 2]
                let high = entries[pair * 2 + 1]
                let a    = (low & Drawn) != 0 ? low & 0xFFFF : 0
                let b    = (high & Drawn) != 0 ? high & 0xFFFF : 0
                words.add(a | (b << 16))
            }
        }

        return first
    }
}

// The geometry of the levels and their pages.
internal impl VirtualShadowMaps
{
    // Returns the size in meters of a texel of level `level` of `light`.
    func levelTexel(light: *const VirtualLight, level: u32)->f32 => Math.pow(2_f32, cast(f32, light.exponent + cast(s32, level)))

    // Returns the window of level `level` of `light` around the light-space point `eye`.
    func levelWindow(light: *const VirtualLight, level: u32, eye: Vector2)->VirtualWindow
    {
        let size = levelTexel(light, level) * PageInterior
        let half = cast(s32, PagesAcross / 2)
        return {Math.floorS32(eye.x / size) - half, Math.floorS32(eye.y / size) - half}
    }

    // Returns the entry of page `x`, `y` of level `level` in the tables of a light.
    func entryIndex(level: u32, x, y: s32)->u64
    {
        let mask = cast(s32, PagesAcross - 1)
        return cast(u64, level) * LevelPages + cast(u64, (y & mask) * cast(s32, PagesAcross) + (x & mask))
    }

    // Reports whether `window` holds page `x`, `y`.
    func holds(window: VirtualWindow, x, y: s32)->bool
    {
        let across = cast(s32, PagesAcross)
        return x >= window.x and y >= window.y and x < window.x + across and y < window.y + across
    }
}

private impl VirtualShadowMaps
{
    // Places the levels of the light of slot `slot` for the camera: its rotation, its depth range,
    // the exponent of its finest level and the window of each level. Turning the light, a finer
    // level than the light has, or casters past its depth range drop or invalidate its pages.
    mtd placeLight(slot: u32, input: VirtualLightInput, camera: VirtualCamera, settings: VirtualShadowSettings)
    {
        let light = ref .lights[slot]
        if not light.active or light.direction.dot(input.direction) < 0.99999
        {
            .dropLight(slot)
            let up = Math.abs(input.direction.y) < 0.99 ? Vector3{0, 1, 0} : Vector3{1, 0, 0}
            light.direction = input.direction
            light.rotation  = Matrix4x4.createLookAt({}, input.direction, up)
            light.depthNear = 0
            light.depthFar  = 0
            light.entries.resize(cast(u64, MaxLevels) * LevelPages)
            light.entries.fill(0)
            light.active = true
        }

        // The size of the sun only changes how the shading filters the pages.
        light.radius = input.radius

        // The depth range keeps a margin so that casters moving a little draw no page again.
        let scene = input.casters.transformed(light.rotation)
        let near  = -scene.max.z
        let far   = -scene.min.z
        if near < light.depthNear or far > light.depthFar
        {
            let margin = 0.25 * (far - near) + 0.01
            light.depthNear = near - margin
            light.depthFar  = far + margin
            .invalidateLight(slot)
        }

        // The finest level holds the pixels at the near plane; a coarser camera keeps it while it
        // asks for at most a few levels fewer.
        let finest = Math.floorS32(Math.log2(Math.max(camera.nearPlane * camera.pixelScale, 1e-30)) + settings.levelBias)
        if light.levels == 0 or finest < light.exponent or finest > light.exponent + 2
        {
            .dropLight(slot)
            light.active   = true
            light.exponent = finest
        }

        let coarsest = Math.floorS32(Math.log2(Math.max(camera.farPlane * camera.pixelScale, 1e-30)) + settings.levelBias)
        light.levels = cast(u32, Math.clamp(coarsest - light.exponent + 1, 1, cast(s32, MaxLevels)))
        let eye = light.rotation.transformPoint(camera.eye)
        for level in MaxLevels
        {
            light.windows[level] = level < light.levels ? levelWindow(light, level, {eye.x, eye.y}) : {}
        }

        // Pages out of their window, or of a level the light no longer has, are free again.
        for page, physical in .pages where page.light == slot
        {
            if page.level >= light.levels or not holds(light.windows[page.level], page.x, page.y)
            {
                .freePage(cast(u32, physical))
            }
        }
    }

    // Frees every page of the light of slot `slot`, and makes earlier marks of it stale.
    mtd dropLight(slot: u32)
    {
        for page, physical in .pages where page.light == slot
        {
            .freePage(cast(u32, physical))
        }

        let light = ref .lights[slot]
        light.active     = false
        light.levels     = 0
        light.generation += 1
    }

    // Makes every drawn page of the light of slot `slot` stale, keeping it where it is.
    mtd invalidateLight(slot: u32)
    {
        for ref page in .pages where page.light == slot and page.drawn
        {
            .stalePage(page)
        }
    }

    mtd freePage(physical: u32)
    {
        let page  = ref .pages[physical]
        let light = ref .lights[page.light]
        if page.drawn
        {
            light.drawnPages[page.level] -= 1
        }

        light.entries[entryIndex(page.level, page.x, page.y)] = 0
        deref page = {}
        .free.add(physical)
    }

    mtd stalePage(page: *VirtualPage)
    {
        let light = ref .lights[page.light]
        light.drawnPages[page.level] -= 1
        light.entries[entryIndex(page.level, page.x, page.y)] &= ~Drawn
        page.drawn = false
    }

    // Invalidates the drawn pages the boxes of the instances `world` changed since the last
    // update touched, before or after the change; every page when the world's log no longer
    // answers for them.
    mtd invalidateChanges(world: *const RenderWorld)
    {
        .changes.clear()
        let known = .cursor.origin != 0 and world.changedSlots(.cursor, ref .changes)
        .cursor = world.changeCursor()
        if not known
        {
            for ref page in .pages where page.light != NoLight and page.drawn
            {
                .stalePage(page)
                .stats.invalidated += 1
            }

            .boxes.clear()
            .boxes.add(world.boxes.toSlice())
            return
        }

        if .boxes.count < world.boxes.count
        {
            let count = .boxes.count
            .boxes.resize(world.boxes.count)
            for slot in count until .boxes.count
            {
                .boxes[slot] = {{}, {-1, -1, -1}}
            }
        }

        for slot in .changes
        {
            .invalidateBox(.boxes[slot])
            let box = slot < world.boxes.count ? world.boxes[slot] : WorldBox{{}, {-1, -1, -1}}
            .invalidateBox(box)
            .boxes[slot] = box
        }
    }

    // Invalidates the drawn pages whose tiles, border included, the light-space footprint of
    // `box` overlaps, for every light.
    mtd invalidateBox(box: WorldBox)
    {
        if box.isEmpty()
        {
            return
        }

        for ref light in .lights where light.active
        {
            let lit = box.transformed(light.rotation)
            for level in light.levels where light.drawnPages[level] != 0
            {
                let texel  = levelTexel(light, level)
                let size   = texel * PageInterior
                let reach  = texel * PageBorder
                let window = light.windows[level]
                let across = cast(s32, PagesAcross)
                let x0     = Math.max(Math.floorS32((lit.center.x - lit.extent.x - reach) / size), window.x)
                let x1     = Math.min(Math.floorS32((lit.center.x + lit.extent.x + reach) / size), window.x + across - 1)
                let y0     = Math.max(Math.floorS32((lit.center.y - lit.extent.y - reach) / size), window.y)
                let y1     = Math.min(Math.floorS32((lit.center.y + lit.extent.y + reach) / size), window.y + across - 1)
                if x0 > x1 or y0 > y1
                {
                    continue
                }

                for y in y0 to y1
                {
                    for x in x0 to x1
                    {
                        let entry = light.entries[entryIndex(level, x, y)]
                        if (entry & Drawn) != 0
                        {
                            .stalePage(ref .pages[(entry & 0xFFFF) - 1])
                            .stats.invalidated += 1
                        }
                    }
                }
            }
        }
    }

    // Takes the pages the newest marks asked for, of the lights whose pages they still mean:
    // a drawn page is cached, any other one is listed in `requests`, with a physical page.
    mtd takeMarks()
    {
        for ref light in .lights
        {
            light.primed = false
        }

        if not .hasMarks
        {
            return
        }

        let across = cast(s32, PagesAcross)
        for ref light, slot in .lights where light.active and .marksSnapshot.generations[slot] == light.generation
        {
            let first  = cast(u64, slot) * MarkBits / 32
            let levels = Math.min(.marksSnapshot.levels[slot], light.levels)
            var asked  = 0_u32
            for word in cast(u64, levels) * LevelPages / 32
            {
                var bits = .marks[first + word]
                while bits != 0
                {
                    let index = word * 32 + cast(u64, Math.trailingZeros(bits))
                    bits &= bits - 1
                    let level  = cast(u32, index / LevelPages)
                    let column = cast(s32, index % PagesAcross)
                    let row    = cast(s32, (index / PagesAcross) % PagesAcross)
                    let marked = .marksSnapshot.windows[slot][level]
                    let x      = marked.x + floorModulo(column - marked.x, across)
                    let y      = marked.y + floorModulo(row - marked.y, across)
                    if holds(light.windows[level], x, y)
                    {
                        .request(cast(u32, slot), level, x, y)
                        asked += 1
                    }
                }
            }

            light.primed = asked != 0 and not .cut
        }

        // Every page the frame asks for is kept before any room is given to the others, the
        // coarsest level first, so that a full pool never evicts a page the frame samples.
        .misses.sort(func(a, b: VirtualMiss)->s32 => a.level > b.level ? -1 : a.level < b.level ? 1 : 0)
        for miss in .misses
        {
            let physical = .allocatePage()
            if physical == NoLight
            {
                .stats.waiting += 1
                continue
            }

            .pages[physical] = {miss.slot, miss.level, miss.x, miss.y, false, .serial}
            .lights[miss.slot].entries[entryIndex(miss.level, miss.x, miss.y)] = physical + 1
            .requests.add(physical)
        }
    }

    // Returns `value` modulo `modulus`, from zero to `modulus` minus one.
    func floorModulo(value, modulus: s32)->s32 => ((value % modulus) + modulus) % modulus

    // Takes page `x`, `y` of level `level` of the light of slot `slot` for the current frame, or
    // lists it in `misses` when it has no physical page.
    mtd request(slot, level: u32, x, y: s32)
    {
        .stats.requested += 1
        let light = ref .lights[slot]
        let index = entryIndex(level, x, y)
        let entry = light.entries[index]
        if entry != 0
        {
            let physical = (entry & 0xFFFF) - 1
            .pages[physical].used = .serial
            if (entry & Drawn) != 0
            {
                .stats.cached += 1
            }
            else
            {
                .requests.add(physical)
            }

            return
        }

        .misses.add({slot, level, x, y})
    }

    // Returns a free physical page, or the room of the drawn page asked for the longest ago and
    // not this frame, or `NoLight` when every page serves this frame.
    mtd allocatePage()->u32
    {
        if not .free.isEmpty()
        {
            return .free.popBack()
        }

        if .victims.isEmpty() and .victimNext == 0
        {
            for page, physical in .pages where page.light != NoLight and page.used < .serial
            {
                .victims.add(cast(u32, physical))
            }

            let pages = .pages.toSlice()
            .victims.sort(func|pages|(a, b: u32)->s32 => pages[a].used < pages[b].used ? -1 : pages[a].used > pages[b].used ? 1 : cast(s32, a) - cast(s32, b))
        }

        while .victimNext < .victims.count
        {
            let physical = .victims[.victimNext]
            .victimNext += 1
            if .pages[physical].light != NoLight and .pages[physical].used < .serial
            {
                if .pages[physical].drawn
                {
                    .stats.evicted += 1
                }

                .freePage(physical)
                return .free.popBack()
            }
        }

        return NoLight
    }

    // Draws the pages of `requests`, the coarsest level first, at most `budget` of them.
    mtd drawRequests(budget: u32)
    {
        let pages = .pages.toSlice()
        .requests.sort(func|pages|(a, b: u32)->s32 => pages[a].level > pages[b].level ? -1 : pages[a].level < pages[b].level ? 1 : cast(s32, a) - cast(s32, b))
        for physical in .requests
        {
            if .draws.count >= budget
            {
                .stats.waiting += 1
                continue
            }

            let page  = ref .pages[physical]
            let light = ref .lights[page.light]
            page.drawn = true
            light.drawnPages[page.level] += 1
            light.entries[entryIndex(page.level, page.x, page.y)] |= Drawn
            .draws.add(physical)
        }

        .stats.drawn = cast(u32, .draws.count)
    }
}

// The filter pools, which hold the tint of the light-filtering casters of each page.
//
// A page whose casters filter light draws them into its tile of the first pool, the nearest, then
// into its tile of the second pool, those behind it, as the filter maps of the cascades do
// (renderer.drawview.swg). The pools have the layout of the depth pool at a quarter of its
// resolution, so the coordinates of a receiver in the depth pool address its tint. A page drawn
// without such casters clears the tiles a former page left a tint in.
impl VirtualShadowMaps
{
    const FilterTexels = PageTexels / 4     // Texels across the tile of a page in the filter pools.
    const TintedFirst  = 1_u8
    const TintedSecond = 2_u8

    // Creates the first filter pool when `wanted`, laid out as the pages of the depth pool, and
    // releases both pools otherwise. Every drawn page is drawn again once a new pool exists, so that
    // its tints come to the pool.
    mtd prepareFilters(device: IDevice, wanted: bool) fail
    {
        let size = .poolSize / PageTexels * FilterTexels
        if not wanted or not .pool.isValid()
        {
            .releaseFilters(device)
            return
        }

        if .filterPool.isValid() and .filterSize == size
        {
            return
        }

        .releaseFilters(device)
        defer #fail .releaseFilters(device)
        .filterPool  = try .createFilter(device, size)
        .filterEntry = try device.createTargetDescriptor(.filterPool)
        .filterSize  = size
        .tinted.resize(.pages.count)
        .invalidateDrawn()
        .tinted.fill(0)
    }

    // Creates the second filter pool, for the pages whose light-filtering casters overlap; every
    // drawn page is drawn again.
    mtd prepareSecondFilter(device: IDevice) fail
    {
        if .secondPool.isValid() or not .filterPool.isValid()
        {
            return
        }

        defer #fail
        {
            device.destroyTarget(.secondPool)
            .secondPool = {}
        }

        .secondPool  = try .createFilter(device, .filterSize)
        .secondEntry = try device.createTargetDescriptor(.secondPool)
        .invalidateDrawn()
    }

    // Destroys the filter pools.
    mtd releaseFilters(device: IDevice)
    {
        device.destroyDescriptor(.secondEntry)
        device.destroyTarget(.secondPool)
        device.destroyDescriptor(.filterEntry)
        device.destroyTarget(.filterPool)
        .secondEntry = {}
        .secondPool  = {}
        .filterEntry = {}
        .filterPool  = {}
        .filterSize  = 0
        .tinted.clear()
    }

    // Returns the region of the tile of physical page `physical` in the filter pools.
    mtd const filterRegion(physical: u32)->PassRegion
    {
        let columns = .poolSize / PageTexels
        return {(physical % columns) * FilterTexels, (physical / columns) * FilterTexels, FilterTexels, FilterTexels}
    }

    // Writes record texel +8 of each light of `grid` with a virtual shadow map: the entries of the
    // filter pools and their sampler, and the buffer entry `marks` of the frame's marks, zero when
    // the frame does not mark.
    mtd const patchRecords(grid: *LightGrid, marks: u32)
    {
        for record in grid.virtualRecords where record != LightGrid.NoRecord
        {
            let first = cast(u64, record + 8) * 4
            grid.virtualWords[first]     = .filterEntry.isValid() ? .filterEntry.index : 0
            grid.virtualWords[first + 1] = .secondEntry.isValid() ? .secondEntry.index : 0
            grid.virtualWords[first + 2] = .filterSampler
            grid.virtualWords[first + 3] = marks
        }
    }

    // Creates a filter pool of `size` texels, with no tint.
    private mtd createFilter(device: IDevice, size: u32)->TargetHandle fail
    {
        let target = try device.createTarget({width: size, height: size, samples: 1, format: .Rgba16Float, sampled: true})
        defer #fail device.destroyTarget(target)
        var commands: CommandList
        commands.beginPass(target, {})
        commands.endPass()
        commands.barrier(Barrier.ofTarget(target, .Color, .ColorTarget, .ShaderRead))
        let lists: [1] *const CommandList = [ref commands]
        discard try device.submit(SubmitDesc{lists: lists})
        return target
    }
}

// Push constants of the marking pass, as shaders/virtualmark.comp reads them.
struct VirtualMarkConstants
{
    lightData: u32
    depth:     u32
    sampler:   u32
    marks:     u32
    size:      [4] u32
    inverseViewProjection: Matrix4x4
}

// Marks the pages of the virtual shadow maps the opaque depth of the frame samples, then copies
// the marks to the readback buffer of their slot ([[VirtualShadowMaps]]).
struct VirtualMarkPass
{
    markPipeline:          PipelineHandle
    clearPipeline:         PipelineHandle
    entry:                 u32     // Buffer table entry of the marks.
    lightData:             u32     // Buffer table entry of the frame's light data.
    sampler:               u32
    width:                 u32
    height:                u32
    samples:               u32     // Samples of the depth: one reads it single-sampled.
    inverseViewProjection: Matrix4x4
    depth:                 GraphResource
    marks:                 GraphResource
    readback:              GraphResource
    copy:                  bool     // Whether this recorder copies the marks rather than drawing them.
}

impl IRenderPass for VirtualMarkPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let bytes = cast(u64, VirtualShadowMaps.MarkWords) * #sizeof(u32)
        if .copy
        {
            commands.copyBuffer(graph.buffer(.marks), 0, graph.buffer(.readback), 0, bytes)
            return
        }

        let clear: [4] u32 = [.entry, VirtualShadowMaps.MarkWords, 0, 0]
        commands.setPipeline(.clearPipeline)
        commands.setPushConstants(clear)
        commands.dispatch((VirtualShadowMaps.MarkWords + 63) / 64)
        commands.barrier(Barrier.ofBuffer(graph.buffer(.marks), .ShaderWrite, .ShaderWrite))

        let depth = graph.depthDescriptor(.depth)
        Swag.assert(depth.isValid(), "the virtual shadow marks need a sampled depth descriptor")
        commands.setPipeline(.markPipeline)
        commands.setPushConstants(VirtualMarkConstants{lightData: .lightData, depth: depth.index, sampler: .sampler, marks: .entry,
                                                       size: [.width, .height, VirtualShadowMaps.MarkBits, .samples],
                                                       inverseViewProjection: .inverseViewProjection})
        commands.dispatch((.width + 7) / 8, (.height + 7) / 8)
    }
}
