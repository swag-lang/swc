#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// The atlas hands out disjoint power-of-two squares until it is full, and starts over each frame.
#test
{
    var atlas: ShadowAtlas
    atlas.reset(1024)
    var tiles: Array!{AtlasTile}
    tiles.add(atlas.allocate(512))
    for 4
    {
        tiles.add(atlas.allocate(256))
    }

    tiles.add(atlas.allocate(512))
    tiles.add(atlas.allocate(512))
    for tile in tiles
    {
        Swag.require(tile.size != 0 and tile.x + tile.size <= 1024 and tile.y + tile.size <= 1024)
    }

    for a, i in tiles
    {
        for b, j in tiles where i < j
        {
            let apart = a.x + a.size <= b.x or b.x + b.size <= a.x or a.y + a.size <= b.y or b.y + b.size <= a.y
            Swag.require(apart, "two atlas tiles overlap")
        }
    }

    Swag.require(atlas.allocate(128).size == 0)
    Swag.require(atlas.allocate(2048).size == 0)

    atlas.reset(1024)
    Swag.require(atlas.allocate(1024).size == 1024)
}

// Plans the cascades of the sun of `world` seen from `view` into `maps` and `grid`.
func cascadesOf(maps: *ShadowMaps, grid: *LightGrid, world: *RenderWorld, view: LightView)
{
    grid.build(world, view)
    maps.atlasSize = 4096
    var settings: ShadowSettings
    settings.cascadeDistance = 40
    maps.plan(grid, settings, Bounds{min: {-30, -1, -30}, max: {30, 8, 30}})
}

// Returns the half width of shadow view `index`, in world units.
func halfWidth(maps: *const ShadowMaps, index: u64)->f32
{
    let m = maps.views[index].viewProjection.m
    return 1 / Math.sqrt(m[0, 0] * m[0, 0] + m[1, 0] * m[1, 0] + m[2, 0] * m[2, 0])
}

// Returns where the world origin falls in the atlas, in texels, through shadow view `index`.
func originTexel(grid: *const LightGrid, index: u32)->Vector2
{
    let words = grid.shadowViews[index].words
    func at(words: [24] u32, index: u32)->f32 => cast #bit (f32, words[index])
    return {at(words, 12) / at(words, 15) * 4096, at(words, 13) / at(words, 15) * 4096}
}

// Cascades are stable: turning the camera keeps their size, and moving it moves them by whole
// texels, so the shadow texels stay put on the world.
#test
{
    var world: RenderWorld
    let sun = Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0.5}, {0, 1, 0}).inverted()
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)

    var maps: ShadowMaps
    var grid: LightGrid
    var view = gridView()
    cascadesOf(ref maps, ref grid, ref world, view)
    Swag.require(maps.viewCount == 4 and grid.gpuLights[0].words[11] == 0 and grid.gpuLights[0].words[14] == 4)
    Swag.require(grid.uniforms.directional[1] == 0 and grid.uniforms.directional[2] == 4)
    for cascade in 3
    {
        Swag.require(grid.uniforms.cascadeSplits[cascade] < grid.uniforms.cascadeSplits[cascade + 1])
    }

    Swag.require(Math.abs(grid.uniforms.cascadeSplits[3] - 40) < 1e-3)

    var sizes: [4] f32
    var texels: [4] Vector2
    for cascade in 4
    {
        sizes[cascade]  = halfWidth(maps, cascade)
        texels[cascade] = originTexel(grid, cascade)
    }

    // Turned: every cascade keeps its size.
    view.view = Matrix4x4.createLookAt({0, 2, 10}, {4, 1, 0}, {0, 1, 0})
    cascadesOf(ref maps, ref grid, ref world, view)
    for cascade in 4
    {
        Swag.require(Math.abs(halfWidth(maps, cascade) - sizes[cascade]) < sizes[cascade] * 1e-5)
    }

    // Moved by a fraction of a texel: the origin stays at the same place within a texel.
    view.view = Matrix4x4.createLookAt({0.013, 2.007, 10.021}, {0.013, 0.007, 0.021}, {0, 1, 0})
    cascadesOf(ref maps, ref grid, ref world, view)
    for cascade in 4
    {
        let moved = originTexel(grid, cascade)
        let shift = moved - texels[cascade]
        Swag.require(Math.abs(shift.x - Math.round(shift.x)) < 0.02 and Math.abs(shift.y - Math.round(shift.y)) < 0.02,
                     "a cascade moved by part of a texel")
    }
}

// Point and spot lights share the view budget by how much of the screen they light: a point light
// takes six views, and the lights left out are unshadowed.
#test
{
    var world: RenderWorld
    for index in 12
    {
        let depth = cast(f32, index) * 3
        discard world.addLight(Light{kind: .Point, intensity: 50, range: 4}, Matrix4x4.createTranslation({0, 1, -depth}))
    }

    var spot = Light{kind: .Spot, intensity: 50, range: 4}
    discard world.addLight(spot, Matrix4x4.createTranslation({2, 1, 4}))

    var grid: LightGrid
    grid.build(ref world, gridView())
    var maps: ShadowMaps
    maps.atlasSize = 4096
    var settings: ShadowSettings
    settings.localViews = 20
    maps.plan(ref grid, settings, Bounds{min: {-30, -1, -30}, max: {30, 8, 30}})

    // The nearest lights are the largest on screen: the spot and the three nearest point lights.
    Swag.require(maps.viewCount == 19)
    var shadowed = 0
    for light, index in grid.gpuLights
    {
        let views = light.words[14]
        if light.words[11] == Swag.U32.Max
        {
            Swag.require(views == 0)
            continue
        }

        shadowed += 1
        Swag.require(views == (index == 12 ? 1 : 6))
        Swag.require(index == 12 or index < 3, "a farther light took the view budget")
    }

    Swag.require(shadowed == 4)
}
