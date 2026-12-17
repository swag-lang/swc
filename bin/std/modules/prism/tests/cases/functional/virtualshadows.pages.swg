#global private

using Core, Core.Math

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

// Returns a world of two triangles, one at the origin and one 6 meters along X.
func twoTriangles(world: *RenderWorld)
{
    var scene: Scene
    scene.meshes.add(triangle())
    scene.nodes.add(Node{mesh: 0})
    scene.nodes.add(Node{mesh: 0, translation: {6, 0, 0}})
    scene.roots.add(0)
    scene.roots.add(1)
    world.extract(ref scene)
}

// Brings `maps` to a frame of one sun traveling `direction` over casters `top` meters high, seen
// from `eye` looking down minus Z, drawing at most `budget` pages, the streamed geometry of the
// instances `streamed` changed.
func frame(maps: *VirtualShadowMaps, world: *const RenderWorld, eye: Vector3 = {0, 2, 5}, direction: Vector3 = {0, -1, 0}, budget: u32 = 256, top: f32 = 4, streamed: [..] const u32 = [])
{
    var casters: Bounds
    casters.add(Vector3{-20, -1, -20})
    casters.add(Vector3{20, top, 20})
    let lights: [1] VirtualLightInput = [{0, direction, casters}]
    let camera = VirtualCamera{eye, {0, 0, -1}, 0.0045, 0.1, 50}
    maps.update(world, camera, lights, {enabled: true, pagesPerFrame: budget}, streamed)
}

// Makes the windows of the newest frame of `maps` those of marks asking for no page.
func beginMarks(maps: *VirtualShadowMaps)
{
    maps.marks.resize(VirtualShadowMaps.MarkWords)
    maps.marks.fill(0)
    maps.marksSnapshot = maps.snapshot
    maps.hasMarks      = true
}

// Returns the page of level `level` of the sun that holds the world point `point`.
func pageOf(maps: *const VirtualShadowMaps, level: u32, point: Vector3)->{x: s32, y: s32}
{
    let light = ref maps.lights[0]
    let lit   = light.rotation.transformPoint(point)
    let size  = VirtualShadowMaps.levelTexel(light, level) * VirtualShadowMaps.PageInterior
    return {Math.floorS32(lit.x / size), Math.floorS32(lit.y / size)}
}

// Asks for the page of level `level` of the sun that holds `point`, as the marking pass does.
func mark(maps: *VirtualShadowMaps, level: u32, point: Vector3)
{
    let page  = pageOf(maps, level, point)
    let index = cast(u64, level) * VirtualShadowMaps.LevelPages + cast(u64, (page.y & 127) * 128 + (page.x & 127))
    maps.marks[index / 32] |= 1_u32 << cast(u32, index % 32)
}

// Returns the entry of the page of level `level` of the sun that holds `point`.
func entryOf(maps: *const VirtualShadowMaps, level: u32, point: Vector3)->u32
{
    let page = pageOf(maps, level, point)
    return maps.lights[0].entries[VirtualShadowMaps.entryIndex(level, page.x, page.y)]
}

// Levels span the near to the far plane: a pixel of 0.45 millimeters at the near plane, and of
// 22.5 centimeters at the far plane. A frame without marks asks for nothing and serves nothing.
// The pages marked are allocated and drawn, then cached while nothing changes.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(16)
    frame(ref maps, ref world)
    Swag.require(maps.lights[0].active and maps.lights[0].exponent == -12 and maps.lights[0].levels == 10)
    Swag.require(maps.stats.lights == 1 and maps.stats.poolPages == 16 and maps.stats.requested == 0)
    Swag.require(maps.stats.drawn == 0 and maps.stats.primed == 0 and maps.free.count == 16)

    beginMarks(ref maps)
    mark(ref maps, 5, {0.5, 0.5, 0})
    mark(ref maps, 5, {6.5, 0.5, 0})
    mark(ref maps, 2, {0, 0, 0})
    frame(ref maps, ref world)
    Swag.require(maps.stats.requested == 3 and maps.stats.drawn == 3 and maps.stats.cached == 0)
    Swag.require(maps.stats.resident == 3 and maps.stats.primed == 1 and maps.free.count == 13)
    Swag.require(maps.pages[maps.draws[0]].level == 5 and maps.pages[maps.draws[2]].level == 2)
    Swag.require((entryOf(ref maps, 5, {0.5, 0.5, 0}) & VirtualShadowMaps.Drawn) != 0)
    Swag.require(maps.lights[0].drawnPages[5] == 2 and maps.lights[0].drawnPages[2] == 1)

    frame(ref maps, ref world)
    Swag.require(maps.stats.requested == 3 and maps.stats.cached == 3 and maps.stats.drawn == 0)
    Swag.require(maps.stats.invalidated == 0 and maps.stats.resident == 3)

    // The record points each level with a drawn page at its table, which names the physical page.
    var words: Array!{u32}
    let first  = maps.writeRecord(0, ref words, {})
    let tables = VirtualShadowMaps.RecordTexels + 10
    Swag.require(first == 0 and words.count == cast(u64, tables + 2 * VirtualShadowMaps.TableTexels) * 4)
    let windows = VirtualShadowMaps.RecordTexels
    Swag.require(words[(windows + 2) * 4 + 2] == tables and words[(windows + 5) * 4 + 2] == tables + VirtualShadowMaps.TableTexels)
    Swag.require(words[(windows + 0) * 4 + 2] == Swag.U32.Max and words[(windows + 9) * 4 + 2] == Swag.U32.Max)
    let page  = pageOf(ref maps, 5, {0.5, 0.5, 0})
    let local = VirtualShadowMaps.entryIndex(5, page.x, page.y) - 5 * VirtualShadowMaps.LevelPages
    let pair  = words[cast(u64, tables + VirtualShadowMaps.TableTexels) * 4 + local / 2]
    let value = (local & 1) != 0 ? pair >> 16 : pair & 0xFFFF
    Swag.require(value == (entryOf(ref maps, 5, {0.5, 0.5, 0}) & 0xFFFF) and value != 0)

    // Every drawn page made stale draws again.
    maps.invalidateDrawn()
    frame(ref maps, ref world)
    Swag.require(maps.stats.drawn == 3 and maps.stats.cached == 0)
}

