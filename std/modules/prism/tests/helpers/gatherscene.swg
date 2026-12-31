#global #[Swag.StrictSafety]
#global internal

using Core

// The scene behind the tests of the final gather: an atlas whose probes stand on its surfaces.
#[Swag.NoCopy]
struct GatherScene
{
    scene: ScreenScene
    atlas: Array!{Shading.F32x4}
}

impl GatherScene
{
    const TilesX = ScreenScene.Width / 16 + 1
    const TilesY = ScreenScene.Height / 16 + 1
    const Width  = TilesX * 4
    const Height = TilesY * 13

    func create(seed = 0_u32)->GatherScene
    {
        var result = GatherScene{scene: ScreenScene.create()}
        var random: Random.Generator
        if seed != 0
        {
            random.seedU32(seed)
        }

        result.atlas.resize(cast(u64, Width) * Height)
        for tile in TilesX * TilesY
        {
            // Some tiles have less than four probes.
            for slot in tile % 6 == 0 ? 2_u32 : 4_u32
            {
                result.addProbe(tile, slot, ref random)
            }
        }

        return result
    }

    private mtd addProbe(tile, slot: u32, random: *Random.Generator)
    {
        let x     = Math.min(tile % TilesX * 16 + random.nextU32() % 16, ScreenScene.Width - 1)
        let y     = Math.min(tile / TilesX * 16 + random.nextU32() % 16, ScreenScene.Height - 1)
        let depth = .scene.depth[y * ScreenScene.Width + x]
        if depth >= 1
        {
            return
        }

        let view      = ref .scene.view
        let world     = view.worldPosition(Shading.texelCenter([cast(s32, x), cast(s32, y)], view.viewport.xy), depth)
        let normal    = Shading.decodeOctahedral(.scene.normals[y * ScreenScene.Width + x].xy)
        let footprint = 2 * view.spread(view.linearDepth(depth)) / (Math.abs(view.projection.y) * view.viewport.y)
        .put(tile, slot, 0, [world.x, world.y, world.z, 1])
        .put(tile, slot, 1, [normal.x, normal.y, normal.z, random.nextF32(0.9, 1.1)])
        .put(tile, slot, 2, [cast(f32, x), cast(f32, y), footprint, tile % 3 == 0 ? 0.0_f32 : random.nextF32()])
        for row in 3_u32 to 4
        {
            .put(tile, slot, row, [random.nextF32(0, 2), random.nextF32() < 0.3 ? 0.0_f32 : 1.0_f32, random.nextF32(0, 2), random.nextF32(0, 2)])
        }

        for row in 5_u32 until 13
        {
            .put(tile, slot, row, [random.nextF32(), random.nextF32(), random.nextF32(), random.nextF32(0.05, 0.2)])
        }
    }

    private mtd put(tile, slot, row: u32, value: Shading.F32x4)
    {
        .atlas[(tile / TilesX * 13 + row) * Width + tile % TilesX * 4 + slot] = value
    }
}
