#global private

using Core, Core.Math

#test
{
    var maps: VirtualShadowMaps
    maps.streamWorld = 2000000
    maps.pacePages(2000000, 64, 0, 16)
    Swag.require(maps.fullQuota == 1)
    maps.stats = {drawingSlots: 1, casterDraws: 500}
    maps.statsSerial = 1
    maps.pacePages(2000000, 64, 0.5, 16)
    Swag.require(maps.fullQuota == 2)
    maps.pacePages(2000000, 64, 0.5, 16)
    Swag.require(maps.fullQuota == 2)
    maps.statsSerial += 1
    maps.pacePages(2000000, 64, 10, 16)
    Swag.require(maps.fullQuota == 1)
    maps.pacePages(2000000, 0, 0, 16)
    Swag.require(maps.fullQuota == 0)
}

// Pages that took longer than their share of a frame let the next frames rest, unless a page has
// no depth at all to show meanwhile.
#test
{
    var maps: VirtualShadowMaps
    maps.streamWorld = 2000000
    maps.pacePages(2000000, 64, 0, 16)
    maps.stats       = {drawingSlots: 1, waiting: 5, stale: 5}
    maps.statsSerial = 1
    maps.pacePages(2000000, 64, 4, 16)
    Swag.require(not maps.restsPages(), "a page within its share let the next one wait")

    maps.statsSerial += 1
    maps.pacePages(2000000, 64, 12, 16)
    Swag.require(maps.fullQuota == 1 and maps.restsPages())
    maps.stats.stale = 4
    Swag.require(not maps.restsPages(), "a page without depth waited")
    maps.stats.stale = 5

    maps.pacePages(2000000, 64, 0, 16)
    Swag.require(maps.restsPages())
    maps.pacePages(2000000, 64, 0, 16)
    Swag.require(not maps.restsPages())
}

// Failing to allocate a replacement must leave the warm pool and its page records usable.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var maps: VirtualShadowMaps
    defer maps.release(gpu)
    expect maps.prepare(gpu, {poolSize: 256})
    let pool  = maps.pool
    let entry = maps.poolEntry
    maps.clearState = false
    maps.lights[0].active = true
    device.textureDenials = 1

    requireError(try maps.prepare(gpu, {poolSize: 512}), GpuMemoryBudgetError)
    Swag.require(maps.pool.id == pool.id and maps.poolEntry.index == entry.index)
    Swag.require(maps.pages == 4 and maps.lights[0].active and not maps.clearState)

    expect maps.prepare(gpu, {poolSize: 512})
    Swag.require(maps.pool.id != pool.id and maps.pages == 16)
    Swag.require(maps.clearState and not maps.lights[0].active)
}

// The renderer falls back to cascades when a cold pool is refused and keeps warm pages when a
// resize is refused. It retries only after the cooldown or a different requested size.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.samples = 1
    renderer.settings.shadows.virtual = {enabled: true, poolSize: 256}
    var world: RenderWorld
    device.textureDenials = 2
    let cold = expect renderer.prepareVirtualShadows(ref world, 0)
    Swag.require(not cold.active and device.textureDenials == 1)
    let cooldown = expect renderer.prepareVirtualShadows(ref world, 0)
    Swag.require(not cooldown.active and device.textureDenials == 1)

    device.textureDenials = 0
    renderer.shadows.virtual.poolRetryAt = 0
    let recovered = expect renderer.prepareVirtualShadows(ref world, 0)
    Swag.require(recovered.active and renderer.shadows.virtual.pages == 4)
    let pool = renderer.shadows.virtual.pool

    renderer.settings.shadows.virtual.poolSize = 512
    device.textureDenials = 1
    let refused = expect renderer.prepareVirtualShadows(ref world, 0)
    Swag.require(refused.active and renderer.shadows.virtual.pool.id == pool.id)
    Swag.require(renderer.shadows.virtual.pages == 4 and device.textureDenials == 0)

    renderer.settings.shadows.virtual.poolSize = 384
    renderer.settings.volumetricFog = {enabled: true, density: 0.1, tileSize: 8, slices: 128}
    let grid = FogGridLayout.fit(3840, 2160, renderer.settings.volumetricFog, 0)
    let smaller = expect renderer.prepareVirtualShadows(ref world, grid.tile)
    Swag.require(smaller.active and renderer.shadows.virtual.pool.id != pool.id)
    Swag.require(renderer.shadows.virtual.pages == 9)
    Swag.require(smaller.lateReach == 4 and smaller.lateFar == renderer.settings.volumetricFog.maxDistance)
}

// Returns a mesh of one unit triangle in the XY plane.
func triangle()->Mesh
{
    var result:    #returntype
    var primitive: Primitive
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices:   [3] u32     = [0, 1, 2]
    primitive.positions.add(corners)
    primitive.indices.add(indices)
    result.primitives.add(#move primitive)
    return result
}

// Returns a world of two triangles, one at the origin and one 6 meters along minus Z.
func twoTriangles(world: *RenderWorld)
{
    var scene: Scene
    scene.meshes.add(triangle())
    scene.nodes.add(Node{mesh: 0})
    scene.nodes.add(Node{mesh: 0, translation: {0, 0, -6}})
    scene.roots.add(0)
    scene.roots.add(1)
    world.extract(ref scene)
}

// Counts each moving instance once, even when the log repeats or recycles a slot.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(32)
    placeSun(ref maps, ref world)
    Swag.require(maps.movingCount == 0 and not maps.layered)

    let first  = world.instanceOf(0)
    let second = world.instanceOf(1)
    let offset = Matrix4x4.createTranslation({1, 0, 0})
    world.setTransform(first, offset)
    world.setTransform(first, Matrix4x4.createTranslation({2, 0, 0}))
    world.setTransform(second, offset)
    placeSun(ref maps, ref world)
    Swag.require(maps.movingCount == 2 and maps.layered)
    placeSun(ref maps, ref world)
    Swag.require(maps.changes.isEmpty() and maps.movingCount == 2 and maps.layered)

    world.remove(first)
    let reused = world.add(0, Matrix4x4.createIdentity())
    Swag.require(reused.slot == first.slot)
    placeSun(ref maps, ref world)
    Swag.require(maps.movingCount == 1 and maps.layered)

    // This tail slot never existed in either snapshot, though the log names it.
    let transient = world.add(0, offset)
    world.setTransform(transient, Matrix4x4.createIdentity())
    world.remove(transient)
    placeSun(ref maps, ref world)
    Swag.require(maps.movingCount == 1 and maps.layered)

    world.remove(second)
    placeSun(ref maps, ref world)
    Swag.require(maps.movingCount == 0 and not maps.layered)
    twoTriangles(ref world)
    let replaced = world.instanceOf(0)
    world.setTransform(replaced, offset)
    placeSun(ref maps, ref world)
    Swag.require(maps.movingCount == 1 and maps.layered)
    world.remove(replaced)
    placeSun(ref maps, ref world)
    Swag.require(maps.movingCount == 0 and not maps.layered)
}