// A frame draws at most its budget, the coarsest level first, and the rest waits for the next
// frame.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(16)
    frame(ref maps, ref world)
    beginMarks(ref maps)
    mark(ref maps, 2, {0, 0, 0})
    mark(ref maps, 5, {0.5, 0.5, 0})
    frame(ref maps, ref world, budget: 1)
    Swag.require(maps.stats.requested == 2 and maps.stats.drawn == 1 and maps.stats.waiting == 1)
    Swag.require(maps.pages[maps.draws[0]].level == 5 and maps.stats.resident == 1)
    frame(ref maps, ref world, budget: 1)
    Swag.require(maps.stats.drawn == 1 and maps.stats.cached == 1 and maps.stats.waiting == 0)
    Swag.require(maps.pages[maps.draws[0]].level == 2 and maps.stats.resident == 2)
}

// A full pool gives the room of the page asked for the longest ago to a new page, and never that
// of a page the frame asks for.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(2)
    frame(ref maps, ref world)
    beginMarks(ref maps)
    mark(ref maps, 5, {0.5, 0.5, 0})
    mark(ref maps, 5, {6.5, 0.5, 0})
    frame(ref maps, ref world)
    Swag.require(maps.stats.drawn == 2 and maps.free.isEmpty())

    beginMarks(ref maps)
    mark(ref maps, 5, {-5.5, 0.5, 0})
    frame(ref maps, ref world)
    Swag.require(maps.stats.requested == 1 and maps.stats.evicted == 1 and maps.stats.drawn == 1)
    Swag.require(maps.stats.resident == 2 and maps.stats.waiting == 0)

    beginMarks(ref maps)
    mark(ref maps, 5, {0.5, 0.5, 0})
    mark(ref maps, 5, {6.5, 0.5, 0})
    mark(ref maps, 5, {-5.5, 0.5, 0})
    frame(ref maps, ref world)
    Swag.require(maps.stats.requested == 3 and maps.stats.cached == 2 and maps.stats.waiting == 1)
    Swag.require(maps.stats.evicted == 0 and maps.stats.drawn == 0)
}

// Moving an instance redraws only the pages its box touches, before and after the move; adding
// one where no page is drawn redraws nothing.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(16)
    frame(ref maps, ref world)
    beginMarks(ref maps)
    mark(ref maps, 5, {0.5, 0.5, 0})
    mark(ref maps, 5, {6.5, 0.5, 0})
    frame(ref maps, ref world)
    Swag.require(maps.stats.drawn == 2)

    world.setTransform(world.instanceOf(0), Matrix4x4.createTranslation({0.1, 0, 0}))
    frame(ref maps, ref world)
    Swag.require(maps.stats.invalidated == 1 and maps.stats.drawn == 1 and maps.stats.cached == 1)
    Swag.require(maps.pages[maps.draws[0]].x == pageOf(ref maps, 5, {0.5, 0.5, 0}).x)

    frame(ref maps, ref world)
    Swag.require(maps.stats.invalidated == 0 and maps.stats.drawn == 0 and maps.stats.cached == 2)

    discard world.add(0, Matrix4x4.createTranslation({30, 0, 30}))
    frame(ref maps, ref world)
    Swag.require(maps.stats.invalidated == 0 and maps.stats.drawn == 0 and maps.stats.cached == 2)

    // Casters past the depth range of the pages make every page stale.
    frame(ref maps, ref world, top: 40)
    Swag.require(maps.stats.drawn == 2 and maps.stats.cached == 0)
}