// The virtual shadow maps of a test, whose passes the CPU device runs as a frame records them,
// with the marks the test sets in place of those of a depth, and a light data of one sun.
struct PageBench
{
    device:     maybe *CpuDevice
    maps:       VirtualShadowMaps
    placed:     VirtualShadowMaps     // The sun of the first frame, placed on the CPU alone, where the marks find their pages.
    world:      RenderWorld
    marks:      Array!{u32}
    upload:     BufferHandle     // The marks of the next frame.
    lateMarks:  Array!{u32}      // The late marks the next frame writes after its allocation, as the transparent surfaces do.
    lateUpload: BufferHandle
    lightData:  BufferHandle
    lightEntry: Descriptor
    state:      BufferHandle     // A copy of the state after the last frame.
    records:    BufferHandle     // A copy of the frame records of the first slots.
    draws:      BufferHandle     // A copy of the draws the culling of the slots wrote.
    words:      Array!{u32}      // The light data of the last frame, before the GPU wrote its tables.
    tables:     u32              // Texel of the first page table in the light data.
}

const BenchRecords   = 16_u32
const BenchDraws     = 64 * 1024_u64
const LightDataWords = 256 * 1024_u64

func gpuOf(bench: *PageBench)->IDevice => unwrap bench.device

func openBench(bench: *PageBench, pages: u32)
{
    bench.device = expect openCpuTestDevice()
    twoTriangles(ref bench.world)
    bench.maps.resetPool(pages)
    expect bench.maps.prepareGpu(gpuOf(bench))
    bench.placed.resetPool(pages)
    placeSun(ref bench.placed, ref bench.world)
    bench.marks.resize(VirtualShadowMaps.MarkWords)
    bench.marks.fill(0)
    bench.lateMarks.resize(VirtualShadowMaps.MarkWords)
    bench.lateMarks.fill(0)
    bench.upload     = expect gpuOf(bench).createBuffer(BufferDesc{size: VirtualShadowMaps.MarkWords * 4, usage: .CopySource, memory: .Upload}, [])
    bench.lateUpload = expect gpuOf(bench).createBuffer(BufferDesc{size: VirtualShadowMaps.MarkWords * 4, usage: .CopySource, memory: .Upload}, [])
    bench.lightData  = expect gpuOf(bench).createBuffer(BufferDesc{size: LightDataWords * 4, usage: .Storage, memory: .Upload}, [])
    bench.lightEntry = expect gpuOf(bench).createBufferDescriptor(bench.lightData, 0, LightDataWords * 4)
    bench.state      = expect gpuOf(bench).createBuffer(BufferDesc{size: cast(u64, VirtualShadowMaps.StateWords) * 4, usage: .CopyDest, memory: .Readback}, [])
    bench.records    = expect gpuOf(bench).createBuffer(BufferDesc{size: GraphRecords.RecordBytes * BenchRecords, usage: .CopyDest, memory: .Readback}, [])
    bench.draws      = expect gpuOf(bench).createBuffer(BufferDesc{size: BenchDraws * 4, usage: .CopyDest, memory: .Readback}, [])
}

func closeBench(bench: *PageBench)
{
    let gpu = gpuOf(bench)
    gpu.destroyBuffer(bench.records)
    gpu.destroyBuffer(bench.draws)
    gpu.destroyBuffer(bench.state)
    gpu.destroyDescriptor(bench.lightEntry)
    gpu.destroyBuffer(bench.lightData)
    gpu.destroyBuffer(bench.upload)
    gpu.destroyBuffer(bench.lateUpload)
    bench.maps.release(gpu)
    closeCpuTestDevice(unwrap bench.device)
}

// The camera of the frames: 0.45 millimeters a pixel at the near plane, 22.5 centimeters at the
// far plane, looking down minus Z with a field of view a meter wide at a meter.
func benchCamera(eye: Vector3)->VirtualCamera
{
    return {eye, {0, 0, -1}, 0.0045, 0.1, 50, Matrix4x4.createTranslation(eye), 0.5, 0.5}
}

// Brings `maps` to a frame of one sun traveling `direction` over casters `top` meters high, seen
// from `eye`, drawing at most `budget` pages, the streamed geometry of the instances `streamed`
// changed and the changed instances `filtering` filter light.
func placeSun(maps: *VirtualShadowMaps, world: *const RenderWorld, eye: Vector3 = {0, 2, 5}, direction: Vector3 = {0, -1, 0}, budget: u32 = 256, top: f32 = 4, streamed: [..] const u32 = [], filtering: [..] const u32 = [])
{
    var casters: Bounds
    casters.add(Vector3{-20, -1, -20})
    casters.add(Vector3{20, top, 20})
    let lights: [1] VirtualLightInput = [{0, direction, casters}]
    maps.update(world, benchCamera(eye), lights, ShadowSettings{softShadows: false, virtual: {enabled: true, pagesPerFrame: budget}}, streamed, filtering)
}

// Runs a frame of the sun of `placeSun` with the marks of the bench, then waits for it and reads
// its counters.
func runFrame(bench: *PageBench, eye: Vector3 = {0, 2, 5}, direction: Vector3 = {0, -1, 0}, budget: u32 = 256, top: f32 = 4, streamed: [..] const u32 = [])
{
    let maps = ref bench.maps
    placeSun(maps, ref bench.world, eye, direction, budget, top, streamed)

    // The light data: a header naming the record of one directional light, the record, then its
    // page tables.
    let gpu    = gpuOf(bench)
    let levels = maps.lights[0].levels
    bench.words.clear()
    bench.words.resize(32)
    bench.words.fill(0)
    bench.words[11] = 1
    bench.words[19] = 8
    bench.tables    = 8 + VirtualShadowMaps.RecordTexels + levels
    discard maps.writeRecord(0, ref bench.words, ShadowSettings{softShadows: false}, bench.tables)
    var data = expect gpu.mapBuffer(bench.lightData)
    Memory.clear(data.buffer, LightDataWords * 4)
    Memory.copy(data.buffer, bench.words.toSlice().buffer, bench.words.count * 4)
    expect gpu.flushBuffer(bench.lightData, 0, LightDataWords * 4)
    var marks = expect gpu.mapBuffer(bench.upload)
    Memory.copy(marks.buffer, bench.marks.toSlice().buffer, bench.marks.count * 4)
    expect gpu.flushBuffer(bench.upload, 0, bench.marks.count * 4)
    var lateWords = expect gpu.mapBuffer(bench.lateUpload)
    Memory.copy(lateWords.buffer, bench.lateMarks.toSlice().buffer, bench.lateMarks.count * 4)
    expect gpu.flushBuffer(bench.lateUpload, 0, bench.lateMarks.count * 4)

    let slot = expect maps.capture(gpu, 0, Shading.FrameConstants{})
    writeSlotTable(bench, slot)
    let pass = maps.pagePass(slot, bench.lightEntry.index, .Mark)
    var list: CommandList
    pass.recordStart(ref list, maps.state, maps.marks)
    list.barrier(Barrier.ofBuffer(maps.marks, .ShaderWrite, .CopyDest))
    list.copyBuffer(bench.upload, 0, maps.marks, 0, bench.marks.count * 4)
    list.barrier(Barrier.ofBuffer(maps.marks, .CopyDest, .ShaderWrite))
    pass.recordAllocation(ref list, maps.state, maps.records)
    list.barrier(Barrier.ofBuffer(maps.lateMarks, .ShaderWrite, .CopyDest))
    list.copyBuffer(bench.lateUpload, 0, maps.lateMarks, 0, bench.lateMarks.count * 4)
    list.barrier(Barrier.ofBuffer(maps.lateMarks, .CopyDest, .ShaderWrite))
    list.barrier(Barrier.ofBuffer(maps.state, .ShaderWrite, .CopySource))
    list.barrier(Barrier.ofBuffer(maps.records, .ShaderWrite, .CopySource))
    pass.recordReadback(ref list, maps.state, maps.frames[slot].readback)
    list.copyBuffer(maps.state, 0, bench.state, 0, cast(u64, VirtualShadowMaps.StateWords) * 4)
    list.copyBuffer(maps.records, 0, bench.records, 0, GraphRecords.RecordBytes * BenchRecords)
    list.barrier(Barrier.ofBuffer(maps.slotDraws, .ShaderWrite, .CopySource))
    list.copyBuffer(maps.slotDraws, 0, bench.draws, 0, Math.min(maps.slotDrawWords, BenchDraws) * 4)
    let ticket = expect submitList(gpu, ref list)
    expect gpu.wait(ticket)
    maps.submitted(slot, ticket, true)
    maps.poll(gpu)
}