// An instance whose streamed levels of detail or clusters changed redraws only the pages its box
// touches, as a moving one does, though it stays where it is.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(16)
    frame(ref maps, ref world)
    beginMarks(ref maps)
    mark(ref maps, 5, {0.5, 0.5, 0})
    mark(ref maps, 5, {6.5, 0.5, 0})
    frame(ref maps, ref world)
    Swag.require(maps.stats.drawn == 2)

    let streamed: [1] u32 = [world.instanceOf(1).slot]
    frame(ref maps, ref world, streamed: streamed)
    Swag.require(maps.stats.invalidated == 1 and maps.stats.drawn == 1 and maps.stats.cached == 1)
    Swag.require(maps.pages[maps.draws[0]].x == pageOf(ref maps, 5, {6.5, 0.5, 0}).x)

    frame(ref maps, ref world)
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
    maps.update(ref world, VirtualCamera{{0, 2, 5}, {0, 0, -1}, 0.0045, 0.1, 50}, lights, {enabled: true})

    var words: Array!{u32}
    let soft = 7 * 4
    discard maps.writeRecord(0, ref words, {maxPenumbra: 16})
    Swag.require(cast #bit (f32, words[soft]) == 16 and cast #bit (f32, words[soft + 1]) == 2)
    Swag.require(cast #bit (f32, words[soft + 2]) == VirtualShadowMaps.LevelBlend and cast #bit (f32, words[soft + 3]) == 0.05)
    Swag.require(cast #bit (f32, words[23]) == cast(f32, VirtualShadowMaps.SoftTexels))

    words.clear()
    discard maps.writeRecord(0, ref words, {maxPenumbra: 4})
    Swag.require(cast #bit (f32, words[soft]) == 4 and cast #bit (f32, words[soft + 1]) == 0)

    words.clear()
    discard maps.writeRecord(0, ref words, {maxPenumbra: 400})
    Swag.require(cast #bit (f32, words[soft + 1]) == cast(f32, VirtualShadowMaps.WideLevels))

    words.clear()
    discard maps.writeRecord(0, ref words, {softShadows: false})
    Swag.require(cast #bit (f32, words[soft]) == 0 and cast #bit (f32, words[soft + 1]) == 0)
}

// Pages scrolled out of their level's window are free again, and a camera that moved too far
// serves no light from its pages. Turning the light frees every page, and earlier marks no
// longer ask for any.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(16)
    frame(ref maps, ref world)
    beginMarks(ref maps)
    mark(ref maps, 0, {0, 2, 5})
    mark(ref maps, 5, {0.5, 0.5, 0})
    frame(ref maps, ref world)
    Swag.require(maps.stats.drawn == 2 and maps.stats.resident == 2)

    frame(ref maps, ref world, eye: {4, 2, 5})
    Swag.require(maps.stats.requested == 1 and maps.stats.cached == 1 and maps.stats.resident == 1)
    Swag.require(maps.stats.primed == 0 and maps.cut and maps.free.count == 15)

    let generation = maps.lights[0].generation
    frame(ref maps, ref world, eye: {4, 2, 5}, direction: Vector3{0.1, -1, 0}.normalized())
    Swag.require(maps.lights[0].generation != generation and maps.lights[0].active)
    Swag.require(maps.stats.requested == 0 and maps.stats.resident == 0 and maps.free.count == 16)

    // A frame without the light drops it.
    maps.disable()
    Swag.require(not maps.lights[0].active and maps.stats.lights == 0)
}

// Record texel +8 of a light names the filter pools, the sampler of their tints and the buffer of
// the frame's marks once the frame knows them, zero before. The tile of a page in the filter
// pools lies where its tile lies in the depth pool, at a quarter of its size, and the tints of
// every tile are unknown once the drawn pages are invalidated.
#test
{
    var world: RenderWorld
    twoTriangles(ref world)
    var maps: VirtualShadowMaps
    maps.resetPool(16)
    frame(ref maps, ref world)

    var grid: LightGrid
    grid.virtualRecords[0] = maps.writeRecord(0, ref grid.virtualWords, {})
    let first = cast(u64, grid.virtualRecords[0] + 8) * 4
    for word in 4
    {
        Swag.require(grid.virtualWords[first + word] == 0, "the record names filter pools or marks before the frame knows them")
    }

    maps.filterSampler = 7
    maps.patchRecords(ref grid, 12)
    Swag.require(grid.virtualWords[first] == 0 and grid.virtualWords[first + 1] == 0, "the record names filter pools that do not exist")
    Swag.require(grid.virtualWords[first + 2] == 7 and grid.virtualWords[first + 3] == 12, "the record lost the sampler of the tints or the marks")

    maps.poolSize = 4 * VirtualShadowMaps.PageTexels
    let region = maps.filterRegion(6)
    Swag.require(region.x == 2 * VirtualShadowMaps.FilterTexels and region.y == VirtualShadowMaps.FilterTexels, "the tile of a page in the filter pools is not where its depths are")
    Swag.require(region.width == VirtualShadowMaps.FilterTexels and region.height == VirtualShadowMaps.FilterTexels)

    maps.tinted.resize(16)
    maps.tinted.fill(0)
    maps.invalidateDrawn()
    Swag.require(maps.tinted[3] == VirtualShadowMaps.TintedFirst | VirtualShadowMaps.TintedSecond, "a failed frame leaves the tints of the filter pools known")
    maps.poolSize = 0
}