// Writes the table of the culling of the page slots of frame slot `slot`: every slot draws both
// triangles of the world, one caster key each, as the view of a level would list them.
func writeSlotTable(bench: *PageBench, slot: u32)
{
    let maps  = ref bench.maps
    let slots = maps.slots
    var words: Array!{u32}
    words.resize(cast(u64, VirtualShadowMaps.CullHeader + slots * VirtualShadowMaps.CullSlotWords))
    words.fill(0)
    for index in slots
    {
        let at = cast(u64, VirtualShadowMaps.CullHeader + index * VirtualShadowMaps.CullSlotWords)
        words[at + 1] = 2
        words[at + 4] = VirtualShadowMaps.NoView
        words[at + 8] = index * 10
    }

    words[0] = slots
    words[2] = slots * 10
    words[3] = maps.slotPool
    words[4] = cast(u32, words.count)
    for box in bench.world.boxes
    {
        let template: [12] u32 = [3, 1, 0, 0, 0, 0,
                                  cast #bit (u32, box.center.x), cast #bit (u32, box.center.y), cast #bit (u32, box.center.z),
                                  cast #bit (u32, box.extent.x), cast #bit (u32, box.extent.y), cast #bit (u32, box.extent.z)]
        words.add(template)
    }

    words[5] = cast(u32, words.count)
    let gpu = gpuOf(bench)
    expect maps.prepareSlotDraws(gpu, slots * 10)
    expect maps.writeSlotTable(gpu, slot, words.toSlice())
}

// Returns the draws the culling of the slots wrote in the last frame.
func slotDrawWords(bench: *PageBench)->[..] const u32
{
    let mapped = expect gpuOf(bench).mapBuffer(bench.draws)
    return Swag.makeSlice(cast([*] const u32, mapped.buffer), BenchDraws)
}

// Returns the page of level `level` of the sun that holds the world point `point`.
func pageOf(maps: *const VirtualShadowMaps, level: u32, point: Vector3)->struct {x: s32, y: s32}
{
    let light = ref maps.lights[0]
    let lit   = light.rotation.transformPoint(point)
    let size  = VirtualShadowMaps.levelTexel(light, level) * VirtualShadowMaps.PageInterior
    return {Math.floorS32(lit.x / size), Math.floorS32(lit.y / size)}
}

// Asks for the page of level `level` of the sun that holds `point`, as the marking pass does, and
// requires that the frame may ask for it unless `anywhere`; into the late marks when `late`, as
// the transparent surfaces do after the allocation.
func mark(bench: *PageBench, level: u32, point: Vector3, anywhere = false, toLate = false)
{
    let page = pageOf(ref bench.placed, level, point)
    Swag.require(anywhere or bench.placed.lights[0].regions[level].holds(page.x, page.y), "the camera's frustum does not reach the page")
    let index = cast(u64, level) * VirtualShadowMaps.LevelPages + cast(u64, (page.y & 127) * 128 + (page.x & 127))
    if toLate
    {
        bench.lateMarks[index / 32] |= 1_u32 << cast(u32, index % 32)
    }
    else
    {
        bench.marks[index / 32] |= 1_u32 << cast(u32, index % 32)
    }
}

func clearMarks(bench: *PageBench)
{
    bench.marks.fill(0)
    bench.lateMarks.fill(0)
}

// Returns the words of the state after the last frame.
func stateWords(bench: *PageBench)->[..] const u32
{
    let mapped = expect gpuOf(bench).mapBuffer(bench.state)
    return Swag.makeSlice(cast([*] const u32, mapped.buffer), cast(u64, VirtualShadowMaps.StateWords))
}

// Returns the entry of the page of level `level` of the sun that holds `point`.
func entryOf(bench: *PageBench, level: u32, point: Vector3)->u32
{
    let page = pageOf(ref bench.maps, level, point)
    return stateWords(bench)[VirtualShadowMaps.entryIndex(level, page.x, page.y)]
}

// Returns the level of the pixels of the frame at `point`, as the marking pass finds it.
func pixelLevel(bench: *PageBench, point: Vector3, eye: Vector3 = {0, 2, 5})->u32
{
    let light = ref bench.placed.lights[0]
    return cast(u32, Math.floorS32(Math.log2((point - eye).length() * 0.0045)) - light.exponent)
}

// The points the tests mark: one on the triangle at the origin, one on the one behind it.
const Near = Vector3{0.5, 0.5, 0}
const Far  = Vector3{0.5, 0.5, -6}

// The levels span the near to the far plane. On the first frame, the pages marked take a physical
// page and a page slot, which writes the frame record that places the page, and the page tables
// of the light data name them: the frame draws every page it marks. A static frame keeps them
// cached and draws none, through no slot.
#test
{
    var bench: PageBench
    openBench(ref bench, 16)
    defer closeBench(ref bench)
    let maps = ref bench.maps
    let near = pixelLevel(ref bench, Near)
    let far  = pixelLevel(ref bench, Far)
    Swag.require(near == 6 and far == 7)
    mark(ref bench, near, Near)
    mark(ref bench, near + 2, Near)
    mark(ref bench, far, Far)
    runFrame(ref bench)
    Swag.require(maps.lights[0].active and maps.lights[0].exponent == -12 and maps.lights[0].levels == 10)
    Swag.require(maps.stats.lights == 1 and maps.stats.poolPages == 16 and maps.stats.primed == 1)
    Swag.require(maps.stats.requested == 3 and
                 maps.stats.drawn == 3 and
                 maps.stats.cached == 0 and
                 maps.stats.waiting == 0)
    Swag.require(maps.stats.resident == 3 and maps.stats.slots == maps.slots and maps.slots >= 3)

    // Each slot of a level draws one of its pages, through the transform of the page and its inverse.
    let words  = stateWords(ref bench)
    var filled = 0_u32
    for group in maps.groups
    {
        for slot in group.first until group.first + group.count
        {
            let at = VirtualShadowMaps.Slots + slot * 4
            if words[at] == 0
            {
                continue
            }

            filled += 1
            Swag.require(words[at + 1] == group.light * VirtualShadowMaps.MaxLevels + group.level)
            if slot >= BenchRecords
            {
                continue
            }

            let x        = cast #bit (s32, words[at + 2])
            let y        = cast #bit (s32, words[at + 3])
            let expected = maps.pageView(group.light, group.level, x, y)
            let mapped   = expect gpuOf(ref bench).mapBuffer(bench.records)
            let record   = cast([*] const f32, mapped.buffer + cast(u64, slot) * GraphRecords.RecordBytes)
            let inverse  = expected.inverted()
            for word in 16
            {
                let value = expected.m[word / 4, word % 4]
                Swag.require(Math.abs(record[word] - value) <= 1e-4 * Math.max(1, Math.abs(value)), "a page slot draws its page through another transform")
                let back = inverse.m[word / 4, word % 4]
                Swag.require(Math.abs(record[16 + word] - back) <= 1e-3 * Math.max(1, Math.abs(back)), "a page slot takes another inverse than that of its transform")
            }
        }
    }

    Swag.require(filled == 3)

    // The page table of a level names the physical page of each drawn page.
    let entry = entryOf(ref bench, near, Near)
    Swag.require((entry & VirtualShadowMaps.Drawn) != 0)
    let page  = pageOf(ref bench.maps, near, Near)
    let local = VirtualShadowMaps.entryIndex(near, page.x, page.y) - cast(u64, near) * VirtualShadowMaps.LevelPages
    let data  = expect gpuOf(ref bench).mapBuffer(bench.lightData)
    let light = cast([*] const u32, data.buffer)
    let pair  = light[cast(u64, bench.tables + near * VirtualShadowMaps.TableTexels) * 4 + local / 2]
    let value = (local & 1) != 0 ? pair >> 16 : pair & 0xFFFF
    Swag.require(value == (entry & 0xFFFF) and value != 0)
    let record = cast(u64, 8 + VirtualShadowMaps.RecordTexels + near) * 4 + 2
    Swag.require(light[record] == bench.tables + near * VirtualShadowMaps.TableTexels - 8)

    runFrame(ref bench)
    Swag.require(maps.stats.requested == 3 and maps.stats.cached == 3 and maps.stats.drawn == 0)
    Swag.require(maps.stats.invalidated == 0 and maps.stats.resident == 3 and maps.stats.slots == 0)

    // Every drawn page made stale draws again.
    maps.invalidateDrawn()
    runFrame(ref bench)
    Swag.require(maps.stats.drawn == 3 and maps.stats.cached == 0 and maps.stats.invalidated == 3)
}

// A frame draws at most its page slots, the coarsest level first, and the rest waits for the next
// frames, whose slots go to the levels the newest completed frame left waiting.
#test
{
    var bench: PageBench
    openBench(ref bench, 16)
    defer closeBench(ref bench)
    let maps = ref bench.maps
    let near = pixelLevel(ref bench, Near)
    mark(ref bench, near, Near)
    mark(ref bench, near + 2, Near)
    runFrame(ref bench, budget: 1)
    Swag.require(maps.slots == 1 and maps.groups[0].level == maps.lights[0].levels - 1)
    Swag.require(maps.stats.requested == 2 and maps.stats.drawn == 0 and maps.stats.waiting == 2)
    Swag.require(maps.lights[0].pending[near] == 1 and maps.lights[0].pending[near + 2] == 1)

    runFrame(ref bench, budget: 1)
    Swag.require(maps.groups[0].level == near + 2 and maps.stats.drawn == 1 and maps.stats.waiting == 1)
    Swag.require((entryOf(ref bench, near + 2, Near) & VirtualShadowMaps.Drawn) != 0)
    runFrame(ref bench, budget: 1)
    Swag.require(maps.groups[0].level == near and
                 maps.stats.drawn == 1 and
                 maps.stats.cached == 1 and
                 maps.stats.waiting == 0)
    runFrame(ref bench, budget: 1)
    Swag.require(maps.slots == 0 and maps.stats.cached == 2 and maps.stats.resident == 2)
}

// A full pool gives the coarsest pages the frame asks for their room first, never takes the room
// of a page the frame asks for, and gives that of the page asked for the longest ago to a new one.
// A page marked after the frames that sized the slots of its level waits for the next frame.
#test
{
    var bench: PageBench
    openBench(ref bench, 2)
    defer closeBench(ref bench)
    let maps = ref bench.maps
    let near = pixelLevel(ref bench, Near)
    let far  = pixelLevel(ref bench, Far)
    mark(ref bench, near, Near)
    mark(ref bench, near + 2, Near)
    mark(ref bench, far, Far)
    runFrame(ref bench)
    Swag.require(maps.stats.requested == 3 and
                 maps.stats.unplaced == 1 and
                 maps.stats.stale == 0 and
                 maps.stats.drawn == 2 and
                 maps.stats.waiting == 1 and
                 maps.stats.resident == 2)
    Swag.require(entryOf(ref bench, near, Near) == 0 and (entryOf(ref bench, far, Far) & VirtualShadowMaps.Drawn) != 0)

    runFrame(ref bench)
    Swag.require(maps.stats.cached == 2 and
                 maps.stats.evicted == 0 and
                 maps.stats.waiting == 1 and
                 maps.stats.drawn == 0)

    // A miss without a slot waits and keeps the depth it would otherwise evict.
    clearMarks(ref bench)
    mark(ref bench, near, Near)
    runFrame(ref bench, budget: 0)
    Swag.require(maps.stats.requested == 1 and maps.stats.evicted == 0 and maps.stats.drawn == 0)
    Swag.require(maps.stats.resident == 2 and maps.stats.waiting == 1)
    runFrame(ref bench)
    Swag.require(maps.stats.drawn == 1 and
                 maps.stats.evicted == 1 and
                 maps.stats.resident == 2 and
                 maps.stats.waiting == 0)
}

// Moving an instance redraws only the pages its box touches, before and after the move; adding
// one where no page is drawn redraws nothing, and casters past the depth range of the pages make
// every page stale.
#test
{
    var bench: PageBench
    openBench(ref bench, 16)
    defer closeBench(ref bench)
    let maps = ref bench.maps
    let near = pixelLevel(ref bench, Near)
    let far  = pixelLevel(ref bench, Far)
    mark(ref bench, near, Near)
    mark(ref bench, far, Far)
    runFrame(ref bench)
    Swag.require(maps.stats.drawn == 2)

    bench.world.setTransform(bench.world.instanceOf(0), Matrix4x4.createTranslation({0.1, 0, 0}))
    runFrame(ref bench)
    Swag.require(maps.stats.invalidated == 1 and maps.stats.drawn == 1 and maps.stats.cached == 1)
    Swag.require((entryOf(ref bench, near, Near) & VirtualShadowMaps.Drawn) != 0)

    runFrame(ref bench)
    Swag.require(maps.stats.invalidated == 0 and
                 maps.stats.drawn == 0 and
                 maps.stats.cached == 2 and
                 maps.stats.slots == 0)

    discard bench.world.add(0, Matrix4x4.createTranslation({30, 0, 30}))
    runFrame(ref bench)
    Swag.require(bench.maps.stats.invalidated == 0 and
                 bench.maps.stats.drawn == 0 and
                 bench.maps.stats.cached == 2)

    runFrame(ref bench, top: 40)
    Swag.require(bench.maps.stats.invalidated == 2 and
                 bench.maps.stats.drawn == 2 and
                 bench.maps.stats.cached == 0)
}

// An instance whose streamed levels of detail or clusters changed redraws only the pages its box
// touches, as a moving one does, though it stays where it is.
#test
{
    var bench: PageBench
    openBench(ref bench, 16)
    defer closeBench(ref bench)
    let maps = ref bench.maps
    mark(ref bench, pixelLevel(ref bench, Near), Near)
    mark(ref bench, pixelLevel(ref bench, Far), Far)
    runFrame(ref bench)
    Swag.require(maps.stats.drawn == 2)

    let streamed: [1] u32 = [bench.world.instanceOf(1).slot]
    runFrame(ref bench, streamed: streamed)
    Swag.require(maps.stats.invalidated == 1 and maps.stats.drawn == 1 and maps.stats.cached == 1)
    Swag.require((entryOf(ref bench, pixelLevel(ref bench, Far), Far) & VirtualShadowMaps.Drawn) != 0)

    runFrame(ref bench)
    Swag.require(maps.stats.invalidated == 0 and maps.stats.drawn == 0 and maps.stats.cached == 2)
}

// The record of a light tells the shading how wide its soft shadows reach in texels of the level
// of a pixel, from how many coarser levels it filters the penumbrae wider than the border of a
// page, how much of a level it blends with the next one, and the size of the sun.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(16)
    var casters: Bounds
    casters.add(Vector3{-20, -1, -20})
    casters.add(Vector3{20, 4, 20})
    let lights: [1] VirtualLightInput = [{0, {0, -1, 0}, casters, 0.05}]
    maps.update(ref world, benchCamera({0, 2, 5}), lights, ShadowSettings{virtual: {enabled: true}})

    var words: Array!{u32}
    let soft = 7 * 4
    discard maps.writeRecord(0, ref words, {maxPenumbra: 16}, 0)
    Swag.require(cast #bit (f32, words[soft]) == 16 and cast #bit (f32, words[soft + 1]) == 2)
    Swag.require(cast #bit (f32, words[soft + 2]) == VirtualShadowMaps.LevelBlend and cast #bit (f32, words[soft + 3]) == 0.05)
    Swag.require(cast #bit (f32, words[23]) == cast(f32, VirtualShadowMaps.SoftTexels))

    words.clear()
    discard maps.writeRecord(0, ref words, {maxPenumbra: 4}, 0)
    Swag.require(cast #bit (f32, words[soft]) == 4 and cast #bit (f32, words[soft + 1]) == 0)

    words.clear()
    discard maps.writeRecord(0, ref words, {maxPenumbra: 400}, 0)
    Swag.require(cast #bit (f32, words[soft + 1]) == cast(f32, VirtualShadowMaps.WideLevels))

    words.clear()
    discard maps.writeRecord(0, ref words, {softShadows: false}, 0)
    Swag.require(cast #bit (f32, words[soft]) == 0 and cast #bit (f32, words[soft + 1]) == 0)
}

// Returns the pages of the regions of every level of the sun.
func regionPages(maps: *const VirtualShadowMaps)->u64
{
    var result = 0_u64
    let light  = ref maps.lights[0]
    for level in light.levels
    {
        result += cast(u64, light.regions[level].count())
    }

    return result
}

// First use and a light rotation have no previous requests. Guessed pages must still obey the
// full-page limit even when many more slots are available to moving casters.
#test
{
    var maps:  VirtualShadowMaps
    var world: RenderWorld
    twoTriangles(ref world)
    maps.resetPool(1024)
    var bounds: Bounds
    bounds.add(Vector3{-20, -1, -20})
    bounds.add(Vector3{20, 4, 20})
    var light: [1] VirtualLightInput = [{0, {0, -1, 0}, bounds}]
    var settings = ShadowSettings{softShadows: false, virtual: {enabled: true, pagesPerFrame: 256, fullPagesPerFrame: 4}}
    let camera   = benchCamera({0, 2, 5})
    maps.update(ref world, camera, light, settings)
    Swag.require(maps.slots == 4)

    light[0].direction = {0, 0, -1}
    maps.update(ref world, camera, light, settings)
    Swag.require(maps.slots == 4)

    maps.pacePages(world.lifetime, 4, 0, 16)
    maps.clearState = true
    maps.update(ref world, camera, light, settings)
    Swag.require(maps.slots == 1 and maps.groups[0].level == 0)
    maps.clearState = true
    maps.update(ref world, camera, light, settings)
    Swag.require(maps.slots == 1 and maps.groups[0].level == 0)
    maps.clearState = true
    maps.update(ref world, camera, light, settings)
    Swag.require(maps.slots == 1 and maps.groups[0].level != 0)

    settings.virtual.fullPagesPerFrame = 0
    maps.update(ref world, camera, light, settings)
    Swag.require(maps.slots == 0)
}

// The pages the depth of a frame may ask for bound the casters each level draws: the frustum
// between the distances whose pixels mark the level, nearer for the finest levels, which the
// pixels nearer than the finest level's footprint mark too. A level is bounded by the window
// around the camera, and a camera without a frustum asks for the whole window.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(16)
    var casters: Bounds
    casters.add(Vector3{-20, -1, -20})
    casters.add(Vector3{20, 4, 20})
    let lights: [1] VirtualLightInput = [{0, {0, -1, 0}, casters}]
    maps.update(ref world, benchCamera({0, 2, 5}), lights, ShadowSettings{softShadows: false, virtual: {enabled: true}})
    let light = ref maps.lights[0]
    for level in light.levels
    {
        let region = light.regions[level]
        Swag.require(not region.isEmpty() and region.count() < VirtualShadowMaps.LevelPages, "a level of a narrow frustum asks for no page or the whole window")
        let page = pageOf(ref maps, level, {0, 2, 4.9})
        Swag.require(level > maps.reach or region.holds(page.x, page.y), "a fine level leaves out the pixels nearest the camera")
    }

    let page = pageOf(ref maps, 0, {0, 0, -40})
    Swag.require(not light.regions[0].holds(page.x, page.y), "the finest level asks for the pages of the far pixels")
    let coarse = pageOf(ref maps, light.levels - 1, {0, 0, -40})
    Swag.require(light.regions[light.levels - 1].holds(coarse.x, coarse.y), "the coarsest level leaves out the far pixels")

    // The coarser levels the cells of the fog ask for widen the regions only as far as the fog
    // reaches: not at all without fog, more for a farther fog.
    let direct         = regionPages(ref maps)
    let fars:  [3] f32 = [0, 4, 1000]
    var pages: [3] u64
    for far, index in fars
    {
        maps.lateReach = 3
        maps.lateFar   = far
        maps.update(ref world, benchCamera({0, 2, 5}), lights, ShadowSettings{softShadows: false, virtual: {enabled: true}})
        pages[index] = regionPages(ref maps)
    }

    Swag.require(pages[0] == direct and pages[1] <= pages[2] and pages[1] > direct, "the fog widens the regions past its far end")
    maps.lateReach = 0
    maps.lateFar   = 0

    var wide = benchCamera({0, 2, 5})
    wide.tanX = 0
    maps.update(ref world, wide, lights, ShadowSettings{softShadows: false, virtual: {enabled: true}})
    Swag.require(maps.lights[0].regions[3].count() == VirtualShadowMaps.LevelPages)
}

// Late feedback can extend one cluster arrival's invalidation, once per level.
#test
{
    var caster = VirtualGeometry{clusters: 4, missing: 0b010}
    caster.clusterArrived(5, true)
    Swag.require(caster.dirty == 0b010 and caster.missing == 0)
    caster.dirty = 0

    Swag.require(caster.observeClusterFeedback(4, 0b010) and caster.dirty == 0)
    Swag.require(caster.observeClusterFeedback(4, 0b110) and caster.dirty == 0b100)
    caster.dirty = 0
    Swag.require(caster.observeClusterFeedback(4, 0b100) and caster.dirty == 0)

    Swag.require(not caster.observeClusterFeedback(5, 0b100) and caster.missing == 0b100)
    caster.clusterArrived(6, true)
    Swag.require(caster.dirty == 0b100)
    caster.dirty = 0
    Swag.require(not caster.observeClusterFeedback(5, 0b010) and caster.dirty == 0b010)
}

// Pages scrolled out of their level's window are free again. Turning the light frees every page,
// and a frame without the light drops it.
#test
{
    var bench: PageBench
    openBench(ref bench, 16)
    defer closeBench(ref bench)
    let maps = ref bench.maps
    mark(ref bench, 0, {0, 2, 4.896})
    mark(ref bench, pixelLevel(ref bench, Near), Near)
    runFrame(ref bench)
    Swag.require(maps.stats.drawn == 2 and maps.stats.resident == 2)

    // The finest level's window, 14 meters wide, leaves the first page behind.
    clearMarks(ref bench)
    mark(ref bench, pixelLevel(ref bench, Near), Near)
    runFrame(ref bench, eye: {10, 2, 5})
    Swag.require(maps.stats.requested == 1 and maps.stats.cached == 1 and maps.stats.resident == 1)

    clearMarks(ref bench)
    runFrame(ref bench, eye: {10, 2, 5}, direction: Vector3{0.1, -1, 0}.normalized())
    Swag.require(maps.lights[0].active and maps.stats.resident == 0)

    // A frame without the light drops it.
    maps.disable()
    Swag.require(not maps.lights[0].active and maps.stats.lights == 0)
}

// A page asked for out of the pages the CPU bounded its level to waits a frame, then its level
// draws over its whole window for a frame, which draws it.
#test
{
    var bench: PageBench
    openBench(ref bench, 16)
    defer closeBench(ref bench)
    let maps   = ref bench.maps
    let behind = Vector3{0, 0, 20}
    let level  = 6_u32
    let page   = pageOf(ref bench.placed, level, behind)
    Swag.require(not bench.placed.lights[0].regions[level].holds(page.x, page.y))
    mark(ref bench, level, behind, anywhere: true)
    runFrame(ref bench)
    Swag.require(maps.stats.requested == 1 and
                 maps.stats.drawn == 0 and
                 maps.stats.waiting == 1 and
                 maps.outsideGroups == (1_u32 << level))
    runFrame(ref bench)
    Swag.require(maps.stats.drawn == 1 and maps.stats.waiting == 0 and maps.outsideGroups == 0)
    runFrame(ref bench)
    Swag.require(maps.stats.cached == 1 and maps.stats.slots == 0)
}

// The late marks a frame writes after its allocation, as the transparent surfaces do, ask for
// their pages on the next frame, which clears them. The CPU learns of them as pages left waiting,
// which the frame after gives a slot, while the passes still mark them; the late marks of a frame
// that starts the state over ask for nothing.
#test
{
    var bench: PageBench
    openBench(ref bench, 16)
    defer closeBench(ref bench)
    let maps = ref bench.maps
    let near = pixelLevel(ref bench, Near)
    mark(ref bench, near, Near, toLate: true)
    runFrame(ref bench)
    Swag.require(maps.stats.requested == 0 and maps.stats.drawn == 0)
    runFrame(ref bench)
    Swag.require(maps.stats.requested == 1 and maps.stats.waiting == 1, "a late mark asks for no page on the next frame")
    clearMarks(ref bench)
    runFrame(ref bench)
    Swag.require(maps.stats.requested == 1 and maps.stats.drawn == 1, "a waiting late mark has no slot on the frame after")
    runFrame(ref bench)
    Swag.require(maps.stats.requested == 0, "the next frame keeps the late marks it took")
    mark(ref bench, near, Near, toLate: true)
    runFrame(ref bench)
    clearMarks(ref bench)
    maps.clearState = true
    runFrame(ref bench)
    Swag.require(maps.stats.requested == 0, "a frame that starts the state over takes the late marks written before it")
}

// Record texel +8 of a light names the filter pools, the sampler of their tints and the buffer of
// the frame's late marks once the frame knows them, zero before. A page slot draws its tints into
// the tile of the staging filters where it draws its depths in the staging texture, at a quarter
// of its size.
#test
{
    var bench: PageBench
    openBench(ref bench, 16)
    defer closeBench(ref bench)
    runFrame(ref bench)
    let maps = ref bench.maps

    var grid: LightGrid
    grid.virtualRecords[0] = maps.writeRecord(0, ref grid.virtualWords, {}, 0)
    let first = cast(u64, grid.virtualRecords[0] + 8) * 4
    for word in 4_u32
    {
        Swag.require(grid.virtualWords[first + word] == 0, "the record names filter pools or marks before the frame knows them")
    }

    maps.filterSampler = 7
    maps.patchRecords(ref grid, 12)
    Swag.require(grid.virtualWords[first] == 0 and grid.virtualWords[first + 1] == 0, "the record names filter pools that do not exist")
    Swag.require(grid.virtualWords[first + 2] == 7 and grid.virtualWords[first + 3] == 12, "the record lost the sampler of the tints or the marks")

    let depth = VirtualShadowMaps.stagingTile(VirtualShadowMaps.StagingColumns + 3)
    let tint  = VirtualShadowMaps.filterTile(VirtualShadowMaps.StagingColumns + 3)
    Swag.require(tint.x * 4 == depth.x and tint.y * 4 == depth.y and tint.width == VirtualShadowMaps.FilterTexels, "a slot draws its tints away from its depths")
}

// Returns whether the world box `box` reaches the tile of the page `view` draws, as the culling of
// the page slots tests it.
func reachesPage(view: Matrix4x4, box: WorldBox)->bool
{
    if box.extent.x < 0
    {
        return false
    }

    for axis in 2
    {
        let clip  = box.center.x * view.m[0, axis] + box.center.y * view.m[1, axis] + box.center.z * view.m[2, axis] + view.m[3, axis]
        let reach = box.extent.x * Math.abs(view.m[0, axis]) + box.extent.y * Math.abs(view.m[1, axis]) + box.extent.z * Math.abs(view.m[2, axis])
        if Math.abs(clip) - reach > 1
        {
            return false
        }
    }

    return true
}

// Each page slot draws only the casters whose boxes reach the page it received, and a slot that
// received no page draws none: the triangle at the origin in the slot of the finest page that
// holds it, the one behind in the slot of the page of its level, and each in no slot left empty.
#test
{
    var bench: PageBench
    openBench(ref bench, 16)
    defer closeBench(ref bench)
    let maps = ref bench.maps
    let near = pixelLevel(ref bench, Near)
    let far  = pixelLevel(ref bench, Far)
    mark(ref bench, near, Near)
    mark(ref bench, near + 2, Near)
    mark(ref bench, far, Far)
    runFrame(ref bench)
    Swag.require(maps.stats.drawn == 3 and maps.slots > 3)
    Swag.require(maps.stats.drawingSlots == 3 and maps.stats.shortSlots == 0, "a page slot without a page draws")
    Swag.require(maps.stats.viewDraws == maps.slots * 2, "the culling of the slots skips casters of their views")

    let words  = stateWords(ref bench)
    let draws  = slotDrawWords(ref bench)
    let boxes  = bench.world.boxes.toSlice()
    var kept   = 0_u32
    var levels = 0_u32
    for group in maps.groups
    {
        for slot in group.first until group.first + group.count
        {
            let at     = VirtualShadowMaps.Slots + slot * 4
            let counts = [draws[slot * 10 + 1], draws[slot * 10 + 6]]
            if words[at] == 0
            {
                Swag.require(counts[0] == 0 and counts[1] == 0, "a page slot without a page draws a caster")
                continue
            }

            let x    = cast #bit (s32, words[at + 2])
            let y    = cast #bit (s32, words[at + 3])
            let view = maps.pageView(group.light, group.level, x, y)
            for box in 2
            {
                Swag.require(counts[box] == (reachesPage(view, boxes[box]) ? 1 : 0), "a page slot draws a caster away from its page, or misses one that reaches it")
                kept += counts[box]
            }

            if group.level == near
            {
                Swag.require(counts[0] == 1 and counts[1] == 0, "the finest page of the triangle at the origin draws the one behind it")
                levels |= 1
            }
            else if group.level == far
            {
                Swag.require(counts[0] == 0 and counts[1] == 1, "the page of the triangle behind draws the one at the origin")
                levels |= 2
            }
        }
    }

    Swag.require(levels == 3 and kept == maps.stats.casterDraws and kept < maps.stats.viewDraws)
}

// A burst of asset arrivals must preserve gaps between distant changed casters.
#test
{
    var maps: VirtualShadowMaps
    maps.lights[0].windows[0] = {-64, -64}
    for _ in VirtualShadowMaps.MaxInvalidations
    {
        maps.invalidations.add({0, 0, {-64, -64, -63, -63}, false})
    }

    maps.invalidations.add({0, 0, {60, 60, 63, 63}, false})
    maps.invalidations.add({0, 0, {-1, -1, 0, 0}, true})
    maps.mergeInvalidations()
    Swag.require(maps.invalidations.count == 6)
    var pages = 0_u32
    for change in maps.invalidations
    {
        pages += change.rect.count()
        Swag.require(change.moving or not change.rect.holds(0, 0))
    }

    Swag.require(pages == 24)
}

// Rectangles merge while a frame lists them, so that a burst of any size holds a bounded list
// that still covers the first and the last change.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(32)
    placeSun(ref maps, ref world)
    maps.invalidations.clear()
    maps.invalidateBox(world.boxes[0])
    let first = maps.invalidations.toSlice()[0]
    var peak  = 0_u64
    for _ in VirtualShadowMaps.HeldInvalidations * 2
    {
        maps.invalidateBox(world.boxes[1])
        peak = Math.max(peak, maps.invalidations.count)
    }

    let last = maps.invalidations.back()
    Swag.require(peak <= VirtualShadowMaps.HeldInvalidations)
    maps.mergeInvalidations()
    Swag.require(maps.invalidations.count <= VirtualShadowMaps.MaxInvalidations)
    for change in [first, last]
    {
        var covered = 0_u32
        for merged in maps.invalidations where merged.light == change.light and merged.level == change.level
        {
            covered += merged.rect.intersection(change.rect).count()
        }

        Swag.require(covered >= change.rect.count(), "a merged list lost a changed page")
    }
}

// Only the instances that move keep the placement they had.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(32)
    placeSun(ref maps, ref world)
    Swag.require(maps.placed.isEmpty())

    let first = world.instanceOf(0)
    world.setTransform(first, Matrix4x4.createTranslation({1, 0, 0}))
    placeSun(ref maps, ref world)
    Swag.require(maps.placed.count == 1 and maps.placed.contains(first.slot))
    world.remove(first)
    placeSun(ref maps, ref world)
    Swag.require(maps.placed.isEmpty())
}

// The grid survives both directions of a dynamic resolution step. Only the sampling footprint changes.
#test
{
    var maps:  VirtualShadowMaps
    var world: RenderWorld
    twoTriangles(ref world)
    var camera = benchCamera({0, 2, 5})
    camera.gridScale  = camera.pixelScale
    camera.pixelScale *= 2
    var casters: Bounds
    casters.add(Vector3{-20, -1, -20})
    casters.add(Vector3{20, 4, 20})
    let lights: [1] VirtualLightInput = [{0, {0, -1, 0}, casters}]
    maps.update(ref world, camera, lights, {})
    let exponent = maps.lights[0].exponent
    let levels   = maps.lights[0].levels
    for scale in [1_f32, 2_f32]
    {
        camera.pixelScale = camera.gridScale * scale
        maps.update(ref world, camera, lights, {})
        Swag.require(maps.lights[0].exponent == exponent and maps.lights[0].levels == levels)
        Swag.require(maps.lights[0].events == 0 and maps.pixelScale == camera.pixelScale)
    }
}

// The tints of a page hold every caster that filters light: such a caster draws its pages whole
// as it keeps moving, while an opaque one draws its layer of them alone.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    placeSun(ref maps, ref world)
    maps.staticPool = {1}
    let moved = [world.instanceOf(0), world.instanceOf(1)]
    for step in 2
    {
        for handle in moved
        {
            world.setTransform(handle, Matrix4x4.createTranslation({0.1 * cast(f32, step + 1), 0, 0}))
        }

        placeSun(ref maps, ref world)
    }

    Swag.require(maps.movingCount == 2 and maps.layered)
    Swag.require(not maps.invalidations.isEmpty())
    for invalidation in maps.invalidations
    {
        Swag.require(invalidation.moving)
    }

    // Only the second filters light. The log names the slots in the order of their moves.
    for handle in moved
    {
        world.setTransform(handle, Matrix4x4.createTranslation({0.4, 0, 0}))
    }

    placeSun(ref maps, ref world, filtering: [moved[1].slot])
    var whole, alone: u32
    for invalidation in maps.invalidations
    {
        whole += invalidation.moving ? 0 : 1
        alone += invalidation.moving ? 1 : 0
    }

    Swag.require(whole != 0 and alone != 0)
}

// The renderer tells the casters that filter light from the opaque ones by their materials.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
    var scene    = screenCube()
    scene.materials[0].alphaMode = .Blend
    scene.materials[0].baseColor = {1, 0, 0, 0.5}
    scene.meshes[0].primitives[0].material = 0
    scene.meshes.add(triangle())
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let opaque = world.add(1, {})
    Swag.require(renderer.castsShadowFilter(ref world, 0))
    Swag.require(not renderer.castsShadowFilter(ref world, opaque.slot))
    Swag.require(not renderer.castsShadowFilter(ref world, opaque.slot + 1))
}
